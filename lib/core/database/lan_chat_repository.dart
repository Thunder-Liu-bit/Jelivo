part of 'chat_database_repository.dart';

/// A row changed on this device after a successful scan. Distinct from
/// generation changes, malformed input and actual storage failures.
final class LanChatChanged extends StateError {
  LanChatChanged() : super('Chat changed');
}

/// Local-only sync metadata. Both backup sanitization and wholesale replacement
/// drop this namespace. This random database generation is NOT a credential.
extension LanChatRepository on ChatDatabaseRepository {
  // Not a valid conversation ID and stripped before advertising chat IDs.
  static const settingsChanged = '/settings';
  static const _sources = {
    'conversation_rows': 'id',
    'message_rows': 'conversation_id',
    'message_part_rows': 'conversation_id',
    'generation_run_rows': 'conversation_id',
    'extension_entity_rows': 'id',
  };

  /// SQLite rolls these entries back with their originating transaction.
  /// They only accelerate a live connection. Every new connection starts
  /// with full reconciliation, including after a crash or process restart.
  Future<void> trackLanChanges(bool enable) => _db.transaction(() async {
    if (enable) {
      await _db.customStatement(
        'CREATE TEMP TABLE IF NOT EXISTS lan_dirty (id TEXT PRIMARY KEY) WITHOUT ROWID',
      );
      await _db.customStatement(
        'CREATE TEMP TABLE IF NOT EXISTS lan_receiving (flag INTEGER PRIMARY KEY)',
      );
    }
    for (final source in _sources.entries) {
      for (final action in ['INSERT', 'UPDATE', 'DELETE']) {
        final name = 'lan_${source.key}_$action';
        final row = action == 'DELETE' ? 'OLD' : 'NEW';
        final contextOnly = source.key == 'extension_entity_rows'
            ? "AND $row.kind IN ('${ContextOperation.entityKind}', '${FolderEntry.folderKind}', '${FolderEntry.linkKind}')"
            : '';
        if (enable) {
          // An outer INSERT OR REPLACE can override a trigger's OR IGNORE.
          // Use an explicit UPSERT conflict target instead.
          await _db.customStatement('''
            CREATE TEMP TRIGGER IF NOT EXISTS $name AFTER $action ON main.${source.key}
            WHEN NOT EXISTS (SELECT 1 FROM lan_receiving) $contextOnly
            BEGIN
              INSERT INTO lan_dirty(id) VALUES($row.${source.value})
              ON CONFLICT(id) DO NOTHING;
            END
          ''');
        } else {
          await _db.customStatement('DROP TRIGGER IF EXISTS temp.$name');
        }
      }
    }
    // Workspaces and installed skills also have writers outside the
    // preferences facade. Only wake for commits in those two namespaces.
    for (final action in ['INSERT', 'UPDATE', 'DELETE']) {
      final name = 'lan_settings_$action';
      if (enable) {
        final row = action == 'DELETE' ? 'OLD' : 'NEW';
        await _db.customStatement('''
          CREATE TEMP TRIGGER IF NOT EXISTS $name AFTER $action ON main.extension_entity_rows
          WHEN $row.kind IN ('workspace', 'skill') AND NOT EXISTS (SELECT 1 FROM lan_receiving)
          BEGIN
            INSERT INTO lan_dirty(id) VALUES('$settingsChanged')
            ON CONFLICT(id) DO NOTHING;
          END
        ''');
      } else {
        await _db.customStatement('DROP TRIGGER IF EXISTS temp.$name');
      }
    }
    if (!enable) {
      await _db.customStatement('DROP TABLE IF EXISTS temp.lan_dirty');
      await _db.customStatement('DROP TABLE IF EXISTS temp.lan_receiving');
    }
  });

  Stream<void> get lanCommits => _db
      .tableUpdates()
      .where(
        (updates) => updates.any((event) => _sources.containsKey(event.table)),
      )
      .map((_) {});

  Future<bool> hasLanGeneration(String generation) async =>
      await _lanMeta('lan2:generation') == generation;

