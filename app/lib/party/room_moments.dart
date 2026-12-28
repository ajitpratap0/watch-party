part of 'party_session.dart';

/// A zero count denotes a bookmark. No title, wall time, reaction or identity
/// belongs to the saved marker.
typedef RoomMoment = ({int seconds, int viewers});

/// Owned by one PartySession. Only the private sheet listens to changes.
class RoomMoments extends ChangeNotifier {
  RoomMoments._(this._room, this.suggestions);

  final PartySession _room;
  final bool suggestions;
  final _markers = <RoomMoment>[];
  late final List<RoomMoment> markers = UnmodifiableListView(_markers);
  static const _capacity = 32;
  static const _freshMs = 15000;
  static const _windowMs = 5000;
  static const _maxDelayMs = 2000;

  bool _foreground = true;
  bool _rendererPlaying = false;
  int? _resumeLocalMs;
  int? _after;
  int? _generation;
  int? _lastSample;
  int? _lastEvent;
  int? _start;
  int? _markerIndex;
  int _firstPosition = 0;
  // Membership order is valid only until the next roster message. Never
  // copy account IDs into the collector, even temporarily for deduplication.
  final _seats = <int>{};

  void _endWindow() {
    _start = null;
    _markerIndex = null;
    _seats.clear();
  }

  void _interrupt({int? after, bool clear = false}) {
    _endWindow();
    _lastEvent = null;
    _after = after ?? (_room.clockReady ? _room.serverNow() : null);
    if (clear) _rendererPlaying = false;
    if (clear && _markers.isNotEmpty) {
      _markers.clear();
      notifyListeners();
    }
  }

  void setForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    _interrupt();
    if (foreground) {
      _resumeLocalMs = _room.serverNow() - _room.client.clock.offsetMs;
    }
  }

  void setRendererPlaying(bool playing) {
    if (_rendererPlaying == playing) return;
    _rendererPlaying = playing;
    if (!isCompanionId(_room.state.mediaId)) _interrupt();
  }

  /// A new calibration cannot connect a window across an unseen clock gap.
  void _onPong() {
    final clock = _room.client.clock;
    final sample = clock.lastReceivedMs;
    if (sample == null) return;
    final previous = _lastSample;
    if (_generation != clock.generation ||
        previous == null ||
        sample < previous ||
        sample - previous >= _freshMs) {
      _interrupt();
    }
    _generation = clock.generation;
    _lastSample = sample;
  }

  bool _usable(int now) {
    final clock = _room.client.clock;
    final sample = clock.lastReceivedMs;
    final local = now - clock.offsetMs;
    return _foreground &&
        _room.ready &&
        _room.members.any((member) => member.id == _room.me?.id) &&
        _room.state.mediaId != null &&
        sample != null &&
        (_resumeLocalMs == null || sample > _resumeLocalMs!) &&
        local >= sample &&
        local - sample < _freshMs;
  }

  int? _position(int at) {
    final state = _room.state;
    if (state.countdownRemaining(at) > 0 || state.rate <= 0) return null;
    final position = state.expectedPosition(at);
    if (!position.isFinite || position < 0 || position > maxReportPosition) {
      return null;
    }
    return position.floor();
  }

  void _append(RoomMoment moment) {
    if (_markers.length == _capacity) {
      _markers.removeAt(0);
      if (_markerIndex != null) _markerIndex = _markerIndex! - 1;
    }
    _markers.add(moment);
  }

  bool _mark() {
    final now = _room.serverNow();
    if (!_usable(now)) return false;
    final position = _position(now);
    if (position == null) return false;
    _append((seconds: position, viewers: 0));
    notifyListeners();
    return true;
  }

  void _react(ReactionReceived event) {
    if (!suggestions) return;
    final now = _room.serverNow();
    final state = _room.state;
    if (!_usable(now) ||
        _generation != _room.client.clock.generation ||
        !_room._hostPresent ||
        !state.playing ||
        (!isCompanionId(state.mediaId) && !_rendererPlaying)) {
      _interrupt();
      return;
    }
    final at = event.at;
    if (_after == null ||
        at <= _after! ||
        at < state.refTime ||
        at > now ||
        now - at > _maxDelayMs ||
        (_lastEvent != null && at < _lastEvent!) ||
        !reactions.contains(event.emoji)) {
      return;
    }
    final seat = _room.members.indexWhere((member) => member.id == event.from);
    if (seat < 0 || seat >= maxMembers) return;
    final position = _position(at);
    if (position == null) return;
    _lastEvent = at;
    if (_start == null || at - _start! > _windowMs) {
      _endWindow();
      _start = at;
      _firstPosition = position;
    }
    if (!_seats.add(seat) || _seats.length < 2) return;
    final marker = (seconds: _firstPosition, viewers: _seats.length);
    final index = _markerIndex;
    if (index == null) {
      _append(marker);
      _markerIndex = _markers.length - 1;
    } else if (index >= 0) {
      _markers[index] = marker;
    } else {
      return; // Already evicted by newer bookmarks.
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _endWindow();
    _markers.clear();
    super.dispose();
  }
}
