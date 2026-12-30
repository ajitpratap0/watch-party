import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../apps/companion.dart';

enum MediaState { none, playing, paused, buffering }

/// What a streaming app on this phone is doing. Times and flags only: the
/// native side never sends a title.
class MediaReading {
  const MediaReading({
    required this.state,
    this.position,
    this.at = 0,
    this.speed = 1,
    this.canSeek = false,
    this.ad = false,
  });

  static const none = MediaReading(state: MediaState.none);

  final MediaState state;

  /// Seconds into the title at [at]; null when the app doesn't share it.
  final double? position;

  /// This phone's clock (ms since epoch) when [position] was true.
  final int at;
  final double speed;
  final bool canSeek;

  /// An ad seems to be on, so [position] says nothing about the title.
  final bool ad;

  /// Playing or paused in the title itself.
  bool get settled =>
      !ad && (state == MediaState.playing || state == MediaState.paused);

  static MediaReading fromMap(Map<Object?, Object?> map) => MediaReading(
    state: switch (map['state']) {
      'playing' => MediaState.playing,
      'paused' => MediaState.paused,
      'buffering' => MediaState.buffering,
      _ => MediaState.none,
    },
    position: (map['pos'] as num?)?.toDouble(),
    at: (map['at'] as num?)?.toInt() ?? 0,
    speed: (map['speed'] as num?)?.toDouble() ?? 1,
    canSeek: map['canSeek'] == true,
    ad: map['ad'] == true,
  );
}

/// The bridge to Android's media sessions. Swapped out in tests.
abstract class MediaSync {
  /// Whether this phone can follow [app] at all.
  bool supports(CompanionApp app);

  /// Whether the viewer has switched on notification access for SyncRoom.
  Future<bool> hasAccess();
  Future<bool> openSettings();

  /// Changes in [app]. Errors when access is off or was withdrawn.
  Stream<MediaReading> readings(CompanionApp app);

  /// Taps on "Jump to the room" in the drift notification.
  Stream<void> get jumps;

  /// Each returns false when the app has nothing open to control.
  Future<bool> play();
  Future<bool> pause();
  Future<bool> seek(double seconds);

  /// Show a drift warning over the streaming app, or take it away.
  Future<void> warn(String? text, {bool canJump = false});
}

class AndroidMediaSync implements MediaSync {
  const AndroidMediaSync();

  static const _methods = MethodChannel('app.watchparty/media_sync');
  static const _changes = EventChannel('app.watchparty/media_sync_changes');
  static final _jumps = StreamController<void>.broadcast();

  // Each of these gave a live position and obeyed pause and play on a phone.
  static const _apps = {'netflix', 'jiohotstar', 'sonyliv'};

  @override
  bool supports(CompanionApp app) =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      _apps.contains(app.appId);

  Future<bool> _ask(String method, [Object? arguments]) async {
    try {
      return await _methods.invokeMethod<bool>(method, arguments) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false; // Android 8.0 and older
    }
  }

  @override
  Future<bool> hasAccess() => _ask('hasAccess');
  @override
  Future<bool> openSettings() => _ask('openSettings');
  @override
  Future<bool> play() => _ask('play');
  @override
  Future<bool> pause() => _ask('pause');
  @override
  Future<bool> seek(double seconds) => _ask('seek', seconds);

  @override
  Future<void> warn(String? text, {bool canJump = false}) =>
      _ask('warn', {'text': text, 'canJump': canJump});

  @override
  Stream<void> get jumps => _jumps.stream;

  @override
  Stream<MediaReading> readings(CompanionApp app) => _changes
      .receiveBroadcastStream(app.androidPackage)
      .where((event) {
        if (event is! Map) return false;
        if (event['jump'] == true) {
          _jumps.add(null);
          return false;
        }
        return true;
      })
      .map((event) => MediaReading.fromMap(event as Map<Object?, Object?>));
}
