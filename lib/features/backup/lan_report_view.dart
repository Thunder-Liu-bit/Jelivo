import 'dart:async';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/providers/auto_lan_provider.dart';
import '../../core/services/chat/chat_service.dart';
import '../../core/services/lan/lan_chat_sync.dart';
import '../../core/services/lan/lan_settings.dart';
import '../../l10n/app_localizations.dart';
import '../../shared/widgets/snackbar.dart';
import '../../utils/platform_utils.dart';
import '../../utils/utf16_safe_cut.dart';
import '../home/widgets/conversation_location_actions.dart';
import 'widgets/backup_category_labels.dart';

/// A settings-only round needs its own receipt, even with zero chat rows.
List<String> lanSettingsLines(
  AppLocalizations l,
  LanRoundReport report, {
  bool details = false,
}) {
  final s = report.settings;
  return [
    if (s.changed) l.lanSettingsTotals(s.sent, s.received),
    if (details && s.transferred.isNotEmpty)
      s.transferred.map((category) => category.label(l)).join(' · '),
    if (s.held > 0) l.lanSettingsHeld(s.held),
    if (details && s.retained.isNotEmpty)
      s.retained.map((category) => category.label(l)).join(' · '),
    if (s.unsupported) l.lanSettingsUnsupported,
    if (s.issue case final issue?)
      switch (issue) {
        LanSettingsIssue.unavailable => l.lanSettingsUnavailable,
        LanSettingsIssue.tooLarge => l.lanSettingsTooLarge,
        LanSettingsIssue.invalid => l.lanSettingsInvalid,
        LanSettingsIssue.changed => l.lanSettingsDeferred,
        LanSettingsIssue.write => l.lanSettingsWriteFailed,
        LanSettingsIssue.refresh => l.lanSettingsRefreshFailed,
        LanSettingsIssue.receipt => l.lanSettingsReceiptFailed,
      },
    if (s.checked && !s.hasActivity) l.lanSettingsChecked,
  ];
}

List<String> lanRoundLines(AppLocalizations l, LanRoundReport report) {
  final settings = lanSettingsLines(l, report);
  return [
    if (report.interrupted)
      l.lanReportUnconfirmed
    else if (settings.isEmpty ||
        report.changedCount + report.attentionCount > 0)
      l.lanReportSummary(report.changedCount, report.attentionCount),
    ...settings,
  ];
}

String lanPhaseLabel(AppLocalizations l, ChatSyncPhase phase) =>
    switch (phase) {
      ChatSyncPhase.scanning => l.lanDeltaScan,
      ChatSyncPhase.comparing => l.lanReportCompare,
      ChatSyncPhase.sending => l.lanReportSend,
      ChatSyncPhase.receiving => l.lanReportReceive,
      ChatSyncPhase.saving => l.lanReportSave,
      ChatSyncPhase.confirming => l.lanDeltaConfirm,
    };

String _explain(AppLocalizations l, SyncNote note) => switch (note) {
  SyncNote.busy => l.lanReasonBusy,
  SyncNote.subtask => l.lanReasonSubtask,
  SyncNote.changed => l.lanReasonChanged,
  SyncNote.archived => l.lanReasonArchived,
  SyncNote.peerPaused => l.lanReasonPeerPaused,
  SyncNote.peerSkipped => l.lanReasonPeerSkipped,
  SyncNote.deleted => l.lanReasonDeleted,
  SyncNote.filesDisabled => l.lanReasonFilesDisabled,
  SyncNote.fileUnavailable => l.lanReasonFileUnavailable,
  SyncNote.unsupported => l.lanReasonUnsupported,
  SyncNote.oversized => l.lanReasonOversized,
  SyncNote.peerVersion => l.lanReasonPeerVersion,
  SyncNote.historyMismatch => l.lanReasonHistoryMismatch,
  SyncNote.revisionMismatch => l.lanReasonRevisionMismatch,
  SyncNote.deletionProtected => l.lanReasonDeletionProtected,
  SyncNote.revisionHeld => l.lanReasonRevisionHeld,
  SyncNote.contextInvalid => l.lanReasonContextInvalid,
  SyncNote.contextHeld => l.lanReasonContextHeld,
  SyncNote.assistantUnavailable => l.lanReasonAssistantUnavailable,
  SyncNote.interrupted => l.lanReasonInterrupted,
  SyncNote.localTitle => l.lanReasonLocalTitle,
  SyncNote.localOwner => l.lanReasonLocalOwner,
  SyncNote.localSelection => l.lanReasonLocalSelection,
};

String _bytes(int n) => n >= 1048576
    ? '${(n / 1048576).toStringAsFixed(2)} MiB'
    : n >= 1024
    ? '${(n / 1024).toStringAsFixed(1)} KiB'
    : '$n B';

