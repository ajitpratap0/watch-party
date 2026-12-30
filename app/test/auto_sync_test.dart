import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/companion.dart';
import 'package:watch_party/party/auto_sync.dart';
import 'package:watch_party/party/auto_sync_card.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/media_sync.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';

const _host = Member(id: 'host', name: 'Priya');
const _guest = Member(id: 'guest', name: 'Ash');
final _netflix = CompanionApp.forAppId('netflix')!;

class _Socket extends PartyClient {
  _Socket(this.now) : super(uri: () async => Uri.parse('ws://test'), now: now);
  final int Function() now;
  final frames = StreamController<ServerMessage>.broadcast(sync: true);
  final statuses = StreamController<ConnectionStatus>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];

  @override
  ConnectionStatus currentStatus = ConnectionStatus.connected;
  @override
  Stream<ServerMessage> get messages => frames.stream;
  @override
  Stream<ConnectionStatus> get status => statuses.stream;
  @override
  void start() => statuses.add(currentStatus);
  @override
  void send(Map<String, Object?> message) => sent.add(message);
  @override
  Future<void> close() async {}

  Iterable<Object?> get ops => sent.map((m) => m['op'] ?? m['t']);
}

class _Media implements MediaSync {
  final changes = StreamController<MediaReading>.broadcast(sync: true);
  final taps = StreamController<void>.broadcast(sync: true);
  final calls = <String>[];
  final warnings = <String?>[];
  bool access = true;

  @override
  bool supports(CompanionApp app) => true;
  @override
  Future<bool> hasAccess() async => access;
  @override
  Future<bool> openSettings() async {
    calls.add('settings');
    return true;
  }

  @override
  Stream<MediaReading> readings(CompanionApp app) => changes.stream;
  @override
  Stream<void> get jumps => taps.stream;
  @override
  Future<bool> play() async {
    calls.add('play');
    return true;
  }

  @override
  Future<bool> pause() async {
    calls.add('pause');
    return true;
  }

  @override
  Future<bool> seek(double seconds) async {
    calls.add('seek ${seconds.round()}');
    return true;
  }

  @override
  Future<void> warn(String? text, {bool canJump = false}) async =>
      warnings.add(text);
}

/// One phone in a Netflix room, on fake time that starts at 100 s.
class _Phone {
  _Phone(
    this.time, {
    bool host = false,
    bool playing = false,
    this.calibrated = true,
  }) {
    socket = _Socket(now);
    session = PartySession('ABCDEFGH', socket);
    if (calibrated) calibrate();
    time.flushMicrotasks();
    socket.frames.add(
      Welcome(
        you: host ? _host : _guest,
        host: _host.id,
        members: const [_host, _guest],
        state: state(playing: playing, version: 1),
        watchTogether: true,
        serverNow: now(),
      ),
    );
    sync = AutoSync(session, media, _netflix);
  }

  final FakeAsync time;
  final bool calibrated;
  late final _Socket socket;
  late final PartySession session;
  late final AutoSync sync;
  final media = _Media();

  int now() => 100000 + time.elapsed.inMilliseconds;
  void calibrate() =>
      socket.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);

  PlaybackState state({
    required bool playing,
    required int version,
    double pos = 60,
    int startsIn = 0,
    String media = 'nf:80100172',
  }) => PlaybackState(
    mediaId: media,
    playing: playing,
    position: pos,
    refTime: now() + startsIn,
    rate: 1,
    version: version,
  );

  void room(PlaybackState s) {
    socket.frames.add(StateUpdate(s, by: _host.id));
    time.flushMicrotasks();
  }

  void app(
    MediaState state, {
    double? pos = 60,
    bool canSeek = true,
    bool ad = false,
  }) => media.changes.add(
    MediaReading(
      state: state,
      position: pos,
      at: now(),
      canSeek: canSeek,
      ad: ad,
    ),
  );

  void wait(int ms) => time.elapse(Duration(milliseconds: ms));

  void close() {
    sync.dispose();
    session.dispose();
    time.flushMicrotasks();
    expect(time.pendingTimers, isEmpty);
  }
}

void _run(
  String name,
  void Function(_Phone) body, {
  bool host = false,
  bool playing = false,
  bool calibrated = true,
}) => test(name, () {
  fakeAsync((time) {
    final phone = _Phone(
      time,
      host: host,
      playing: playing,
      calibrated: calibrated,
    );
    body(phone);
    phone.close();
  });
});

