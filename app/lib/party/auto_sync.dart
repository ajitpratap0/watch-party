import 'dart:async';

import 'package:flutter/foundation.dart';

import '../l10n.dart';
import '../apps/companion.dart';
import '../sync/media_sync.dart';
import '../sync/protocol.dart';
import 'party_session.dart';

enum AutoSyncStatus {
  /// The streaming app has nothing open yet.
  waiting,

  /// An ad is on, or the app is loading. Nothing is sent or compared.
  holding,

  /// The app is open but doesn't say where it is.
  noPosition,

  /// The room hasn't started this title yet.
  ready,
  inSync,
  drifted,

  /// So far apart that it's probably another episode.
  farApart,

  /// Live TV: its position is a place in a short window, not in a title.
  live,

  /// Moving this phone to the room after a tap.
  jumping,

  /// The room is playing and this phone isn't, or the other way round.
  mismatch,
}

/// Keeps one phone's streaming app and the room together.
///
/// The host's app leads: pausing, resuming or skipping in it moves the room.
/// An ad on the host's phone pauses the room until it ends. Everyone's app
/// follows the room's pause and play. Nobody's app is ever moved to another
/// position without a tap.
class AutoSync extends ChangeNotifier {
  AutoSync(this.session, this.media, this.app, {this.onAccessLost}) {
    _mediaId = session.state.mediaId;
    _lastPlaying = session.state.playing;
    _started = _running(session.state);
    _subs
      ..add(session.stateChanges.listen(_onRoom))
      ..add(media.readings(app).listen(_onReading, onError: (_) => _lost()))
      ..add(media.jumps.listen((_) => jump()));
    session.addListener(_check);
    if (session.state.playing && !_started) _playWhenDue(session.state);
    _tick = Timer.periodic(const Duration(seconds: 5), (_) => _check());
  }

  final PartySession session;
  final MediaSync media;
  final CompanionApp app;
  final VoidCallback? onAccessLost;

  /// Warn past this many seconds, and stop warning once back under half.
  static const tolerance = 3.0;
  static const farApart = 600.0;

  /// On a phone, jumps landed 1 to 2.3 seconds early while playing. Aim past
  /// the room, then wait there paused: pausing is exact and jumping isn't.
  static const _overshoot = 3.0;
  static const _landing = Duration(milliseconds: 1500);

  /// JioHotstar kept the ad's own clock for 1.7 seconds after an ad ended.
  static const _afterAd = Duration(seconds: 4);

  /// How long an ad must last before the host's room waits for it.
  static const _adStart = Duration(milliseconds: 1500);

  /// The apps whose picture followed a jump in the phone trial.
  static const _jumpApps = {'netflix', 'jiohotstar'};

  /// Seeking and buffering look like a pause for a moment.
  static const _settle = Duration(milliseconds: 800);
  static const _commandTimeout = Duration(seconds: 4);

  final _subs = <StreamSubscription<dynamic>>[];
  late final Timer _tick;
  Timer? _due;
  Timer? _change;
  Timer? _commandExpiry;
  Timer? _recheck;
  Timer? _jumpWait;
  Timer? _adWait;
  Timer? _adEnded;

  /// This ad has already been offered a hold, whatever came of it.
  bool _adSeen = false;

  /// The room version our hold was asked at; its answer is the next one.
  int? _holdAsked;

  /// The room paused or played during an ad, so the app still has to.
  bool _commandOwed = false;

  /// The paused room state our hold made. Any other change ends the hold.
  int? _holdVersion;

  /// Where the app last sat paused, to tell a skip from pressing play.
  double? _pausedAt;
  bool _jumping = false;
  bool _disposed = false;

  String? _mediaId;
  bool _lastPlaying = false;

  /// The room has run this title. Until then a countdown starts it, so opening
  /// Netflix on the right page can't start everybody.
  bool _started = false;

  MediaReading _reading = MediaReading.none;

  /// The host's last steady play state, so only a real change moves the room.
  bool? _steady;

  /// What we just told the app to do. Its echo isn't the viewer's doing.
  bool? _expected;

  /// A play that couldn't be timed because the server clock wasn't known yet.
  bool _playOwed = false;

  /// Server time at which the host was first seen away from the room.
  int? _offSince;

  ({double position, int at})? _anchor;
  int _stalls = 0;
  bool _warned = false;
  double? _warnedOff;
  int _reportedAt = 0;

