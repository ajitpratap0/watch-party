import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';
import 'support/room.dart';

const code = 'ABCDEFGH';

void main() {
  Future<RoomLog> mount(WidgetTester tester, {String? video}) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final log = RoomLog();
    await tester.pumpWidget(
      app(
        await testPrefs(),
        log.open(
          PartyScreen(
            api: fakeApi(),
            code: code,
            title: 'Movie night',
            initialVideoId: video,
          ),
        ),
      ),
    );
    return log;
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  }

  const notice =
      'Asha is the host now, so what you picked hasn’t loaded. '
      'Ask them to pass you the remote.';

  testWidgets('the creator hears why their video is not on, once', (
    tester,
  ) async {
    final log = await mount(tester, video: 'aqz-KE-bpKQ');
    final client = log.clients[code]!;
    bool loaded() => client.sent.any((m) => m.containsValue('aqz-KE-bpKQ'));
    client.welcome(host: 'asha');
    await tester.pump();
    expect(find.text(notice), findsOneWidget);
    expect(loaded(), isFalse);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 9));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(notice), findsNothing);
    client.welcome(host: 'asha');
    await tester.pump();
    expect(find.text(notice), findsNothing);
    // It still loads once they pass the remote.
    client.incoming.add(const MembersUpdate([roomMe, roomAsha], host: 'me'));
    await tester.pump();
    expect(loaded(), isTrue);
    await finish(tester);
  });

  testWidgets('a creator who is host sees no such notice', (tester) async {
    final log = await mount(tester, video: 'aqz-KE-bpKQ');
    log.clients[code]!.welcome();
    await tester.pump();
    expect(find.byType(SnackBar), findsNothing);
    await finish(tester);
  });

  for (final error in ['removed', 'party_ended', 'room_full']) {
    testWidgets('$error stops the video', (tester) async {
      final log = await mount(tester);
      final client = log.clients[code]!..welcome();
      await tester.pump();
      final player = log.players[code]!;
      expect(player.stops, 0);
      client.incoming.add(ServerError(error, 'over'));
      await tester.pump(const Duration(seconds: 1));
      expect(player.stops, 1);
      await finish(tester);
    });
  }

  testWidgets('a phone with a fast clock lists arrivals in order', (
    tester,
  ) async {
    final log = await mount(tester);
    final client = log.clients[code]!;
    final server =
        DateTime.now().millisecondsSinceEpoch -
        const Duration(minutes: 10).inMilliseconds;
    client.welcome(members: const [roomMe], serverNow: server);
    await tester.pump();
    client.incoming.add(const MembersUpdate([roomMe, roomAsha], host: 'me'));
    client.incoming.add(
      ChatReceived(
        ChatMessage(
          id: '1',
          from: roomAsha,
          text: 'Hello from Asha',
          at: server + 1000,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final joined = find.textContaining('Asha joined the room');
    expect(joined, findsOneWidget);
    expect(
      tester.getTopLeft(joined).dy,
      lessThan(tester.getTopLeft(find.text('Hello from Asha')).dy),
    );
    await finish(tester);
  });
}