void main() {
  group('a guest’s phone', () {
    _run('presses play when the countdown ends, not before', (p) {
      p.app(MediaState.paused);
      expect(p.sync.status, AutoSyncStatus.ready);
      p.room(p.state(playing: true, version: 2, startsIn: 3500));
      p.wait(3400);
      expect(p.media.calls, isEmpty);
      p.wait(200);
      expect(p.media.calls, ['play']);
      p.app(MediaState.playing);
      expect(p.sync.status, AutoSyncStatus.inSync);
    });

    _run('keeps a countdown that arrives before the clock is known', (p) {
      p.app(MediaState.paused);
      p.room(p.state(playing: true, version: 2, startsIn: 3500));
      p.wait(1000);
      p.calibrate();
      p.socket.frames.add(const Pong(clientSent: 0, serverTime: 0));
      p.wait(2400);
      expect(p.media.calls, isEmpty);
      p.wait(200);
      expect(p.media.calls, ['play']);
    }, calibrated: false);

    _run('a cancelled countdown starts nothing', (p) {
      p.app(MediaState.paused);
      p.room(p.state(playing: true, version: 2, startsIn: 3500));
      p.wait(1000);
      p.room(p.state(playing: false, version: 3));
      p.wait(5000);
      expect(p.media.calls, isEmpty);
    });

    _run('pauses and resumes with the room', (p) {
      p.app(MediaState.playing);
      p.room(p.state(playing: false, version: 2));
      expect(p.media.calls, ['pause']);
      p.app(MediaState.paused);
      p.room(p.state(playing: true, version: 3));
      p.wait(10);
      expect(p.media.calls, ['pause', 'play']);
    }, playing: true);

    _run('never moves the room', (p) {
      p.app(MediaState.playing);
      p.app(MediaState.paused);
      p.wait(20000);
      expect(p.socket.ops.where((op) => op != 'at'), isEmpty);
      expect(p.sync.status, AutoSyncStatus.mismatch);
      expect(p.media.calls, isEmpty);
    }, playing: true);

    _run('warns about drift, then jumps past the room and waits', (p) {
      p.app(MediaState.playing, pos: 48);
      expect(p.sync.status, AutoSyncStatus.drifted);
      expect(p.media.warnings, ['You’re 12s behind the room']);
      p.wait(5000);
      p.media.taps.add(null);
      p.time.flushMicrotasks();
      expect(p.media.calls, ['seek 68']);
      expect(p.sync.status, AutoSyncStatus.jumping);
      p.app(MediaState.playing, pos: 67); // landed a second early
      p.wait(1500);
      expect(p.media.calls, ['seek 68', 'pause']);
      p.app(MediaState.paused, pos: 68.5);
      p.wait(1900);
      expect(p.media.calls, hasLength(2));
      p.wait(200);
      expect(p.media.calls, ['seek 68', 'pause', 'play']);
      p.app(MediaState.playing, pos: 68.5);
      expect(p.sync.drift, closeTo(0, .2));
      expect(p.sync.status, AutoSyncStatus.inSync);
      expect(p.media.warnings.last, isNull);
    }, playing: true);

    _run('pauses again when a jump starts a paused app', (p) {
      p.app(MediaState.playing);
      p.room(p.state(playing: false, version: 2));
      p.app(MediaState.paused, pos: 30);
      expect(p.sync.status, AutoSyncStatus.drifted);
      p.media.calls.clear();
      unawaited(p.sync.jump());
      p.time.flushMicrotasks();
      p.app(MediaState.playing, pos: 57);
      p.wait(1500);
      expect(p.media.calls, ['seek 60', 'pause']);
      p.app(MediaState.paused, pos: 58.6);
      expect(p.sync.status, AutoSyncStatus.inSync);
    }, playing: true);

    _run('a room pause during a jump wins', (p) {
      p.app(MediaState.playing, pos: 20);
      unawaited(p.sync.jump());
      p.time.flushMicrotasks();
      p.room(p.state(playing: false, version: 2));
      p.app(MediaState.playing, pos: 61);
      p.wait(1500);
      expect(p.media.calls, ['seek 63', 'pause']);
    }, playing: true);

    _run('shares its position at most every ten seconds', (p) {
      p.app(MediaState.playing);
      p.wait(19000);
      expect(p.socket.ops, ['at', 'at']);
    }, playing: true);

    _run('starts a title that sits at zero', (p) {
      p.app(MediaState.paused, pos: 0, ad: true);
      p.room(p.state(playing: true, version: 2, pos: 0, startsIn: 1000));
      p.wait(1100);
      expect(p.media.calls, ['play']);
      p.app(MediaState.playing, pos: 0);
      p.wait(4100);
      expect(p.sync.status, AutoSyncStatus.inSync);
    });

    _run('follows a pause it missed during an ad', (p) {
      p.app(MediaState.playing);
      p.app(MediaState.playing, pos: 4, ad: true, canSeek: false);
      p.room(p.state(playing: false, version: 2));
      p.wait(5000);
      expect(p.media.calls, isEmpty);
      p.app(MediaState.playing);
      p.wait(4100);
      expect(p.media.calls, ['pause']);
    }, playing: true);

    _run('says once that the room is paused while the app plays', (p) {
      p.app(MediaState.playing);
      p.room(p.state(playing: false, version: 2));
      p.app(MediaState.paused);
      p.app(MediaState.playing);
      p.wait(20000);
      expect(p.media.warnings, ['The room is paused']);
    }, playing: true);

    _run('stays quiet during an ad', (p) {
      p.app(MediaState.playing, pos: 4, ad: true, canSeek: false);
      p.room(p.state(playing: false, version: 2));
      p.wait(20000);
      expect(p.media.calls, isEmpty);
      expect(p.media.warnings, isEmpty);
      expect(p.socket.sent, isEmpty);
      expect(p.sync.status, AutoSyncStatus.holding);
      expect(p.sync.canJump, isFalse);
    }, playing: true);

    _run('says when the app ignores a command', (p) {
      p.app(MediaState.playing);
      p.room(p.state(playing: false, version: 2));
      p.wait(4100);
      expect(p.sync.unresponsive, isTrue);
      expect(p.sync.status, AutoSyncStatus.mismatch);
      expect(p.media.calls, ['pause']);
    }, playing: true);
  });

  group('the host’s phone', () {
    _run(
      'pausing and resuming the app moves the room',
      (p) {
        p.app(MediaState.playing);
        p.wait(5000);
        p.app(MediaState.paused, pos: 65);
        p.wait(500);
        expect(p.socket.sent, isEmpty);
        p.wait(400);
        expect(p.socket.sent.single, {
          't': 'watch',
          'op': 'pause',
          'version': 1,
          'pos': 65,
        });
        p.room(p.state(playing: false, version: 2, pos: 65));
        p.app(MediaState.playing, pos: 65);
        p.wait(900);
        expect(p.socket.sent.last['op'], 'play');
        expect(p.socket.sent.last['pos'], closeTo(65.8, .01));
        expect(p.media.calls, isEmpty);
      },
      host: true,
      playing: true,
    );

    _run(
      'a flicker while loading is not a pause',
      (p) {
        p.app(MediaState.playing);
        p.app(MediaState.paused);
        p.wait(300);
        p.app(MediaState.buffering);
        p.wait(3000);
        p.app(MediaState.playing, pos: 63.3);
        p.wait(5000);
        expect(p.socket.sent, isEmpty);
      },
      host: true,
      playing: true,
    );

    _run('opening the title cannot start the room', (p) {
      p.app(MediaState.paused);
      p.app(MediaState.playing);
      p.wait(10000);
      expect(p.socket.sent, isEmpty);
      expect(p.sync.status, AutoSyncStatus.ready);
    }, host: true);

    _run(
      'an accepted pause request is not echoed back',
      (p) {
        p.app(MediaState.playing);
        p.room(p.state(playing: false, version: 2));
        expect(p.media.calls, ['pause']);
        p.app(MediaState.playing); // still reacting
        p.wait(1000);
        p.app(MediaState.paused);
        p.wait(5000);
        expect(p.socket.sent, isEmpty);
      },
      host: true,
      playing: true,
    );

    _run(
      'skipping ahead moves the room once',
      (p) {
        p.app(MediaState.playing);
        p.wait(5000);
        p.app(MediaState.playing, pos: 300);
        p.wait(1600);
        expect(p.socket.sent.single['op'], 'seek');
        expect(p.socket.sent.single['pos'], closeTo(301.5, .2));
        p.room(p.state(playing: true, version: 2, pos: 301.6));
        p.wait(20000);
        expect(p.socket.sent, hasLength(1));
        expect(p.media.warnings, isEmpty);
      },
      host: true,
      playing: true,
    );

    _run(
      'an ad holds the room, and its clock never moves it',
      (p) {
        p.app(MediaState.playing);
        p.wait(5000);
        p.app(MediaState.none, pos: null); // reopened the title
        p.app(MediaState.playing, pos: 0, ad: true, canSeek: false);
        p.wait(1600);
        expect(p.socket.sent.single['op'], 'pause');
        expect(p.socket.sent.single['pos'], closeTo(65, .1));
        p.room(p.state(playing: false, version: 2, pos: 65));
        p.wait(20000);
        expect(p.media.calls, isEmpty);
        p.app(MediaState.playing, pos: 21); // the ad's clock, for a moment
        p.wait(1700);
        p.app(MediaState.playing, pos: 65);
        p.wait(2200);
        expect(p.socket.sent, hasLength(1));
        p.wait(200);
        expect(p.socket.sent.last['op'], 'play');
        expect(p.socket.sent.last['pos'], closeTo(67.3, .2));
        p.room(p.state(playing: true, version: 3, pos: 67.3));
        p.wait(20000);
        expect(p.socket.sent, hasLength(2));
        expect(p.media.calls, isEmpty);
      },
      host: true,
      playing: true,
    );

    _run(
      'the host can overrule an ad hold',
      (p) {
        p.app(MediaState.playing);
        p.app(MediaState.playing, pos: 0, ad: true, canSeek: false);
        p.wait(1600);
        p.room(p.state(playing: false, version: 2));
        p.room(p.state(playing: true, version: 3));
        p.wait(20000);
        expect(p.socket.sent, hasLength(1));
      },
      host: true,
      playing: true,
    );

    _run(
      'skipping while Netflix is paused keeps the room paused',
      (p) {
        p.app(MediaState.playing);
        p.room(p.state(playing: false, version: 2));
        p.app(MediaState.paused);
        p.media.calls.clear();
        p.app(MediaState.buffering, pos: 90);
        p.app(MediaState.playing, pos: 90);
        expect(p.media.calls, ['pause']);
        p.wait(300);
        p.app(MediaState.paused, pos: 90.3);
        p.wait(5000);
        expect(p.socket.ops, ['seek']);
        expect(p.socket.sent.single['pos'], closeTo(90.3, .01));
        p.room(p.state(playing: false, version: 3, pos: 90.3));
        p.app(MediaState.playing, pos: 90.3); // pressing play still works
        p.wait(900);
        expect(p.socket.sent.last['op'], 'play');
      },
      host: true,
      playing: true,
    );

    _run(
      'live TV stops leading the room',
      (p) {
        p.app(MediaState.playing);
        for (var i = 0; i < 12; i++) {
          p.wait(5000);
          p.app(MediaState.playing);
        }
        expect(p.sync.status, AutoSyncStatus.live);
        final sent = p.socket.sent.length;
        for (var i = 0; i < 12; i++) {
          p.wait(5000);
          p.app(MediaState.playing);
        }
        expect(p.socket.sent, hasLength(sent));
      },
      host: true,
      playing: true,
    );

    _run(
      'nothing carries over to the next title',
      (p) {
        p.app(MediaState.playing);
        p.room(p.state(playing: false, version: 2, media: 'nf:99999999'));
        p.app(MediaState.paused);
        p.wait(1000);
        p.app(MediaState.playing);
        p.wait(5000);
        expect(p.socket.sent, isEmpty);
      },
      host: true,
      playing: true,
    );
  });

  testWidgets('is off until agreed to, and recovers when access is given', (
    tester,
  ) async {
    final socket = _Socket(() => 100000);
    final session = PartySession('ABCDEFGH', socket);
    addTearDown(session.dispose);
    socket.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    await tester.pump();
    socket.frames.add(
      const Welcome(
        you: _guest,
        host: 'host',
        members: [_host, _guest],
        state: PlaybackState(
          mediaId: 'nf:80100172',
          playing: false,
          position: 60,
          refTime: 100000,
          rate: 1,
          version: 1,
        ),
        serverNow: 100000,
      ),
    );
    final media = _Media()..access = false;
    final prefs = await testPrefs();
    await tester.pumpWidget(
      app(
        prefs,
        Scaffold(
          body: AutoSyncCard(session: session, media: media, app: _netflix),
        ),
      ),
    );
    expect(media.changes.hasListener, isFalse);

    await tester.tap(find.text('Follow my Netflix'));
    await tester.pumpAndSettle();
    expect(find.textContaining('doesn’t read your notifications'), findsOne);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(prefs.autoSync, isFalse);
    expect(media.calls, isEmpty);

    await tester.tap(find.text('Follow my Netflix'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(media.calls, ['settings']);
    expect(find.textContaining('Notification access is off'), findsOne);

    media.access = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Open the title in Netflix to begin.'), findsOne);
    media.changes.add(
      const MediaReading(state: MediaState.paused, position: 60, at: 100000),
    );
    await tester.pump();
    expect(
      find.text('Netflix is ready. It starts with the countdown.'),
      findsOne,
    );

    media.changes.addError(StateError('withdrawn'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Notification access is off'), findsOne);

    await tester.tap(find.text('Stop following Netflix'));
    await tester.pumpAndSettle();
    expect(find.text('Follow my Netflix'), findsOne);
    expect(media.changes.hasListener, isFalse);
  });
}
