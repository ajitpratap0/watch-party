import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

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
  @override
  void send(Map<String, Object?> msg) => sent.add(msg);
  @override
  Future<void> close() async {
    await states.close();
    await frames.close();
    await super.close();
  }

  void welcome() {
    const member = Member(id: 'me', name: 'Ash');
    frames.add(
      const Welcome(
        you: member,
        host: 'me',
        members: [member],
        state: PlaybackState.empty,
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