  // Archiving does not bump updatedAt. Recheck after both scans finish,
  // before disclosing any titles, and again inside each write transaction.
  Future<Set<String>> lanArchivedIds(Set<String>? scope) async {
    final rows = await _db
        .customSelect(
          'SELECT c.id FROM conversation_rows c '
          'WHERE NOT (${MessageSearchIndex.unarchivedSql}) '
          '${scope == null ? '' : 'AND c.id IN (SELECT value FROM json_each(?))'}',
          variables: [
            if (scope != null) Variable.withString(jsonEncode(scope.toList())),
          ],
        )
        .get();
    return {for (final row in rows) row.read<String>('id')};
  }

  /// A deletion or assistant move can race the remote scan. Discard that
  /// snapshot before sending its name, content or folder link. Use a single
  /// parameter regardless of the number of conversations.
  Future<Set<String>> staleLanChats(Iterable<Conversation> chats) async {
    if (chats.isEmpty) return {};
    final rows = await _db
        .customSelect(
          'SELECT s.key AS id FROM json_each(?) s '
          'LEFT JOIN conversation_rows c ON c.id=s.key '
          'WHERE c.id IS NULL OR c.assistant_id IS NOT s.value',
          variables: [
            Variable.withString(
              jsonEncode({for (final c in chats) c.id: c.assistantId}),
            ),
          ],
        )
        .get();
    return {for (final row in rows) row.read<String>('id')};
  }

  Future<bool> lanChatStillActive(Conversation chat) async {
    final row = await _db
        .customSelect(
          'SELECT 1 FROM conversation_rows c WHERE c.id = ? AND c.assistant_id IS ? '
          'AND ${MessageSearchIndex.unarchivedSql}',
          variables: [Variable(chat.id), Variable<String>(chat.assistantId)],
        )
        .getSingleOrNull();
    return row != null;
  }

  Future<void> requireActiveLanChat(String id) async {
    final row = await _db
        .customSelect(
          'SELECT 1 FROM conversation_rows c WHERE c.id = ? '
          'AND ${MessageSearchIndex.unarchivedSql}',
          variables: [Variable(id)],
        )
        .getSingleOrNull();
    if (row == null) throw StateError('Chat no longer active');
  }

  /// Avoid decoding (or opening a transaction for) chats with no history.
  Future<Set<String>> lanContextIds(Set<String>? scope) async {
    final table = _db.extensionEntityRows;
    final query = _db.selectOnly(table)
      ..addColumns([table.id])
      ..where(table.kind.equals(ContextOperation.entityKind));
    if (scope != null) query.where(table.id.isIn(scope));
    return {for (final row in await query.get()) row.read(table.id)!};
  }

  Future<bool> hasForeignLanMessages(String id, Iterable<String> ids) async {
    if (ids.isEmpty) return false;
    final row = await _db
        .customSelect(
          'SELECT 1 FROM message_rows WHERE conversation_id <> ? '
          'AND id IN (SELECT value FROM json_each(?)) LIMIT 1',
          variables: [
            Variable.withString(id),
            Variable.withString(jsonEncode(ids.toList())),
          ],
        )
        .getSingleOrNull();
    return row != null;
  }

  /// Apply a complete operation chain only after all referenced pages and
  /// the final message order have landed. A concurrent local edit wins.
  Future<void> applyLanContext({
    required String generation,
    required String id,
    required String previous,
    required List<ContextOperation> operations,
    required String Function(List<ContextOperation>) digest,
    required Map<String, String> unchanged,
    required String Function(ChatMessage) fingerprint,
    required List<String> order,
    required bool receiving,
  }) => _lanWrite(receiving, () async {
    await requireActiveLanChat(id);
    if (!await hasLanGeneration(generation) ||
        (await lanBusyChats({id})).isNotEmpty ||
        !listEquals(await getMessageIds(id), order)) {
      throw StateError('Chat changed before context commit');
    }
    final current = digest(await _readContextOperations(id));
    if (current == digest(operations)) return;
    if (current != previous) throw StateError('Context changed');
    final selected = await _contextMetadata(id);
    final groups = {for (final m in selected) m.groupId};
    final covered = <String>{};
    for (final op in operations) {
      if (op.revoked) continue;
      if (op.isCompression) covered.addAll(op.sourceGroups);
      if (!groups.contains(op.anchorGroupId) ||
          !groups.contains(op.appliedAfterGroupId) ||
          !op.sourceGroups.every(groups.contains)) {
        throw StateError('Missing context source');
      }
    }
    final ids = [
      for (final row in selected)
        if (covered.contains(row.groupId) && unchanged.containsKey(row.id))
          row.id,
    ];
    for (final batch in ids.slices(64)) {
      final messages = await getMessagesByIds(batch);
      if (messages.length != batch.length ||
          messages.any(
            (m) => m.conversationId != id || fingerprint(m) != unchanged[m.id],
          )) {
        throw StateError('Compression source changed');
      }
    }
    ContextHistory.project(selected, operations);
    await _writeContextOperations(id, operations);
  });