String _elapsed(Duration d) =>
    '${d.inMinutes.toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

String _when(BuildContext context, DateTime time) {
  final local = time.toLocal();
  final date = MaterialLocalizations.of(context).formatShortDate(local);
  final clock = TimeOfDay.fromDateTime(local).format(context);
  return '$date · $clock';
}

/// Tick only this label. Transfer progress callbacks are not timers and
/// several seconds may pass with no bytes while a peer prepares its index.
class LanTransferClock extends StatefulWidget {
  const LanTransferClock({
    super.key,
    required this.elapsed,
    required this.bytes,
  });
  final Duration Function() elapsed;
  final int Function() bytes;
  @override
  State<LanTransferClock> createState() => _LanTransferClockState();
}

class _LanTransferClockState extends State<LanTransferClock> {
  late final Timer _timer;
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = widget.bytes();
    return Text(
      [
        _elapsed(widget.elapsed()),
        if (bytes > 0)
          '${AppLocalizations.of(context)!.lanReportBytes} ${_bytes(bytes)}',
      ].join(' · '),
      style: Theme.of(context).textTheme.bodySmall,
    );
  }
}

/// Optional provider: never creates a session or enables a new platform.
class LanSidebarReceipt extends StatelessWidget {
  const LanSidebarReceipt({super.key});
  @override
  Widget build(BuildContext context) {
    final sync = context.read<AutoLanProvider?>();
    if (sync == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        final l = AppLocalizations.of(context)!;
        final report = sync.lastReport ?? sync.last?.report;
        if (!sync.paired || report?.finishedAt == null) {
          return const SizedBox.shrink();
        }
        final needsReview =
            report!.interrupted ||
            report.attentionCount > 0 ||
            report.settings.attention;
        final summary = lanRoundLines(l, report).join('\n');
        final time = TimeOfDay.fromDateTime(report.finishedAt!).format(context);
        return Tooltip(
          message: report.interrupted ? l.lanReportUnconfirmed : summary,
          child: TextButton(
            onPressed: () => showLanReports(context, sync: sync),
            child: Row(
              children: [
                Icon(
                  needsReview ? LucideIcons.circleAlert : LucideIcons.refreshCw,
                  size: 16,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    [
                      l.lanReportTitle,
                      time,
                      if (report.interrupted || report.settings.attention)
                        l.lanReportReview
                      else if (needsReview)
                        '${l.lanReportReview} ${report.attentionCount}',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Icon(LucideIcons.chevronRight, size: 16),
              ],
            ),
          ),
        );
      },
    );
  }
}

Future<void> showLanReports(
  BuildContext context, {
  AutoLanProvider? sync,
  LanRoundReport? manual,
}) {
  assert((sync == null) != (manual == null));
  final chat = context.read<ChatService?>();
  final desktop = PlatformUtils.isDesktopTarget;
  final panel = _LanReports(
    chat: chat,
    sync: sync,
    manual: manual,
    desktop: desktop,
  );
  if (!desktop) {
    return Navigator.of(
      context,
      rootNavigator: true,
    ).push<void>(MaterialPageRoute(builder: (_) => panel));
  }
  return showDialog<void>(
    context: context,
    builder: (_) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(width: 600, height: 680, child: panel),
    ),
  );
}

class _LanReports extends StatefulWidget {
  const _LanReports({
    required this.chat,
    required this.sync,
    required this.manual,
    required this.desktop,
  });
  final ChatService? chat;
  final AutoLanProvider? sync;
  final LanRoundReport? manual;
  final bool desktop;
  @override
  State<_LanReports> createState() => _LanReportsState();
}

class _LanReportsState extends State<_LanReports> {
  LanRoundReport? _selected;

