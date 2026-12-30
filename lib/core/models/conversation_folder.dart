import 'conversation.dart';

/// A user gesture in the sidebar. A resumed draft owns its original target.
final class FolderStart {
  final String assistantId;
  final String? folderId;
  final String? draftId;

  const FolderStart.create(this.assistantId, String folder)
    : folderId = folder,
      draftId = null;
  const FolderStart.resume(this.assistantId, String draft)
    : folderId = null,
      draftId = draft;
}

/// Definition (value = name) or chat assignment (value = folder ID).
/// Null values are durable removals. Event IDs break ties between offline edits.
final class FolderEntry {
  static const folderKind = 'conversationFolder';
  static const linkKind = 'conversationFolderLink';
  final String id;
  final String assistant;
  final String? value;
  final int revision;
  final String event;
  final bool link;
  const FolderEntry({
    required this.id,
    required this.assistant,
    required this.value,
    required this.revision,
    required this.event,
    required this.link,
  });
  String get kind => link ? linkKind : folderKind;
  Map<String, dynamic> toJson() => {
    'id': id,
    'assistant': assistant,
    'value': value,
    'revision': revision,
    'event': event,
    'link': link,
  };
  factory FolderEntry.fromJson(Map<String, dynamic> json) {
    final e = FolderEntry(
      id: json['id'] as String,
      assistant: json['assistant'] as String,
      value: json['value'] as String?,
      revision: json['revision'] as int,
      event: json['event'] as String,
      link: json['link'] as bool,
    );
    if (!json.containsKey('value') ||
        e.revision <= 0 ||
        e.revision > 9007199254740991 ||
        [e.id, e.assistant, e.event, ?e.value].any(
          (s) =>
              s.trim().isEmpty ||
              s.length > 256 ||
              s.contains(RegExp(r'[\x00-\x1f]')),
        )) {
      throw const FormatException('Invalid folder entry');
    }
    return e;
  }
  bool supersedes(FolderEntry? prior) {
    if (prior == null) return true;
    if (assistant != prior.assistant || link != prior.link) return false;
    // Never resurrect a deleted folder with an offline rename.
    if (!link && (value == null) != (prior.value == null)) return value == null;
    return revision > prior.revision ||
        revision == prior.revision && event.compareTo(prior.event) > 0;
  }
}

final class ConversationFolders {
  final Map<String, FolderEntry> definitions;
  final Map<String, FolderEntry> links;
  const ConversationFolders([
    this.definitions = const {},
    this.links = const {},
  ]);
  List<FolderEntry> forAssistant(String? id) =>
      [
        for (final f in definitions.values)
          if (f.assistant == id && f.value != null) f,
      ]..sort((a, b) {
        final cmp = a.value!.toLowerCase().compareTo(b.value!.toLowerCase());
        return cmp == 0 ? a.id.compareTo(b.id) : cmp;
      });

  String? folderOf(Conversation chat) {
    final link = links[chat.id];
    final folder = definitions[link?.value];
    if (folder == null ||
        folder.value == null ||
        folder.assistant != chat.assistantId ||
        link?.assistant != folder.assistant) {
      return null;
    }
    return folder.id;
  }
}
