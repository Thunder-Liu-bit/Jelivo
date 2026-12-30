import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';
import 'package:provider/provider.dart';

import '../../core/models/backup.dart';
import '../../core/providers/assistant_provider.dart';
import '../../core/providers/backup_provider.dart';
import '../../core/providers/auto_lan_provider.dart';
import '../../core/providers/local_snapshot_provider.dart';
import '../../core/providers/s3_backup_provider.dart';
import '../../core/providers/settings_provider.dart';
import '../../core/services/backup/backup_activity.dart';
import '../../core/services/backup/backup_cancel_token.dart';
import '../../core/services/backup/data_sync.dart';
import '../../core/services/backup/lan_sync.dart';
import '../../core/services/chat/chat_service.dart';
import '../../core/services/lan/lan_channel.dart';
import '../../core/services/lan/lan_chat_sync.dart';
import '../../core/services/lan/lan_settings.dart';
import '../../core/services/screen_wakelock.dart';
import '../../core/services/storage/storage_space.dart';
import '../../icons/lucide_adapter.dart';
import '../../l10n/app_localizations.dart';
import '../../utils/app_directories.dart';
import '../scan/pages/qr_scan_page.dart';
import 'lan_report_view.dart';
import 'backup_restart_dialog.dart';
import 'auto_lan_dialog.dart';

class LanSyncButton extends StatelessWidget {
  const LanSyncButton({super.key});
  @override
  Widget build(BuildContext context) {
    final backup = context.watch<BackupProvider>();
    final automatic = context.read<AutoLanProvider?>();
    final manual = OutlinedButton(
      onPressed: backup.busy
          ? null
          : () async {
              final cfg = context.read<SettingsProvider>().webDavConfig;
              final merged = await showDialog<bool>(
                context: context,
                barrierDismissible: false,
                builder: (_) => _LanDialog(backup, cfg),
              );
              if (merged == true && context.mounted) {
                await showBackupRestartRequiredDialog(
                  context,
                  skippedConversations: backup.skippedConversations,
                );
              }
            },
      child: Text(AppLocalizations.of(context)!.lanTitle),
    );
    if (automatic == null) return manual;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        manual,
        OutlinedButton.icon(
          onPressed: () => showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (_) => AutoLanDialog(sync: automatic),
          ),
          icon: const Icon(Lucide.RefreshCw),
          label: Text(AppLocalizations.of(context)!.lanAuto),
        ),
      ],
    );
  }
}

class _LanDialog extends StatefulWidget {
  final BackupProvider backup;
  final WebDavConfig cfg;
  const _LanDialog(this.backup, this.cfg);
  @override
  State<_LanDialog> createState() => _LanDialogState();
}

enum _Step {
  pairing,
  preparing,
  waiting,
  transferring,
  verifying,
  confirming,
  merging,
  merged,
}