  @override
  Widget build(BuildContext context) {
    final sync = widget.sync;
    return ListenableBuilder(
      listenable: Listenable.merge([sync, widget.chat]),
      builder: (context, _) {
        final l = AppLocalizations.of(context)!;
        final rounds = widget.manual == null
            ? sync!.recentRounds
            : [widget.manual!];
        final report = rounds.contains(_selected)
            ? _selected
            : rounds.firstOrNull ?? sync?.last?.report;
        final details = report?.details.toList() ?? const <ChatSyncDetail>[];
        final canSync =
            sync != null &&
            !sync.editing &&
            !sync.runningOnce &&
            switch (sync.state) {
              AutoLanState.online ||
              AutoLanState.paused ||
              AutoLanState.onceFailed ||
              AutoLanState.offline => true,
              _ => false,
            };
        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: !widget.desktop,
            title: Text(l.lanReportTitle),
            actions: [if (widget.desktop) const CloseButton()],
          ),
          body: report == null
              ? Center(child: Text(l.lanAutoReset))
              : ListView.builder(
                  key: ObjectKey(report),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                  itemCount: details.length + 1,
                  itemBuilder: (ctx, i) {
                    if (i > 0) {
                      final detail = details[i - 1];
                      return _ReportRow(
                        key: ValueKey(detail.id),
                        detail: detail,
                        chat: widget.chat,
                      );
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (rounds.length > 1)
                          DropdownButton<LanRoundReport>(
                            isExpanded: true,
                            value: report,
                            onChanged: (item) => setState(
                              () => _selected = item == rounds.first
                                  ? null
                                  : item,
                            ),
                            items: [
                              for (final (index, r) in rounds.indexed)
                                DropdownMenuItem(
                                  value: r,
                                  child: Text(
                                    '#${rounds.length - index}  ${_when(context, r.finishedAt!)}  ·  ${_elapsed(r.elapsed)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                          )
                        else if (report.finishedAt != null)
                          Text(
                            '${_when(context, report.finishedAt!)}  ·  ${_elapsed(report.elapsed)}',
                          ),
                        const SizedBox(height: 8),
                        if (report.interrupted)
                          Text(
                            l.lanReportUnconfirmed,
                            style: TextStyle(
                              color: Theme.of(ctx).colorScheme.error,
                            ),
                          ),
                        Text(
                          l.lanReportSummary(
                            report.changedCount,
                            report.attentionCount,
                          ),
                          style: Theme.of(ctx).textTheme.titleMedium,
                        ),
                        Text(l.lanReportTotals(report.sent, report.received)),
                        for (final line in lanSettingsLines(
                          l,
                          report,
                          details: true,
                        ))
                          Text(line),
                        if (report.folderDefinitions > 0)
                          Text(
                            '${l.lanReportFolders} · ${report.folderDefinitions}',
                          ),
                        if (report.sentBytes + report.receivedBytes > 0)
                          Text(
                            '${l.lanReportBytes}  ↑ ${_bytes(report.sentBytes)}  ↓ ${_bytes(report.receivedBytes)}',
                          ),
                        if (sync != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            l.lanReportRetention,
                            style: Theme.of(ctx).textTheme.bodySmall,
                          ),
                        ],
                        const Divider(height: 24),
                      ],
                    );
                  },
                ),
          bottomNavigationBar: sync == null || report == null
              ? null
              : SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: sync.state == AutoLanState.syncing
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(lanPhaseLabel(l, sync.phase)),
                              LanTransferClock(
                                elapsed: () => sync.elapsed,
                                bytes: () => sync.transferredBytes,
                              ),
                              const LinearProgressIndicator(),
                            ],
                          )
                        : OutlinedButton(
                            onPressed: canSync ? sync.syncNow : null,
                            child: Text(l.lanAutoNow),
                          ),
                  ),
                ),
        );
      },
    );
  }
}

String _counts(AppLocalizations l, SyncTally t) => [
  if (t.messages > 0) '${l.lanReportMessages} ${t.messages}',
  if (t.versions > 0) '${l.lanReportVersions} ${t.versions}',
  if (t.edits > 0) '${l.lanReportEdits} ${t.edits}',
  if (t.repairs > 0) '${l.lanReportRepairs} ${t.repairs}',
].join(' · ');

