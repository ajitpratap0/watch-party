import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_service.dart';

class _RoomSocket extends PartyClient {
  _RoomSocket() : super(uri: () async => Uri.parse('ws://test'));

  final states = StreamController<ConnectionStatus>.broadcast(sync: true);
  final frames = StreamController<ServerMessage>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  @override
  ConnectionStatus currentStatus = ConnectionStatus.closed;

  void report(ConnectionStatus status) {
    currentStatus = status;
    states.add(status);
  }

  @override
  Stream<ConnectionStatus> get status => states.stream;
  @override
  Stream<ServerMessage> get messages => frames.stream;
  @override
  void start() {}
  bool answers = true;
  @override
  bool get responsive => answers;
  @override
  void send(Map<String, Object?> msg) => sent.add(msg);
  @override
  Future<void> close() async {
    await states.close();
    await frames.close();
    await super.close();
  }

  void welcome({bool voiceCalls = false}) {
    const member = Member(id: 'me', name: 'Ash');
    frames.add(
      Welcome(
        you: member,
        host: 'me',
        members: const [member],
        state: PlaybackState.empty,
        voiceCalls: voiceCalls,
        serverNow: 0,
      ),
    );
  }
}

void main() {
  late _RoomSocket socket;
  late PartySession session;
  setUp(() {
    socket = _RoomSocket();
    session = PartySession('ABCDEFGH', socket);
  });
  tearDown(() => session.dispose());

  test(
    'only a fresh welcome and valid calibration restore playback readiness',
    () {
      var readyCount = 0;
      session.addListener(() {
        if (session.ready && session.clockReady) readyCount++;
      });
      const pong = Pong(clientSent: 100, serverTime: 100);
      for (final clockFirst in [false, true]) {
        socket.report(ConnectionStatus.connected);
        if (!clockFirst) socket.welcome();
        final before = readyCount;
        socket.clock.addSample(sentMs: 100, serverMs: 100, receivedMs: 99);
        socket.frames.add(pong);
        expect(session.clockReady, isFalse);
        socket.clock.addSample(sentMs: 100, serverMs: 100, receivedMs: 101);
        socket.frames.add(pong);
        if (clockFirst) {
          expect(readyCount, before);
          socket.welcome();
        }
        socket.frames.add(pong);
        expect(readyCount, before + 1);
        socket.clock.reset();
        socket.report(ConnectionStatus.reconnecting);
      }
    },
  );

  test(
    'voice calls match replies by id and need a live, capable socket',
    () async {
      socket.report(ConnectionStatus.connected);
      socket.welcome();
      expect(session.voiceCall('ice', {}), isNull, reason: 'older server');
      socket.welcome(voiceCalls: true);
      socket.answers = false;
      expect(session.voiceCall('ice', {}), isNull, reason: 'silent socket');
      socket.answers = true;
      final first = session.voiceCall('ice', {})!;
      final second = session.voiceCall('publish', {'a': 1})!;
      final failed = expectLater(
        second,
        throwsA(
          isA<ApiException>()
              .having((e) => e.status, 'status', 429)
              .having((e) => e.body, 'body', '{"error":"rate_limited"}'),
        ),
      );
      expect(socket.sent, [
        Outgoing.voiceCall(1, 'ice', {}),
        Outgoing.voiceCall(2, 'publish', {'a': 1}),
      ]);
      socket.frames
        ..add(
          const VoiceReply(id: 2, status: 429, body: {'error': 'rate_limited'}),
        )
        ..add(const VoiceReply(id: 9, status: 200, body: {}))
        ..add(const VoiceReply(id: 1, status: 200, body: {'ok': true}));
      expect(await first, {'ok': true});
      await failed;
      final lost = expectLater(
        session.voiceCall('tracks', {})!,
        throwsA(isA<VoiceSocketLost>()),
      );
      socket.report(ConnectionStatus.reconnecting);
      await lost;
      expect(session.voiceCall('ice', {}), isNull);
    },
  );

  test('chat waits for a fresh welcome after every connection', () {
    socket.report(ConnectionStatus.connected);
    expect(session.ready, isFalse);
    session.sendChat('too early');
    socket.welcome();
    expect(session.ready, isTrue);
    session.sendChat('hello');
    socket.report(ConnectionStatus.reconnecting);
    expect(session.ready, isFalse);
    session.sendChat('offline');
    socket.report(ConnectionStatus.connected);
    expect(session.ready, isFalse);
    session.sendChat('old membership');
    socket.welcome();
    expect(session.ready, isTrue);
    session.sendChat('back');
    expect(socket.sent, [Outgoing.chat('hello'), Outgoing.chat('back')]);
  });

  for (final sameProvider in [false, true]) {
    test(
      'guest reconnect adopts ${sameProvider ? 'same-provider title' : 'video'}, paused seek and host before Play',
      () {
        const guest = Member(id: 'me', name: 'Ash');
        const oldHost = Member(id: 'old-host', name: 'Old host');
        const newHost = Member(id: 'new-host', name: 'New host');
        final previous = PlaybackState(
          mediaId: sameProvider ? 'nf:series' : 'previous-video',
          mediaTitle: sameProvider ? 'Episode 1' : null,
          playing: true,
          position: 12,
          refTime: 1000,
          rate: 1,
          version: 8,
        );
        final current = PlaybackState(
          mediaId: sameProvider ? 'nf:series' : 'current-video',
          mediaTitle: sameProvider ? 'Episode 2' : null,
          playing: false,
          position: 90,
          refTime: 9000,
          rate: 1,
          version: 11,
        );
        socket.report(ConnectionStatus.connected);
        socket.frames.add(
          Welcome(
            you: guest,
            host: 'old-host',
            members: [guest, oldHost, newHost],
            state: previous,
            serverNow: 1000,
          ),
        );
        socket.frames.add(
          const PositionReport(from: 'old-host', pos: 15, at: 1000),
        );
        session.sendChat('before');

        socket.report(ConnectionStatus.reconnecting);
        expect(session.ready, isFalse);
        expect(session.state, same(previous));
        session.sendChat('offline');
        socket.report(ConnectionStatus.connected);
        expect(session.ready, isFalse);
        session.sendChat('awaiting snapshot');
        socket.frames.add(
          Welcome(
            you: guest,
            host: 'new-host',
            members: [guest, newHost],
            state: current,
            serverNow: 9000,
          ),
        );

        expect(session.ready, isTrue);
        expect(session.isHost, isFalse);
        expect(session.hostId, 'new-host');
        expect(session.members.map((member) => member.id), ['me', 'new-host']);
        expect(session.state, same(current));
        expect(session.lastChangeBy, isNull);
        expect(session.positionReports, isEmpty);
        session.sendChat('after');
        expect(socket.sent, [Outgoing.chat('before'), Outgoing.chat('after')]);

        socket.frames.add(StateUpdate(previous, by: 'old-host'));
        expect(session.state, same(current));
        socket.frames.add(
          StateUpdate(
            PlaybackState(
              mediaId: current.mediaId,
              mediaTitle: current.mediaTitle,
              playing: true,
              position: 90,
              refTime: 10000,
              rate: 1,
              version: 12,
            ),
            by: 'new-host',
          ),
        );
        expect(session.state.mediaId, current.mediaId);
        expect(session.state.mediaTitle, current.mediaTitle);
        expect(session.state.position, 90);
        expect(session.state.version, 12);
        expect(session.state.playing, isTrue);
        expect(session.lastChangeBy, 'new-host');
      },
    );
  }

  test('a socket failure stops input before its status event arrives', () {
    socket.report(ConnectionStatus.connected);
    socket.welcome();
    socket.currentStatus = ConnectionStatus.reconnecting;
    expect(session.ready, isFalse);
    session.sendChat('still here');
    expect(socket.sent, isEmpty);
  });

  PlaybackState episode(String title, int version) => PlaybackState(
    mediaId: 'nf:series',
    mediaTitle: title,
    playing: false,
    position: 0,
    refTime: 0,
    rate: 1,
    version: version,
  );

  test('new episode titles clear reports for the same provider ID', () {
    socket.welcome();
    socket.frames.add(StateUpdate(episode('Episode 1', 1), by: 'me'));
    socket.frames.add(const PositionReport(from: 'me', pos: 12, at: 0));
    socket.frames.add(StateUpdate(episode('Episode 2', 2), by: 'me'));
    expect(session.positionReports, isEmpty);
  });

  test('departed members cannot regain old reports on return', () {
    socket.welcome();
    const me = Member(id: 'me', name: 'Ash');
    const other = Member(id: 'other', name: 'Other');
    socket.frames.add(const MembersUpdate([me, other], host: 'me'));
    socket.frames.add(const PositionReport(from: 'other', pos: 12, at: 0));
    socket.frames.add(const MembersUpdate([me], host: 'me'));
    socket.frames.add(const MembersUpdate([me, other], host: 'me'));
    expect(session.positionReports, isEmpty);
  });

  test('ordinary state updates and host changes preserve reports', () {
    socket.welcome();
    const me = Member(id: 'me', name: 'Ash');
    const other = Member(id: 'other', name: 'Other');
    socket.frames.add(StateUpdate(episode('Episode 1', 1), by: 'me'));
    socket.frames.add(const MembersUpdate([me, other], host: 'me'));
    const report = PositionReport(from: 'other', pos: 12, at: 0);
    socket.frames.add(report);
    socket.frames.add(StateUpdate(episode('Episode 1', 2), by: 'me'));
    socket.frames.add(const MembersUpdate([me, other], host: 'other'));
    expect(session.positionReports, {'other': report});
  });

  PlaybackState snapshot({
    bool playing = true,
    double pos = 10,
    int at = 1000,
    int version = 1,
  }) => PlaybackState(
    mediaId: 'nf:series',
    playing: playing,
    position: pos,
    refTime: at,
    rate: 1,
    version: version,
  );

  for (final next in [
    snapshot(pos: 90, version: 2),
    snapshot(playing: false, version: 2),
    snapshot(at: 9000000000000, version: 2),
  ]) {
    test(
      'same-title discontinuity clears reports ${next.refTime}/${next.position}/${next.playing}',
      () {
        socket.frames.add(StateUpdate(snapshot(), by: 'me'));
        socket.frames.add(const PositionReport(from: 'me', pos: 12, at: 1000));
        socket.frames.add(StateUpdate(next, by: 'me'));
        expect(session.positionReports, isEmpty);
      },
    );
  }

  test('continuous heartbeat and unchanged welcome preserve reports', () {
    socket.frames.add(StateUpdate(snapshot(), by: 'me'));
    const report = PositionReport(from: 'me', pos: 12, at: 1000);
    socket.frames.add(report);
    final next = snapshot(pos: 11, at: 2000, version: 2);
    socket.frames.add(StateUpdate(next, by: 'me'));
    const me = Member(id: 'me', name: 'Ash');
    socket.frames.add(
      Welcome(
        you: me,
        host: 'me',
        members: const [me],
        state: next,
        serverNow: 2000,
      ),
    );
    expect(session.positionReports, {'me': report});
    expect(session.clockForReport(report).expectedPosition(report.at), 10);
  });

  test('trimmed chat text respects the server limit', () {
    socket.report(ConnectionStatus.connected);
    socket.welcome();
    final message = 'a' * 500;
    session.sendChat('   ');
    session.sendChat('  $message  ');
    session.sendChat('${message}b');
    expect(socket.sent, [Outgoing.chat(message)]);
  });
}
