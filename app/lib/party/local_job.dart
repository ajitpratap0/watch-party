/// One foreground speech or language job across overlapping room routes.
abstract final class LocalJob {
  static Object? _owner;

  static bool tryAcquire(Object owner) {
    if (_owner != null) return false;
    _owner = owner;
    return true;
  }

  static void release(Object owner) {
    if (identical(_owner, owner)) _owner = null;
  }
}
