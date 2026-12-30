import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import '../../../core/models/conversation_folder.dart';
import '../../../theme/app_font_weights.dart';
import '../../../core/services/chat/chat_service.dart';
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/snackbar.dart';

Future<String?> editConversationFolder(
  BuildContext context,
  String owner, {
  FolderEntry? folder,
  bool delete = false,
}) async {
  final l = AppLocalizations.of(context)!;
  final chat = context.read<ChatService>();
  var name = folder?.value ?? '';
  final form = GlobalKey<FormState>();
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      void submit() {
        if (delete || form.currentState!.validate()) Navigator.pop(ctx, true);
      }

      return AlertDialog(
        scrollable: true,
        title: Text(
          delete
              ? l.chatFolderDelete
              : folder == null
              ? l.chatFolderCreate
              : l.sideDrawerMenuRename,
        ),
        content: delete
            ? Text('$name\n${l.chatFolderDeleteHint}')
            : Form(
                key: form,
                child: TextFormField(
                  initialValue: name,
                  autofocus: true,
                  maxLength: 80,
                  decoration: InputDecoration(
                    labelText: l.chatFolderName,
                    errorMaxLines: 6,
                  ),
                  onChanged: (value) => name = value,
                  onFieldSubmitted: (_) => submit(),
                  validator: (text) {
                    final value = text?.trim().toLowerCase() ?? '';
                    if (value.isEmpty ||
                        value.length > 80 ||
                        value.contains(RegExp(r'[\x00-\x1f]')) ||
                        chat.folders
                            .forAssistant(owner)
                            .any(
                              (other) =>
                                  other.id != folder?.id &&
                                  other.value!.toLowerCase() == value,
                            )) {
                      return l.chatFolderInvalid;
                    }
                    return null;
                  },
                ),
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l.sideDrawerCancel),
          ),
          FilledButton(
            onPressed: submit,
            child: Text(delete ? l.sideDrawerMenuDelete : l.sideDrawerSave),
          ),
        ],
      );
    },
  );
  if (confirmed != true || !context.mounted) return null;
  try {
    return await chat.editFolder(owner, delete ? null : name, id: folder?.id);
  } catch (_) {
    if (context.mounted) showAppSnackBar(context, message: l.chatFolderFailed);
    return null;
  }
}

Future<bool> chooseConversationFolder(
  BuildContext context,
  String? owner,
  Set<String> ids,
) async {
  final chat = context.read<ChatService>();
  final l = AppLocalizations.of(context)!;
  if (owner == null ||
      ids.any((id) => chat.getConversation(id)?.assistantId != owner)) {
    showAppSnackBar(context, message: l.chatFolderOwner);
    return false;
  }
  final folders = chat.folders.forAssistant(owner);
  final current = {
    for (final id in ids) chat.folders.folderOf(chat.getConversation(id)!),
  };
  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(l.chatFolderMove),
      children: [
        ListTile(
          leading: const Icon(LucideIcons.folderPlus),
          title: Text(l.chatFolderCreate),
          onTap: () => Navigator.pop(ctx, '+'),
        ),
        for (final folder in folders)
          ListTile(
            leading: const Icon(LucideIcons.folder),
            title: Text(folder.value!),
            trailing: current.length == 1 && current.contains(folder.id)
                ? const Icon(LucideIcons.check)
                : null,
            onTap: () => Navigator.pop(ctx, folder.id),
          ),
        if (current.any((id) => id != null))
          ListTile(
            leading: const Icon(LucideIcons.folderMinus),
            title: Text(l.chatFolderRemove),
            onTap: () => Navigator.pop(ctx, ''),
          ),
      ],
    ),
  );
  if (choice == null || !context.mounted) return false;
  final key = choice == '+'
      ? await editConversationFolder(context, owner)
      : choice;
  if (key == null || !context.mounted) return false;
  try {
    await chat.moveToFolder(owner, ids, key.isEmpty ? null : key);
    return true;
  } catch (_) {
    if (context.mounted) showAppSnackBar(context, message: l.chatFolderFailed);
    return false;
  }
}

typedef FolderStarter = Future<void> Function(FolderStart start);

Future<void> _pickFolderDraft(
  BuildContext context,
  String assistant,
  FolderStarter onStart, {
  FolderEntry? folder,
}) async {
  final service = context.read<ChatService>();
  final drafts =
      service
          .folderDraftsFor(assistant)
          .where(
            (d) =>
                folder == null ||
                service.composerDrafts?.folderTarget(d.id) == folder.id,
          )
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  if (drafts.isEmpty && folder != null) {
    await onStart(FolderStart.create(assistant, folder.id));
    return;
  }
  final l = AppLocalizations.of(context)!;
  final material = MaterialLocalizations.of(context);
  var previews = const <String, String>{};
  try {
    previews =
        await service.composerDrafts?.folderDraftPreviews(
          drafts.map((d) => d.id),
        ) ??
        previews;
  } catch (_) {
    // A missing preview must not prevent recovering the original draft.
  }
  if (!context.mounted) return;
  String folderName(String draftId) =>
      service
          .folders
          .definitions[service.composerDrafts?.folderTarget(draftId)]
          ?.value ??
      l.chatFolderUnfiled;
  final result = await showDialog<FolderStart>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(folder?.value ?? l.chatFolderDrafts),
      children: [
        if (folder != null)
          ListTile(
            leading: const Icon(LucideIcons.plus),
            title: Text(l.chatFolderNew),
            onTap: () =>
                Navigator.pop(ctx, FolderStart.create(assistant, folder.id)),
          ),
        for (final draft in drafts)
          ListTile(
            leading: const Icon(LucideIcons.filePenLine),
            title: Text(
              (previews[draft.id]?.isNotEmpty ?? false)
                  ? previews[draft.id]!
                  : folderName(draft.id),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              [
                if (folder == null && (previews[draft.id]?.isNotEmpty ?? false))
                  folderName(draft.id),
                l.composerDraftLabel,
                material.formatShortDate(draft.createdAt.toLocal()),
                material.formatTimeOfDay(
                  TimeOfDay.fromDateTime(draft.createdAt.toLocal()),
                ),
              ].join(' · '),
            ),
            onTap: () =>
                Navigator.pop(ctx, FolderStart.resume(assistant, draft.id)),
          ),
      ],
    ),
  );
  if (result != null && context.mounted) await onStart(result);
}

