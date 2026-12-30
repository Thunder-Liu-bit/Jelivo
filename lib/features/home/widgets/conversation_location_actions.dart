import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/models/conversation_location.dart';
import '../../../core/services/chat/chat_service.dart';
import '../../../l10n/app_localizations.dart';
import '../../../shared/widgets/snackbar.dart';

Future<void> copyConversationLocation(
  BuildContext context,
  ChatService chat,
  String conversationId, {
  String? revisionId,
}) async {
  if (!context.mounted) return;
  final l = AppLocalizations.of(context)!;
  final address = ConversationLocation.forIds(conversationId, revisionId);
  String feedback;
  try {
    if (address == null || !await chat.hasLocation(address)) {
      feedback = l.chatLinkMissing;
    } else {
      if (!context.mounted) return;
      await Clipboard.setData(ClipboardData(text: address.address));
      feedback = l.chatLinkCopied;
    }
  } catch (_) {
    feedback = l.chatLinkCopyError;
  }
  if (context.mounted) showAppSnackBar(context, message: feedback);
}

Future<bool> confirmLocationRevision(
  BuildContext context,
  String content,
) async {
  final l = AppLocalizations.of(context)!;
  final preview = content.trim();
  final switchVersion = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l.chatLinkVersion),
      scrollable: true,
      content: SelectableText(
        preview.isEmpty ? l.chatLinkEmpty : preview,
        minLines: 1,
        maxLines: 14,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(l.homePageCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(l.chatLinkSelect),
        ),
      ],
    ),
  );
  return switchVersion == true;
}
