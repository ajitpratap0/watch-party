import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import 'support/harness.dart';

class _Client extends PartyClient {
  _Client() : super(uri: () async => Uri.parse('ws://test')) {
    clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
  }

  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final statuses = StreamController<ConnectionStatus>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  int starts = 0;
  int closes = 0;

  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  Stream<ConnectionStatus> get status => statuses.stream;
  @override
  ConnectionStatus get currentStatus => ConnectionStatus.connected;
  @override
  int serverNow() => 0;
  @override
  void start() {
    starts++;
    statuses.add(ConnectionStatus.connected);
  }

  @override
  void send(Map<String, Object?> message) => sent.add(message);
  @override
  Future<void> close() async {
    closes++;
    await incoming.close();
    await statuses.close();
    await super.close();
  }
}

class _Player implements YoutubePlayerController {
  final changes = StreamController<YoutubePlayerValue>.broadcast(sync: true);
  final targets = <(String, String, double?)>[];
  final closing = Completer<void>();
  int closes = 0;
  double position = 0;

  @override
  YoutubePlayerValue value = YoutubePlayerValue();
  @override
  Stream<YoutubePlayerValue> get stream => changes.stream;
  @override
  Future<double> get currentTime async => position;
  @override
  Future<void> cueVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {
    targets.add(('cue', videoId, startSeconds));
    position = startSeconds ?? 0;
  }

  @override
  Future<void> loadVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {
    targets.add(('load', videoId, startSeconds));
    position = startSeconds ?? 0;
  }

  @override
  Future<void> seekTo({
    required double seconds,
    bool allowSeekAhead = false,
  }) async => position = seconds;

  @override
  Future<void> playVideo() async {}
  @override
  Future<void> pauseVideo() async {}

  @override
  Future<void> close() {
    closes++;
    return closing.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Replace only the native rendering boundary. Preserve the production player's
// key and capture its controller on mount, as YoutubePlayer itself does.
class _Renderer extends StatefulWidget {
  _Renderer(YoutubePlayer player)
    : controller = player.controller,
      super(key: player.key);
  final YoutubePlayerController controller;

  @override
  State<_Renderer> createState() => _RendererState();
}

class _RendererState extends State<_Renderer> {
  late final controller = widget.controller;
  bool disposed = false;

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

void main() {
  for (final host in [true, false]) {
    testWidgets(
      'Retry player replaces the renderer and recovers the ${host ? 'host' : 'guest'} without replacing the room',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final client = _Client();
        final retired = _Player();
        final replacement = _Player();
        final players = [retired, replacement];
        var created = 0;
        addTearDown(() async {
          for (final player in players) {
            if (!player.closing.isCompleted) player.closing.complete();
            await player.changes.close();
          }
        });
        await tester.pumpWidget(
          app(
            await testPrefs(),
            PartyScreen.testing(
              api: fakeApi({
                'GET /api/voice': {'enabled': true},
              }),
              code: 'ABCDEFGH',
              title: 'Movie night',
              clientFactory: () => client,
              playerFactory: () => players[created++],
              playerBuilder: _Renderer.new,
            ),
          ),
        );
        final playback = PlaybackState(
          mediaId: 'aqz-KE-bpKQ',
          playing: !host,
          position: 245,
          refTime: 0,
          rate: 1,
          version: 1,
        );
        client.incoming.add(
          Welcome(
            you: const Member(id: 'me', name: 'Me'),
            host: host ? 'me' : 'other',
            state: playback,
            members: const [Member(id: 'me', name: 'Me')],
            serverNow: 0,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        final room = tester.widget<RoomView>(find.byType(RoomView));
        final session = room.session;
        final voice = room.voice;
        expect(voice, isNotNull);
        room.chatInput.text = 'Unsent chat';
        room.videoInput.text = 'Unsubmitted video';
        final renderer = tester.state<_RendererState>(find.byType(_Renderer));
        expect(renderer.controller, same(retired));
        expect(retired.targets.single, (
          host ? 'cue' : 'load',
          'aqz-KE-bpKQ',
          245.0,
        ));
        await tester.pump(const Duration(seconds: 19));
        final retry = find.widgetWithText(OutlinedButton, 'Retry player');
        expect(retry, findsOneWidget);
        final staleTap = tester.widget<OutlinedButton>(retry).onPressed!;
        client.sent.clear();
        await tester.tap(retry);
        await tester.pump();
        expect(created, 2);
        expect(retired.closes, 1);
        expect(retired.closing.isCompleted, isFalse);
        expect(renderer.disposed, isTrue);
        final newRenderer = tester.state<_RendererState>(
          find.byType(_Renderer),
        );
        expect(newRenderer, isNot(same(renderer)));
        expect(newRenderer.controller, same(replacement));
        staleTap();
        await tester.pump(const Duration(seconds: 1));
        expect(created, 2);
        expect(replacement.targets.single, (
          host ? 'cue' : 'load',
          'aqz-KE-bpKQ',
          245.0,
        ));
        expect(retired.changes.hasListener, isFalse);
        final recovered = tester.widget<RoomView>(find.byType(RoomView));
        expect(recovered.session, same(session));
        expect(recovered.session.state, same(playback));
        expect(recovered.session.isHost, host);
        expect(recovered.session.ready, isTrue);
        expect(recovered.voice, same(voice));
        expect(recovered.chatInput.text, 'Unsent chat');
        expect(recovered.videoInput.text, 'Unsubmitted video');
        expect(client.starts, 1);
        expect(client.closes, 0);
        expect(client.sent, isEmpty);
        expect(find.text('Retry player'), findsNothing);
        retired.closing.complete();
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(replacement.closes, 1);
        expect(client.closes, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
