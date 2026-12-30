import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../../core/providers/assistant_provider.dart';
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/snackbar.dart';
import '../controllers/conversation_search_controller.dart';

Future<bool> confirmSearchRestore(
  BuildContext context,
  ConversationSearchController search,
  String id,
) async {
  final conversation = search.archivedTarget(id);
  if (conversation == null) return true;
  final l = AppLocalizations.of(context)!;
  final yes = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l.chatArchiveTitle),
      content: Text(l.chatSearchRestore),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(l.sideDrawerCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(l.chatArchiveRestore),
        ),
      ],
    ),
  );
  if (yes != true || !context.mounted) return false;
  try {
    if (await search.restore(conversation)) return true;
  } catch (_) {
    // A concurrent archive cleanup can remove this chat.
  }
  if (context.mounted) {
    search.refresh();
    showAppSnackBar(context, message: l.chatArchiveFailed);
  }
  return false;
}

class ConversationSearchFilters extends StatelessWidget {
  const ConversationSearchFilters(this.search, {super.key, this.onChanged});
  final ConversationSearchController search;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final assistants = context.watch<AssistantProvider>();
    final cs = Theme.of(context).colorScheme;
    Widget filter(
      IconData icon,
      String tooltip,
      String value,
      Map<String, String> items,
      ValueChanged<String> select, {
      required bool selected,
    }) {
      final label = items[value] ?? tooltip;
      return Expanded(
        child: PopupMenuButton<String>(
          tooltip: tooltip,
          initialValue: value,
          position: PopupMenuPosition.under,
          onSelected: (v) {
            select(v);
            onChanged?.call();
          },
          itemBuilder: (_) => [
            for (final entry in items.entries)
              CheckedPopupMenuItem(
                value: entry.key,
                checked: entry.key == value,
                child: Text(entry.value),
              ),
          ],
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Each chip gets a third of the available width, including in a
              // narrow desktop dialog. Give the label priority over decoration.
              final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
              final compact = constraints.maxWidth < 142 * scale;
              final color = selected ? cs.onSecondaryContainer : cs.onSurface;
              return Container(
                constraints: const BoxConstraints(minHeight: 44),
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 4 : 9,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: selected
                      ? cs.secondaryContainer
                      : cs.surfaceContainerHighest.withValues(alpha: .55),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    if (!compact) ...[
                      Icon(icon, size: 15, color: cs.primary),
                      const SizedBox(width: 5),
                    ],
                    Expanded(
                      child: Text(
                        label,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          fontSize: compact ? 12 : 14,
                          color: color,
                        ),
                        textAlign: compact ? TextAlign.center : TextAlign.start,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Icon(LucideIcons.chevronDown, size: 13, color: color),
                  ],
                ),
              );
            },
          ),
        ),
      );
    }

    return ListenableBuilder(
      listenable: search,
      builder: (context, _) {
        final folders = search.folders;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              filter(
                LucideIcons.users,
                l.settingsPageAssistant,
                search.assistantId ?? '',
                {
                  '': l.conversationSearchScopeAll,
                  for (final a in assistants.assistants) a.id: a.name,
                },
                (id) => search.selectAssistant(id.isEmpty ? null : id),
                selected:
                    search.scope == ConversationSearchScope.all ||
                    search.assistantId != assistants.currentAssistantId,
              ),
              const SizedBox(width: 6),
              filter(
                LucideIcons.folder,
                l.chatFolderName,
                search.folderId ?? '',
                {
                  '': l.chatFolderAll,
                  for (final f in folders)
                    f.id: search.assistantId == null
                        ? [
                            assistants.getById(f.assistant)?.name,
                            f.value,
                          ].join(' · ')
                        : f.value!,
                },
                (id) => search.selectFolder(id.isEmpty ? null : id),
                selected: search.folderId != null,
              ),
              const SizedBox(width: 6),
              filter(
                LucideIcons.archive,
                l.chatArchiveTitle,
                search.archived.toString(),
                {
                  'false': l.chatSearchActive,
                  'true': l.chatSearchArchived,
                  'null': l.chatSearchBoth,
                },
                (id) => search.selectArchive(bool.tryParse(id)),
                selected: search.archived != false,
              ),
            ],
          ),
        );
      },
    );
  }
}
