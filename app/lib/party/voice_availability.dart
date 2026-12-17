import 'dart:async';

import 'package:flutter/foundation.dart';

import 'party_session.dart';

/// Retries an unavailable capability after a connected room welcome.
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

  void _update() {
    final ready = session.ready && session.voiceOn;
    if (ready != _ready) {
      _ready = ready;
      _generation++;
      _attempted = false;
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
    try {
      enabled = await lookup();
    } catch (_) {
      // The next connected welcome can retry a transient request failure.
    }
    if (_disposed) return;
    _pending = false;
    if (generation == _generation) _setAvailable(enabled && _ready);
    // A reconnect may have completed while the previous lookup was pending.
    _update();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    session.removeListener(_update);
    super.dispose();
  }
}