class _ReportRow extends StatelessWidget {
  const _ReportRow({super.key, required this.detail, required this.chat});
  final ChatSyncDetail detail;
  final ChatService? chat;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final d = detail;
    final local = chat?.getListedConversation(d.id);
    final sent = [
      if (d.createdThere) l.lanReportCreated,
      if (d.titleChangedThere) l.lanReportRenamed,
      if (d.sent.total > 0) _counts(l, d.sent),
      if (d.sentHistory) l.lanReportHistory,
    ];
    final received = [
      if (d.createdHere) l.lanReportCreated,
      if (d.titleChangedHere) l.lanReportRenamed,
      if (d.received.total > 0) _counts(l, d.received),
      if (d.receivedHistory) l.lanReportHistory,
      if (d.folderChanged) l.lanReportAssigned,
      if (d.orderChanged) l.lanReportOrder,
    ];
    final reasons = [
      for (final note in d.notes.where((n) => n.needsAttention))
        _explain(l, note),
      for (final note in d.notes.where((n) => !n.needsAttention))
        _explain(l, note),
    ];
    final summary = [
      if (received.isNotEmpty)
        '${l.lanReportReceived} · ${received.join(' · ')}',
      if (sent.isNotEmpty) '${l.lanReportSent} · ${sent.join(' · ')}',
      if (d.awaitingAck > 0) '${l.lanReportPending} · ${d.awaitingAck}',
      if (d.sentBytes + d.receivedBytes > 0)
        '${l.lanReportBytes}  ↑ ${_bytes(d.sentBytes)}  ↓ ${_bytes(d.receivedBytes)}',
    ];
    // Keep the first explanation visible even when collapsed. Never repeat
    // it in the body or truncate advice that has no other place to appear.
    final lines = [
      ...reasons,
      if (reasons.isEmpty && d.sent.rows + d.received.rows > 0)
        l.lanReportTotals(d.sent.rows, d.received.rows),
      ...summary,
    ];
    final title = Text(
      local?.title ?? l.lanReportUnknown,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    final subtitle = lines.isEmpty
        ? null
        : Text(
            lines.first,
            style: d.needsAttention
                ? TextStyle(color: Theme.of(context).colorScheme.error)
                : null,
          );
    if (local == null && lines.length <= 1) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: title,
        subtitle: subtitle,
      );
    }
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      expandedAlignment: AlignmentDirectional.centerStart,
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      title: title,
      subtitle: subtitle,
      children: [
        for (final line in lines.skip(1))
          Padding(padding: const EdgeInsets.only(top: 6), child: Text(line)),
        if (local != null)
          Wrap(
            children: [
              if (d.versionSample != null)
                TextButton(
                  onPressed: () => _inspect(context, chat!, versions: true),
                  child: Text(l.lanReportViewVersions),
                ),
              if (d.receivedHistory ||
                  d.sentHistory ||
                  d.notes.contains(SyncNote.contextHeld) ||
                  d.notes.contains(SyncNote.contextInvalid))
                TextButton(
                  onPressed: () => _inspect(context, chat!, versions: false),
                  child: Text(l.lanReportViewHistory),
                ),
              TextButton.icon(
                onPressed: () => copyConversationLocation(context, chat!, d.id),
                icon: const Icon(LucideIcons.link, size: 16),
                label: Text(l.chatLinkCopy),
              ),
            ],
          ),
      ],
    );
  }

  // Read the current local records only on demand. Do not fetch originals,
  // select a revision, undo a summary or unarchive on a diagnostic screen.
  Future<void> _inspect(
    BuildContext context,
    ChatService chat, {
    required bool versions,
  }) async {
    final l = AppLocalizations.of(context)!;
    final id = detail.id;
    if (chat.getListedConversation(id) == null) return;
    final items = <({DateTime time, String text, bool active})>[];
    try {
      if (versions) {
        final headers = await chat.loadVersionHeadersForRevisions(id, {
          detail.versionSample!,
        });
        if (headers.isEmpty ||
            !headers.any((m) => m.id == detail.versionSample)) {
          throw StateError('missing_revision');
        }
        final group = headers.first.groupId ?? headers.first.id;
        final selected = chat.getVersionSelections(id)[group];
        final active =
            headers.where((m) => m.version == selected).lastOrNull ??
            headers.reduce((a, b) => a.version > b.version ? a : b);
        final messages = await chat.loadMessagesByIds(
          headers.map((m) => m.id).toList(),
        );
        for (final m in messages) {
          if (m.conversationId != id || (m.groupId ?? m.id) != group) continue;
          items.add((
            time: m.timestamp,
            text: m.content,
            active: m.id == active.id,
          ));
        }
      } else {
        final history = await chat.loadContextOperations(id, refresh: true);
        for (final op in history.reversed) {
          if (op.isCompression && !op.revoked) {
            items.add((time: op.createdAt, text: op.summary, active: false));
          }
        }
      }
    } catch (_) {
      if (context.mounted) showAppSnackBar(context, message: l.chatLinkMissing);
      return;
    }
    if (!context.mounted || chat.getListedConversation(id) == null) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          versions ? l.lanReportViewVersions : l.lanReportViewHistory,
        ),
        content: SizedBox(
          width: 480,
          height: 360,
          child: ListenableBuilder(
            listenable: chat,
            builder: (context, _) {
              if (chat.getListedConversation(id) == null) {
                return Text(l.chatLinkMissing);
              }
              if (items.isEmpty) {
                return Text(
                  versions ? l.chatLinkMissing : l.contextOperationsEmpty,
                );
              }
              return ListView.builder(
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final item = items[index];
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          [
                            _when(context, item.time),
                            if (item.active) l.contextOperationActive,
                          ].join(' · '),
                          style: Theme.of(ctx).textTheme.labelMedium,
                        ),
                        const SizedBox(height: 4),
                        SelectableText(
                          item.text.isEmpty
                              ? l.chatLinkEmpty
                              : truncateHeadUtf16Safe(item.text, 4096),
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l.commonClose),
          ),
        ],
      ),
    );
  }
}
