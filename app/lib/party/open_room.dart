import 'package:flutter/widgets.dart';

/// The room this phone is in. Entering another one leaves it first, so two
/// rooms never share the speaker or keep a microphone open.
abstract interface class OpenRoom {
  static OpenRoom? _current;
  static OpenRoom? get current => _current;

  static void entered(OpenRoom room) => _current = room;

  /// [closed] completes once the room has let go of the speaker and mic.
  static void left(OpenRoom room, Future<void> closed) {
    if (identical(_current, room)) _current = null;
    late final Future<void> closing;
    closing = closed.catchError((Object _) {}).whenComplete(() {
      if (identical(_closing, closing)) _closing = null;
    });
    _closing = closing;
  }

  /// The last room left, while it is still closing.
  static Future<void>? _closing;
  static Future<void>? get closing => _closing;

  /// Don't make every later room wait for one that can't close.
  static void stopWaiting() => _closing = null;

  /// Whether this phone is already in [code] and can go on using it.
  static bool isIn(String code) =>
      _current?.code == code && _current?.usable == true;

  String get code;

  /// False once the room is over, full or being left.
  bool get usable;
  Route<Object?>? get route;

  /// Completes once the socket, player and voice are closed. The route stays,
  /// empty, for the caller to remove.
  Future<void> leave();
}
