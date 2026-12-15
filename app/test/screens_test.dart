import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';
import 'support/screens.dart';

/// Every Figma screen builds at phone size without overflow or errors.
void main() {
  testWidgets('live YouTube playback replaces a companion preview badge', (
    tester,
  ) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(await figmaScreens()['room_companion']!());
    expect(find.text('Netflix'), findsWidgets);
    final room = tester.widget<RoomView>(find.byType(RoomView));
    final session = room.session as FakeSession;
    session.show(
      members: session.members,
      me: session.me!,
      host: session.hostId!,
      state: const PlaybackState(
        mediaId: 'dQw4w9WgXcQ',
        playing: false,
        position: 0,
        refTime: 1,
        rate: 1,
        version: 4,
      ),
    );
    await tester.pump();
    expect(find.text('YouTube'), findsOneWidget);
    expect(find.text('Netflix'), findsNothing);
  });

  for (final MapEntry(key: name, value: build) in figmaScreens().entries) {
    testWidgets('$name renders', (tester) async {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(await build());
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    });
  }
}
