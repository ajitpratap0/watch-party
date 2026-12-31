import 'dart:async';

import '../sync/protocol.dart';

/// Added to every wait. People tap a little early or late, and a message that
/// lands two seconds after the wicket is better than one just before it.
const spoilerMargin = 2.0;

/// Closer than this, two screens count as level.
const _level = 1.0;

/// Seconds to hold something from a person whose screen runs [theirs] seconds
/// behind, for a viewer who is [mine] behind. Someone with no delay set could
/// be first of all, so they count as 0. A viewer with none set holds nothing.
double spoilerWait(double? mine, double? theirs) {
  final lead = (mine ?? 0) - (theirs ?? 0);
  return lead < _level ? 0 : lead + spoilerMargin;
}

class _Held {
  _Held(this.message, this.from, this.arrived, this.theirs);
  final ServerMessage message;
  final String from;
  final int arrived;
  final double? theirs;
  Timer? timer;
}

/// Holds chat and reactions in a live match until this viewer's screen has
/// caught up with the sender's. It never says that something is waiting: a
/// sudden pile of messages would itself give away a wicket.
class SpoilerGuard {
  SpoilerGuard({required this.now, required this.release});

  /// Server time (ms).
  final int Function() now;
  final void Function(ServerMessage message) release;

  final _held = <_Held>[];
  double? _mine;

  /// Past this, something is flooding the room. Let the oldest go.
  static const _maxHeld = 300;

  /// Deliver [message] now or once this screen gets there.
  /// A replayed one has waited since [at], on the same clock as [now].
  void add(ServerMessage message, String from, double? theirs, {int? at}) {
    if (spoilerWait(_mine, theirs) == 0) return release(message);
    if (_held.length >= _maxHeld) _held.removeAt(0).timer?.cancel();
    final held = _Held(message, from, at ?? now(), theirs);
    _held.add(held);
    _schedule(held);
  }

  /// The viewer's delay changed. What is already waiting follows it.
  set mine(double? value) {
    if (value == _mine) return;
    _mine = value;
    for (final held in [..._held]) {
      _schedule(held);
    }
  }

  void _schedule(_Held held) {
    held.timer?.cancel();
    final wait = spoilerWait(_mine, held.theirs) * 1000;
    final left = held.arrived + wait.round() - now();
    void go() {
      if (_held.remove(held)) release(held.message);
    }

    if (left <= 0) return go();
    held.timer = Timer(Duration(milliseconds: left), go);
  }

  void removeFrom(Set<String> people) => _held.removeWhere((held) {
    if (!people.contains(held.from)) return false;
    held.timer?.cancel();
    return true;
  });

  void clear() {
    for (final held in _held) {
      held.timer?.cancel();
    }
    _held.clear();
  }
}