  AutoSyncStatus _status = AutoSyncStatus.waiting;
  AutoSyncStatus get status => _status;

  /// Seconds ahead of the room (negative: behind); null when not comparable.
  double? _drift;
  double? get drift => _drift;

  /// The last command had no effect in time.
  bool _unresponsive = false;
  bool get unresponsive => _unresponsive;

  bool get canJump =>
      _live &&
      !_jumping &&
      _jumpApps.contains(app.appId) &&
      _reading.settled &&
      _reading.canSeek &&
      _reading.position != null &&
      _started;

  bool get _live =>
      !_disposed &&
      session.ready &&
      session.clockReady &&
      session.isCurrent?.call() != false &&
      session.state.mediaId == _mediaId;

  bool _running(PlaybackState s) => s.playing && session.clockReady
      ? s.countdownRemaining(session.serverNow()) == 0
      : false;

  /// The app's position now, on the server's clock like the room's.
  double? get _here {
    final from = _reading.position;
    if (from == null || _reading.state != MediaState.playing) return from;
    final elapsed =
        session.serverNow() - session.client.clock.serverNow(_reading.at);
    return from + (elapsed > 0 ? elapsed : 0) / 1000 * _reading.speed;
  }

  // --- the room changed ----------------------------------------------------
  void _onRoom(PlaybackState s) {
    if (_disposed) return;
    if (s.mediaId != _mediaId) {
      _mediaId = s.mediaId;
      _started = false;
      _steady = null;
      _pausedAt = null;
      _anchor = null;
      _stalls = 0;
    }
    _holdVersion = !s.playing && _holdAsked == s.version - 1 ? s.version : null;
    _holdAsked = null;
    _commandOwed = false;
    _due?.cancel();
    _offSince = null;
    _playOwed = false;
    final was = _lastPlaying;
    _lastPlaying = s.playing;
    if (s.playing) {
      if (!was || !_running(s)) _playWhenDue(s);
      if (_running(s)) _started = true;
    } else if (was) {
      _change?.cancel();
      _command(false);
    }
    _check();
  }

  /// A countdown gives every phone the same moment to press play.
  void _playWhenDue(PlaybackState s) {
    _due?.cancel();
    _playOwed = !session.clockReady;
    if (_playOwed) return;
    final wait = s.countdownRemaining(session.serverNow());
    _due = Timer(Duration(milliseconds: wait), () {
      if (!_live || !identical(session.state, s)) return;
      _started = true;
      _change?.cancel();
      _command(true);
      _check();
    });
  }

  void _command(bool play) {
    if (_jumping) return;
    // SonyLIV at 0:00 looks the same before a title starts and behind an ad.
    final playingAd = _reading.ad && _reading.state != MediaState.paused;
    if (!session.ready || _reading.state == MediaState.none) return;
    if (playingAd) {
      _commandOwed = true;
      return;
    }
    if (_reading.settled && (_reading.state == MediaState.playing) == play) {
      _steady = play;
      return;
    }
    _expected = play;
    _unresponsive = false;
    _commandExpiry?.cancel();
    _commandExpiry = Timer(_commandTimeout, () {
      _expected = null;
      // Accept what the app is really doing, without moving the room for it.
      if (_reading.settled) _steady = _reading.state == MediaState.playing;
      _unresponsive = true;
      _check();
    });
    unawaited(play ? media.play() : media.pause());
  }

  // --- the streaming app changed -------------------------------------------
  void _onReading(MediaReading next) {
    if (_disposed) return;
    if (next.ad) {
      _adEnded?.cancel();
      _adEnded = null;
    } else if (_reading.ad && next.state != MediaState.none) {
      _adEnded?.cancel();
      _adEnded = Timer(_afterAd, _resumeAfterAd);
    }
    _reading = next;
    if (next.state == MediaState.none) {
      // Closing the app isn't a pause for everyone, but playing again after
      // it is a change.
      if (_steady != null) _steady = false;
      _change?.cancel();
    }
    _watchForLive(next);
    if (next.settled && next.state == MediaState.paused) {
      _pausedAt = next.position;
    }
    if (_jumping) return; // jump() settles the play state when it's done
    if (next.settled) {
      final playing = next.state == MediaState.playing;
      if (_expected != null) {
        if (playing == _expected) {
          _expected = null;
          _commandExpiry?.cancel();
          _steady = playing;
        }
      } else if (_steady == null) {
        _steady = playing;
      } else if (playing == _steady) {
        _change?.cancel();
      } else {
        _unresponsive = false;
        _change?.cancel();
        final from = _pausedAt, to = next.position;
        if (playing &&
            app.appId == 'netflix' &&
            _live &&
            _started &&
            !session.state.playing &&
            from != null &&
            to != null &&
            (to - from).abs() > 2) {
          // Netflix plays after any skip. The viewer skipped; the room is
          // still paused.
          _command(false);
          _check();
          return;
        }
        _change = Timer(_settle, () => _changed(playing));
      }
    } else {
      _change?.cancel();
    }
    _check();
  }

