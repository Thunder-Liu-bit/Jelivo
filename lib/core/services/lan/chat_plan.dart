import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;

import '../../models/chat_message.dart';
import '../../models/message_part.dart';
import '../backup/backup_sha256.dart';
import 'lan_attachments.dart';
import 'lan_channel.dart';

String lanEncodedHash(List<int> bytes) =>
    backupSha256.convert(bytes).toString();
String lanHash(Object value) => lanEncodedHash(utf8.encode(jsonEncode(value)));
String localFingerprint(ChatMessage message) => lanHash(message.toJson());

// Local translations, token accounting and timing are not body edits. The
// original full hash still authenticates every byte of a transferred row.
String lanBodyHash(LanMap wire) => lanHash([
  wire['id'],
  wire['conversationId'],
  wire['role'],
  wire['groupId'],
  wire['parts'],
  wire['quotes'],
]);

bool validLanId(String id) =>
    id.isNotEmpty &&
    id.length <= 256 &&
    id != '.' &&
    id != '..' &&
    !id.contains(RegExp(r'[/\\\x00-\x1f]'));

/// Keep the wire representation independent of local paths, row IDs, SQL
/// orders, time zone and the device's attachment registry.
Future<LanMap?> projectMessage(
  ChatMessage message,
  LanAttachments? files, {
  void Function()? onFileBlocked,
}) async {
  if (message.isStreaming || !validLanId(message.id)) return null;
  final parts = <LanMap>[];
  for (final part in message.parts) {
    if (part is ImagePart || part is FilePart) {
      final descriptor = await files?.describe(part);
      if (descriptor == null) {
        onFileBlocked?.call();
        return null;
      }
      parts.add(descriptor);
    } else {
      if (part is MalformedPart || part is UnknownPart) return null;
      parts.add({'kind': part.kind, 'payload': part.encodePayload()});
    }
  }
  final value = message.toJson()
    ..remove('content')
    ..remove('reasoningText')
    ..['parts'] = parts
    ..['timestamp'] = message.timestamp.toUtc().toIso8601String()
    ..['reasoningStartAt'] = message.reasoningStartAt?.toUtc().toIso8601String()
    ..['reasoningFinishedAt'] = message.reasoningFinishedAt
        ?.toUtc()
        .toIso8601String();
  return value;
}

ChatMessage decodeLanMessage(LanMap value, LanAttachments? files) {
  final parts = <LanMap>[];
  for (final part in (value['parts'] as List).cast<LanMap>()) {
    final kind = part['kind'] as String;
    if (kind == 'image' || kind == 'file') {
      if (files == null) throw const FormatException();
      final uri = files.uriFor(part['hash'] as String);
      final mime = part['mime'] as String?;
      final MessagePart attachment = kind == 'image'
          ? ImagePart(uri: uri, mime: mime)
          : FilePart(uri: uri, mime: mime, name: part['name'] as String);
      parts.add({'kind': kind, 'payload': attachment.encodePayload()});
    } else {
      final parsed = MessagePart.fromRow(kind, part['payload'] as String);
      if (parsed is UnknownPart) throw const FormatException();
      parts.add(part);
    }
  }
  final message = ChatMessage.fromJson({...value, 'parts': parts});
  if (!validLanId(message.id) || message.isStreaming || message.version < 0) {
    throw const FormatException();
  }
  return message;
}

enum ChatPlanBlock { history, revision, olderPeer, file, deletion }

final class ChatPlan {
  final send = <String, String>{};
  final receive = <String, String>{};
  final repair = <String>{};
  final agreement = <String, String>{};
  final order = <String>[];
  final held = <String>{};
  final versions = <String, int>{};
  final selections = <String, int>{};
  final selectionDifferences = <String>{};
  late String title;
  bool preservesTitles = false;
  bool preservesSelection = false;
  bool protectsDeletion = false;
  bool missingFiles = false;
  bool conflict = false;
  bool revisionHeld = false;
  bool get messageConflict => held.isNotEmpty;

