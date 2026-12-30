import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_service.dart';

class _Client extends PartyClient {
  _Client() : super(uri: () async => Uri.parse('ws://test'));
  final frames = StreamController<ServerMessage>.broadcast(sync: true);
  @override
  Stream<ServerMessage> get messages => frames.stream;
  @override
  void start() {}
}

class _Voice extends Fake implements CloudflareVoice {
  List<VoicePeer> peers = const [];
  @override
  void updatePeers(List<VoicePeer> value) => peers = value;
  @override
  void reannounce() {}
}

void main() {
  test('voice never plays this account from another device', () async {
    final client = _Client();
    final voice = _Voice();
    final session = PartySession('ROOM', client)..voice = voice;
    addTearDown(session.dispose);
    Map<String, Object?> member(String id) => {'id': id, 'name': id};
    Map<String, Object?> peer(String user, String device) => {
      'conn': device,
      'userId': user,
      'sessionId': 'session-$device',
      'track': 'mic',
      'muted': false,
    };
    final peers = [
      peer('me', 'phone'),
      peer('me', 'tablet'),
      peer('priya', 'other'),
    ];
    void receive(Map<String, Object?> frame) =>
        client.frames.add(ServerMessage.fromJson(frame)!);

    receive({
      't': 'welcome',
      'you': member('me'),
      'host': 'me',
      'members': [member('me'), member('priya')],
      'now': 1,
      'voice': peers,
      'state': {
        'mediaId': null,
        'playing': false,
        'position': 0,
        'refTime': 1,
        'rate': 1,
        'version': 1,
      },
    });
    expect(voice.peers.map((p) => p.userId), ['priya']);
    receive({'t': 'voice', 'peers': peers});
    expect(voice.peers.map((p) => p.userId), ['priya']);
    expect(session.voicePeers.length, 3, reason: 'the roster shows everyone');
  });
}
