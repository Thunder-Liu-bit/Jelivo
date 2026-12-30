part of 'lan_chat_sync.dart';

/// Local observations only. None of these fields are sent to a peer, logged
/// or persisted. In particular a peer's generic skip is NOT a busy diagnosis.
enum SyncNote {
  busy,
  subtask,
  changed,
  archived,
  peerPaused,
  peerSkipped,
  deleted,
  filesDisabled,
  fileUnavailable,
  unsupported,
  oversized,
  peerVersion,
  historyMismatch,
  revisionMismatch,
  deletionProtected,
  revisionHeld,
  contextInvalid,
  contextHeld,
  assistantUnavailable,
  interrupted,
  localTitle,
  localOwner,
  localSelection;

  bool get needsAttention => switch (this) {
    localTitle || localOwner || localSelection => false,
    _ => true,
  };
}

/// A revision already present at the destination is an edit. The first
/// revision of a new group is a new message; its siblings are versions.
final class SyncTally {
  int messages = 0;
  int versions = 0;
  int edits = 0;
  int repairs = 0;
  int get rows => messages + versions + edits;
  int get total => rows + repairs;
}

final class ChatSyncDetail {
  ChatSyncDetail(this.id);
  final String id;
  final notes = <SyncNote>{};
  final sent = SyncTally();
  final received = SyncTally();
  int sentBytes = 0;
  int receivedBytes = 0;
  int awaitingAck = 0;
  // One stable local revision to inspect a merged version group on demand.
  String? versionSample;
  bool receivedHistory = false;
  bool sentHistory = false;
  bool folderChanged = false;
  bool createdHere = false;
  bool createdThere = false;
  bool titleChangedHere = false;
  bool titleChangedThere = false;
  bool orderChanged = false;
  bool get needsAttention => notes.any((note) => note.needsAttention);
  bool get hasChanges =>
      sent.total + received.total > 0 ||
      receivedHistory ||
      sentHistory ||
      folderChanged ||
      createdHere ||
      createdThere ||
      titleChangedHere ||
      titleChangedThere ||
      orderChanged;
}

/// Only IDs and counters are retained. Resolve titles against the current
/// database at display time so renames, archives and deletions are respected.
final class LanRoundReport {
  final _details = <String, ChatSyncDetail>{};
  final _watch = Stopwatch();
  DateTime? finishedAt;
  bool confirmed = false;
  final settings = LanSettingsResult();
  int folderDefinitions = 0;
  int sentBytes = 0;
  int receivedBytes = 0;
  int sent = 0;
  int received = 0;

  Duration get elapsed => _watch.elapsed;
  bool get interrupted => finishedAt != null && !confirmed;
  int get attentionCount =>
      _details.values.where((d) => d.needsAttention).length;
  int get changedCount => _details.values.where((d) => d.hasChanges).length;
  bool get hasActivity =>
      interrupted ||
      _details.isNotEmpty ||
      folderDefinitions > 0 ||
      settings.hasActivity;
  ChatSyncDetail? operator [](String id) => _details[id];
  ChatSyncDetail _chat(String id) =>
      _details.putIfAbsent(id, () => ChatSyncDetail(id));
  void _note(String id, SyncNote note) => _chat(id).notes.add(note);

  Iterable<ChatSyncDetail> get details sync* {
    for (final needsAttention in [true, false]) {
      for (final entry in _details.values) {
        if (entry.needsAttention == needsAttention) yield entry;
      }
    }
  }

  void _finish(ChatSyncResult result) {
    _watch.stop();
    finishedAt = DateTime.now();
    // The legacy result counts transmitted repair frames as sent rows,
    // but excludes them from received rows. Keep this view symmetric.
    sent = _details.values.fold(0, (n, d) => n + d.sent.rows);
    received = _details.values.fold(0, (n, d) => n + d.received.rows);
    sentBytes = result.sentBytes;
    receivedBytes = result.receivedBytes;
    // A preference that intentionally differs is useful context for a
    // merge, but isn't new activity on subsequent idle scans.
    _details.removeWhere(
      (_, d) =>
          !d.hasChanges &&
          !d.needsAttention &&
          d.sentBytes + d.receivedBytes == 0 &&
          d.awaitingAck == 0,
    );
  }
}

/// The destination's sets are initialized once per chat, never per page.
/// Counts advance after a transaction (incoming) or a validated ACK (outgoing).
final class _SyncCounter {
  _SyncCounter(List<LanMap> destination, this.plan, this.tally)
    : _known = {for (final row in destination) row['id'] as String},
      _groups = {
        for (final row in destination) (row['group'] ?? row['id']) as String,
      };
  final ChatPlan plan;
  final SyncTally tally;
  final Set<String> _known;
  final Set<String> _groups;

  /// Returns true for a new version of a group already at the destination.
  bool add(String id, String? group) {
    if (plan.repair.contains(id)) {
      tally.repairs++;
    } else if (!_known.add(id)) {
      tally.edits++;
    } else if (_groups.add(group ?? id)) {
      tally.messages++;
    } else {
      tally.versions++;
      return true;
    }
    return false;
  }
}

/// Scoped to the current pairing. Heartbeats and identical pause-only scans
/// must not steadily push a real transfer or a lost receipt out of view.
final class LanReportHistory {
  static const limit = 6;
  final _rounds = <LanRoundReport>[];
  List<LanRoundReport> get rounds => List.unmodifiable(_rounds);
  LanRoundReport? get latest => _rounds.firstOrNull;

  void clear() => _rounds.clear();

  void add(LanRoundReport report) {
    if (report.finishedAt == null) return;
    // A later successful check must clear a stale retry/upgrade warning even
    // when the previous attempt wrote every value before losing its receipt.
    final resolved =
        report.settings.checked &&
        !report.settings.attention &&
        (latest?.settings.deferred == true ||
            latest?.settings.unsupported == true);
    if (!report.hasActivity && !resolved) return;
    if (report.confirmed &&
        report.settings.unsupported &&
        report._details.isEmpty &&
        report.folderDefinitions == 0 &&
        latest?.settings.unsupported == true) {
      // Old peers repeat the same capability on every full check. The
      // previous receipt already shows that warning alongside real work.
      return;
    }
    if (!report.interrupted &&
        !report.settings.changed &&
        report.folderDefinitions == 0 &&
        report.changedCount == 0) {
      final existing = _rounds.indexWhere(
        (r) =>
            r.confirmed &&
            !r.settings.changed &&
            r.settings.unsupported == report.settings.unsupported &&
            r.settings.issue == report.settings.issue &&
            setEquals(r.settings.retained, report.settings.retained) &&
            r.settings.held == report.settings.held &&
            r.folderDefinitions == 0 &&
            r.changedCount == 0 &&
            r._details.length == report._details.length &&
            report._details.values.every(
              (d) => setEquals(d.notes, r[d.id]?.notes),
            ),
      );
      if (existing >= 0) _rounds.removeAt(existing);
    }
    _rounds.insert(0, report);
    if (_rounds.length > limit) _rounds.removeLast();
  }
}
