import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/room_input_assist.dart';

void main() {
  test('malformed encodings in shared links fail closed while editing', () {
    for (final url in [
      'https://youtu.be/%FF',
      'https://youtube.com/watch?v=%FF',
      'https://youtu.be/abcdefghijk?token=%FF',
    ]) {
      expect(roomShare(url, StreamingApp.youtube), isNull);
    }
  });

  testWidgets('a Netflix share requires a tap and preserves an edited title', (
    tester,
  ) async {
    final link = TextEditingController(
      text: 'Watch Midnight Train on Netflix https://www.netflix.com/watch/80100172?trackId=999',
    );
    final show = TextEditingController();
    final room = TextEditingController(text: 'My room');
    addTearDown(() {
      link.dispose();
      show.dispose();
      room.dispose();
    });
    var applied = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RoomInputAssist(
            app: StreamingApp.netflix,
            link: link,
            show: show,
            room: room,
            defaultRoom: 'My room',
            onApply: () => applied++,
          ),
        ),
      ),
    );
    expect(show.text, isEmpty);
    final initial = find.textContaining('Use “Midnight Train”');
    expect(initial, findsOneWidget);
    final stale = tester.widget<TextButton>(find.byType(TextButton)).onPressed!;
    show.text = 'This Other Movie';
    stale();
    expect(applied, 0);
    await tester.pump();
    expect(initial, findsNothing);
    show.clear();
    await tester.pump();
    await tester.tap(initial);
    await tester.pump();
    expect(show.text, 'Midnight Train');
    expect(room.text, 'Midnight Train');
    expect(link.text, 'https://www.netflix.com/title/80100172');
    expect(applied, 1);
    expect(find.byType(TextButton), findsNothing);
  });
  test('recognizes a shared title and drops tracking parameters', () {
    final suggestion = roomShare(
      'Watch Midnight Train on Netflix\nhttps://www.netflix.com/watch/80100172?trackId=999',
      StreamingApp.netflix,
    );
    expect(suggestion?.title, 'Midnight Train');
    expect(suggestion?.url, 'https://www.netflix.com/title/80100172');
    expect(
      roomShare(
        'Midnight Train - YouTube https://youtu.be/abcdefghijk?si=abcd',
        StreamingApp.youtube,
      )?.title,
      'Midnight Train',
    );
    expect(
      roomShare(
        'https://www.primevideo.com/detail/B012345678?tag=secret',
        StreamingApp.primeVideo,
      )?.url,
      'https://www.primevideo.com/detail/B012345678',
    );
  });
  test('never infer a label from the identifier or tracking query', () {
    expect(
      roomShare(
        'https://youtu.be/abcdefghijk?title=Mine',
        StreamingApp.youtube,
      )?.title,
      isNull,
    );
  });
  test('reject ambiguous, untrusted, mismatched and oversized shares', () {
    for (final link in [
      'https://www.netflix.com.evil.test/title/80100172',
      'https://alice@www.netflix.com/title/80100172',
      'https://netflix.com:8000/title/80100172',
      'https://netflix.com/title/80100172 https://netflix.com/title/80100173',
      'https://youtu.be/abcdefghijk',
      'https://www.netflix.com/title/80100172\u202e',
      '${'x' * 4096} https://www.netflix.com/title/80100172',
    ]) {
      expect(roomShare('Midnight Train $link', StreamingApp.netflix), isNull);
    }
  });
}
