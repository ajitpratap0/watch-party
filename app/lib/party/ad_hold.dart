import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../apps/companion.dart';
import 'party_session.dart';

/// Notices when YouTube stops this viewer's video for an ad, and asks the
/// room to wait.
///
/// YouTube's player API has no ad event. What it does show is a video that
/// should be playing but whose position stands still, so a very slow load
/// looks the same and holds the room too. The server limits how long and how
/// often one phone can do that.
class AdHold {
  AdHold(
    this.session,
    this.player, {
    required this.loadedMedia,
    this.now = DateTime.now,
  }) {
    _positions = player.videoStateStream.listen((v) {
      _position = v.position.inMilliseconds / 1000;
      _fresh = true;
    });
    _timer = Timer.periodic(checkEvery, (_) => check());
  }

  final PartySession session;
  final YoutubePlayerController player;

  /// The video the player was last told to load.
  final String? Function() loadedMedia;
  final DateTime Function() now;

  static const checkEvery = Duration(milliseconds: 500);

  /// Ordinary starts and seeks settle well within this.
  static const stalledAfter = Duration(seconds: 3);

  /// The player says it is loading, so give the network longer.
  static const bufferingAfter = Duration(seconds: 6);

  /// Stop protecting a player that never recovers (server HOLD_MAX_MS).
  static const giveUpAfter = Duration(seconds: 90);

  /// A viewer who pauses during an ad doesn't keep the room for long.
  static const pausedLimit = Duration(seconds: 10);
  static const _releaseWait = Duration(seconds: 3);

  late final StreamSubscription<YoutubeVideoState> _positions;
  late final Timer _timer;
  double? _position;
  bool _fresh = false;
  double? _previous;
  DateTime? _previousAt;

  String? _media;
  DateTime? _since;
  double? _roomAtStall;
  DateTime? _pausedSince;
  DateTime? _releasedAt;
  bool _confirmed = false;
  bool _asked = false;

  /// True while PlayerSync must leave the player alone.
  bool get blocking {
    if (!session.ready || session.state.mediaId != _media) return false;
    // An older server can't wait for the host, whose reports then keep the
    // room together after the ad.
    if (session.isHost && !session.canHold) return false;
    final released = _releasedAt;
    if (released != null &&
        now().difference(released) < _releaseWait &&
        session.heldFor.contains(session.me?.id)) {
      return true;
    }
    final since = _since;
    if (since == null || now().difference(since) >= giveUpAfter) return false;
    if (_confirmed || session.held) return true;
    // A guest's correction would move the frozen position and hide the ad.
    return !session.isHost && player.value.playerState == PlayerState.playing;
  }

  bool get _foreground {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @visibleForTesting
  void check() {
    final state = session.state;
    final fresh = _fresh;
    _fresh = false;
    if (!session.ready ||
        !session.clockReady ||
        !_foreground ||
        state.mediaId == null ||
        isCompanionId(state.mediaId) ||
        state.mediaId != loadedMedia() ||
        state.countdownRemaining(session.serverNow()) > 0 ||
        (!state.playing && !session.held && !_confirmed)) {
      _finish();
      _media = state.mediaId;
      return;
    }
    if (state.mediaId != _media) _finish();
    _media = state.mediaId;
    final at = now();
    final local = player.value.playerState;
    if (local != PlayerState.paused) _pausedSince = null;
    if (local != PlayerState.playing) _previous = null;
    switch (local) {
      case PlayerState.playing:
        // Without two reports to compare, nothing is known yet.
        if (!fresh) return;
        final before = _previous;
        final beforeAt = _previousAt;
        _previous = _position;
        _previousAt = at;
        if (before == null) return;
        if ((_position! - before).abs() > .05) {
          _finish(position: _position);
          return;
        }
        _stall(beforeAt ?? at);
      case PlayerState.unStarted:
        _stall(at);
      case PlayerState.buffering:
        // While the room is held, this is only our own seek settling.
        if (state.playing) _stall(at);
      case PlayerState.paused:
        final paused = _pausedSince ??= at;
        if (!_confirmed || at.difference(paused) >= pausedLimit) {
          _finish();
          return;
        }
      default:
        _finish();
        return;
    }
    final since = _since;
    if (since == null) return;
    final wait = local == PlayerState.buffering ? bufferingAfter : stalledAfter;
    if (at.difference(since) >= wait) _confirmed = true;
    if (_confirmed &&
        !_asked &&
        session.canHold &&
        (state.playing || session.held)) {
      _asked = true;
      session.askToHold(position: _roomAtStall);
    }
  }

  void _stall(DateTime at) {
    if (_since != null) return;
    _since = at;
    _releasedAt = null;
    final late = now().difference(at).inMilliseconds;
    _roomAtStall = session.state.expectedPosition(session.serverNow() - late);
  }

  /// The video moves again, or there is nothing left to wait for.
  void _finish({double? position}) {
    if (_asked) {
      session.holdDone(position: position);
      _releasedAt = position == null ? null : now();
    }
    _since = null;
    _roomAtStall = null;
    _pausedSince = null;
    _confirmed = false;
    _asked = false;
  }

  void dispose() {
    _timer.cancel();
    unawaited(_positions.cancel());
    if (_asked) session.holdDone();
  }
}
