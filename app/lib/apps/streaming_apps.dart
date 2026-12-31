import 'package:material_ui/material_ui.dart';

import '../l10n.dart';

/// A streaming service a room can watch on (Figma "Connected apps").
///
/// Only YouTube plays inside SyncRoom. Other services use companion mode,
/// where everyone watches in their own app.
class StreamingApp {
  const StreamingApp({
    required this.id,
    required this._name,
    required this.initials,
    required this.background,
    required this.foreground,
    this.playsInApp = false,
    this.shortName,
    this.icon,
  });

  final String id;
  final String _name;

  /// Services keep their own names in every language.
  String get name => switch (id) {
    'file' => appText.appOwnVideo,
    'unknown' => appText.appUnknown,
    _ => _name,
  };
  final String initials;
  final Color background;
  final Color foreground;

  /// One line for the "More apps to save" list.
  String get blurb => switch (id) {
    'youtube' => appText.appBlurbYoutube,
    'jiohotstar' => appText.appBlurbJioHotstar,
    'netflix' => appText.appBlurbNetflix,
    'prime' => appText.appBlurbPrimeVideo,
    'appletv' => appText.appBlurbAppleTv,
    'zee5' => appText.appBlurbZee5,
    'sonyliv' => appText.appBlurbSonyLiv,
    'disneyplus' => appText.appBlurbDisneyPlus,
    'hbomax' => appText.appBlurbHboMax,
    'willow' => appText.appBlurbWillow,
    'skygo' => appText.appBlurbSkyGo,
    'now' => appText.appBlurbNow,
    'kayo' => appText.appBlurbKayo,
    'shahid' => appText.appBlurbShahid,
    'starzplay' => appText.appBlurbStarzPlay,
    'osnplus' => appText.appBlurbOsnPlus,
    'cricbuzz' => appText.appBlurbCricbuzz,
    'file' => appText.appBlurbFile,
    _ => '',
  };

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
    playsInApp: true,
  );
  static const jioHotstar = StreamingApp(
    id: 'jiohotstar',
    name: 'JioHotstar',
    initials: 'JH',
    background: Color(0xFFB9C2FF),
    foreground: Color(0xFF1B1470),
  );
  static const netflix = StreamingApp(
    id: 'netflix',
    name: 'Netflix',
    initials: 'N',
    background: Color(0xFFFF7480),
    foreground: Color(0xFF3D0514),
  );
  static const primeVideo = StreamingApp(
    id: 'prime',
    name: 'Prime Video',
    initials: 'PV',
    background: Color(0xFF4F46E5),
    foreground: Color(0xFFFFFFFF),
  );
  static const appleTv = StreamingApp(
    id: 'appletv',
    name: 'Apple TV',
    initials: 'TV',
    background: Color(0xFFFFF6E2),
    foreground: Color(0xFF2A1247),
  );
  static const zee5 = StreamingApp(
    id: 'zee5',
    name: 'Zee5',
    shortName: 'Zee5',
    initials: 'Z5',
    background: Color(0xFF7F38F7),
    foreground: Color(0xFFFFFFFF),
  );
  static const sonyLiv = StreamingApp(
    id: 'sonyliv',
    name: 'SonyLIV',
    initials: 'SL',
    background: Color(0xFFFFD8A0),
    foreground: Color(0xFF3A2300),
  );
  static const disneyPlus = StreamingApp(
    id: 'disneyplus',
    name: 'Disney+',
    initials: 'D+',
    background: Color(0xFFA9C7FF),
    foreground: Color(0xFF0B1E5B),
  );
  static const hboMax = StreamingApp(
    id: 'hbomax',
    name: 'HBO Max',
    initials: 'HB',
    background: Color(0xFFD3C4FF),
    foreground: Color(0xFF2A1066),
  );
  static const willow = StreamingApp(
    id: 'willow',
    name: 'Willow',
    initials: 'WL',
    background: Color(0xFFB8E6A8),
    foreground: Color(0xFF123B0A),
  );
  static const skyGo = StreamingApp(
    id: 'skygo',
    name: 'Sky Go',
    initials: 'SG',
    background: Color(0xFF9FDCF5),
    foreground: Color(0xFF06324A),
  );
  static const now = StreamingApp(
    id: 'now',
    name: 'NOW',
    initials: 'NW',
    background: Color(0xFF8CE3D6),
    foreground: Color(0xFF06372F),
  );
  static const kayo = StreamingApp(
    id: 'kayo',
    name: 'Kayo Sports',
    initials: 'KS',
    background: Color(0xFF9BEBB4),
    foreground: Color(0xFF07391A),
  );
  static const shahid = StreamingApp(
    id: 'shahid',
    name: 'Shahid',
    initials: 'SH',
    background: Color(0xFFA6E8E0),
    foreground: Color(0xFF063A38),
  );
  static const starzPlay = StreamingApp(
    id: 'starzplay',
    name: 'STARZPLAY',
    initials: 'SZ',
    background: Color(0xFFFFC5DE),
    foreground: Color(0xFF560A30),
  );
  static const osnPlus = StreamingApp(
    id: 'osnplus',
    name: 'OSN+',
    initials: 'O+',
    background: Color(0xFFFFCFA3),
    foreground: Color(0xFF4A2400),
  );
  static const cricbuzz = StreamingApp(
    id: 'cricbuzz',
    name: 'Cricbuzz',
    initials: 'CB',
    background: Color(0xFFA5E3C4),
    foreground: Color(0xFF063826),
  );

  /// Everyone plays their own copy of a video file inside Yapcorn. Not a
  /// service, so it isn't in [all].
  static const file = StreamingApp(
    id: 'file',
    name: '',
    initials: '',
    icon: Icons.video_file_rounded,
    background: Color(0xFFFFD9E4),
    foreground: Color(0xFF4A0E2A),
  );

  /// A service this build doesn't know. Never offered, so not in [all].
  static const unknown = StreamingApp(
    id: 'unknown',
    name: '',
    initials: '?',
    background: Color(0xFF3A2C86),
    foreground: Color(0xFFFFF4DC),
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
