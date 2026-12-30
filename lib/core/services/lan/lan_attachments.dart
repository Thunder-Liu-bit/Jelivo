import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../../../utils/kelivo_file_uri.dart';
import '../../../utils/sandbox_path_resolver.dart';
import '../../database/chat_database_repository.dart';
import '../../models/message_part.dart';
import '../backup/backup_sha256.dart';
import 'lan_channel.dart';

const _limit = 8 * 1024 * 1024 * 1024;
const _chunk = 256 * 1024;
final _hashPattern = RegExp(r'^[a-f0-9]{64}$');
final _extension = RegExp(r'^\.[a-z0-9]{1,10}$');

class LanAttachments {
  LanAttachments(
    this.root,
    this.cache,
    this.channel,
    this.repository,
    this.onBytes,
  );

  final Directory root;
  final Directory cache;
  final LanChannel channel;
  final ChatDatabaseRepository repository;
  final void Function(int bytes) onBytes;
  final _byPath = <String, String>{};
  final _missing = <String, int>{};
  final _files = <String, ({String uri, File file, int size})>{};
  int sent = 0;
  int received = 0;
  bool _swept = false;

  Future<String> _hash(File file) async {
    final hash = await backupSha256
        .bind(
          file.openRead().map((bytes) {
            channel.check();
            return bytes;
          }),
        )
        .first;
    return hash.toString();
  }

  Future<LanMap?> describe(MessagePart part) async {
    if (part is ImagePart && part.unavailable ||
        part is FilePart && part.unavailable) {
      return null;
    }
    final uri = switch (part) {
      ImagePart(:final uri) || FilePart(:final uri) => uri,
      _ => throw const FormatException(),
    };
    final canonical = KelivoFileUri.isKelivoFileUri(uri)
        ? uri
        : KelivoFileUri.encodeFromAbsolute(uri, root: root.path);
    if (canonical == null) return null;
    final segments = KelivoFileUri.decodeToSegments(canonical);
    if (segments == null || !{'upload', 'images'}.contains(segments.first)) {
      return null;
    }
    var hash = _byPath[canonical];
    if (hash == null) {
      final file = await SandboxPathResolver.managedFile(
        canonical,
        contentRoot: root.path,
      );
      if (file == null) {
        // Restore only a previously verified, content-addressed download.
        final match = RegExp(
          r'^kelivo-file:///upload/lan-([a-f0-9]{64})\.[a-z0-9]{1,10}$',
        ).firstMatch(canonical);
        if (match == null) return null;
        hash = match[1]!;
        final size = await repository.lanBlobSize(hash);
        if (size == null) return null;
        _missing[hash] = size;
      } else {
        final size = await file.length();
        if (size > _limit) return null;
        hash = await repository.lanFileHash(file, canonical, _hash);
        _files[hash] = (uri: canonical, file: file, size: size);
      }
      _byPath[canonical] = hash;
    }
    final ext = p.extension(segments.last).toLowerCase();
    return {
      'kind': part.kind,
      'hash': hash,
      'size': _files[hash]?.size ?? _missing[hash]!,
      'ext': _extension.hasMatch(ext) ? ext : '.bin',
      if (part is FilePart) 'name': part.name,
      'mime': part is FilePart ? part.mime : (part as ImagePart).mime,
    };
  }

  String uriFor(String hash) => _files[hash]!.uri;

  bool needsRepair(LanMap row) =>
      _missing.isNotEmpty &&
      (row['parts'] as List).cast<LanMap>().any(
        (p) => _missing.containsKey(p['hash']),
      );

  /// The offer is derived solely from messages on this page. A receiver
  /// cannot request a path, or even an unrelated hash known to this device.
  Map<String, LanMap> _offers(List<LanMap> page) {
    final offers = <String, LanMap>{};
    for (final row in page) {
      for (final part in (row['parts'] as List).cast<LanMap>()) {
        if (part['kind'] != 'file' && part['kind'] != 'image') continue;
        final hash = part['hash'] as String;
        final size = part['size'] as int;
        if (!_hashPattern.hasMatch(hash) ||
            !_extension.hasMatch(part['ext'] as String) ||
            size < 0 ||
            size > _limit) {
          throw const FormatException();
        }
        offers[hash] = part;
      }
    }
    return offers;
  }