class _LanDialogState extends State<_LanDialog> {
  final code = TextEditingController();
  LanSync session = LanSync();
  LanChatSync? _sync;
  bool _incremental = false;
  bool _includeFiles = true;
  String? _deltaStatus;
  String? _deltaResult;
  bool _cancellingDelta = false;
  BackupCancelToken? _token;
  int? percent;
  List<InternetAddress> addresses = [];
  String? invite, error;
  _Step? step;
  bool get running => step != null && error == null;
  bool get canRetry => switch (step) {
    _Step.confirming || _Step.merging || _Step.merged => false,
    _ => true,
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      if (mounted) {
        setState(
          () => addresses = interfaces
              .expand((i) => i.addresses)
              .where(isLanAddress)
              .toList(),
        );
      }
    } on SocketException {
      /* Joining by code remains available. */
    }
  }

  @override
  void dispose() {
    _token?.cancel();
    _sync?.close();
    session.close();
    code.dispose();
    super.dispose();
  }

  void progress(_Step next, [int? value]) {
    if (mounted) {
      setState(() {
        invite = null;
        step = next;
        percent = value;
      });
    }
  }

  String _failure(AppLocalizations l, Object cause) {
    // The local result matters more than a late transport error. Never show
    // raw exception strings, which can contain paths or pairing material.
    if (step == _Step.merged) return l.lanLocalMerged;
    if (step == _Step.merging) return l.lanMergeFailed;
    if (step == _Step.confirming) return l.lanReceiptLost;
    if (step == _Step.pairing) return l.lanError;
    if (InsufficientStorageSpace.causedBy(cause)) {
      return l.backupAutoLocalDirFull;
    }
    if (cause is TimeoutException) return l.lanTimeout;
    if (cause is FileSystemException) return l.lanFileError;
    if (step == _Step.verifying) {
      return l.backupProgressFailedAt(l.backupProgressVerifying);
    }
    if (step == _Step.preparing) return l.lanExportFailed;
    if (cause is FormatException) return l.lanInvalidArchive;
    return l.lanDisconnected;
  }

  Future<void> _runIncremental(InternetAddress? ip, AppLocalizations l) async {
    final join = ip == null ? ChatInvite.parse(code.text) : null;
    code.clear();
    final chat = context.read<ChatService>();
    if (!chat.initialized) await chat.init();
    final root = await AppDirectories.getContentDirectory();
    final cache = await getTemporaryDirectory();
    if (!mounted) return;
    final sync = _sync = LanChatSync(
      settings: context.read<LanSettingsSync?>(),
      assistants: context.read<AssistantProvider?>(),
      repository: chat.chatRepositoryOrNull!,
      root: root,
      cache: cache,
      includeFiles: _includeFiles,
      onChanged: chat.refreshLanChats,
      progress: (phase, done, total) {
        if (!mounted) return;
        final status = lanPhaseLabel(l, phase);
        final value =
            phase != ChatSyncPhase.confirming && total > 1 && done < total
            ? done * 100 ~/ total
            : null;
        if (_deltaStatus == status && value == percent && invite == null) {
          return;
        }
        setState(() {
          invite = null;
          _deltaStatus = status;
          percent = value;
        });
      },
    );
    final report = await sync.run(
      host: ip,
      join: join,
      onInvite: (value) {
        if (mounted) setState(() => invite = value);
      },
    );
    if (mounted) {
      setState(() {
        step = null;
        percent = null;
        _deltaResult = [
          ...lanRoundLines(l, report.report),
          if (report.report.sent + report.report.received > 0 ||
              !report.report.settings.hasActivity &&
                  !report.report.settings.checked)
            l.lanReportTotals(report.report.sent, report.report.received),
        ].join('\n');
      });
    }
  }

  Future<void> _run([InternetAddress? ip]) async {
    if (running) return;
    final l = AppLocalizations.of(context)!;
    final backup = widget.backup;
    final cfg = widget.cfg;
    if (backup.busy ||
        context.read<LocalSnapshotProvider?>()?.working == true ||
        context.read<S3BackupProvider?>()?.busy == true ||
        !BackupActivity.tryBeginLanSync()) {
      setState(() => error = l.localSnapshotBusyMessage);
      return;
    }
    ScreenWakelock.acquireTransfer();
    progress(_Step.pairing);
    try {
      if (_incremental) {
        await _runIncremental(ip, l);
        return;
      }
      final join = ip == null ? LanInvite.parse(code.text) : null;
      code.clear();
      await session.run(
        host: ip,
        join: join,
        onInvite: (value) {
          if (mounted) setState(() => invite = value);
        },
        exportEncrypted: (password) {
          progress(_Step.preparing);
          final token = _token = BackupCancelToken();
          return backup.exportToFile(
            cfg,
            password: password,
            cancelToken: token,
          );
        },
        releaseExport: (file) =>
            DataSync.deleteTempDirectoryWhenIsolateSafe(file.parent),
        onTransfer: () => progress(_Step.waiting),
        onProgress: (value) {
          if (value < 100) progress(_Step.transferring, value);
        },
        onConfirmingReceipt: () => progress(_Step.confirming),
        onMerge: () => progress(_Step.merging),
        mergeEncrypted: (file, password, beforeMerge) async {
          progress(_Step.verifying);
          await backup.restoreFromLocalFile(
            file,
            cfg,
            mode: RestoreMode.merge,
            beforeMerge: beforeMerge,
            cancelToken: _token,
            onPassword: ({required bool retry}) async =>
                retry ? null : password,
          );
          progress(_Step.merged);
        },
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (cause) {
      if (mounted) {
        setState(() {
          invite = null;
          percent = null;
          error = _incremental && _sync?.authenticated == true
              ? InsufficientStorageSpace.causedBy(cause)
                    ? l.backupAutoLocalDirFull
                    : l.lanDeltaInterrupted
              : _failure(l, cause);
        });
      }
    } finally {
      _token?.dispose();
      _token = null;
      ScreenWakelock.releaseTransfer();
      BackupActivity.endLanSync();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final receipt = _sync?.result.report;
    final stage =
        error ??
        _deltaResult ??
        _deltaStatus ??
        switch (step) {
          _Step.preparing => l.lanPack,
          _Step.waiting => l.lanWaiting,
          _Step.transferring => l.lanSend,
          _Step.verifying => l.backupProgressVerifying,
          _Step.confirming => l.lanConfirm,
          _Step.merging => l.lanMerge,
          _Step.merged => l.lanAwaitMerge,
          _ => null,
        };
    return PopScope(
      canPop: !running && step != _Step.merged,
      child: AlertDialog(
        scrollable: true,
        title: Text(l.lanTitle),
        content: SizedBox(
          width: 370,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!running && stage == null) ...[
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _incremental,
                  title: Text(l.lanDelta),
                  onChanged: (value) => setState(() {
                    _incremental = value;
                    code.clear();
                  }),
                ),
                if (_incremental)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l.lanDeltaFiles),
                    value: _includeFiles,
                    onChanged: (value) =>
                        setState(() => _includeFiles = value ?? false),
                  ),
              ],
              Text(_incremental ? l.lanDeltaHint : l.lanHint),
              if (_incremental) ...[
                const SizedBox(height: 6),
                Text(l.lanSettingsRule),
              ],
              const SizedBox(height: 8),
              Text(
                l.lanStayOpen,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 16),
              if (invite != null) ...[
                Container(
                  width: 210,
                  color: Colors.white,
                  padding: const EdgeInsets.all(14),
                  child: PrettyQrView.data(data: invite!),
                ),
                SelectableText(invite!),
              ] else if (stage != null)
                Text(stage),
              if (_incremental &&
                  !running &&
                  receipt != null &&
                  receipt.finishedAt != null)
                TextButton(
                  onPressed: () => showLanReports(context, manual: receipt),
                  child: Text(l.lanReportTitle),
                ),
              if (running) ...[
                if (_incremental && _sync?.authenticated == true)
                  LanTransferClock(
                    elapsed: () =>
                        _sync?.result.report.elapsed ?? Duration.zero,
                    bytes: () => _sync?.transferredBytes ?? 0,
                  ),
                if (percent != null) Text('$percent%'),
                LinearProgressIndicator(
                  value: percent == null ? null : percent! / 100,
                ),
              ],
              if (!running && stage == null) ...[
                for (final ip in addresses)
                  OutlinedButton(
                    onPressed: () => _run(ip),
                    child: Text('${l.lanHost} · ${ip.address}'),
                  ),
                TextField(
                  controller: code,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: InputDecoration(labelText: l.lanCode),
                ),
                if (Platform.isAndroid)
                  TextButton(
                    onPressed: () async {
                      final value = await Navigator.of(context).push<String>(
                        MaterialPageRoute(builder: (_) => const QrScanPage()),
                      );
                      if (mounted && value != null) code.text = value;
                    },
                    child: Text(l.qrScanPageTitle),
                  ),
                FilledButton(onPressed: () => _run(), child: Text(l.lanJoin)),
              ],
            ],
          ),
        ),
        actions: [
          if (canRetry && error != null)
            TextButton(
              onPressed: () => setState(() {
                session = LanSync();
                _sync = null;
                _deltaStatus = null;
                _deltaResult = null;
                _cancellingDelta = false;
                step = null;
                error = null;
                _load();
              }),
              child: Text(l.retry),
            ),
          TextButton(
            onPressed: running && (step == _Step.merging || _cancellingDelta)
                ? null
                : () {
                    if (running && step == _Step.merging) return;
                    if (running &&
                        _incremental &&
                        _sync?.authenticated == true) {
                      setState(() => _cancellingDelta = true);
                      _sync?.close();
                      // Wait for an in-flight write and present its actual receipt.
                      return;
                    }
                    _token?.cancel();
                    _sync?.close();
                    session.close();
                    if (running && !canRetry) {
                      // Closing the wait must show the unconfirmed result
                      // before continuing to the normal restart prompt.
                      return;
                    }
                    Navigator.of(context).pop(step == _Step.merged);
                  },
            child: Text(
              running && _incremental ? l.homePageCancel : l.commonClose,
            ),
          ),
        ],
      ),
    );
  }
}
