import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/moments_sheet.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';

class _Client extends PartyClient {
  _Client() : super(uri: () async => Uri.parse('ws://test'));
  int local = 1000;
  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final statuses = StreamController<ConnectionStatus>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];

  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  Stream<ConnectionStatus> get status => statuses.stream;
  @override
  ConnectionStatus get currentStatus => ConnectionStatus.connected;
  @override
  int serverNow() => clock.serverNow(local);
  @override
  void start() => statuses.add(ConnectionStatus.connected);
  @override
  void send(Map<String, Object?> message) => sent.add(message);
  @override
  Future<void> close() async {
    await incoming.close();
    await statuses.close();
    await super.close();
  }

  void calibrate() {
    clock.addSample(sentMs: local, serverMs: local + 9000, receivedMs: local);
    incoming.add(Pong(clientSent: local, serverTime: serverNow()));
  }

  void react(String from, {int? at, String emoji = '🔥'}) => incoming.add(
    ReactionReceived(from: from, emoji: emoji, at: at ?? serverNow()),
  );
}

const crew = [
  Member(id: 'a', name: 'Alice'),
  Member(id: 'b', name: 'Bob'),
  Member(id: 'c', name: 'Claire'),
];

PlaybackState playback({
  String id = 'nf:12345',
  String title = 'Title',
  int version = 1,
  bool playing = true,
  int refTime = 10000,
}) => PlaybackState(
  mediaId: id,
  mediaTitle: title,
  position: 60,
  refTime: refTime,
  rate: 1,
  playing: playing,
  version: version,
);

