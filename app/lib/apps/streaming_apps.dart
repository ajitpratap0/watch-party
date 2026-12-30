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
    this.icon,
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

  /// Shown on the badge instead of [initials].
  final IconData? icon;

  static const youtube = StreamingApp(
    id: 'youtube',
    name: 'YouTube',
    initials: 'YT',
    background: Color(0xFFFFB59C),
    foreground: Color(0xFF4A1200),
    blurb: 'Plays right inside Yapcorn',
    playsInApp: true,
  );
  static const jioHotstar = StreamingApp(
    id: 'jiohotstar',
    name: 'JioHotstar',
    initials: 'JH',
    background: Color(0xFFB9C2FF),
    foreground: Color(0xFF1B1470),
    blurb: 'Cricket, Disney and Indian originals',
  );
  static const netflix = StreamingApp(
    id: 'netflix',
    name: 'Netflix',
    initials: 'N',
    background: Color(0xFFFF7480),
    foreground: Color(0xFF3D0514),
    blurb: 'Movies, series and specials',
  );
  static const primeVideo = StreamingApp(
    id: 'prime',
    name: 'Prime Video',
    initials: 'PV',
    background: Color(0xFF4F46E5),
    foreground: Color(0xFFFFFFFF),
    blurb: 'Movies, series and live sport',
  );
  static const appleTv = StreamingApp(
    id: 'appletv',
    name: 'Apple TV',
    initials: 'TV',
    background: Color(0xFFFFF6E2),
    foreground: Color(0xFF2A1247),
    blurb: 'Apple originals and films',
  );
  static const zee5 = StreamingApp(
    id: 'zee5',
    name: 'Zee5',
    shortName: 'Zee5',
    initials: 'Z5',
    background: Color(0xFF7F38F7),
    foreground: Color(0xFFFFFFFF),
    blurb: 'Movies, regional shows & live TV',
  );
  static const sonyLiv = StreamingApp(
    id: 'sonyliv',
    name: 'SonyLIV',
    initials: 'SL',
    background: Color(0xFFFFD8A0),
    foreground: Color(0xFF3A2300),
    blurb: 'Live football, cricket & originals',
  );
  static const disneyPlus = StreamingApp(
    id: 'disneyplus',
    name: 'Disney+',
    initials: 'D+',
    background: Color(0xFFA9C7FF),
    foreground: Color(0xFF0B1E5B),
    blurb: 'Disney, Pixar, Marvel and Star Wars',
  );
  static const hboMax = StreamingApp(
    id: 'hbomax',
    name: 'HBO Max',
    initials: 'HB',
    background: Color(0xFFD3C4FF),
    foreground: Color(0xFF2A1066),
    blurb: 'HBO series, films and specials',
  );
  static const willow = StreamingApp(
    id: 'willow',
    name: 'Willow',
    initials: 'WL',
    background: Color(0xFFB8E6A8),
    foreground: Color(0xFF123B0A),
    blurb: 'Live cricket in the US and Canada',
  );
  static const skyGo = StreamingApp(
    id: 'skygo',
    name: 'Sky Go',
    initials: 'SG',
    background: Color(0xFF9FDCF5),
    foreground: Color(0xFF06324A),
    blurb: 'Sky channels and live sport',
  );
  static const now = StreamingApp(
    id: 'now',
    name: 'NOW',
    initials: 'NW',
    background: Color(0xFF8CE3D6),
    foreground: Color(0xFF06372F),
    blurb: 'Sky shows and live sport passes',
  );
  static const kayo = StreamingApp(
    id: 'kayo',
    name: 'Kayo Sports',
    initials: 'KS',
    background: Color(0xFF9BEBB4),
    foreground: Color(0xFF07391A),
    blurb: 'Live cricket and other sport in Australia',
  );
  static const shahid = StreamingApp(
    id: 'shahid',
    name: 'Shahid',
    initials: 'SH',
    background: Color(0xFFA6E8E0),
    foreground: Color(0xFF063A38),
    blurb: 'Arabic series, films and live TV',
  );
  static const starzPlay = StreamingApp(
    id: 'starzplay',
    name: 'STARZPLAY',
    initials: 'SZ',
    background: Color(0xFFFFC5DE),
    foreground: Color(0xFF560A30),
    blurb: 'Series, films and live sport in the Gulf',
  );
  static const osnPlus = StreamingApp(
    id: 'osnplus',
    name: 'OSN+',
    initials: 'O+',
    background: Color(0xFFFFCFA3),
    foreground: Color(0xFF4A2400),
    blurb: 'HBO, Arabic and Turkish series',
  );
  static const cricbuzz = StreamingApp(
    id: 'cricbuzz',
    name: 'Cricbuzz',
    initials: 'CB',
    background: Color(0xFFA5E3C4),
    foreground: Color(0xFF063826),
    blurb: 'Live cricket in the Gulf',
  );

  /// Everyone plays their own copy of a video file inside Yapcorn. Not a
  /// service, so it isn't in [all].
  static const file = StreamingApp(
    id: 'file',
    name: 'Your own video',
    initials: '',
    icon: Icons.video_file_rounded,
    background: Color(0xFFFFD9E4),
    foreground: Color(0xFF4A0E2A),
    blurb: 'Everyone opens their own copy',
  );

  /// A service this build doesn't know. Never offered, so not in [all].
  static const unknown = StreamingApp(
    id: 'unknown',
    name: 'Another app',
    initials: '?',
    background: Color(0xFF3A2C86),
    foreground: Color(0xFFFFF4DC),
    blurb: '',
  );

  /// Every service. `AppRegion` decides which come first in each country.
  static const all = [
    jioHotstar,
    netflix,
    primeVideo,
    youtube,
    appleTv,
    zee5,
    sonyLiv,
    disneyPlus,
    hboMax,
    willow,
    skyGo,
    now,
    kayo,
    shahid,
    starzPlay,
    osnPlus,
    cricbuzz,
  ];

  /// The app a room names, or [unknown] when a newer build added it.
  static StreamingApp forRoom(String id) => byId(id) ?? unknown;

  static StreamingApp? byId(String id) {
    if (id == file.id) return file;
    for (final a in all) {
      if (a.id == id) return a;
    }
    return null;
  }
}
