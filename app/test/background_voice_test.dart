import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/voice/background_voice.dart';
import 'package:watch_party/voice/voice_service.dart';

class _Voice extends Fake implements CloudflareVoice {
  @override
  final status = ValueNotifier(VoiceStatus.off);
  @override
  final muted = ValueNotifier(false);
  @override
  VoidCallback? onCapture;
  @override
  bool wantsVoice = false;
  @override
  bool hourlyLimitReached = false;
  int joins = 0;
  Future<void> Function()? onJoin;

  @override
  Future<void> join() async {
    joins++;
    wantsVoice = true;
    status.value = VoiceStatus.joining;
    await onJoin?.call();
  }

  @override
  Future<void> leave() async {
    wantsVoice = false;
    status.value = VoiceStatus.off;
  }

  @override
  Future<void> setMuted(bool value) async => muted.value = value;

  void connect() {
    unawaited(join());
    onCapture?.call();
    status.value = VoiceStatus.live;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late List<MethodCall> calls;
  late _Voice voice;
  late BackgroundVoice background;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    calls = [];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      BackgroundVoice.channel,
      (call) async {
        calls.add(call);
        return true;
      },
    );
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    voice = _Voice();
    background = BackgroundVoice(voice);
  });

  tearDown(() {
    background.dispose();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      BackgroundVoice.channel,
      null,
    );
    debugDefaultTargetPlatformOverride = null;
  });

  String title() => (calls.last.arguments as Map)['title'] as String;
  void leaveApp() {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      binding.handleAppLifecycleStateChanged(state);
    }
  }

  void returnToApp() {
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      binding.handleAppLifecycleStateChanged(state);
    }
  }

  Future<void> tap(String action) =>
      binding.defaultBinaryMessenger.handlePlatformMessage(
        BackgroundVoice.channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(action)),
        (_) {},
      );

  test('the service starts at capture and stops on leave', () async {
    voice.status.value = VoiceStatus.joining;
    expect(calls, isEmpty, reason: 'no microphone yet');
    voice.wantsVoice = true;
    voice.onCapture!();
    expect(title(), 'Connecting voice…');
    voice.status.value = VoiceStatus.live;
    expect(title(), 'You’re in voice');
    await voice.leave();
    expect(calls.last.method, 'stop');
  });

  test('a first join that fails releases the service', () {
    voice.wantsVoice = true;
    voice.onCapture!();
    leaveApp();
    voice.status.value = VoiceStatus.failed;
    expect(calls.last.method, 'stop');
  });

  test('notification actions mute and leave', () async {
    voice.connect();
    await tap('toggleMute');
    expect(voice.muted.value, isTrue);
    expect((calls.last.arguments as Map)['text'], 'You’re muted');
    expect((calls.last.arguments as Map)['muted'], isTrue);
    await tap('leave');
    expect(voice.status.value, VoiceStatus.off);
    expect(calls.last.method, 'stop');
  });

  test('an automatic reconnect keeps the service', () {
    voice.connect();
    voice.status.value = VoiceStatus.off;
    voice.status.value = VoiceStatus.joining;
    expect(title(), 'Reconnecting voice…');
    expect(calls.map((c) => c.method), isNot(contains('stop')));
  });

  test('a call lost in another app retries, then gives up', () {
    fakeAsync((async) {
      voice.connect();
      final before = voice.joins;
      voice.onJoin = () async {
        voice.status.value = VoiceStatus.failed;
        throw StateError('offline');
      };
      leaveApp();
      voice.status.value = VoiceStatus.failed;
      expect(title(), 'Reconnecting voice…');
      async.elapse(const Duration(seconds: 2));
      expect(voice.joins, before + 1);
      async.elapse(const Duration(minutes: 5));
      expect(voice.joins, before + BackgroundVoice.retryDelays.length);
      expect(calls.last.method, 'stop');
    });
  });

  test('a short connection does not earn fresh retries', () {
    fakeAsync((async) {
      voice.connect();
      final before = voice.joins;
      voice.onJoin = () async => voice.status.value = VoiceStatus.live;
      leaveApp();
      // Every rejoin connects, then drops well before the stable period.
      for (final delay in BackgroundVoice.retryDelays) {
        voice.status.value = VoiceStatus.failed;
        async.elapse(Duration(seconds: delay));
        expect(voice.status.value, VoiceStatus.live);
      }
      voice.status.value = VoiceStatus.failed;
      async.elapse(const Duration(minutes: 5));
      expect(voice.joins, before + BackgroundVoice.retryDelays.length);
      expect(calls.last.method, 'stop');
    });
  });

  test('leaving or returning during a retry wait', () {
    fakeAsync((async) {
      voice.connect();
      final before = voice.joins;
      voice.onJoin = () async => voice.status.value = VoiceStatus.live;
      leaveApp();
      voice.status.value = VoiceStatus.failed;
      returnToApp();
      async.flushMicrotasks();
      expect(voice.joins, before + 1, reason: 'returning retries at once');
      leaveApp();
      voice.status.value = VoiceStatus.failed;
      unawaited(tap('leave'));
      async.elapse(const Duration(minutes: 5));
      expect(voice.joins, before + 1);
      expect(calls.last.method, 'stop');
    });
  });

  test('failures on screen or at the hourly limit wait for the viewer', () {
    fakeAsync((async) {
      voice.connect();
      voice.status.value = VoiceStatus.failed;
      expect(calls.last.method, 'stop');
      voice.connect();
      final before = voice.joins;
      leaveApp();
      voice.hourlyLimitReached = true;
      voice.status.value = VoiceStatus.failed;
      async.elapse(const Duration(minutes: 5));
      expect(voice.joins, before);
      expect(calls.last.method, 'stop');
    });
  });

  test('resuming restores a service Android refused', () {
    voice.connect();
    leaveApp();
    calls.clear();
    returnToApp();
    expect(calls.single.method, 'show');
  });

  test('only returning to the app starts a running service again', () {
    bool restarts() => (calls.last.arguments as Map)['restart'] as bool;
    voice.connect();
    expect(restarts(), isFalse);
    leaveApp();
    returnToApp();
    expect(restarts(), isTrue);
    voice.muted.value = true;
    expect(restarts(), isFalse);
  });

  test('a call in another room makes the earlier one leave', () {
    fakeAsync((async) {
      final other = _Voice();
      final otherBackground = BackgroundVoice(other);
      voice.connect();
      other.connect();
      async.flushMicrotasks();
      expect(voice.status.value, VoiceStatus.off);
      expect(other.status.value, VoiceStatus.live);
      expect(calls.map((c) => c.method), isNot(contains('stop')));
      unawaited(tap('toggleMute'));
      async.flushMicrotasks();
      expect(other.muted.value, isTrue);
      expect(voice.muted.value, isFalse);
      otherBackground.dispose();
      expect(calls.last.method, 'stop');
    });
  });

  test('a call in another room ends the earlier one’s retries', () {
    fakeAsync((async) {
      final other = _Voice();
      final otherBackground = BackgroundVoice(other);
      voice.connect();
      final before = voice.joins;
      leaveApp();
      voice.status.value = VoiceStatus.failed;
      other.connect();
      async.elapse(const Duration(minutes: 5));
      expect(voice.joins, before);
      expect(voice.wantsVoice, isFalse);
      expect(calls.last.method, 'show');
      otherBackground.dispose();
    });
  });

  test('closing the room stops the service', () {
    voice.connect();
    background.dispose();
    expect(calls.last.method, 'stop');
  });
}
