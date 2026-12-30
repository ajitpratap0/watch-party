import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/files/file_sync.dart';
import 'package:watch_party/files/local_video.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/files.dart';
import 'support/harness.dart';

const _me = Member(id: 'me', name: 'Me');
const _ria = Member(id: 'ria', name: 'Ria');
const _id = 'file:7200000-abc';

class _Session extends FakeSession {
  _Session(this.clock) {
    client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
  }
  final int Function() clock;
  final sent = <Map<String, Object?>>[];
  @override
  int serverNow() => clock();
  @override
  void sendRaw(Map<String, Object?> message) => sent.add(message);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  /// A room, one phone's copy, and the time they share.
  void room(
    void Function(FakeAsync time, _Room room) body, {
    String host = 'ria',
    int seekTakes = 0,
  }) => fakeAsync((time) {
    int clock() => time.elapsed.inMilliseconds;
    final session = _Session(clock);
    final player = FakeFilePlayer(clock: clock, seekTakes: seekTakes);
    final r = _Room(session, player, clock, host)..state(playing: false);
    r.sync = FileSync(
      session,
      player,
      now: () => DateTime.fromMillisecondsSinceEpoch(clock()),
    );
    time.flushMicrotasks();
    body(time, r);
    r.sync.dispose();
    session.dispose();
    time.flushMicrotasks();
  });

  test('a paused room holds this copy at the same moment', () {
    room((time, r) {
      r.state(playing: false, position: 600);
      time.elapse(const Duration(seconds: 1));
      expect(r.player.playing, isFalse);
      expect(r.player.now, 600);
      // Holding still needs no more jumps.
      expect(r.player.seeks, [600]);
    });
  });

  test('a playing room starts this copy where the room is', () {
    room((time, r) {
      time.elapse(const Duration(seconds: 5));
      r.state(playing: true, position: 600, refTime: 0);
      time.elapse(const Duration(seconds: 5));
      expect(r.player.playing, isTrue);
      expect(r.gap.abs(), lessThan(.1));
    });
  });

  test('a small gap closes without a jump', () {
    room((time, r) {
      r.state(playing: true, position: 0);
      time.elapse(const Duration(seconds: 2));
      final jumps = r.player.seeks.length;
      r.player
        ..seek(r.player.now - .4)
        ..seeks.removeLast();
      time.elapse(const Duration(seconds: 2));
      expect(r.player.speed, greaterThan(1));
      expect(r.player.speed, lessThanOrEqualTo(1 + FileSync.maxNudge));
      time.elapse(const Duration(seconds: 25));
      expect(r.gap.abs(), lessThan(.06));
      expect(r.player.speed, 1);
      expect(r.player.seeks, hasLength(jumps));
    });
  });

  test('a big gap closes with one jump', () {
    room((time, r) {
      r.state(playing: true, position: 0);
      time.elapse(const Duration(seconds: 2));
      final jumps = r.player.seeks.length;
      r.state(playing: true, position: 3000);
      time.elapse(const Duration(seconds: 12));
      expect(r.gap.abs(), lessThan(.06));
      expect(r.player.seeks, hasLength(jumps + 1));
    });
  });

  test('a phone that is slow to jump learns to aim ahead', () {
    room(seekTakes: 1500, (time, r) {
      r.state(playing: true, position: 0);
      time.elapse(const Duration(seconds: 2));
      r.state(playing: true, position: 3000);
      time.elapse(const Duration(seconds: 20));
      final jumps = r.player.seeks.length;
      expect(r.gap.abs(), lessThan(.1));
      r.state(playing: true, position: 5000);
      time.elapse(const Duration(seconds: 15));
      expect(r.gap.abs(), lessThan(.1));
      expect(r.player.seeks, hasLength(jumps + 1));
    });
  });

  test('a jump that never lands is not repeated without pause', () {
    room(seekTakes: 60000, (time, r) {
      r.state(playing: true, position: 0);
      r.state(playing: true, position: 3000);
      time.elapse(const Duration(seconds: 60));
      expect(r.player.seeks.length, lessThan(15));
    });
  });

