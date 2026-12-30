import 'package:material_ui/material_ui.dart';

/// A streaming service a room can watch on (Figma "Connected apps").
///
/// Only YouTube plays inside SyncRoom. Other services use companion mode,
/// where everyone watches in their own app.
class StreamingApp {
  const StreamingApp({
    required this.id,
    required this.name,
    required this.initials,
    required this.background,
    required this.foreground,
    required this.blurb,
    this.playsInApp = false,
    this.shortName,
  });

  final String id;
  final String name;
  final String initials;
  final Color background;
  final Color foreground;

  /// One line for the "More apps to save" list.
  final String blurb;

  /// Plays inside SyncRoom (no account to link, rooms work today).
  final bool playsInApp;

  /// Label for the create-room grid when [name] is too long.
  final String? shortName;

  static const youtube = StreamingApp(
    id: 'youtube',
    name: 'YouTube',
    initials: 'YT',
    background: Color(0xFFFFB59C),
    foreground: Color(0xFF5C1900),
    blurb: 'Plays right inside SyncRoom',
    playsInApp: true,
  );
  static const jioHotstar = StreamingApp(
    id: 'jiohotstar',
    name: 'JioHotstar',
    initials: 'JH',
    background: Color(0xFFB7C4FF),
    foreground: Color(0xFF002682),
    blurb: 'Cricket, Disney and Indian originals',
  );
  static const netflix = StreamingApp(
    id: 'netflix',
    name: 'Netflix',
    initials: 'N',
    background: Color(0xFFFFB4AB),
    foreground: Color(0xFF690005),
    blurb: 'Movies, series and specials',
  );
  static const primeVideo = StreamingApp(
    id: 'prime',
    name: 'Prime Video',
    initials: 'PV',
    background: Color(0xFF1D4ED8),
    foreground: Color(0xFFCAD3FF),
    blurb: 'Movies, series and live sport',
  );
  static const appleTv = StreamingApp(
    id: 'appletv',
    name: 'Apple TV',
    initials: 'TV',
    background: Color(0xFFE2E1ED),
    foreground: Color(0xFF2E3039),
    blurb: 'Apple originals and films',
  );
  static const zee5 = StreamingApp(
    id: 'zee5',
    name: 'Zee5',
    shortName: 'Zee5',
    initials: 'Z5',
    background: Color(0xFF282932),
    foreground: Color(0xFFE2E1ED),
    blurb: 'Movies, regional shows & live TV',
  );
  static const sonyLiv = StreamingApp(
    id: 'sonyliv',
    name: 'SonyLIV',
    initials: 'SL',
    background: Color(0xFF282932),
    foreground: Color(0xFFE2E1ED),
    blurb: 'Live football, cricket & originals',
  );

  /// A service this build doesn't know. Never offered, so not in [all].
  static const unknown = StreamingApp(
    id: 'unknown',
    name: 'Another app',
    initials: '?',
    background: Color(0xFF282932),
    foreground: Color(0xFFE2E1ED),
    blurb: '',
  );

  /// In the order the create-room grid shows them.
  static const all = [
    jioHotstar,
    netflix,
    primeVideo,
    youtube,
    appleTv,
    zee5,
    sonyLiv,
  ];

  /// The app a room names, or [unknown] when a newer build added it.
  static StreamingApp forRoom(String id) => byId(id) ?? unknown;

  static StreamingApp? byId(String id) {
    for (final a in all) {
      if (a.id == id) return a;
    }
    return null;
  }
}