class FolderCreateActions extends StatelessWidget {
  const FolderCreateActions({super.key, required this.assistant, this.onStart});
  final String assistant;
  final FolderStarter? onStart;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final hasDrafts =
        onStart != null &&
        context.select<ChatService, bool>(
          (s) => s.folderDraftsFor(assistant).isNotEmpty,
        );
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton.icon(
          icon: const Icon(LucideIcons.folderPlus, size: 17),
          label: Text(l.chatFolderCreate),
          onPressed: () => editConversationFolder(context, assistant),
        ),
        if (hasDrafts)
          IconButton(
            tooltip: l.chatFolderDrafts,
            icon: const Icon(LucideIcons.filePenLine, size: 18),
            onPressed: () => _pickFolderDraft(context, assistant, onStart!),
          ),
      ],
    );
  }
}

enum _FolderCommand { start, rename, delete }

class ConversationFolderHeader extends StatelessWidget {
  const ConversationFolderHeader({
    super.key,
    required this.folder,
    required this.count,
    this.onStart,
  });
  final FolderEntry folder;
  final int count;
  final FolderStarter? onStart;

  @override
  Widget build(BuildContext context) {
    final folded = context.select<ChatService, bool>(
      (s) => s.folderFolded(folder.id),
    );
    final l = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final menu = GlobalKey<PopupMenuButtonState<_FolderCommand>>();
    void open() => menu.currentState?.showButtonMenu();
    Future<void> create() =>
        _pickFolderDraft(context, folder.assistant, onStart!, folder: folder);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => context.read<ChatService>().toggleFolder(folder.id),
        onLongPress: open,
        onSecondaryTap: open,
        child: Row(
          children: [
            const SizedBox(width: 6),
            Icon(
              folded ? LucideIcons.chevronRight : LucideIcons.chevronDown,
              size: 16,
            ),
            const SizedBox(width: 6),
            Icon(
              folded ? LucideIcons.folder : LucideIcons.folderOpen,
              size: 17,
              color: cs.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                folder.value!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: AppFontWeights.semibold,
                  color: cs.onSurface,
                ),
              ),
            ),
            Text(
              count.toString(),
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
            if (onStart != null && MediaQuery.sizeOf(context).width >= 700)
              IconButton(
                tooltip: l.chatFolderNew,
                icon: const Icon(LucideIcons.plus, size: 18),
                onPressed: create,
              ),
            PopupMenuButton<_FolderCommand>(
              key: menu,
              icon: const Icon(LucideIcons.ellipsis, size: 18),
              onSelected: (op) async {
                if (op == _FolderCommand.start) {
                  await create();
                  return;
                }
                await editConversationFolder(
                  context,
                  folder.assistant,
                  folder: folder,
                  delete: op == _FolderCommand.delete,
                );
              },
              itemBuilder: (_) => [
                if (onStart != null)
                  PopupMenuItem(
                    value: _FolderCommand.start,
                    child: Text(l.chatFolderNew),
                  ),
                PopupMenuItem(
                  value: _FolderCommand.rename,
                  child: Text(l.sideDrawerMenuRename),
                ),
                PopupMenuItem(
                  value: _FolderCommand.delete,
                  child: Text(
                    l.chatFolderDelete,
                    style: TextStyle(color: cs.error),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class PendingFolderChip extends StatelessWidget {
  const PendingFolderChip({super.key, required this.conversationId});
  final String conversationId;

  @override
  Widget build(BuildContext context) {
    final folder = context.select<ChatService?, (String, String?)?>((s) {
      final id = s?.pendingFolder(conversationId);
      if (s == null || id == null || id.isEmpty) return null;
      final current = s.folders.definitions[id];
      return (
        id,
        current?.assistant == s.getConversation(conversationId)?.assistantId
            ? current?.value
            : null,
      );
    });
    if (folder == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 12, end: 12),
      child: InputChip(
        avatar: const Icon(LucideIcons.folder, size: 16),
        label: Text(
          folder.$2 ?? l.chatFolderUnavailable,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        deleteButtonTooltipMessage: l.chatFolderRemove,
        onDeleted: () async {
          try {
            await context.read<ChatService>().composerDrafts?.clearFolderTarget(
              conversationId,
            );
          } catch (_) {
            if (context.mounted) {
              showAppSnackBar(context, message: l.chatFolderFailed);
            }
          }
        },
      ),
    );
  }
}