void main() {
  late _Client client;
  late PartySession session;
  var current = true;

  void welcome({int me = 0, PlaybackState? state}) => client.incoming.add(
    Welcome(
      you: crew[me],
      members: crew,
      host: 'a',
      state: state ?? playback(),
      serverNow: client.serverNow(),
    ),
  );

  void start({
    bool enabled = true,
    bool automatic = true,
    PlaybackState? state,
  }) {
    current = true;
    client = _Client();
    session = PartySession(
      'ABCDEFGH',
      client,
      enableMoments: enabled,
      enableReactionMoments: automatic,
      isCurrent: () => current,
    );
    addTearDown(session.dispose);
    client.calibrate();
    welcome(state: state);
    client.local += 1000;
  }

  test('the reaction switch alone cannot enable collection', () {
    start(enabled: false);
    expect(session.moments, isNull);
    expect(session.markMoment(), isFalse);
  });

  test(
    'manual markers are bounded, private and invalid after account loss',
    () {
      start(automatic: false);
      client.react('a');
      client.react('b');
      final markers = session.moments!.markers;
      expect(markers, isEmpty);
      for (var i = 0; i < 40; i++) {
        client.local += 1000;
        client.calibrate();
        expect(session.markMoment(), isTrue);
      }
      expect(markers, hasLength(32));
      expect(markers.last, (seconds: 101, viewers: 0));
      expect(client.sent, isEmpty);
      current = false;
      expect(session.markMoment(), isFalse);
      session.dispose();
      expect(markers, isEmpty);
    },
  );

  test(
    'groups at the first event time, counts one per account and caps a burst',
    () {
      start();
      final markers = session.moments!.markers;
      client.local += 1000;
      client.react('a', at: 11000);
      client.react('a', at: 11000);
      client.react('a', at: 12000);
      client.react('stranger');
      client.react('b', emoji: '?');
      expect(markers, isEmpty);
      client.local += 4000;
      client.react('b');
      for (var i = 0; i < 50; i++) {
        client.react('b');
        client.react('c');
      }
      expect(markers.single, (seconds: 61, viewers: 3));
      client.local++;
      client.react('a');
      expect(markers, hasLength(1));
      expect(client.sent, isEmpty);
    },
  );

  test(
    'rejects stale calibration, clock resets, future and delayed reactions',
    () {
      start();
      final markers = session.moments!.markers;
      client.react('a');
      client.react('b', at: 11001);
      client.react('b', at: 10999);
      expect(markers, isEmpty);
      client.clock.reset();
      client.calibrate();
      client.local++;
      client.react('b');
      expect(markers, isEmpty);
      client.local += 3000;
      client.react('a', at: 11002);
      expect(markers, isEmpty);
      client.local = client.clock.lastReceivedMs! + 15000;
      client.react('a');
      client.react('b');
      expect(session.markMoment(), isFalse);
      expect(markers, isEmpty);
    },
  );

  test('a gap longer than five seconds starts a new group', () {
    start();
    client.react('a');
    client.local += 5001;
    client.react('b');
    expect(session.moments!.markers, isEmpty);
    client.react('a');
    expect(session.moments!.markers.single, (seconds: 66, viewers: 2));
  });

  test('a new video needs its own renderer signal', () {
    start(state: playback(id: 'video'));
    session.moments!.setRendererPlaying(true);
    client.incoming.add(StateUpdate(playback(id: 'next', version: 2), by: 'a'));
    client.local++;
    client.react('a');
    client.react('b');
    expect(session.moments!.markers, isEmpty);
    session.moments!.setRendererPlaying(true);
    client.local++;
    client.react('a');
    client.react('b');
    expect(session.moments!.markers, hasLength(1));
  });

  for (final reason in [
    'seek',
    'host',
    'members',
    'foreground',
    'reconnect',
    'buffer',
    'pause',
    'countdown',
  ]) {
    test('a $reason boundary discards a partly observed group', () {
      start(state: playback(id: 'video'));
      session.moments!.setRendererPlaying(true);
      client.local++;
      client.react('a');
      client.local += 100;
      switch (reason) {
        case 'seek':
          client.incoming.add(
            StateUpdate(
              playback(id: 'video', version: 2, refTime: client.serverNow()),
              by: 'a',
            ),
          );
        case 'host':
          client.incoming.add(const MembersUpdate(crew, host: 'b'));
        case 'members':
          client.incoming.add(MembersUpdate(crew.take(2).toList(), host: 'a'));
        case 'foreground':
          session.moments!.setForeground(false);
          client.react('b');
          session.moments!.setForeground(true);
          client.local++;
          client.calibrate();
        case 'reconnect':
          client.statuses.add(ConnectionStatus.reconnecting);
          client.statuses.add(ConnectionStatus.connected);
          welcome(state: playback(id: 'video'));
        case 'buffer':
          session.moments!.setRendererPlaying(false);
          client.react('b');
          session.moments!.setRendererPlaying(true);
        case 'pause' || 'countdown':
          client.incoming.add(
            StateUpdate(
              playback(
                id: 'video',
                version: 2,
                playing: reason == 'countdown',
                refTime: 18000,
              ),
              by: 'a',
            ),
          );
      }
      client.local += 500;
      client.react('a', at: 11001);
      client.react('b');
      expect(session.moments!.markers, isEmpty);
      client.react('a');
      expect(
        session.moments!.markers,
        hasLength(['pause', 'countdown'].contains(reason) ? 0 : 1),
      );
    });
  }

  test('title and welcome account changes clear pending and saved markers', () {
    start();
    final markers = session.moments!.markers;
    expect(session.markMoment(), isTrue);
    client.react('a');
    client.incoming.add(
      StateUpdate(playback(title: 'New', version: 2), by: 'a'),
    );
    client.local++;
    client.react('b');
    expect(markers, isEmpty);
    expect(session.markMoment(), isTrue);
    welcome(me: 1, state: session.state);
    expect(markers, isEmpty);
  });

  testWidgets(
    'private estimates have no room actions and retire with the account',
    (tester) async {
      start();
      final prefs = await testPrefs();
      await prefs.bindAccount('a');
      await tester.pumpWidget(
        app(prefs, Scaffold(body: MomentsButton(session: session))),
      );
      await tester.tap(find.byTooltip('Private moments'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Room estimates'), findsOneWidget);
      expect(find.text('No moments yet.'), findsOneWidget);
      await tester.tap(find.text('Mark this moment'));
      await tester.pumpAndSettle();
      expect(find.textContaining('01:01'), findsOneWidget);
      client.react('a');
      client.react('b');
      await tester.pump();
      expect(find.textContaining('2 viewers'), findsOneWidget);
      expect(find.textContaining('Alice'), findsNothing);
      expect(client.sent, isEmpty);
      await prefs.bindAccount('b');
      await tester.pumpAndSettle();
      expect(find.textContaining('01:01'), findsNothing);
      expect(find.text('Mark this moment'), findsNothing);
    },
  );
}
