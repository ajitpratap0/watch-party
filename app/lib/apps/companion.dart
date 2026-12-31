/// Companion mode: streaming services that can't be embedded. Each viewer
/// plays the title in their own app; the room only keeps the clock.
///
/// A companion media id is `<prefix>:<ref>`, e.g. "nf:80100172". `ref` is the
/// service's own title id when we know it (then [CompanionApp.titleUrl]
/// deep-links to it), or any other token (we then search by the room's
/// `mediaTitle`).
///
/// Mirrors server/src/companion.ts 1:1; keep in step.
library;

import '../l10n.dart';

class CompanionApp {
  const CompanionApp({
    required this.prefix,
    required this.appId,
    required this._name,
    required this.androidPackage,
    required this.homeUrl,
    this.titleUrl,
    this.idPattern,
    this.searchUrl,
  });

  /// Media id prefix, before the colon.
  final String prefix;

  /// Matches `StreamingApp.id`.
  final String appId;
  final String _name;
  String get name => appId == 'unknown' ? appText.roomUnknownApp : _name;
  final String androidPackage;

  /// App home, the last resort.
  final String homeUrl;

  /// Deep link to one title; `{id}` is the ref. Used only when the ref
  /// matches [idPattern].
  final String? titleUrl;
  final String? idPattern;

  /// Search by title; `{q}` is the URL-encoded title.
  final String? searchUrl;

  String get storeUrl =>
      'https://play.google.com/store/apps/details?id=$androidPackage';

  static const all = <CompanionApp>[
    CompanionApp(
      prefix: 'nf',
      appId: 'netflix',
      name: 'Netflix',
      androidPackage: 'com.netflix.mediaclient',
      homeUrl: 'https://www.netflix.com/',
      titleUrl: 'https://www.netflix.com/title/{id}',
      idPattern: r'^\d{5,12}$',
      searchUrl: 'https://www.netflix.com/search?q={q}',
    ),
    CompanionApp(
      prefix: 'pv',
      appId: 'prime',
      name: 'Prime Video',
      androidPackage: 'com.amazon.avod.thirdpartyclient',
      homeUrl: 'https://www.primevideo.com/',
      titleUrl: 'https://www.primevideo.com/detail/{id}',
      idPattern: r'^[A-Za-z0-9]{10,40}$',
      searchUrl: 'https://www.primevideo.com/search/?phrase={q}',
    ),
    CompanionApp(
      prefix: 'hs',
      appId: 'jiohotstar',
      name: 'JioHotstar',
      androidPackage: 'in.startv.hotstar',
      homeUrl: 'https://www.hotstar.com/',
      searchUrl: 'https://www.hotstar.com/in/explore?search_query={q}',
    ),
    // JioCinema merged into JioHotstar; old links still resolve there.
    CompanionApp(
      prefix: 'jc',
      appId: 'jiohotstar',
      name: 'JioCinema',
      androidPackage: 'in.startv.hotstar',
      homeUrl: 'https://www.hotstar.com/',
      searchUrl: 'https://www.hotstar.com/in/explore?search_query={q}',
    ),
    CompanionApp(
      prefix: 'atv',
      appId: 'appletv',
      name: 'Apple TV',
      androidPackage: 'com.apple.atve.androidtv.appletv',
      homeUrl: 'https://tv.apple.com/',
      searchUrl: 'https://tv.apple.com/search?term={q}',
    ),
    CompanionApp(
      prefix: 'z5',
      appId: 'zee5',
      name: 'Zee5',
      androidPackage: 'com.graymatrix.did',
      homeUrl: 'https://www.zee5.com/',
      searchUrl: 'https://www.zee5.com/search?q={q}',
    ),
    CompanionApp(
      prefix: 'sl',
      appId: 'sonyliv',
      name: 'SonyLIV',
      androidPackage: 'com.sonyliv',
      homeUrl: 'https://www.sonyliv.com/',
      searchUrl: 'https://www.sonyliv.com/search?searchTerm={q}',
    ),
    // No search links for these: none has been checked on a phone yet.
    CompanionApp(
      prefix: 'dp',
      appId: 'disneyplus',
      name: 'Disney+',
      androidPackage: 'com.disney.disneyplus',
      homeUrl: 'https://www.disneyplus.com/',
    ),
    CompanionApp(
      prefix: 'hbo',
      appId: 'hbomax',
      name: 'HBO Max',
      androidPackage: 'com.wbd.stream',
      homeUrl: 'https://play.hbomax.com/',
    ),
    CompanionApp(
      prefix: 'wl',
      appId: 'willow',
      name: 'Willow',
      androidPackage: 'tv.willow',
      homeUrl: 'https://www.willow.tv/',
    ),
    CompanionApp(
      prefix: 'sg',
      appId: 'skygo',
      name: 'Sky Go',
      androidPackage: 'com.bskyb.skygo',
      homeUrl: 'https://www.sky.com/',
    ),
    CompanionApp(
      prefix: 'now',
      appId: 'now',
      name: 'NOW',
      androidPackage: 'com.bskyb.nowtv.beta',
      homeUrl: 'https://www.nowtv.com/',
    ),
    CompanionApp(
      prefix: 'ky',
      appId: 'kayo',
      name: 'Kayo Sports',
      androidPackage: 'au.com.kayosports',
      homeUrl: 'https://kayosports.com.au/',
    ),
    CompanionApp(
      prefix: 'sh',
      appId: 'shahid',
      name: 'Shahid',
      androidPackage: 'net.mbc.shahid',
      homeUrl: 'https://shahid.mbc.net/',
    ),
    CompanionApp(
      prefix: 'sz',
      appId: 'starzplay',
      name: 'STARZPLAY',
      androidPackage: 'com.parsifal.starz',
      homeUrl: 'https://starzplay.com/',
    ),
    CompanionApp(
      prefix: 'osn',
      appId: 'osnplus',
      name: 'OSN+',
      androidPackage: 'com.osn.go',
      homeUrl: 'https://osnplus.com/',
    ),
    CompanionApp(
      prefix: 'cb',
      appId: 'cricbuzz',
      name: 'Cricbuzz',
      androidPackage: 'com.cricbuzz.android',
      homeUrl: 'https://www.cricbuzz.com/',
    ),
  ];