  Future<Set<String>> takeLanChanges() async {
    // Atomic drain of the temporary queue. Avoid BEGIN IMMEDIATE against
    // the main chat database on every idle heartbeat.
    final rows = await _db
        .customSelect('DELETE FROM temp.lan_dirty RETURNING id')
        .get();
    return {for (final row in rows) row.read<String>('id')};
  }

  Future<List<Conversation>> lanChatSummaries(Set<String> ids) async {
    final rows = await (_db.select(
      _db.conversationRows,
    )..where((t) => t.id.isIn(ids))).get();
    return [
      for (final row in rows)
        await _conversationFromRow(
          row,
          includeMessageIds: false,
          mcpServerIds: const [],
        ),
    ];
  }

  Future<Set<String>> blockedLanChats(String peer, Set<String> absent) async {
    if (absent.isEmpty) return {};
    final deleted =
        await (_db.select(_db.tombstoneRows)..where(
              (t) =>
                  t.scope.equals(
                    ChatDatabaseRepository.tombstoneScopeConversation,
                  ) &
                  t.entityId.isIn(absent),
            ))
            .get();
    final result = {for (final t in deleted) t.entityId};
    for (final id in absent) {
      if (await _lanMeta('lan2:$peer:$id') != null) result.add(id);
    }
    return result;
  }

  Future<DateTime?> lanDeletedAt(String id) async {
    final row =
        await (_db.select(_db.tombstoneRows)..where(
              (t) =>
                  t.scope.equals(
                    ChatDatabaseRepository.tombstoneScopeConversation,
                  ) &
                  t.entityId.equals(id),
            ))
            .getSingleOrNull();
    return row?.deletedAt;
  }

  Future<String> lanGeneration() => _writeTransaction(() async {
    const key = 'lan2:generation';
    final old = await _lanMeta(key);
    if (old != null) return old;
    final id = const Uuid().v4();
    await _setLanMeta(key, id);
    return id;
  });

  bool ownsPreferences(BusinessPreferences preferences) =>
      preferences.sharesDatabaseIdentity(_db);

  Future<Set<String>> retainedLanOwners(Set<String> removed) async {
    if (removed.isEmpty) return const {};
    final rows = await _db
        .customSelect(
          'SELECT DISTINCT assistant_id FROM conversation_rows '
          'WHERE assistant_id IN (SELECT value FROM json_each(?))',
          variables: [Variable.withString(jsonEncode(removed.toList()))],
        )
        .get();
    return {for (final row in rows) row.read<String>('assistant_id')};
  }

  Future<void> lanSettingsTransaction(Future<void> Function() write) =>
      _lanWrite(true, write);

  Future<String?> lanSettingsHistory(String peer) =>
      _lanMeta('lan2:settings:$peer');

  Future<void> rememberLanSettings(
    String generation,
    String peer,
    String history,
  ) => _writeTransaction(() async {
    if (!await hasLanGeneration(generation)) {
      throw StateError('Database replaced');
    }
    await _setLanMeta('lan2:settings:$peer', history);
  });

