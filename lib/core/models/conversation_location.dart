/// An in-app address, never a download request. Revisions keep their IDs
/// across LAN reconciliation even when their local version numbers change.
final class ConversationLocation {
  const ConversationLocation._(this.conversationId, this.messageId);

  static const _prefix = 'jelivo://conversation/';
  static const _message = '?message=';
  static final _unsafe = RegExp(
    r'[/\\%?#&\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',
  );
  final String conversationId;
  final String? messageId;

  static bool matchesScheme(String text) =>
      text.trimLeft().toLowerCase().startsWith('jelivo:');

  static bool _valid(String id) =>
      id.isNotEmpty &&
      id.length <= 256 &&
      id == id.trim() &&
      id != '.' &&
      id != '..' &&
      !_unsafe.hasMatch(id);

  static ConversationLocation? forIds(
    String conversationId, [
    String? messageId,
  ]) {
    if (!_valid(conversationId) || (messageId != null && !_valid(messageId))) {
      return null;
    }
    final location = ConversationLocation._(conversationId, messageId);
    try {
      // The URI encoder replaces unpaired surrogates. Never make an address
      // for another record when importing legacy IDs.
      if (Uri.decodeComponent(Uri.encodeComponent(conversationId)) !=
              conversationId ||
          (messageId != null &&
              Uri.decodeComponent(Uri.encodeComponent(messageId)) !=
                  messageId)) {
        return null;
      }
    } on ArgumentError {
      return null;
    }
    return location;
  }

  String get address =>
      _prefix +
      Uri.encodeComponent(conversationId) +
      (messageId == null ? '' : _message + Uri.encodeComponent(messageId!));

  static ConversationLocation? parse(String text) {
    final raw = text.trim();
    if (raw.length > 4700 || !raw.startsWith(_prefix)) return null;
    final parts = raw.substring(_prefix.length).split(_message);
    if (parts.length > 2) return null;
    try {
      final result = forIds(
        Uri.decodeComponent(parts.first),
        parts.length == 2 ? Uri.decodeComponent(parts.last) : null,
      );
      // Round-trip the original spelling, before URI path normalization.
      return result?.address == raw ? result : null;
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }
}