  /// Stands in for a service added after this build shipped. The room clock
  /// still works; only opening the service needs an update.
  static const unknown = CompanionApp(
    prefix: '',
    appId: 'unknown',
    name: '',
    androidPackage: '',
    homeUrl: '',
  );

  /// The registry entry for a companion media id, [unknown] for a prefix this
  /// build doesn't know, or null (YouTube ids have no colon).
  static CompanionApp? forMediaId(String? mediaId) {
    if (mediaId == null) return null;
    final i = mediaId.indexOf(':');
    if (i <= 0) return null;
    final prefix = mediaId.substring(0, i);
    for (final a in all) {
      if (a.prefix == prefix) return a;
    }
    return unknown;
  }

  /// The primary entry for a `StreamingApp.id` (JioHotstar over JioCinema).
  static CompanionApp? forAppId(String appId) {
    for (final a in all) {
      if (a.appId == appId) return a;
    }
    return null;
  }

  /// The title id in a pasted link ("netflix.com/title/80100172"), or null.
  String? refFromLink(String link) {
    final input = link.trim();
    final uri = Uri.tryParse(input.contains('://') ? input : 'https://$input');
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    final host = uri.host.toLowerCase();
    final netflix = host == 'netflix.com' || host == 'www.netflix.com';
    final prime = host == 'primevideo.com' || host == 'www.primevideo.com';
    final amazon = RegExp(
      r'^(?:www\.)?amazon\.(?:com|[a-z]{2}|co\.[a-z]{2}|com\.[a-z]{2})$',
    ).hasMatch(host);
    final pattern = switch (prefix) {
      'nf' when netflix => RegExp(
        r'^/(?:[a-z-]+/)?(?:title|watch)/(\d{5,12})(?:/|$)',
      ),
      'pv' when prime || amazon => RegExp(
        r'^/(?:[^/]+/)*(?:detail|dp)/([A-Za-z0-9]{10,40})(?:/|$)',
      ),
      _ => null,
    };
    return pattern?.firstMatch(uri.path)?.group(1);
  }

  /// A media id for a title: the title id from [link] when there is one,
  /// else a fresh token (the room then searches by title).
  String mediaIdFor({String? link, required int nowMs}) {
    final ref = link == null ? null : refFromLink(link);
    return '$prefix:${ref ?? 'q-${nowMs.toRadixString(36)}'}';
  }

  /// A media id for a live match, which has no shared clock. Older apps read
  /// it as an ordinary title. Mirrors isLiveMatch in server/src/match.ts.
  String liveIdFor({required int nowMs}) =>
      '$prefix:$_live${nowMs.toRadixString(36)}';

  /// Where "Open in (app)" goes: the title itself, else a search for it,
  /// else the app.
  Uri launchUri(String mediaId, [String? title]) {
    final ref = mediaId.substring(mediaId.indexOf(':') + 1);
    final t = title?.trim() ?? '';
    if (titleUrl != null &&
        idPattern != null &&
        RegExp(idPattern!).hasMatch(ref)) {
      return Uri.parse(titleUrl!.replaceAll('{id}', ref));
    }
    if (searchUrl != null && t.isNotEmpty) {
      return Uri.parse(searchUrl!.replaceAll('{q}', Uri.encodeComponent(t)));
    }
    return Uri.parse(homeUrl);
  }
}

const _live = 'live-';

/// True when the room's title is a live match.
bool isLiveMatch(String? mediaId) =>
    CompanionApp.forMediaId(mediaId) != null &&
    mediaId!.substring(mediaId.indexOf(':') + 1).startsWith(_live);

/// True for ids YouTube doesn't play: streaming apps, and people's own files.
bool isCompanionId(String? mediaId) => CompanionApp.forMediaId(mediaId) != null;
