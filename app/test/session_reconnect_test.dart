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