  test('a new instruction does not wait for the last one to settle', () {
    room((time, r) {
      r.state(playing: true, position: 0);
      time.flushMicrotasks();
      r.state(playing: true, position: 3000);
      time.elapse(const Duration(milliseconds: 100));
      expect(r.player.now, greaterThan(2999));
    });
  });

  test('a countdown holds the picture until it ends', () {
    room((time, r) {
      r.state(playing: true, position: 60, refTime: 3500);
      time.elapse(const Duration(seconds: 3));
      expect(r.player.playing, isFalse);
      time.elapse(const Duration(seconds: 2));
      expect(r.player.playing, isTrue);
    });
  });

  test('the app going away pauses this copy, and coming back catches up', () {
    room((time, r) {
      r.state(playing: true, position: 0);
      time.elapse(const Duration(seconds: 2));
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
        binding.handleAppLifecycleStateChanged(s);
      }
      time.elapse(const Duration(seconds: 30));
      expect(r.player.playing, isFalse);
      expect(r.session.sent, isEmpty);
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        binding.handleAppLifecycleStateChanged(s);
      }
      time.elapse(const Duration(seconds: 5));
      expect(r.player.playing, isTrue);
      expect(r.gap.abs(), lessThan(.1));
    });
  });

  test('a host pause stops this phone before the server answers', () {
    room(host: 'me', (time, r) {
      r.state(playing: true, position: 0);
      time.elapse(const Duration(seconds: 10));
      r.sync.toggle();
      time.elapse(const Duration(milliseconds: 600));
      expect(r.player.playing, isFalse);
      expect(r.session.sent.single, containsPair('op', 'pause'));
      expect(r.session.sent.single['pos'], closeTo(10, .01));
      // The message was lost, so the room is still playing: rejoin it.
      time.elapse(const Duration(seconds: 6));
      expect(r.player.playing, isTrue);
    });
  });

  test('a guest cannot move the room', () {
    room((time, r) {
      r.sync
        ..toggle()
        ..seek(50);
      time.elapse(const Duration(seconds: 1));
      expect(r.session.sent, isEmpty);
    });
  });

  test('the host ends the film once, and play starts it again', () {
    room(host: 'me', (time, r) {
      r.state(playing: true, position: 7198);
      time.elapse(const Duration(seconds: 10));
      expect(r.player.playing, isFalse);
      expect(r.session.sent, hasLength(1));
      expect(r.session.sent.single, containsPair('op', 'pause'));
      expect(r.session.sent.single['pos'], 7200);
      r.state(playing: false, position: 7200);
      r.sync.toggle();
      expect(r.session.sent.last, containsPair('op', 'play'));
      expect(r.session.sent.last['pos'], 0);
    });
  });

  test('a guest at the end leaves the room alone', () {
    room((time, r) {
      r.state(playing: true, position: 7198);
      time.elapse(const Duration(seconds: 10));
      expect(r.player.playing, isFalse);
      expect(r.session.sent, isEmpty);
    });
  });

  test('ids carry a length, and names read like titles', () {
    final video = LocalVideo(
      uri: Uri.parse('content://a/1'),
      name: 'Our.Holiday_Film.2024.mkv',
      length: const Duration(minutes: 90),
    );
    final id = video.mediaId(1767000000000);
    expect(id, matches(r'^file:5400000-[a-z0-9]+$'));
    expect(fileLength(id), const Duration(minutes: 90));
    expect(video.title, 'Our Holiday Film 2024');
    for (final other in [null, 'dQw4w9WgXcQ', 'nf:80100172', 'file:0-a']) {
      expect(isFileId(other), isFalse);
    }
  });
}

class _Room {
  _Room(this.session, this.player, this.clock, this.host);
  final _Session session;
  final FakeFilePlayer player;
  final int Function() clock;
  final String host;
  late final FileSync sync;
  int _version = 0;

  double get gap => player.now - session.state.expectedPosition(clock());

  void state({required bool playing, double position = 0, int? refTime}) =>
      session.show(
        members: const [_me, _ria],
        me: _me,
        host: host,
        state: PlaybackState(
          mediaId: _id,
          mediaTitle: 'Holiday',
          playing: playing,
          position: position,
          refTime: refTime ?? clock(),
          rate: 1,
          version: ++_version,
        ),
      );
}
