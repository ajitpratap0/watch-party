import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show ValueKey;
import 'package:watch_party/friends/friend_models.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';
import 'support/screens.dart';

/// Every Figma screen builds at phone size without overflow or errors.
void main() {
  testWidgets('sample rooms use valid invitation codes across entry screens', (
    tester,
  ) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final screens = figmaScreens();
    await tester.pumpWidget(await screens['home']!());
    final prefs = tester.widget<PrefsScope>(find.byType(PrefsScope)).notifier!;
    final rooms = prefs.recentRooms.map((room) => room.code).toSet();
    expect(rooms, isNotEmpty);
    for (final code in rooms) {
      expect(isPartyCode(code), isTrue, reason: 'Recent room: $code');
      expect(inviteCodeFrom(inviteUri(code)), code);
    }

    final friends = FriendsData.fromJson(sampleFriends());
    // Friend codes have seven characters; room invitation codes have eight.
    expect(friends.code, matches(RegExp(r'^[2-9ABCDEFGHJKMNPQRSTUVWXYZ]{7}$')));
    for (final friend in friends.watching) {
      final code = (friend.presence as Watching).partyId;
      expect(isPartyCode(code), isTrue, reason: 'Friend room: $code');
      expect(rooms, contains(code));
    }

    for (final name in ['join_ready', 'join_connect_app']) {
      await tester.pumpWidget(await screens[name]!());
      final preview = tester.widget<JoinPartyScreen>(
        find.byType(JoinPartyScreen),
      );
      expect(rooms, contains(preview.party.id));
    }
    await tester.pumpWidget(await screens['room_companion']!());
    final room = tester.widget<RoomView>(find.byType(RoomView));
    expect(rooms, contains(room.session.code));
    expect(tester.takeException(), isNull);
  });

  testWidgets('live YouTube playback replaces a companion preview badge', (
    tester,
  ) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(await figmaScreens()['room_companion']!());
    expect(find.textContaining('watching on Netflix'), findsWidgets);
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
    expect(find.byKey(const ValueKey('youtube-stage')), findsOneWidget);
    expect(find.textContaining('Netflix'), findsNothing);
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