  /// The host is watching an ad: pause the room until the title is back.
  void _holdForAd() {
    final wanted =
        _live &&
        session.isHost &&
        _started &&
        _reading.ad &&
        _running(session.state);
    if (!_reading.ad && _reading.state != MediaState.none) _adSeen = false;
    if (!wanted || _adSeen) {
      _adWait?.cancel();
      return;
    }
    if (_adWait?.isActive == true) return;
    final since = session.state.expectedPosition(session.serverNow());
    _adWait = Timer(_adStart, () {
      if (!_live || !session.isHost || !_reading.ad) return;
      if (!_running(session.state) || since > maxReportPosition) return;
      _adSeen = true;
      _holdAsked = session.state.version;
      session.pause(since);
    });
  }

  /// The title is back. Settle whatever the ad put off.
  void _resumeAfterAd() {
    _adEnded = null;
    if (_disposed) return;
    if (_reading.state == MediaState.buffering) {
      _adEnded = Timer(const Duration(seconds: 1), _resumeAfterAd);
      return;
    }
    final held = _holdVersion == session.state.version;
    final owed = _commandOwed && !held;
    _holdVersion = null;
    _commandOwed = false;
    if (_live && _reading.settled) {
      // The room moved during the ad: follow it. Otherwise the host leads,
      // which is also what ends a hold.
      owed
          ? _command(session.state.playing)
          : _changed(_reading.state == MediaState.playing);
    }
    _check();
  }

  /// A title moves one second a second. A live channel's position stays put.
  void _watchForLive(MediaReading next) {
    final position = next.position;
    if (next.ad || next.state != MediaState.playing || position == null) {
      _anchor = null;
      return;
    }
    final from = _anchor;
    if (from != null && next.at - from.at < 5000) return;
    _anchor = (position: position, at: next.at);
    if (from == null) return;
    final moved = position - from.position;
    final expected = (next.at - from.at) / 1000 * next.speed;
    // One short advance can be a rewind; three in a row can't.
    moved.abs() < expected / 2 ? _stalls++ : _stalls = 0;
  }

  void _changed(bool playing) {
    if (_disposed ||
        !_reading.settled ||
        (_reading.state == MediaState.playing) != playing) {
      return;
    }
    _steady = playing;
    if (_live &&
        session.isHost &&
        _started &&
        _adEnded == null &&
        _due?.isActive != true) {
      final here = _here ?? session.state.expectedPosition(session.serverNow());
      if (playing != session.state.playing && here <= maxReportPosition) {
        playing ? session.play(here) : session.pause(here);
      }
    }
    _check();
  }

  // --- comparing -----------------------------------------------------------
  void _check() {
    if (_disposed) return;
    if (_playOwed && _live) _playWhenDue(session.state);
    if (!_started && _live && _running(session.state)) _started = true;
    final before = (_status, _drift?.round(), _unresponsive, canJump);
    _drift = null;
    _status = _compare();
    _holdForAd();
    _lead();
    _warn();
    _share();
    if (before != (_status, _drift?.round(), _unresponsive, canJump)) {
      notifyListeners();
    }
  }

  AutoSyncStatus _compare() {
    if (_reading.state == MediaState.none) return AutoSyncStatus.waiting;
    if (_jumping) return AutoSyncStatus.jumping;
    // The session announces a change just before [_onRoom] acts on it.
    final told = session.state.playing == _lastPlaying;
    if (!_live || !told || !_reading.settled || _adEnded != null) {
      return AutoSyncStatus.holding;
    }
    if (!_started) return AutoSyncStatus.ready;
    if ((_reading.state == MediaState.playing) != session.state.playing) {
      return _expected != null || _change?.isActive == true
          ? AutoSyncStatus.holding
          : AutoSyncStatus.mismatch;
    }
    final here = _here;
    if (here == null) return AutoSyncStatus.noPosition;
    if (_stalls >= 3) return AutoSyncStatus.live;
    final off = here - session.state.expectedPosition(session.serverNow());
    _drift = off;
    if (off.abs() >= farApart) return AutoSyncStatus.farApart;
    final limit = _warned ? tolerance / 2 : tolerance;
    return off.abs() > limit ? AutoSyncStatus.drifted : AutoSyncStatus.inSync;
  }