  // A failed three-way merge must not advance the shared base. In particular,
  // forgetting a prior receipt would turn a local deletion into a new message.
  void retain(String id, Map<String, String> previous) {
    held.add(id);
    send.remove(id);
    receive.remove(id);
    final key = 'm:$id';
    agreement.remove(key);
    if (previous[key] case final hash?) agreement[key] = hash;
    conflict = true;
  }

  /// With no common ancestor, a divergent body is never overwritten.
  /// A missing revision previously present here is a possible local delete.
  /// Automatic deletion and resurrecting it are both out of scope.
  static ChatPlan? compare({
    required LanMap? local,
    required LanMap? remote,
    required List<LanMap> mine,
    required List<LanMap> theirs,
    required Map<String, String> previous,
    bool mergeRows = false,
    void Function(ChatPlanBlock)? onBlocked,
  }) {
    ChatPlan? block(ChatPlanBlock issue) {
      onBlocked?.call(issue);
      return null;
    }

    final plan = ChatPlan();
    final a = local?['title'] as String?;
    final b = remote?['title'] as String?;
    final left = {for (final r in mine) r['id']: r};
    final right = {for (final r in theirs) r['id']: r};
    final removed = (remote?['removed'] as List? ?? const []).toSet();
    final priorHistory =
        mergeRows &&
        mine.any(
          (row) =>
              row['base'] != null && row['base'] == right[row['id']]?['base'],
        );
    bool shared() =>
        priorHistory ||
        _sharedHistory(
          mine,
          theirs,
          forkedTails: mergeRows && local?['created'] == remote?['created'],
        );
    // A copied or imported chat can have a familiar name but a different
    // lineage. Neither the name nor the conversation ID alone is proof.
    if (a != null && b != null) {
      if (local!['id'] != remote!['id']) return block(ChatPlanBlock.history);
      // Ownership is local once a conversation exists, even for the
      // unbound conversations imported by the first preview.
      if (local['assistant'] != remote['assistant'] && !shared()) {
        return block(ChatPlanBlock.history);
      }
      final leftIds = {for (final r in mine) r['id']};
      if (mine.isNotEmpty &&
          theirs.isNotEmpty &&
          !theirs.any((r) => leftIds.contains(r['id'])) &&
          !(mergeRows &&
              (mine.any((r) => removed.contains(r['id'])) ||
                  theirs.any((r) => previous.containsKey('m:${r['id']}'))))) {
        return block(ChatPlanBlock.history);
      }
      if ((mine.isEmpty || theirs.isEmpty) &&
          local['created'] != remote['created']) {
        return block(ChatPlanBlock.history);
      }
    }
    plan.title = a ?? b!;
    if (a != null && b != null && a != b) {
      final base = previous['@'];
      if (base != null && base == remote!['base']) {
        if (base == lanHash(a)) {
          plan.title = b;
        } else if (base != lanHash(b)) {
          if (!shared()) return block(ChatPlanBlock.history);
          if (mergeRows) {
            plan.preservesTitles = true;
          } else {
            plan.conflict = true;
          }
        }
      } else {
        // With no agreed title we can exchange a verified common history
        // but must preserve both names. Otherwise isolate the entire chat.
        if (!shared()) return block(ChatPlanBlock.history);
        plan.preservesTitles = true;
      }
    }
    if (!plan.conflict && !plan.preservesTitles) {
      plan.agreement['@'] = lanHash(plan.title);
    }
    final slots = <(String, int), String>{};
    final rank = <String, int>{};
    final byId = <String, LanMap>{};
    for (final side in [mine, theirs]) {
      final seen = <String>{};
      for (final (i, row) in side.indexed) {
        final id = row['id'] as String;
        if (!validLanId(id) ||
            !seen.add(id) ||
            (row['hash'] as String).length != 64) {
          throw const FormatException();
        }
        final group = row['group'] as String?;
        final version = row['version'] as int;
        if (!mergeRows &&
            group != null &&
            slots.putIfAbsent((group, version), () => id) != id) {
          return block(ChatPlanBlock.olderPeer);
        }
        final prior = byId.putIfAbsent(id, () => row);
        if (prior['group'] != group ||
            (!mergeRows && prior['version'] != version)) {
          return block(ChatPlanBlock.revision);
        }
        if (i < (rank[id] ?? side.length)) rank[id] = i;
      }
    }
    for (final id in rank.keys) {
      if (plan.held.contains(id)) continue;
      final l = left[id], r = right[id];
      final x = l?['hash'] as String?, y = r?['hash'] as String?;
      final bodyX = mergeRows ? (l?['body'] as String? ?? x) : x;
      final bodyY = mergeRows ? (r?['body'] as String? ?? y) : y;
      final key = 'm:$id';
      final missingHere = l?['missing'] == true;
      final missingThere = r?['missing'] == true;
      if (missingHere || missingThere) {
        if (x != y || missingHere == missingThere) {
          if (!mergeRows) return block(ChatPlanBlock.file);
          plan.missingFiles = true;
          plan.retain(id, previous);
          continue;
        }
        // Both peers must exclude a file-only repair from source edits
        // when one side is also sending a new compression.
        plan.repair.add(id);
        if (missingHere) {
          plan.receive[id] = y!;
        } else {
          plan.send[id] = x!;
        }
      }
      if (bodyX == bodyY) {
        plan.agreement[key] = bodyX!;
      } else if (x == null || y == null) {
        // Both ends announce which IDs they previously held but now lack.
        if ((x == null && previous.containsKey(key)) ||
            (y == null && removed.contains(id))) {
          if (!mergeRows) return block(ChatPlanBlock.deletion);
          plan.protectsDeletion = true;
          plan.retain(id, previous);
          continue;
        }
        if (x == null) {
          plan.receive[id] = y!;
        } else {
          plan.send[id] = x;
        }
        plan.agreement[key] = (bodyX ?? bodyY)!;
      } else {
        final base = l!['base'];
        if (base != null &&
            base == r!['base'] &&
            (base == x || base == bodyX)) {
          plan.receive[id] = y;
          plan.agreement[key] = bodyY!;
        } else if (base != null &&
            base == r!['base'] &&
            (base == y || base == bodyY)) {
          plan.send[id] = x;
          plan.agreement[key] = bodyX!;
        } else {
          plan.revisionHeld = true;
          plan.retain(id, previous);
        }
      }
    }
    if (mergeRows) {
      plan._mapVersions(mine, theirs, local, remote);
      // Use common messages as anchors. A gap on one device must not
      // reshuffle the surviving messages on every subsequent sync.
      final common = left.keys.where(right.containsKey).toList();
      if (listEquals(common, right.keys.where(left.containsKey).toList())) {
        var i = 0, j = 0;
        for (final anchor in [...common, null]) {
          while (true) {
            final l = i < mine.length ? mine[i] : null;
            final r = j < theirs.length ? theirs[j] : null;
            final takeLeft = l != null && l['id'] != anchor;
            final takeRight = r != null && r['id'] != anchor;
            if (!takeLeft && !takeRight) break;
            final row = !takeRight || takeLeft && _earlier(l, r)
                ? mine[i++]
                : theirs[j++];
            final id = row['id'] as String;
            if (left.containsKey(id) || plan.receive.containsKey(id)) {
              plan.order.add(id);
            }
          }
          if (anchor != null) {
            plan.order.add(anchor);
            i++;
            j++;
          }
        }
        return plan;
      }
    }
    plan.order.addAll(
      rank.keys.where(
        (id) =>
            !mergeRows || left.containsKey(id) || plan.receive.containsKey(id),
      ),
    );
    plan.order.sort((x, y) {
      final cmp = rank[x]!.compareTo(rank[y]!);
      return cmp == 0 ? x.compareTo(y) : cmp;
    });
    return plan;
  }

