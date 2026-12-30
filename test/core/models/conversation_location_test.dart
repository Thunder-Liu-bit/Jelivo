import 'package:Kelivo/core/models/conversation_location.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('addresses contain only opaque IDs and survive canonical escaping', () {
    for (final value in ['77', '导入 1:α', 'one+two', 'v-2.7', '🔖']) {
      final plain = ConversationLocation.forIds(value)!;
      expect(ConversationLocation.parse(plain.address)!.conversationId, value);
      expect(ConversationLocation.parse(plain.address)!.messageId, isNull);
      final link = ConversationLocation.forIds(value, 'a:b')!;
      final parsed = ConversationLocation.parse('  ${link.address}\n')!;
      expect(parsed.conversationId, value);
      expect(parsed.messageId, 'a:b');
    }
    expect(
      ConversationLocation.forIds('c', 'r')!.address,
      'jelivo://conversation/c?message=r',
    );
  });

  test(
    'no fallback, path traversal, second query parameter or ambiguous URI',
    () {
      for (final invalid in [
        '',
        'https://conversation/c',
        'jelivo:conversation/c',
        'jelivo://x@conversation/c',
        'jelivo://conversation:80/c',
        'jelivo://conversation/c#fragment',
        'jelivo://conversation/c?',
        for (final part in [
          '',
          '.',
          '..',
          'a/../b',
          'a/',
          '%2F',
          '%5C',
          '%252F',
          '%00',
          '%0D',
          '%E2%80%AE',
          'x y',
          'a?extra=x',
          'x?message=',
          'x?message=r&other=2',
          '%',
          '%zz',
          '%FF',
          '%C0%80',
          '%2E%2E',
          'a' * 257,
          'x?message=one?message=two',
          'x?message=one&message=two',
        ]) ...[
          'jelivo://conversation/$part',
          'jelivo://conversation/c?message=$part',
        ],
      ]) {
        expect(ConversationLocation.parse(invalid), isNull, reason: invalid);
      }
    },
  );
}