  Future<String?> _lanMeta(String key) async {
    final row = await (_db.select(
      _db.chatStorageMetaRows,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Future<void> _setLanMeta(String key, String value) async {
    await _db
        .into(_db.chatStorageMetaRows)
        .insertOnConflictUpdate(
          ChatStorageMetaRowsCompanion.insert(key: key, value: value),
        );
  }

  /// Cache only stable metadata. Never store the file path or its content.
  Future<String> lanFileHash(
    File file,
    String uri,
    Future<String> Function(File) hash,
  ) async {
    final key = 'lan2:file:${sha256.convert(utf8.encode(uri))}';
    String stamp(FileStat stat) =>
        '${stat.size}:${stat.modified.microsecondsSinceEpoch}:${stat.changed.microsecondsSinceEpoch}:';
    final before = stamp(await file.stat());
    final cached = await _lanMeta(key);
    if (cached != null &&
        cached.startsWith(before) &&
        cached.length == before.length + 64) {
      return cached.substring(before.length);
    }
    final digest = await hash(file);
    if (before != stamp(await file.stat())) {
      throw const FileSystemException('File changed');
    }
    await _setLanMeta(key, '$before$digest');
    return digest;
  }

  Future<void> rememberLanBlob(String hash, int size) =>
      _setLanMeta('lan2:blob:$hash', size.toString());

  Future<int?> lanBlobSize(String hash) async =>
      int.tryParse(await _lanMeta('lan2:blob:$hash') ?? '');

  Future<Set<String>> previouslySyncedChats(String peer) async {
    final prefix = 'lan2:$peer:';
    final table = _db.chatStorageMetaRows;
    final keys =
        await (_db.selectOnly(table)
              ..addColumns([table.key])
              ..where(table.key.like('$prefix%')))
            .get();
    return {
      for (final key in keys) key.read(table.key)!.substring(prefix.length),
    };
  }

  Future<Map<String, String>> lanAgreement(String peer, String id) async {
    final text = await _lanMeta('lan2:$peer:$id');
    if (text == null) return {};
    return Map<String, String>.from(jsonDecode(text) as Map);
  }

  Future<void> rememberLanAgreement(
    String generation,
    String peer,
    String id,
    Map<String, String> hashes, {
    Conversation? ifStillActive,
  }) => _writeTransaction(() async {
    if (await _lanMeta('lan2:generation') != generation) {
      throw StateError('Database replaced');
    }
    if (ifStillActive != null) {
      if (ifStillActive.id != id || !await lanChatStillActive(ifStillActive)) {
        return;
      }
    } else {
      await requireActiveLanChat(id);
    }
    await _setLanMeta('lan2:$peer:$id', jsonEncode(hashes));
  });

  Future<Set<String>> lanBusyChats([Set<String>? ids]) =>
      activeGenerationChatIds(ids);

  // Suppress only our own writes inside the transaction. Clearing dirty IDs
  // after a round would also swallow concurrent edits to the very same chat.
  Future<void> _lanWrite(bool receiving, Future<void> Function() write) =>
      _writeTransaction(() async {
        if (!receiving) return write();
        await _db.customStatement('INSERT INTO temp.lan_receiving VALUES (1)');
        await write();
        await _db.customStatement('DELETE FROM temp.lan_receiving');
      });

  /// No network or file access in this transaction. A page either lands in
  /// full or is offered again. Existing rows are never implicitly upserted.
  Future<void> applyLanPage({
    required String generation,
    required Conversation expected,
    required bool create,
    required List<ChatMessage> messages,
    required Map<String, String> replaced,
    required String Function(ChatMessage) fingerprint,
    required DateTime updatedAt,
    required String title,
    required Map<String, int> selections,
    bool receiving = false,
    DateTime? restoreDeletedAt,
    String? restorePeer,
  }) => _lanWrite(receiving, () async {
    final id = expected.id;
    final current = await getConversation(id, includeMessageIds: false);
    if (await _lanMeta('lan2:generation') != generation) {
      throw StateError('Database replaced');
    }
    if (create != (current == null) ||
        (current != null &&
            (current.archivedAtMillis != null ||
                current.title != expected.title ||
                current.assistantId != expected.assistantId ||
                !current.updatedAt.isAtSameMomentAs(expected.updatedAt)))) {
      throw LanChatChanged();
    }
    final busy = await _db
        .customSelect(
          """
      SELECT 1 FROM generation_run_rows WHERE conversation_id = ?
        AND state IN ('preparing','requesting','streaming','waiting_tool')
      UNION ALL SELECT 1 FROM message_rows WHERE conversation_id = ?
        AND is_streaming = 1 LIMIT 1
    """,
          variables: [Variable(id), Variable(id)],
        )
        .get();
    if (busy.isNotEmpty) throw LanChatChanged();
    if (create) {
      final removed = await lanDeletedAt(id);
      if (removed != restoreDeletedAt) throw StateError('Deletion changed');
      if (removed != null) {
        if (!receiving || restorePeer == null) throw StateError('Deleted chat');
        // Only an explicit, single-use local approval may consume this marker.
        // A failed insert rolls it back. A partial restore can resume normally.
        await (_db.delete(_db.tombstoneRows)..where(
              (t) =>
                  t.scope.equals(
                    ChatDatabaseRepository.tombstoneScopeConversation,
                  ) &
                  t.entityId.equals(id),
            ))
            .go();
        await (_db.delete(
          _db.chatStorageMetaRows,
        )..where((t) => t.key.equals('lan2:$restorePeer:$id'))).go();
      }
    }
    final chat = current ?? expected;
    chat.title = title;
    chat.updatedAt = updatedAt;
    chat.versionSelections = {...selections, ...chat.versionSelections};
    await putConversation(chat);
    var order = await _nextMessageOrder(id);
    final before = {
      for (final m in await getMessagesByIds([for (final m in messages) m.id]))
        m.id: m,
    };
    for (final message in messages) {
      if (message.conversationId != id || message.isStreaming) {
        throw const FormatException();
      }
      final previous = before[message.id];
      if (previous == null && !replaced.containsKey(message.id)) {
        await _db
            .into(_db.messageRows)
            .insert(_messageCompanion(message, order++));
        await _replaceMessageParts(message);
      } else if (previous != null &&
          previous.conversationId == id &&
          !previous.isStreaming &&
          previous.groupId == message.groupId &&
          previous.version == message.version &&
          fingerprint(previous) == replaced[message.id]) {
        await updateMessage(message);
        // Artifacts describe a particular body. Never reuse an old provider's
        // continuation metadata with a new revision of that body.
        await (_db.delete(
          _db.providerArtifactRows,
        )..where((t) => t.revisionId.equals(message.id))).go();
      } else {
        throw StateError('Revision changed');
      }
    }
  });

  Future<void> orderLanMessages(
    String generation,
    String id,
    List<String> order, {
    bool receiving = false,
  }) => _lanWrite(receiving, () async {
    if (await _lanMeta('lan2:generation') != generation) {
      throw StateError('Database replaced');
    }
    await requireActiveLanChat(id);
    final actual = await getMessageIds(id);
    if (listEquals(actual, order)) return;
    if (actual.length != order.length || !actual.toSet().containsAll(order)) {
      throw StateError('Message list changed');
    }
    var from = 0;
    while (from < order.length && actual[from] == order[from]) {
      from++;
    }
    // Avoid rewriting an unchanged prefix, especially on long chats.
    final suffix = order.skip(from).toList();
    final slots =
        await (_db.selectOnly(_db.messageRows)
              ..addColumns([_db.messageRows.messageOrder])
              ..where(_db.messageRows.conversationId.equals(id))
              ..orderBy([OrderingTerm.asc(_db.messageRows.messageOrder)])
              ..limit(suffix.length, offset: from))
            .get();
    final orders = [
      for (final row in slots) row.read(_db.messageRows.messageOrder)!,
    ];
    for (final temporary in [true, false]) {
      await _db.batch((batch) {
        for (var i = 0; i < suffix.length; i++) {
          batch.update(
            _db.messageRows,
            MessageRowsCompanion(
              messageOrder: Value(temporary ? orders.last + i + 1 : orders[i]),
            ),
            where: (row) =>
                row.conversationId.equals(id) & row.id.equals(suffix[i]),
          );
        }
      });
    }
  });
}
