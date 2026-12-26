import 'package:flutter_test/flutter_test.dart';
import 'package:maxim_messenger/ui/demo/demo_profile.dart';

void main() {
  test(
    'Practice messages, replies, edits and forwards stay in one visit',
    () async {
      final profile = DemoProfile();
      final second = DemoProfile();
      addTearDown(second.dispose);
      final family = profile.chats.first;
      final friend = profile.chats[1];
      final last = family.messages.last;
      profile.markRead(family);
      expect(family.unread, 0);
      expect(second.chats.first.unread, isPositive);
      await profile.send(family, 'A reply', replyTo: last);
      expect(family.messages.last.replyToId, last.id);
      expect(family.messages.last.replyToPreview, last.text);
      await profile.edit(family, family.messages.last, 'Edited');
      expect(family.preview, 'Edited');
      await profile.forward(friend, family.messages.last);
      expect(profile.chats.first, same(friend));
      expect(friend.preview, 'Edited');
      expect(second.chats.first.preview, last.text);
      profile.dispose();
      expect(family.messages, isEmpty);
      expect(friend.messages, isEmpty);
      expect(profile.chats, isEmpty);
    },
  );

  test(
    'Dark Message uses a local round trip, hides previews and protects forwards',
    () async {
      final profile = DemoProfile();
      addTearDown(profile.dispose);
      final chat = profile.chats.first;
      final other = profile.chats[1];
      final count = other.messages.length;
      profile.setProtected(chat, true);
      await profile.send(chat, 'Local practice message');
      final packet = chat.messages.last;
      expect(profile.isProtected(packet), isTrue);
      expect(packet.text, isNot(contains('Local practice message')));
      expect(profile.display(packet).text, 'Local practice message');
      profile.setProtected(chat, false);
      expect(chat.preview, '🔒 Dark Message');
      await profile.forward(other, packet);
      expect(other.messages, hasLength(count));
      profile.setLocked(true);
      expect(profile.display(packet).text, '🔒 Dark Message');
      profile.setLocked(false);
      expect(profile.display(packet).text, 'Local practice message');
      await profile.send(chat, 'Ordinary message');
      expect(chat.preview, 'Ordinary message');
    },
  );

  test(
    'Closing a practice session during a send cannot restore its contents',
    () async {
      final profile = DemoProfile();
      final chat = profile.chats.first;
      final sending = profile.send(chat, 'Closing');
      profile.dispose();
      await sending;
      expect(profile.chats, isEmpty);
      expect(chat.messages, isEmpty);
    },
  );
}
