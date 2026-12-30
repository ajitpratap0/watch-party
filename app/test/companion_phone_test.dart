import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/companion_room.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/reaction_overlay.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';
import 'support/screens.dart';

class _Session extends FakeSession {
  _Session() {
    client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
  }

  final sent = <String>[];
  @override
  int serverNow() => 0;
  @override
  void countdown([double? pos]) => sent.add('countdown $pos');
  @override
  void pause(double pos) => sent.add('pause $pos');
  @override
  void reportPosition(double pos) => sent.add('at $pos');
}

class _WatchSession extends _Session {
  int now = 10000;
  @override
  int serverNow() => now;
  @override
  bool get watchTogether => true;
}

class _ReactionSession extends _Session {
  final incoming = StreamController<ReactionReceived>.broadcast();
  @override
  Stream<ReactionReceived> get reactions => incoming.stream;
}

void main() {
  testWidgets(
    'a countdown hidden behind chat never cues play on keyboard dismissal',
    (tester) async {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final chat = TextEditingController();
      final video = TextEditingController();
      final health = ValueNotifier(SyncHealth.ok);
      final room = _WatchSession();
      addTearDown(room.dispose);
      addTearDown(chat.dispose);
      addTearDown(video.dispose);
      addTearDown(health.dispose);
      const host = Member(id: 'host', name: 'Maya');
      const guest = Member(id: 'guest', name: 'Ari');
      void update({required bool playing}) => room.show(
        members: const [host, guest],
        me: guest,
        host: host.id,
        state: PlaybackState(
          mediaId: 'nf:80100172',
          mediaTitle: 'Night Shift · S1 E3',
          playing: playing,
          position: 720,
          refTime: 25000,
          rate: 1,
          version: playing ? 2 : 1,
        ),
      );
      update(playing: false);
      await tester.pumpWidget(
        app(
          await testPrefs(),
          RoomView(
            title: 'Movie',
            app: StreamingApp.netflix,
            session: room,
            player: const SizedBox.shrink(),
            health: health,
            voice: null,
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
      await tester.enterText(find.byType(TextField), 'draft');
      tester.view.viewInsets = const FakeViewPadding(bottom: 900);
      await tester.pumpAndSettle();
      expect(find.byType(CompanionPanel), findsNothing);
      update(playing: true);
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(CompanionPanel, skipOffstage: false), findsOneWidget);
      room.now = 25020;
      tester.view.viewInsets = const FakeViewPadding();
      await tester.pump();
      expect(find.byType(CompanionPanel), findsOneWidget);
      expect(find.text('Play!'), findsNothing);
      expect(find.text('Playing'), findsOneWidget);
      expect(chat.text, 'draft');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final width in [320.0, 393.0]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('companion controls fit width $width and text $scale', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width * 3, 873 * 3);
        tester.view.devicePixelRatio = 3;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(await figmaScreens()['room_companion']!());
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text('Open Netflix'), findsOneWidget);
        await tester.ensureVisible(find.text('My time'));
        await tester.pump();
        await tester.tap(find.text('My time'));
        await tester.pump();
        expect(find.text('I’m here'), findsOneWidget);
        for (final label in ['−10', '−1', '+1', '+10']) {
          expect(find.text(label), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets(
    'invalid manual time stays visible and cannot be accepted or shared',
    (tester) async {
      final session = _Session();
      addTearDown(session.dispose);
      const me = Member(id: 'me', name: 'Tester');
      session.show(
        members: const [me],
        me: me,
        host: 'other',
        state: const PlaybackState(
          mediaId: 'nf:first',
          playing: false,
          position: 1,
          refTime: 0,
          rate: 1,
          version: 1,
        ),
      );
      await tester.pumpWidget(
        app(
          await testPrefs(),
          Scaffold(
            body: SingleChildScrollView(
              child: CompanionPanel(session: session),
            ),
          ),
        ),
      );
      await tester.tap(find.text('My time'));
      await tester.pump();
      await tester.tap(find.byTooltip('Edit manual time'));
      await tester.pumpAndSettle();
      for (final entry in ['12:60', '-1', '48:00:01', '42:18x']) {
        await tester.enterText(find.byType(TextField), entry);
        await tester.pump();
        expect(find.text(entry), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Use time'),
              )
              .onPressed,
          isNull,
        );
        expect(find.textContaining('Preview '), findsNothing);
      }
      await tester.enterText(find.byType(TextField), '42:18');
      await tester.pump();
      expect(find.text('Preview 42:18'), findsOneWidget);
      await tester.tap(find.text('Use time'));
      await tester.pumpAndSettle();
      expect(session.sent, isEmpty);
      await tester.tap(find.text('−1'));
      await tester.pump();
      await tester.tap(find.text('I’m here'));
      expect(session.sent, ['at 2537.0']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final host in [true, false]) {
    testWidgets(
      'companion reactions stay visible for ${host ? 'host' : 'guest'} across media changes',
      (tester) async {
        final session = _ReactionSession();
        final chat = TextEditingController();
        final video = TextEditingController();
        final health = ValueNotifier(SyncHealth.ok);
        tester.view.physicalSize = phone * 3;
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);
        const me = Member(id: 'me', name: 'Tester');
        void show(String? mediaId) => session.show(
          members: const [me],
          me: me,
          host: host ? 'me' : 'other',
          state: PlaybackState(
            mediaId: mediaId,
            playing: false,
            position: 0,
            refTime: 0,
            rate: 1,
            version: 1,
          ),
        );
        show('nf:80100172');
        await tester.pumpWidget(
          app(
            await testPrefs(),
            RoomView(
              title: 'Movie',
              app: StreamingApp.netflix,
              session: session,
              player: const Text('Native player'),
              health: health,
              voice: null,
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
        for (final mediaId in [
          'nf:80100172',
          'aqz-KE-bpKQ',
          'nf:80100172',
          null,
        ]) {
          show(mediaId);
          await tester.pump();
          expect(find.byType(ReactionOverlay), findsOneWidget);
          final area = tester.getSize(find.byType(ReactionOverlay));
          expect(
            area.width,
            greaterThanOrEqualTo(64),
            reason: 'media: $mediaId',
          );
          expect(
            area.height,
            greaterThanOrEqualTo(64),
            reason: 'media: $mediaId',
          );
          expect(
            find.byType(ReactionOverlay, skipOffstage: false),
            findsOneWidget,
          );
          session.incoming.add(
            const ReactionReceived(from: 'me', emoji: '🔥', at: 0),
          );
          await tester.pump();
          expect(
            tester
                .state<ReactionOverlayState>(find.byType(ReactionOverlay))
                .visible,
            contains('🔥'),
          );
          expect(tester.takeException(), isNull);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await session.incoming.close();
        session.dispose();
        chat.dispose();
        video.dispose();
        health.dispose();
      },
    );
  }

  testWidgets('large phone text keeps companion clock and controls usable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final prefs = await testPrefs();
    final session = _Session();
    const me = Member(id: 'host', name: 'Host');
    session.show(
      members: const [me],
      me: me,
      host: me.id,
      state: const PlaybackState(
        mediaId: 'nf:80100172',
        mediaTitle: 'A title',
        playing: true,
        position: 754,
        refTime: 0,
        rate: 1,
        version: 1,
      ),
    );
    await tester.pumpWidget(
      app(
        prefs,
        Scaffold(
          body: SingleChildScrollView(child: CompanionPanel(session: session)),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Playing'), findsOneWidget);
    expect(find.byKey(const ValueKey('host-clock')), findsOneWidget);
    await tester.tap(find.text('My time'));
    await tester.pump();
    await tester.ensureVisible(find.text('+10'));
    await tester.tap(find.text('+10'));
    await tester.pump();
    await tester.ensureVisible(find.text('I’m here'));
    await tester.tap(find.text('I’m here'));
    await tester.ensureVisible(find.textContaining('Start 3-2-1'));
    await tester.tap(find.textContaining('Start 3-2-1'));
    // Advance to the server-confirmed playing state before pausing.
    session.state = const PlaybackState(
      mediaId: 'nf:80100172',
      mediaTitle: 'A title',
      playing: true,
      position: 764,
      refTime: 0,
      rate: 1,
      version: 2,
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.ensureVisible(find.byTooltip('Pause for everyone'));
    await tester.tap(find.byTooltip('Pause for everyone'));
    expect(session.sent, ['at 764.0', 'countdown 764.0', 'pause 764.0']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });
}
