import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n.dart';
import 'voice_service.dart';

/// Keeps voice alive on Android while the viewer watches in another app.
///
/// Holds a microphone foreground service from capture until voice ends, and
/// answers Mute and Leave from its notification. The room shows a manual retry
/// after a failed reconnect, but nobody sees that from Netflix, so this retries
/// a lost call a few times while the app is in the background.
class BackgroundVoice with WidgetsBindingObserver {
  BackgroundVoice(this.voice) {
    if (!_supported) return;
    voice.onCapture = _onCapture;
    voice.status.addListener(_onStatus);
    voice.muted.addListener(_show);
    WidgetsBinding.instance.addObserver(this);
  }

  final CloudflareVoice voice;

  static const channel = MethodChannel('app.watchparty/voice_call');
  static const retryDelays = [2, 5, 10, 20, 40, 60];

  /// A call must last this long before a later loss gets fresh retries.
  static const stableAfter = Duration(seconds: 30);

  // One native service serves the latest room that captured the microphone.
  static BackgroundVoice? _owner;

  final bool _supported =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool _wasLive = false;
  int _attempt = 0;
  Timer? _retry;
  Timer? _stable;
  bool _disposed = false;

  bool get _owned => !_disposed && identical(_owner, this);
  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _onCapture() {
    if (_disposed) return;
    _owner = this;
    channel.setMethodCallHandler(_onAction);
    _show();
  }

  Future<void> _onAction(MethodCall call) async {
    if (!_owned) return;
    switch (call.method) {
      case 'toggleMute':
        await voice.setMuted(!voice.muted.value);
      case 'leave':
        _cancelRetry();
        await voice.leave();
    }
  }

  void _onStatus() {
    if (!_owned) return;
    if (voice.status.value != VoiceStatus.live) _stable?.cancel();
    switch (voice.status.value) {
      case VoiceStatus.live:
        _wasLive = true;
        _cancelRetry();
        _stable = Timer(stableAfter, () => _attempt = 0);
        _show();
      case VoiceStatus.joining:
        _show();
      case VoiceStatus.failed:
        if (_wasLive &&
            !_foreground &&
            !voice.hourlyLimitReached &&
            _attempt < retryDelays.length) {
          _retry = Timer(Duration(seconds: retryDelays[_attempt++]), _rejoin);
          _show();
        } else {
          _stop();
        }
      case VoiceStatus.off:
        // A reconnect passes through off without the viewer leaving.
        if (!voice.wantsVoice) _stop();
    }
  }

  void _cancelRetry() {
    _retry?.cancel();
    _retry = null;
  }

  Future<void> _rejoin() async {
    _cancelRetry();
    try {
      await voice.join();
    } catch (_) {
      // The failed status schedules the next attempt or ends the service.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !_owned) return;
    if (_retry != null) {
      unawaited(_rejoin());
    } else {
      // Android refuses the first start if the viewer switched too quickly.
      _show();
    }
  }

  void _show() {
    if (!_owned) return;
    final muted = voice.muted.value;
    final live = voice.status.value == VoiceStatus.live;
    _invoke('show', {
      'title': live
          ? appText.backgroundVoiceYoureInVoice
          : _wasLive
          ? appText.backgroundVoiceReconnectingVoice
          : appText.backgroundVoiceConnectingVoice,
      'text': muted
          ? appText.backgroundVoiceYoureMuted
          : appText.backgroundVoiceYourMicrophoneIsOn,
      'muted': muted,
    });
  }

  void _stop() {
    _cancelRetry();
    _stable?.cancel();
    _wasLive = false;
    _attempt = 0;
    if (!identical(_owner, this)) return;
    _owner = null;
    _invoke('stop');
  }

  static void _invoke(String method, [Object? arguments]) {
    unawaited(
      channel.invokeMethod<Object?>(method, arguments).catchError((Object e) {
        // Voice still works on screen without the service.
        debugPrint('voice: background service failed (${e.runtimeType})');
        return null;
      }),
    );
  }

  void dispose() {
    if (_disposed) return;
    _stop();
    _disposed = true;
    if (!_supported) return;
    voice.onCapture = null;
    voice.status.removeListener(_onStatus);
    voice.muted.removeListener(_show);
    WidgetsBinding.instance.removeObserver(this);
  }
}
