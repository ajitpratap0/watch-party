import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/sync/clock.dart';
import 'package:watch_party/sync/drift.dart';
import 'package:watch_party/sync/protocol.dart';

void main() {
  group('PlaybackState', () {
    test('expectedPosition advances only while playing', () {
      final s = PlaybackState.fromJson({
        'mediaId': 'abc',
        'playing': true,
        'position': 10,
        'refTime': 1000,
        'rate': 1.5,
        'version': 3,
      });
      expect(s.expectedPosition(3000), closeTo(13, 1e-9));
      final paused = PlaybackState.fromJson({
        'mediaId': 'abc',
        'playing': false,
        'position': 10,
        'refTime': 1000,
        'rate': 1,
        'version': 3,
      });
      expect(paused.expectedPosition(9000), 10);
    });
  });

  group('ServerMessage.fromJson', () {
    test('decodes every message type', () {
      final state = {
        'mediaId': null,
        'playing': false,
        'position': 0,
        'refTime': 1,
        'rate': 1,
        'version': 0,
      };
      final member = {'id': 'u1', 'name': 'Asha'};
      expect(
        ServerMessage.fromJson({
          't': 'welcome',
          'v': 1,
          'you': member,
          'host': 'u1',
          'state': state,
          'members': [member],
          'now': 5,
        }),
        isA<Welcome>(),
      );
      expect(
        ServerMessage.fromJson({'t': 'pong', 'c': 1, 's': 2}),
        isA<Pong>(),
      );
      expect(
        ServerMessage.fromJson({'t': 'state', 'state': state, 'by': 'u1'}),
        isA<StateUpdate>(),
      );
      expect(
        ServerMessage.fromJson({
          't': 'members',
          'members': [member],
          'host': null,
        }),
        isA<MembersUpdate>(),
      );
      expect(
        ServerMessage.fromJson({
          't': 'chat',
          'id': 'c1',
          'from': member,
          'text': 'hi',
          'at': 9,
        }),
        isA<ChatReceived>(),
      );
      expect(
        ServerMessage.fromJson({'t': 'err', 'code': 'not_host', 'msg': 'x'}),
        isA<ServerError>(),
      );
      expect(ServerMessage.fromJson({'t': 'future-thing'}), isNull);
    });

    test('outgoing play omits a null position', () {
      expect(Outgoing.play(), {'t': 'ctl', 'op': 'play'});
      expect(Outgoing.play(4.5), {'t': 'ctl', 'op': 'play', 'pos': 4.5});
      expect(Outgoing.play(4.5, 1000), {
        't': 'ctl',
        'op': 'play',
        'pos': 4.5,
        'at': 1000,
      });
      expect(Outgoing.seek(2, 7), {
        't': 'ctl',
        'op': 'seek',
        'pos': 2,
        'at': 7,
      });
      expect(Outgoing.heartbeat(3, true), {
        't': 'hb',
        'pos': 3,
        'playing': true,
      });
    });
  });

  group('ClockSync', () {
    test('uses the lowest-latency sample', () {
      final c = ClockSync();
      // Server is 5000 ms ahead. Slow sample has asymmetric delay; fast one is clean.
      c.addSample(
        sentMs: 0,
        serverMs: 5300,
        receivedMs: 400,
      ); // rtt 400 → offset 5100
      c.addSample(
        sentMs: 1000,
        serverMs: 6020,
        receivedMs: 1040,
      ); // rtt 40 → offset 5000
      expect(c.offsetMs, 5000);
      expect(c.bestRttMs, 40);
      expect(c.serverNow(2000), 7000);
    });

    test('keeps a bounded window and ignores negative rtt', () {
      final c = ClockSync(window: 2);
      c.addSample(
        sentMs: 0,
        serverMs: 10,
        receivedMs: 2,
      ); // best, but will fall out
      c.addSample(sentMs: 0, serverMs: 100, receivedMs: 50);
      c.addSample(sentMs: 0, serverMs: 200, receivedMs: 60);
      c.addSample(sentMs: 10, serverMs: 0, receivedMs: 5); // ignored
      expect(c.offsetMs, 75); // 100 - 25
    });
  });

  group('DriftPolicy', () {
    const p = DriftPolicy();
    Correction decide({
      String? room = 'v',
      bool roomPlaying = true,
      double roomPos = 10,
      String? local = 'v',
      bool localPlaying = true,
      double localPos = 10,
      bool buffering = false,
    }) => p.decide(
      roomMediaId: room,
      roomPlaying: roomPlaying,
      roomPosition: roomPos,
      localMediaId: local,
      localPlaying: localPlaying,
      localPosition: localPos,
      localBuffering: buffering,
    );

    test('does nothing when in step or nothing loaded', () {
      expect(decide(), isA<NoCorrection>());
      expect(decide(localPos: 10.2), isA<NoCorrection>());
      expect(decide(room: null, local: null), isA<NoCorrection>());
    });

    test('loads a different video', () {
      final c = decide(room: 'new', roomPos: 3, roomPlaying: false);
      expect(
        c,
        isA<LoadMedia>()
            .having((l) => l.mediaId, 'id', 'new')
            .having((l) => l.playing, 'playing', false),
      );
    });

    test('matches play/pause', () {
      expect(
        decide(localPlaying: false),
        isA<SetPlaying>().having((s) => s.playing, 'playing', true),
      );
      expect(
        decide(roomPlaying: false),
        isA<SetPlaying>().having((s) => s.playing, 'playing', false),
      );
    });

    test(
      'seeks past the 0.25 s threshold, landing slightly ahead while playing',
      () {
        expect(
          decide(localPos: 9.5),
          isA<SeekTo>().having((s) => s.position, 'pos', closeTo(10.1, 1e-9)),
        );
        expect(
          decide(roomPlaying: false, localPlaying: false, localPos: 12),
          isA<SeekTo>().having((s) => s.position, 'pos', 10),
        );
      },
    );

    test('waits while buffering', () {
      expect(
        decide(localPlaying: false, buffering: true, localPos: 5),
        isA<NoCorrection>(),
      );
    });
  });
}
