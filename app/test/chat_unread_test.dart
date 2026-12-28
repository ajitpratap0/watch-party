import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/room_chat.dart';
import 'package:watch_party/sync/protocol.dart';

const user = Member(id: 'private-id', name: 'Secret');
ChatMessage line(int i, [String text = 'That was really funny']) =>
    ChatMessage(id: 'm$i', from: user, at: i, text: text);

void main() {
  test('only visible confirmed IDs count, even at capacity', () {
    final chat = RoomChat();
    expect(chat.unread, isEmpty);
    chat.timeline([const RoomEvent(1, 'Joined')]);
    expect(chat.unread, isEmpty);
    for (var i = 0; i < 200; i++) {
      chat.add(line(i));
    }
    chat.markVisible({'m0', 'm198'});
    expect(chat.lastVisibleId, 'm198');
    expect(chat.unread, hasLength(198));
    chat.markVisible({'m0'});
    expect(chat.lastVisibleId, 'm0');
    chat.add(line(200));
    expect(chat.hasGap, isTrue);
    expect(chat.unread.first.id, 'm1');
    chat.clear();
    expect(chat.hasGap, isFalse);
    expect(chat.lastVisibleId, isNull);
    expect(chat.unread, isEmpty);
    chat.markDisconnected();
    expect(chat.hasGap, isTrue);
    chat.dispose();
    expect(chat.hasGap, isFalse);
  });
}
