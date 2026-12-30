import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/ui/glass.dart';
import 'package:watch_party/voice/voice_service.dart';

import 'support/harness.dart';

/// A room that has been told its service but has no title yet.
class _AppSession extends FakeSession {
  _AppSession(this.appId);
  @override
  final String? appId;
}

const _me = Member(id: 'me', name: 'Me');
const _host = Member(id: 'host', name: 'Host');

/// Rooms whose service a newer build added must not turn into YouTube rooms.
void main() {
  late CloudflareVoice voice;
  setUp(() {
    voice = CloudflareVoice(api: fakeApi(), code: 'ABCDEFGH', announce: (_) {});
  });
  tearDown(() => voice.dispose());

  Future<FakeSession> room(
    WidgetTester tester, {
    String? appId,
    String? mediaId,
    String host = 'host',
  }) async {
    final session = _AppSession(appId);
    addTearDown(session.dispose);
    final health = ValueNotifier(SyncHealth.ok);
    final chat = TextEditingController();
    final video = TextEditingController();
    addTearDown(health.dispose);
    addTearDown(chat.dispose);
    addTearDown(video.dispose);
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    session.show(
      members: const [_me, _host],
      me: _me,
      host: host,
      state: PlaybackState(
        mediaId: mediaId,
        mediaTitle: mediaId == null ? null : 'New show',
        playing: false,
        position: 60,
        refTime: 0,
        rate: 1,
        version: 1,
      ),
    );
    await tester.pumpWidget(
      app(
        await testPrefs(),
        RoomView(
          title: 'Movie night',
          app: StreamingApp.youtube,
          session: session,
          player: const Text('YouTube player'),
          health: health,
          voice: voice,
          events: const [],
          chatInput: chat,
          videoInput: video,
          onSend: () {},
          onLoadVideo: () {},
          onResync: () {},
          onStats: () {},
          onInvite: () {},
          onPassRemote: () {},
        ),
      ),
    );
    await tester.pump();
    return session;
  }

  testWidgets('a playing title shows the room clock, not YouTube', (
    tester,
  ) async {
    await room(tester, appId: 'newflix', mediaId: 'zz:42');
    expect(find.text('YouTube player').hitTestable(), findsNothing);
    expect(_badge(StreamingApp.youtube), findsNothing);
    expect(_badge(StreamingApp.unknown), findsOneWidget);
    expect(find.text('New show'), findsOneWidget);
    expect(find.byKey(const ValueKey('host-clock')), findsOneWidget);
    final open = find.text('Open the room’s app');
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pump();
    expect(find.textContaining('Update this app'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a guest waits for the host before a title is picked', (
    tester,
  ) async {
    await room(tester, appId: 'newflix');
    expect(_badge(StreamingApp.unknown), findsOneWidget);
    expect(find.text('Waiting for the host to pick a title'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a host can still switch the room to YouTube', (tester) async {
    await room(tester, appId: 'newflix', host: 'me');
    expect(find.text('Paste a YouTube link'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a room that names no app still falls back to YouTube', (
    tester,
  ) async {
    await room(tester);
    expect(find.text('YouTube player', skipOffstage: false), findsOneWidget);
    expect(find.text('Nothing playing yet'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (appId, mediaId) in [('newflix', null), (null, 'zz:42')]) {
    testWidgets('the preview says so for app $appId, media $mediaId', (
      tester,
    ) async {
      final screen = JoinPartyScreen(
        api: fakeApi({
          'GET /api/voice': {'enabled': false},
        }),
        party: PartyInfo(
          id: 'ABCDEFGH',
          title: 'Invited room',
          hostUserId: 'host',
          appId: appId,
          mediaId: mediaId,
        ),
      );
      expect(screen.service, StreamingApp.unknown);
      await tester.pumpWidget(app(await testPrefs(), screen));
      await tester.pumpAndSettle();
      expect(find.text('Watching on a newer app'), findsOneWidget);
      expect(find.textContaining('Update this app'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

Finder _badge(StreamingApp app) =>
    find.byWidgetPredicate((widget) => widget is AppBadge && widget.app == app);
