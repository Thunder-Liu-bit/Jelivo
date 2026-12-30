import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../../core/providers/auto_lan_provider.dart';
import '../../core/services/backup/lan_sync.dart';
import '../../core/services/lan/lan_chat_sync.dart';
import '../../l10n/app_localizations.dart';
import '../scan/pages/qr_scan_page.dart';
import 'lan_report_view.dart';

class AutoLanDialog extends StatefulWidget {
  const AutoLanDialog({super.key, required this.sync});
  final AutoLanProvider sync;

  @override
  State<AutoLanDialog> createState() => _AutoLanDialogState();
}

class _AutoLanDialogState extends State<AutoLanDialog> {
  final _code = TextEditingController();
  List<InternetAddress> _addresses = const [];
  bool _files = false;
  bool _confirmForget = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadAddresses());
  }

  Future<void> _loadAddresses() async {
    try {
      final networks = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      if (mounted) {
        setState(
          () => _addresses = networks
              .expand((n) => n.addresses)
              .where(isLanAddress)
              .toList(),
        );
      }
    } on SocketException {
      // Joining by code remains available.
    }
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final value = await Navigator.of(
      context,
    ).push<String>(MaterialPageRoute(builder: (_) => const QrScanPage()));
    if (mounted && value != null) _code.text = value;
  }

  Future<void> _restore(LanRecovery item) async {
    final l = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(item.title, maxLines: 3, overflow: TextOverflow.ellipsis),
        content: Text(l.lanAutoRecoverConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.homePageCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.backupPageRestore),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) widget.sync.restoreChat(item);
  }

  String? _label(AppLocalizations l, AutoLanState state) => switch (state) {
    AutoLanState.loading ||
    AutoLanState.connecting ||
    AutoLanState.pairing => l.lanAutoConnecting,
    AutoLanState.unpaired => null,
    AutoLanState.online => l.lanAutoOnline,
    AutoLanState.syncing => lanPhaseLabel(l, widget.sync.phase),
    AutoLanState.busy => l.lanAutoWait,
    AutoLanState.paused => l.lanAutoPaused,
    AutoLanState.onceFailed => l.lanAutoOnceError,
    AutoLanState.offline => l.lanAutoRetry,
    AutoLanState.failed => l.lanError,
    AutoLanState.storageError => l.lanAutoStorage,
    AutoLanState.reset => l.lanAutoReset,
  };

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final sync = widget.sync;
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        final state = sync.state;
        final label = _label(l, state);
        final invite = sync.invite;
        final report = sync.last;
        final recent = sync.lastReport ?? report?.report;
        final time = recent?.finishedAt;
        final pairing = state == AutoLanState.pairing;
        final canPair =
            state == AutoLanState.unpaired || state == AutoLanState.failed;
        final hasError =
            state == AutoLanState.storageError || state == AutoLanState.reset;
        return PopScope(
          canPop: !pairing,
          child: AlertDialog(
            scrollable: true,
            title: Text(l.lanAuto),
            content: SizedBox(
              width: 390,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (sync.paired && !sync.enabled && !hasError) ...[
                    Text(l.lanAutoHint),
                    const SizedBox(height: 6),
                    Text(l.lanSettingsRule),
                    const SizedBox(height: 12),
                  ],
                  if (sync.paired && !hasError)
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l.lanAuto),
                      subtitle: Text(
                        sync.includeFiles
                            ? l.lanAutoFilesOn
                            : l.lanAutoFilesOff,
                      ),
                      value: sync.enabled,
                      onChanged: sync.editing || sync.runningOnce
                          ? null
                          : sync.setEnabled,
                    ),
                  if (label != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          state == AutoLanState.syncing && sync.total > 0
                              ? '$label  ${sync.done}/${sync.total}'
                              : label,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                    ),
                  if (pairing ||
                      state == AutoLanState.syncing ||
                      state == AutoLanState.loading)
                    LinearProgressIndicator(
                      value:
                          state == AutoLanState.syncing &&
                              sync.total > 0 &&
                              sync.phase != ChatSyncPhase.confirming
                          ? sync.done / sync.total
                          : null,
                    ),
                  if (state == AutoLanState.syncing)
                    LanTransferClock(
                      elapsed: () => sync.elapsed,
                      bytes: () => sync.transferredBytes,
                    ),
                  if (recent != null && time != null) ...[
                    const SizedBox(height: 12),
                    for (final line in lanRoundLines(l, recent)) Text(line),
                    TextButton(
                      onPressed: () => showLanReports(context, sync: sync),
                      child: Text(
                        '${l.lanReportTitle} · ${TimeOfDay.fromDateTime(time).format(context)}',
                      ),
                    ),
                  ],
                  if (sync.paired && !hasError) ...[
                    const SizedBox(height: 10),
                    OutlinedButton(
                      onPressed: sync.editing
                          ? null
                          : sync.runningOnce
                          ? sync.cancelOnce
                          : switch (state) {
                              AutoLanState.online ||
                              AutoLanState.offline ||
                              AutoLanState.paused ||
                              AutoLanState.onceFailed => sync.syncNow,
                              _ => null,
                            },
                      child: Text(
                        sync.runningOnce ? l.homePageCancel : l.lanAutoNow,
                      ),
                    ),
                  ],
                  if (report != null &&
                      !hasError &&
                      report.recoverable.isNotEmpty)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text(l.lanAutoRecover),
                      children: [
                        for (final item in report.recoverable.values)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              MaterialLocalizations.of(
                                context,
                              ).formatShortDate(item.deletedAt),
                            ),
                            trailing: TextButton(
                              onPressed: state == AutoLanState.online
                                  ? () => _restore(item)
                                  : null,
                              child: Text(l.backupPageRestore),
                            ),
                          ),
                      ],
                    ),
                  if (sync.paired || hasError)
                    if (_confirmForget)
                      Row(
                        children: [
                          Expanded(
                            child: TextButton(
                              onPressed: () =>
                                  setState(() => _confirmForget = false),
                              child: Text(l.homePageCancel),
                            ),
                          ),
                          Expanded(
                            child: FilledButton(
                              onPressed: sync.editing
                                  ? null
                                  : () async {
                                      await sync.forget();
                                      if (mounted) {
                                        setState(() => _confirmForget = false);
                                      }
                                      await _loadAddresses();
                                    },
                              child: Text(l.lanAutoForget),
                            ),
                          ),
                        ],
                      )
                    else
                      TextButton(
                        onPressed: sync.editing
                            ? null
                            : () => setState(() => _confirmForget = true),
                        child: Text(l.lanAutoForget),
                      ),
                  if (canPair || pairing) ...[
                    Text(l.lanAutoHint),
                    const SizedBox(height: 6),
                    Text(l.lanSettingsRule),
                    const SizedBox(height: 12),
                  ],
                  if (invite != null) ...[
                    Center(
                      child: Container(
                        width: 218,
                        padding: const EdgeInsets.all(14),
                        color: Colors.white,
                        child: PrettyQrView.data(data: invite),
                      ),
                    ),
                    SelectableText(invite),
                  ],
                  if (canPair) ...[
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l.lanDeltaFiles),
                      value: _files,
                      onChanged: (value) =>
                          setState(() => _files = value ?? false),
                    ),
                    if (!_files)
                      Text(
                        l.lanAutoFilesOff,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    for (final ip in _addresses)
                      OutlinedButton(
                        onPressed: () {
                          _code.clear();
                          sync.pair(host: ip, files: _files);
                        },
                        child: Text('${l.lanHost} · ${ip.address}'),
                      ),
                    TextField(
                      controller: _code,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      decoration: InputDecoration(labelText: l.lanCode),
                    ),
                    if (Platform.isAndroid)
                      TextButton(
                        onPressed: _scan,
                        child: Text(l.qrScanPageTitle),
                      ),
                    const SizedBox(height: 10),
                    FilledButton(
                      onPressed: () {
                        final code = _code.text;
                        _code.clear();
                        sync.pair(code: code, files: _files);
                      },
                      child: Text(l.lanJoin),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  if (pairing) sync.cancelPairing();
                  Navigator.of(context).pop();
                },
                child: Text(pairing ? l.homePageCancel : l.commonClose),
              ),
            ],
          ),
        );
      },
    );
  }
}
