part of 'lan_chat_sync.dart';

// Only the profile for a newly received chat may be requested. Filter on
// both sides. Local files, workspace bindings, tool access, credentials for
// providers and device permissions are not part of the assistant profile.
LanMap _portableProfile(LanMap source, {required bool files}) {
  const fields = {
    'id',
    'name',
    'useAssistantAvatar',
    'useAssistantName',
    'chatModelProvider',
    'chatModelId',
    'temperature',
    'topP',
    'contextMessageSize',
    'limitContextMessages',
    'streamOutput',
    'reasoning',
    'maxTokens',
    'systemPrompt',
    'allowConversationSystemPrompt',
    'allowConversationPromptInjection',
    'messageTemplate',
    'searchEnabled',
    'subagentDescription',
    'imageToolDefaults',
    'useGradientBackground',
    'gradientBackgroundAnimated',
    'gradientBackgroundPhase',
    'gradientBackgroundOffsetX',
    'gradientBackgroundOffsetY',
    'customHeaders',
    'customBody',
    'enableMemory',
    'useUserProfile',
    'memoryFullInjectionTypes',
    'autoOrganizeMemory',
    'memoryOrganizeEveryNTurns',
    'memorySmartAddMode',
    'memoryWriteScope',
    'allowPastConversationRecall',
    'generateConversationSummary',
    'recentChatsSummaryMessageCount',
    'appendCurrentTimeToUserMessage',
    'useIso8601TimeFormat',
    'presetMessages',
    'regexRules',
  };
  bool portableImage(Object? value) =>
      value is String &&
      (value.startsWith('https://') ||
          value.startsWith('http://') ||
          files && value.startsWith('data:image/'));
  return {
    for (final key in fields)
      if (source.containsKey(key)) key: source[key],
    for (final key in ['avatar', 'background'])
      if (portableImage(source[key])) key: source[key],
    'skillIds': <String>[],
    'healthDataTypeIds': <String>[],
    'generalSubagentEnabled': false,
    'defaultWorkspaceSetup': 'suggest',
  };
}

extension _LanAssistantExchange on LanChatSync {
  Future<bool> _ensureNewOwner(String id, {required bool sending}) async {
    if (!validLanId(id)) return false;
    final directory = assistants;
    await directory?.loaded;
    final existing = directory?.getById(id);
    // Do not send a system prompt or custom headers when the ID is known.
    if (sending) {
      final request = await _channel.read(
        'assistant',
        wait: LanChatSync._prepareTimeout,
      );
      if (request['id'] != id) throw const FormatException();
      if (request['need'] != true) return request['known'] == true;
      final profile = existing == null
          ? null
          : _portableProfile(existing.toJson(), files: _files != null);
      final ok =
          profile != null &&
          utf8.encode(jsonEncode(profile)).length <= LanChannel.maxFrame - 1024;
      await _channel.send('profile', {'profile': ok ? profile : null});
      if (!ok) return false;
      final receipt = await _channel.read(
        'profileSaved',
        wait: LanChatSync._prepareTimeout,
      );
      return receipt['id'] == id;
    }
    await _channel.send('assistant', {
      'id': id,
      'known': existing != null,
      'need': existing == null && directory != null,
    });
    if (existing != null || directory == null) return existing != null;
    final data = (await _channel.read('profile'))['profile'] as LanMap?;
    if (data == null) return false;
    if (data['id'] != id) throw const FormatException();
    final owner = Assistant.fromJson(
      _portableProfile(data, files: _files != null),
    );
    _channel.check();
    if (!await repository.hasLanGeneration(_generation)) {
      throw StateError('Database replaced');
    }
    await directory.importLanAssistant(owner);
    await _channel.send('profileSaved', {'id': id});
    return true;
  }
}
