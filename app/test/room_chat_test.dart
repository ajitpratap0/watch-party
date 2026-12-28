import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/room_chat.dart';
import 'package:watch_party/sync/protocol.dart';

void main() {
  const user = Member(id: 'viewer', name: 'Viewer');
  ChatMessage message(int id, int at) =>
      ChatMessage(id: 'm$id', from: user, text: 'Repeated', at: at);

  test('timestamp ties keep newest arrivals first, then local events', () {
    final chat = RoomChat();
    addTearDown(chat.dispose);
    final events = [const RoomEvent(8, 'Joined'), const RoomEvent(8, 'Left')];
    final first = message(1, 8);
    final second = message(2, 8);
    final earlier = message(3, 2);
    chat
      ..add(first)
      ..add(second)
      ..add(earlier);
    final timeline = chat.timeline(events);
    expect(timeline.rows, [second, first, events.last, events.first, earlier]);
    expect(timeline.indexOfMessage('m1'), 1);
    expect(chat.timeline([...events]), same(timeline));
    events.removeAt(0);
    events.add(const RoomEvent(9, 'New'));
    expect(chat.timeline(events).rows, [
      events.last,
      second,
      first,
      events.first,
      earlier,
    ]);
  });

  test('eviction at capacity and clearing invalidate the timeline', () {
    final chat = RoomChat();
    addTearDown(chat.dispose);
    for (var i = 0; i < 200; i++) {
      chat.add(message(i, 42));
    }
    final before = chat.timeline([]);
    final latest = message(200, 42);
    chat.add(latest);
    final after = chat.timeline([]);
    expect(after.rows, hasLength(200));
    expect(after.rows.first, same(latest));
    expect(after.rows, isNot(contains(before.rows.last)));
    expect(after.indexOfMessage('m0'), isNull);
    expect(after.indexOfMessage('m200'), 0);
    expect(chat.timeline([]), same(after));
    chat.clear();
    expect(chat.timeline([]).rows, isEmpty);
  });
}
