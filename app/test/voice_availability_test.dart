import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/party/voice_availability.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_service.dart';

import 'support/harness.dart';

class _Client extends PartyClient {
  _Client() : super(uri: () async => Uri.parse('ws://test'));
  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final changes = StreamController<ConnectionStatus>.broadcast(sync: true);
  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  Stream<ConnectionStatus> get status => changes.stream;
  @override
  ConnectionStatus currentStatus = ConnectionStatus.connecting;
  @override
  void start() {}
  void disconnect() {
    currentStatus = ConnectionStatus.reconnecting;
    changes.add(currentStatus);
  }

  void welcome({bool voiceOn = true}) {
    currentStatus = ConnectionStatus.connected;
    changes.add(currentStatus);
    incoming.add(
      ServerMessage.fromJson({
        't': 'welcome',
        'you': {'id': 'guest', 'name': 'Guest'},
        'host': 'guest',
        'members': [
          {'id': 'guest', 'name': 'Guest'},
        ],
        'voiceOn': voiceOn,
        'state': {
          'mediaId': null,
          'position': 0,
          'refTime': 0,
          'playing': false,
          'rate': 1,
          'version': 0,
        },
        'now': 0,
      })!,
    );
  }

  @override
  Future<void> close() async {
    await incoming.close();
    await changes.close();
    await super.close();
  }
}

class _Voice extends CloudflareVoice {
  _Voice() : super(api: fakeApi(), code: 'ABCDEFGH', announce: (_) {});
  int leaves = 0;
  @override
  Future<void> leave() async {
    leaves++;
    status.value = VoiceStatus.off;
  }
}

void main() {
  late _Client client;
  late PartySession session;
  late VoiceAvailability availability;
  late List<Completer<bool>> requests;
  setUp(() {
    client = _Client();
    session = PartySession('ABCDEFGH', client);
    requests = [];
    availability = VoiceAvailability(session, () {
      final request = Completer<bool>();
      requests.add(request);
      return request.future;
    });
  });
  tearDown(() {
    availability.dispose();
    session.dispose();
  });
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('a failed check retries only after a new connected welcome', () async {
    client.welcome();
    requests.single.completeError(StateError('offline'));
    await settle();
    expect(availability.available, false);
    session.notifyListeners();
    expect(requests, hasLength(1));
    client.disconnect();
    client.welcome();
    expect(requests, hasLength(2));
    requests.last.complete(true);
    await settle();
    expect(availability.available, true);
    session.notifyListeners();
    expect(requests, hasLength(2));
  });

  test(
    'confirmed capability retains voice controls throughout reconnect',
    () async {
      client.welcome();
      requests.single.complete(true);
      await settle();
      expect(availability.available, true);
      client.disconnect();
      expect(availability.available, true);
      client.welcome();
      expect(availability.available, true);
      // A transient capability request cannot remove existing Mute and Leave.
      expect(requests, hasLength(1));
      session.notifyListeners();
      expect(availability.available, true);
    },
  );

  test(
    'disabled room policy leaves active voice before hiding controls',
    () async {
      final voice = _Voice();
      session.voice = voice;
      client.welcome();
      requests.single.complete(true);
      await settle();
      voice.status.value = VoiceStatus.live;
      client.disconnect();
      client.welcome(voiceOn: false);
      expect(voice.status.value, VoiceStatus.off);
      expect(voice.leaves, 1);
      expect(availability.available, false);
      expect(requests, hasLength(1));
      session.voice = null;
      await voice.dispose();
    },
  );

  test('unavailable capability is checked again on reconnect', () async {
    client.welcome();
    requests.single.complete(false);
    await settle();
    client.disconnect();
    client.welcome();
    expect(requests, hasLength(2));
    requests.last.complete(true);
    await settle();
    expect(availability.available, true);
  });

  test(
    'reconnect queues a fresh check without overlapping a slow one',
    () async {
      client.welcome();
      session.notifyListeners();
      client.disconnect();
      client.welcome();
      expect(requests, hasLength(1));
      requests.single.complete(true);
      await settle();
      expect(availability.available, false);
      expect(requests, hasLength(2));
      requests.last.complete(true);
      await settle();
      expect(availability.available, true);
    },
  );

  test('room settings suppress lookup and discard an older response', () async {
    client.welcome(voiceOn: false);
    expect(requests, isEmpty);
    client.disconnect();
    client.welcome();
    expect(requests, hasLength(1));
    client.disconnect();
    client.welcome(voiceOn: false);
    requests.single.complete(true);
    await settle();
    expect(availability.available, false);
    expect(requests, hasLength(1));
  });

  test(
    'disposal ignores pending results and never queues another lookup',
    () async {
      client.welcome();
      client.disconnect();
      client.welcome();
      var changes = 0;
      availability.addListener(() => changes++);
      availability.dispose();
      requests.single.complete(true);
      await settle();
      expect(changes, 0);
      expect(requests, hasLength(1));
    },
  );
}
