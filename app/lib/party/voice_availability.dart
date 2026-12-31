import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'party_session.dart';

/// Checks once per connection whether the server has voice. A check that fails
/// says nothing about voice, so it is tried again while connected.
/// Once confirmed, keep Mute and Leave accessible through network outages.
class VoiceAvailability extends ChangeNotifier {
  VoiceAvailability(this.session, this.lookup) {
    session.addListener(_update);
    _update();
  }

  final PartySession session;
  final Future<bool> Function() lookup;
  bool _available = false;
  bool get available => _available;
  bool _ready = false;
  bool _pending = false;
  bool _attempted = false;
  bool _disposed = false;
  int _generation = 0;
  Timer? _retry;
  int _retrySeconds = _firstRetry;
  static const _firstRetry = 2;

  void _update() {
    final ready = session.ready && session.voiceOn;
    if (ready != _ready) {
      _ready = ready;
      _generation++;
      _attempted = false;
      _retry?.cancel();
      _retrySeconds = _firstRetry;
    }
    // An authoritative disabled room also makes PartySession leave voice.
    // A transport interruption alone must not hide an active microphone.
    if (!session.voiceOn) _setAvailable(false);
    if (_ready && !_available && !_pending && !_attempted) {
      unawaited(_check());
    }
  }

  void _setAvailable(bool value) {
    if (_available == value) return;
    _available = value;
    notifyListeners();
  }

  Future<void> _check() async {
    _pending = true;
    _attempted = true;
    final generation = _generation;
    var enabled = false;
    var failed = false;
    try {
      enabled = await lookup();
    } catch (_) {
      failed = true;
    }
    if (_disposed) return;
    _pending = false;
    if (generation == _generation) {
      _setAvailable(enabled && _ready);
      if (failed && _ready) _retryLater();
    }
    // A reconnect may have completed while the previous lookup was pending.
    _update();
  }

  void _retryLater() {
    _retry = Timer(Duration(seconds: _retrySeconds), () {
      _attempted = false;
      _update();
    });
    _retrySeconds = math.min(_retrySeconds * 2, 60);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _retry?.cancel();
    session.removeListener(_update);
    super.dispose();
  }
}