  /// The host skipped or fell behind: move the room to the host.
  void _lead() {
    final off = _drift;
    if (!session.isHost || off == null || off.abs() <= tolerance) {
      _offSince = null;
      return;
    }
    // One stray reading during a skip isn't a new position.
    final now = session.serverNow();
    final since = _offSince ??= now;
    if (now - since < 1500) {
      if (_recheck?.isActive != true) {
        _recheck = Timer(const Duration(milliseconds: 1500), _check);
      }
      return;
    }
    _offSince = null;
    final here = _here;
    if (here != null && here <= maxReportPosition) session.seek(here);
  }

  /// Warn a guest over the streaming app. Say it again only when it has
  /// changed enough to matter, so a dismissed warning stays dismissed.
  void _warn() {
    final off = _drift;
    final stray =
        _status == AutoSyncStatus.mismatch &&
        !session.state.playing &&
        _reading.state == MediaState.playing;
    final drifted = _status == AutoSyncStatus.drifted && off != null;
    if (session.isHost || !(stray || drifted)) {
      if (!_warned) return;
      _warned = false;
      _warnedOff = null;
      unawaited(media.warn(null));
      return;
    }
    final amount = drifted ? off : 0.0;
    final last = _warnedOff;
    if (_warned && last != null && (amount - last).abs() < 5) return;
    _warned = true;
    _warnedOff = amount;
    unawaited(
      media.warn(
        drifted ? describeDrift(off) : appText.autoSyncTheRoomIsPaused,
        canJump: canJump,
      ),
    );
  }

  /// Tell the room where a guest's phone really is, at most every ten seconds.
  void _share() {
    final here = _here;
    if (session.isHost ||
        _drift == null ||
        here == null ||
        here > maxReportPosition) {
      return;
    }
    final now = session.serverNow();
    if (now - _reportedAt < 10000) return;
    _reportedAt = now;
    session.reportPosition(here);
  }

  // --- the viewer asked ----------------------------------------------------
  /// Move this phone's app to where the room is, and match its play state.
  Future<void> jump() async {
    if (!canJump) return;
    _change?.cancel();
    _jumping = true;
    _unresponsive = false;
    _check();
    final playing = session.state.playing;
    double room() => session.state.expectedPosition(session.serverNow());
    if (await media.seek(room() + (playing ? _overshoot : 0))) {
      await _pauseFor(_landing);
      final here = _here;
      final early = here == null ? 0 : here - room();
      if (playing &&
          _live &&
          session.state.playing &&
          _reading.state == MediaState.playing &&
          early > .5 &&
          early <= 10) {
        await media.pause();
        await _pauseFor(Duration(milliseconds: (early * 1000).round()));
      }
    } else {
      _unresponsive = true;
    }
    if (_disposed) return;
    _jumping = false;
    if (_reading.settled) _steady = _reading.state == MediaState.playing;
    // Netflix starts playing after a jump made while it was paused. The room
    // may also have changed meanwhile.
    if (_live && (!session.state.playing || _running(session.state))) {
      _command(session.state.playing);
    }
    _check();
  }

  /// Never completes after [dispose], which leaves [jump] where it was.
  Future<void> _pauseFor(Duration time) {
    final done = Completer<void>();
    _jumpWait = Timer(time, done.complete);
    return done.future;
  }

  void _lost() {
    if (_disposed) return;
    _reading = MediaReading.none;
    _check();
    onAccessLost?.call();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _tick.cancel();
    _due?.cancel();
    _change?.cancel();
    _commandExpiry?.cancel();
    _recheck?.cancel();
    _jumpWait?.cancel();
    _adWait?.cancel();
    _adEnded?.cancel();
    session.removeListener(_check);
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    if (_warned) unawaited(media.warn(null));
    super.dispose();
  }
}

/// "You’re 12s behind the room".
String describeDrift(double off) {
  final n = off.abs().round();
  final span = n < 60
      ? appText.secondsShort(n)
      : '${n ~/ 60}:${(n % 60).toString().padLeft(2, '0')}';
  return off > 0 ? appText.driftAhead(span) : appText.driftBehind(span);
}
