import 'package:flutter/widgets.dart';

/// The room this phone is in. Entering another one leaves it first, so two
/// rooms never share the speaker or keep a microphone open.
abstract interface class OpenRoom {
  static OpenRoom? _current;
  static OpenRoom? get current => _current;

  static void entered(OpenRoom room) => _current = room;
  static void left(OpenRoom room) {
    if (identical(_current, room)) _current = null;
  }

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