  Future<void> send(List<LanMap> page) async {
    final offers = _offers(page);
    if (offers.isEmpty) return;
    final needs =
        (await channel.read('need', wait: const Duration(minutes: 5)))['files']
            as LanMap;
    for (final item in needs.entries) {
      final file = _files[item.key];
      final offset = item.value as int;
      if (!offers.containsKey(item.key) ||
          file == null ||
          offset < 0 ||
          offset > file.size ||
          sent + file.size - offset > _limit) {
        throw const FormatException();
      }
      final safe = await SandboxPathResolver.managedFile(
        file.uri,
        contentRoot: root.path,
      );
      if (safe == null || await safe.length() != file.size) {
        throw const FormatException();
      }
      final input = await safe.open();
      try {
        await input.setPosition(offset);
        var left = file.size - offset;
        while (left > 0) {
          final data = await input.read(min(left, _chunk));
          if (data.isEmpty) throw const FormatException();
          await channel.bytes(data);
          sent += data.length;
          left -= data.length;
          onBytes(data.length);
        }
      } finally {
        await input.close();
      }
    }
  }

  Future<Directory> _directory(Directory parent, String name) async {
    final dir = Directory(p.join(parent.path, name));
    await dir.create(recursive: true);
    if (!p.equals(
      await dir.resolveSymbolicLinks(),
      p.join(await parent.resolveSymbolicLinks(), name),
    )) {
      throw const FormatException();
    }
    return dir;
  }

  Future<void> receive(List<LanMap> page) async {
    final offers = _offers(page);
    if (offers.isEmpty) return;
    final needs = <String, int>{};
    final partials = <String, File>{};
    final upload = await _directory(root, 'upload');
    final staging = await _directory(cache, 'kelivo-chat-sync');
    if (!_swept) {
      _swept = true;
      final cutoff = DateTime.now().subtract(const Duration(days: 2));
      await for (final item in staging.list(followLinks: false)) {
        if (item is File &&
            RegExp(r'^[a-f0-9]{64}\.part$').hasMatch(p.basename(item.path))) {
          try {
            if ((await item.lastModified()).isBefore(cutoff)) {
              await item.delete();
            }
          } on FileSystemException {
            // A concurrent platform cache sweep may have removed it.
          }
        }
      }
    }
    for (final entry in offers.entries) {
      final hash = entry.key;
      final size = entry.value['size'] as int;
      if (_files[hash]?.size == size && !_missing.containsKey(hash)) continue;
      final uri = 'kelivo-file:///upload/lan-$hash${entry.value['ext']}';
      final present = await SandboxPathResolver.managedFile(
        uri,
        contentRoot: root.path,
      );
      if (present != null &&
          await present.length() == size &&
          await _hash(present) == hash) {
        await repository.rememberLanBlob(hash, size);
        _missing.remove(hash);
        _files[hash] = (uri: uri, file: present, size: size);
        continue;
      }
      final partial = File(p.join(staging.path, '$hash.part'));
      final type = await FileSystemEntity.type(
        partial.path,
        followLinks: false,
      );
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.file) {
        throw const FormatException();
      }
      final length = await partial.exists() ? await partial.length() : 0;
      if (length > size) await partial.delete();
      needs[hash] = length > size ? 0 : length;
      partials[hash] = partial;
    }
    await channel.send('need', {'files': needs});
    for (final entry in needs.entries) {
      final hash = entry.key;
      final part = offers[hash]!;
      final size = part['size'] as int;
      final partial = partials[hash]!;
      var left = size - entry.value;
      if (received + left > _limit) throw const FormatException();
      final out = await partial.open(mode: FileMode.append);
      try {
        while (left > 0) {
          final bytes = await channel.receive(limit: min(_chunk, left));
          await out.writeFrom(bytes);
          left -= bytes.length;
          received += bytes.length;
          onBytes(bytes.length);
        }
        await out.flush();
      } finally {
        await out.close();
      }
      if (await _hash(partial) != hash) {
        await partial.delete();
        throw const FormatException();
      }
      final name = 'lan-$hash${part['ext']}';
      final target = File(p.join(upload.path, name));
      if (await FileSystemEntity.type(target.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw const FileSystemException('Existing file does not match');
      }
      // The app cache may be on another volume. Publish only a complete file
      // in the content directory, never a partial at the final URI.
      final temp = await upload.createTemp('.lan-');
      try {
        final copy = await partial.copy(p.join(temp.path, name));
        await copy.rename(target.path);
      } finally {
        await temp.delete(recursive: true);
      }
      await partial.delete();
      await repository.rememberLanBlob(hash, size);
      _missing.remove(hash);
      final uri = 'kelivo-file:///upload/$name';
      _files[hash] = (uri: uri, file: target, size: size);
      _byPath[uri] = hash;
    }
  }
}
