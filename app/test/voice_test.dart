import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:watch_party/party/local_job.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_plan.dart';
import 'package:watch_party/voice/voice_service.dart';

import 'support/harness.dart';

VoicePeer peer(String session, {String user = 'u', bool muted = false}) =>
    VoicePeer(
      conn: 'c-$session',
      userId: user,
      sessionId: session,
      track: 'mic',
      muted: muted,
    );

void main() {
  test('only the owner can free the foreground job slot', () {
    final a = Object(), b = Object();
    expect(LocalJob.tryAcquire(a), isTrue);
    LocalJob.release(b);
    expect(LocalJob.tryAcquire(b), isFalse);
    LocalJob.release(a);
    expect(LocalJob.tryAcquire(b), isTrue);
    LocalJob.release(a);
    expect(LocalJob.tryAcquire(a), isFalse);
    LocalJob.release(b);
  });

  CloudflareVoice service() =>
      CloudflareVoice(api: fakeApi(), code: 'ROOM', announce: (_) {});

  test(
    'even an off-state leave holds a barrier until its queue drains',
    () async {
      final v = service();
      addTearDown(v.dispose);
      final leave = v.leave();
      final pending = v.reserveDictation(() async => true);
      pending?.finish();
      await leave;
      expect(pending, isNull);
      v.reserveDictation(() async => true)!.finish();
    },
  );

  test('muting a live call never frees its microphone', () async {
    final v = service();
    addTearDown(v.dispose);
    v.status.value = VoiceStatus.live;
    await v.setMuted(true);
    expect(v.reserveDictation(() async => true), isNull);
  });

  test(
    'voice reserves immediately and waits for overlapping room capture',
    () async {
      final first = service(), next = service();
      addTearDown(first.dispose);
      addTearDown(next.dispose);
      final release = Completer<bool>();
      var calls = 0;
      final lease = first.reserveDictation(() {
        calls++;
        return release.future;
      })!;
      final join = next.join();
      expect(lease.cancelled, isTrue);
      final cancelled = lease.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      expect(next.status.value, isNot(VoiceStatus.failed));
      final leave = next.leave();
      expect(first.reserveDictation(() async => true), isNull);
      release.complete(true);
      await Future.wait([join, leave]);
      expect(await cancelled, isTrue);
      final retry = first.reserveDictation(() async => true)!;
      lease.finish();
      expect(next.reserveDictation(() async => true), isNull);
      retry.finish();
    },
  );

  test('unconfirmed capture release blocks voice setup and re-entry', () async {
    final v = service();
    addTearDown(v.dispose);
    var released = false;
    final lease = v.reserveDictation(() async => released)!;
    await expectLater(v.join(), throwsStateError);
    await v.leave();
    lease.finish(); // a transcript raced the rejected cancellation
    expect(v.reserveDictation(() async => true), isNull);
    released = true;
    expect(await lease.cancel(), isTrue);
  });

  test(
    'Android room voice keeps communication routing without taking media focus',
    () {
      expect(CloudflareVoice.androidAudioConfiguration.toMap(), {
        ...AndroidAudioConfiguration.communication.toMap(),
        'manageAudioFocus': false,
      });
    },
  );

  group('planPulls', () {
    test('pulls new peers, never our own session', () {
      final plan = planPulls(
        pulling: const [],
        peers: [peer('me'), peer('a'), peer('b')],
        mySessionId: 'me',
      );
      expect(plan.pull.map((p) => p.sessionId), ['a', 'b']);
      expect(plan.close, isEmpty);
    });

    test('closes pulls for people who left, keeps the rest', () {
      final plan = planPulls(
        pulling: const ['a/mic', 'gone/mic'],
        peers: [peer('a', muted: true), peer('c')],
        mySessionId: 'me',
      );
      expect(plan.pull.map((p) => p.sessionId), ['c']);
      expect(plan.close, ['gone/mic']);
    });

    test('muting does not cause a re-pull', () {
      final plan = planPulls(
        pulling: const ['a/mic'],
        peers: [peer('a', muted: true)],
        mySessionId: 'me',
      );
      expect(plan.isEmpty, isTrue);
    });
  });

  group('voice messages', () {
    test('parses voice updates and welcome peers', () {
      final m = ServerMessage.fromJson({
        't': 'voice',
        'peers': [
          {
            'conn': 'c1',
            'userId': 'alice',
            'sessionId': 's1',
            'track': 'mic',
            'muted': false,
          },
        ],
      });
      expect(m, isA<VoiceUpdate>());
      expect((m as VoiceUpdate).peers.single.key, 's1/mic');
      expect(Outgoing.voice(sessionId: 's1', track: 'mic', muted: true), {
        't': 'voice',
        'sessionId': 's1',
        'track': 'mic',
        'muted': true,
      });
      expect(Outgoing.voiceLeave(), {'t': 'voice', 'leave': true});
    });
  });
}
