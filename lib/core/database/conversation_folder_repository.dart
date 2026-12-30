part of 'chat_database_repository.dart';

extension ConversationFolderRepository on ChatDatabaseRepository {
  static const foldedKey = 'ui:foldedConversationFolders';

  Future<Set<String>> readFoldedFolders() async {
    final data = await (_db.select(
      _db.chatStorageMetaRows,
    )..where((row) => row.key.equals(foldedKey))).getSingleOrNull();
    if (data == null) return {};
    try {
      final ids = jsonDecode(data.value);
      if (ids is List) return ids.whereType<String>().toSet();
    } on FormatException {
      // Invalid presentation preferences must not prevent chat startup.
    }
    return {};
  }

  Future<void> saveFoldedFolders(Set<String> ids) async {
    await _db
        .into(_db.chatStorageMetaRows)
        .insertOnConflictUpdate(
          ChatStorageMetaRowsCompanion.insert(
            key: foldedKey,
            value: jsonEncode(ids.toList()),
          ),
        );
  }

  Future<ConversationFolders> readFolders({Set<String>? chatIds}) async {
    final definitions = <String, FolderEntry>{};
    final links = <String, FolderEntry>{};
    final rows =
        await (_db.select(_db.extensionEntityRows)..where(
              (r) =>
                  r.kind.equals(FolderEntry.folderKind) |
                  (r.kind.equals(FolderEntry.linkKind) &
                      (chatIds == null
                          ? const Constant(true)
                          : r.id.isIn(chatIds))),
            ))
            .get();
    for (final row in rows) {
      try {
        final entry = FolderEntry.fromJson(
          jsonDecode(row.payload) as Map<String, dynamic>,
        );
        if (entry.kind != row.kind || entry.id != row.id) continue;
        (entry.link ? links : definitions)[row.id] = entry;
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    return ConversationFolders(
      Map.unmodifiable(definitions),
      Map.unmodifiable(links),
    );
  }

  Future<void> _saveFolderEntry(FolderEntry entry) async {
    await _db
        .into(_db.extensionEntityRows)
        .insertOnConflictUpdate(
          ExtensionEntityRowsCompanion.insert(
            kind: entry.kind,
            id: entry.id,
            ownerId: Value(entry.link ? entry.id : entry.assistant),
            sortOrder: 0,
            payload: jsonEncode(entry.toJson()),
            updatedAt: DateTime.now(),
          ),
        );
  }

  Future<String> editFolder(String assistant, String? name, {String? id}) =>
      _writeTransaction(() async {
        final folders = await readFolders();
        final prior = folders.definitions[id];
        if (id != null &&
            (prior?.value == null || prior?.assistant != assistant)) {
          throw StateError('Folder changed');
        }
        final value = name?.trim();
        if (value != null &&
            (value.isEmpty ||
                value.length > 80 ||
                value.contains(RegExp(r'[\x00-\x1f]')) ||
                folders
                    .forAssistant(assistant)
                    .any(
                      (f) =>
                          f.id != id &&
                          f.value!.toLowerCase() == value.toLowerCase(),
                    ))) {
          throw ArgumentError('Invalid or duplicate folder name');
        }
        if (assistant.isEmpty || (id == null && value == null)) {
          throw ArgumentError();
        }
        final key = id ?? const Uuid().v4();
        await _saveFolderEntry(
          FolderEntry(
            id: key,
            assistant: assistant,
            value: value,
            revision: (prior?.revision ?? 0) + 1,
            event: const Uuid().v4(),
            link: false,
          ),
        );
        return key;
      });

  /// Runs in the transaction that inserts the new conversation. Never reuse
  /// an earlier sidebar snapshot or create a missing definition.
  Future<void> _fileNewConversation(
    Conversation target, {
    String? folder,
    String? sourceId,
  }) async {
    final owner = target.assistantId;
    if (owner == null || owner.isEmpty) return;
    if (sourceId != null) {
      final source =
          await (_db.selectOnly(_db.conversationRows)
                ..addColumns([_db.conversationRows.assistantId])
                ..where(_db.conversationRows.id.equals(sourceId)))
              .getSingleOrNull();
      if (source?.read(_db.conversationRows.assistantId) != owner) return;
    }
    if (sourceId == null && (folder == null || folder.isEmpty)) return;
    final state = await readFolders(
      chatIds: {if (sourceId != null) sourceId, target.id},
    );
    if (state.links.containsKey(target.id)) return;
    if (sourceId != null) {
      final link = state.links[sourceId];
      if (link?.assistant != owner) return;
      folder = link?.value;
    }
    final definition = state.definitions[folder];
    if (definition?.assistant != owner || definition?.value == null) return;
    await _saveFolderEntry(
      FolderEntry(
        id: target.id,
        assistant: owner,
        value: folder,
        revision: 1,
        event: const Uuid().v4(),
        link: true,
      ),
    );
  }

  Future<void> moveToFolder(
    String assistant,
    Set<String> ids,
    String? folder,
  ) => _writeTransaction(() async {
    final folders = await readFolders();
    if (folder != null &&
        !folders.forAssistant(assistant).any((f) => f.id == folder)) {
      throw StateError('Folder changed');
    }
    for (final id in ids) {
      final chat = await (_db.select(
        _db.conversationRows,
      )..where((c) => c.id.equals(id))).getSingleOrNull();
      if (chat?.assistantId != assistant) {
        throw StateError('Conversation owner changed');
      }
      final prior = folders.links[id];
      if (prior?.assistant == assistant && prior?.value == folder) continue;
      await _saveFolderEntry(
        FolderEntry(
          id: id,
          assistant: assistant,
          value: folder,
          revision: (prior?.revision ?? 0) + 1,
          event: const Uuid().v4(),
          link: true,
        ),
      );
    }
  });

  /// Accept links only for verified chats, rechecking archive and ownership
  /// after the network round trip.
  Future<bool> mergeLanFolders(
    Iterable<FolderEntry> incoming,
    Map<String, String> owners, {
    required String generation,
    required bool receiving,
    void Function(FolderEntry)? onCommitted,
  }) async {
    final applied = <FolderEntry>[];
    await _lanWrite(receiving, () async {
      if (!await hasLanGeneration(generation)) {
        throw StateError('Database replaced');
      }
      final state = await readFolders(
        chatIds: owners.length <= 200 ? owners.keys.toSet() : null,
      );
      final definitions = {...state.definitions};
      final seen = <(bool, String)>{};
      for (final entry in incoming) {
        if (!seen.add((entry.link, entry.id))) throw const FormatException();
        if (entry.link) {
          // After both users move a chat to the same new assistant, a dormant
          // link from the previous assistant is no longer a competing edit.
          // The manifest and live row must still agree on the incoming owner.
          final prior = state.links[entry.id];
          final current = prior?.assistant == entry.assistant ? prior : null;
          if (owners[entry.id] != entry.assistant ||
              !entry.supersedes(current) ||
              (entry.value != null &&
                  definitions[entry.value]?.assistant != entry.assistant)) {
            continue;
          }
          final row = await _db
              .customSelect(
                'SELECT 1 FROM conversation_rows c WHERE c.id = ? AND c.assistant_id = ? AND ${MessageSearchIndex.unarchivedSql}',
                variables: [Variable(entry.id), Variable(entry.assistant)],
              )
              .getSingleOrNull();
          if (row == null) continue;
        } else {
          if (!entry.supersedes(definitions[entry.id])) continue;
          definitions[entry.id] = entry;
        }
        await _saveFolderEntry(entry);
        applied.add(entry);
      }
    });
    if (onCommitted != null) {
      for (final entry in applied) {
        onCommitted(entry);
      }
    }
    return applied.isNotEmpty;
  }
}
