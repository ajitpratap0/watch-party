/**
 * Companion mode: streaming services that can't be embedded. Each viewer
 * plays the title in their own app; the room only keeps the clock.
 *
 * A companion media id is `<prefix>:<ref>`, e.g. "nf:80100172". `ref` is the
 * service's own title id when we know it (then `titleUrl` deep-links to it),
 * or any other token (we then search by the room's `mediaTitle`).
 *
 * Mirrored 1:1 in app/lib/apps/companion.dart; keep in step.
 */

export interface CompanionApp {
  /** Media id prefix, before the colon. */
  prefix: string;
  /** Matches StreamingApp.id in the Flutter app. */
  appId: string;
  name: string;
  androidPackage: string;
  /** App home, the last resort. */
  homeUrl: string;
  /** Deep link to one title; `{id}` is the ref. Used only when the ref matches `idPattern`. */
  titleUrl: string | null;
  idPattern: RegExp | null;
  /** Search by title; `{q}` is the URL-encoded title. */
  searchUrl: string | null;
}

const play = (pkg: string) => `https://play.google.com/store/apps/details?id=${pkg}`;

export const COMPANION_APPS: readonly CompanionApp[] = [
  {
    prefix: "nf",
    appId: "netflix",
    name: "Netflix",
    androidPackage: "com.netflix.mediaclient",
    homeUrl: "https://www.netflix.com/",
    titleUrl: "https://www.netflix.com/title/{id}",
    idPattern: /^\d{5,12}$/,
    searchUrl: "https://www.netflix.com/search?q={q}",
  },
  {
    prefix: "pv",
    appId: "prime",
    name: "Prime Video",
    androidPackage: "com.amazon.avod.thirdpartyclient",
    homeUrl: "https://www.primevideo.com/",
    titleUrl: "https://www.primevideo.com/detail/{id}",
    idPattern: /^[A-Za-z0-9]{10,40}$/,
    searchUrl: "https://www.primevideo.com/search/?phrase={q}",
  },
  {
    prefix: "hs",
    appId: "jiohotstar",
    name: "JioHotstar",
    androidPackage: "in.startv.hotstar",
    homeUrl: "https://www.hotstar.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: "https://www.hotstar.com/in/explore?search_query={q}",
  },
  {
    // JioCinema merged into JioHotstar; old links still resolve there.
    prefix: "jc",
    appId: "jiohotstar",
    name: "JioCinema",
    androidPackage: "in.startv.hotstar",
    homeUrl: "https://www.hotstar.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: "https://www.hotstar.com/in/explore?search_query={q}",
  },
  {
    prefix: "atv",
    appId: "appletv",
    name: "Apple TV",
    androidPackage: "com.apple.atve.androidtv.appletv",
    homeUrl: "https://tv.apple.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: "https://tv.apple.com/search?term={q}",
  },
  {
    prefix: "z5",
    appId: "zee5",
    name: "Zee5",
    androidPackage: "com.graymatrix.did",
    homeUrl: "https://www.zee5.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: "https://www.zee5.com/search?q={q}",
  },
  {
    prefix: "sl",
    appId: "sonyliv",
    name: "SonyLIV",
    androidPackage: "com.sonyliv",
    homeUrl: "https://www.sonyliv.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: "https://www.sonyliv.com/search?searchTerm={q}",
  },
  // No search links for these: none has been checked on a phone yet.
  {
    prefix: "dp",
    appId: "disneyplus",
    name: "Disney+",
    androidPackage: "com.disney.disneyplus",
    homeUrl: "https://www.disneyplus.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: null,
  },
  {
    prefix: "hbo",
    appId: "hbomax",
    name: "HBO Max",
    androidPackage: "com.wbd.stream",
    homeUrl: "https://play.hbomax.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: null,
  },
  {
    prefix: "wl",
    appId: "willow",
    name: "Willow",
    androidPackage: "tv.willow",
    homeUrl: "https://www.willow.tv/",
    titleUrl: null,
    idPattern: null,
    searchUrl: null,
  },
  {
    prefix: "sg",
    appId: "skygo",
    name: "Sky Go",
    androidPackage: "com.bskyb.skygo",
    homeUrl: "https://www.sky.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: null,
  },
  {
    prefix: "now",
    appId: "now",
    name: "NOW",
    androidPackage: "com.bskyb.nowtv.beta",
    homeUrl: "https://www.nowtv.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: null,
  },
  {
    prefix: "ky",
    appId: "kayo",
    name: "Kayo Sports",
    androidPackage: "au.com.kayosports",
    homeUrl: "https://kayosports.com.au/",
    titleUrl: null,
    idPattern: null,
    searchUrl: null,
  },
  {
    prefix: "sh",
    appId: "shahid",
    name: "Shahid",
    androidPackage: "net.mbc.shahid",
    homeUrl: "https://shahid.mbc.net/",
    titleUrl: null,
    idPattern: null,
    searchUrl: null,
  },
  {
    prefix: "sz",
    appId: "starzplay",
    name: "STARZPLAY",
    androidPackage: "com.parsifal.starz",
    homeUrl: "https://starzplay.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: null,
  },
  {
    prefix: "osn",
    appId: "osnplus",
    name: "OSN+",
    androidPackage: "com.osn.go",
    homeUrl: "https://osnplus.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: null,
  },
  {
    prefix: "cb",
    appId: "cricbuzz",
    name: "Cricbuzz",
    androidPackage: "com.cricbuzz.android",
    homeUrl: "https://www.cricbuzz.com/",
    titleUrl: null,
    idPattern: null,
    searchUrl: null,
  },
];

export const storeUrl = (app: CompanionApp) => play(app.androidPackage);

/** The registry entry for a companion media id, or null (YouTube ids have no colon). */
export function companionApp(mediaId: string | null | undefined): CompanionApp | null {
  if (!mediaId) return null;
  const i = mediaId.indexOf(":");
  if (i <= 0) return null;
  const prefix = mediaId.slice(0, i);
  return COMPANION_APPS.find((a) => a.prefix === prefix) ?? null;
}

/** A media id with a colon must name a known companion app and carry a ref. */
export function isValidCompanionId(mediaId: string): boolean {
  const i = mediaId.indexOf(":");
  return i > 0 && i < mediaId.length - 1 && companionApp(mediaId) !== null;
}

/** Where "Open in <app>" goes: the title itself, else a search for it, else the app. */
export function companionUrl(mediaId: string, title?: string | null): string | null {
  const app = companionApp(mediaId);
  if (!app) return null;
  const ref = mediaId.slice(mediaId.indexOf(":") + 1);
  if (app.titleUrl && app.idPattern?.test(ref)) return app.titleUrl.replace("{id}", ref);
  if (app.searchUrl && title && title.trim()) return app.searchUrl.replace("{q}", encodeURIComponent(title.trim()));
  return app.homeUrl;
}