  // A revision ID is portable, its position in the version picker is local.
  // Offline edits can both request slot 2. Keep the old slots stable, allocate
  // only incoming collisions, and translate the selected revision by ID.
  void _mapVersions(
    List<LanMap> mine,
    List<LanMap> theirs,
    LanMap? local,
    LanMap? remote,
  ) {
    final occupied = <String, Set<int>>{};
    final maxima = <String, int>{};
    final localChoices = Map<String, int>.from(
      local?['selections'] as Map? ?? {},
    );
    final peerChoices = Map<String, int>.from(
      remote?['selections'] as Map? ?? {},
    );
    final left = <String, LanMap>{}, right = <String, LanMap>{};
    void index(
      List<LanMap> rows,
      Map<String, int> choices,
      Map<String, LanMap> selected,
      bool here,
    ) {
      for (final row in rows) {
        final id = row['id'] as String;
        final group = row['group'] as String? ?? id;
        final version = row['version'] as int;
        final prev = selected[group]?['version'] as int?;
        if (prev == null ||
            choices[group] == version ||
            (prev != choices[group] && version > prev)) {
          selected[group] = row;
        }
        if (here) {
          versions[id] = version;
          (occupied[group] ??= {}).add(version);
        }
        if ((maxima[group] ?? -1) < version) maxima[group] = version;
      }
    }

    index(mine, localChoices, left, true);
    index(theirs, peerChoices, right, false);
    for (final row in theirs) {
      final id = row['id'] as String;
      if (!receive.containsKey(id) || versions.containsKey(id)) continue;
      final group = row['group'] as String? ?? id;
      var slot = row['version'] as int;
      if (!(occupied[group] ??= {}).add(slot)) {
        slot = maxima[group]! + 1;
        maxima[group] = slot;
        occupied[group]!.add(slot);
      }
      versions[id] = slot;
    }
    for (final entry in right.entries) {
      final group = entry.key;
      final id = entry.value['id'] as String;
      final here = left[group];
      if (here != null && here['id'] != id) {
        selectionDifferences.add(group);
        // A new version may become the latest by number. Preserve a locally
        // selected alternative, including an implicit selection on a fork.
        if (localChoices.containsKey(group) ||
            send.containsKey(here['id']) ||
            (local?['context'] as List?)?.isNotEmpty == true) {
          preservesSelection = true;
          selections[group] = here['version'] as int;
          continue;
        }
      }
      if (versions[id] case final int value
          when peerChoices.containsKey(group) ||
              here != null && here['id'] != id) {
        selections[group] = value;
      }
    }
  }

  static bool _earlier(LanMap a, LanMap b) {
    final t = (a['time'] as int).compareTo(b['time'] as int);
    return t == 0
        ? (a['id'] as String).compareTo(b['id'] as String) < 0
        : t < 0;
  }

  static bool _sharedHistory(
    List<LanMap> mine,
    List<LanMap> theirs, {
    required bool forkedTails,
  }) {
    final shorter = mine.length < theirs.length ? mine : theirs;
    final longer = identical(shorter, mine) ? theirs : mine;
    if (shorter.isEmpty) return false;
    for (final (index, row) in shorter.indexed) {
      final peer = longer[index];
      if (row['id'] != peer['id'] ||
          (row['body'] ?? row['hash']) != (peer['body'] ?? peer['hash']) ||
          row['group'] != peer['group'] ||
          (row['body'] == null && row['version'] != peer['version'])) {
        // Only independent appends may diverge after a verified prefix.
        // A copied message later in a different history is not an anchor.
        if (!forkedTails || index == 0) return false;
        final rest = shorter.skip(index).map((r) => r['id']).toSet();
        return !longer.skip(index).any((r) => rest.contains(r['id']));
      }
    }
    return true;
  }
}
