import { Hono } from "hono";
import type { Env } from "./env";

/**
 * Party invite links: https://<worker>/j/<code>.
 *
 * - /.well-known/assetlinks.json lets Android verify the app owns /j/* (App Links).
 * - /.well-known/apple-app-site-association does the same for iOS (Universal Links).
 * - /j/:code is the page people land on when the app isn't installed (and the
 *   page chat apps read for the link preview).
 */

export const ANDROID_PACKAGE = "app.watchparty.watch_party";
export const IOS_BUNDLE_ID = "app.watchparty.watchParty";
export const APP_NAME = "Yapcorn";

const APPS = {
  production: { name: APP_NAME, androidPackage: ANDROID_PACKAGE },
  beta: { name: "Yapcorn Beta", androidPackage: `${ANDROID_PACKAGE}.beta` },
} as const;

/** Only an omitted flag selects production. A malformed flag must not open the wrong app. */
function linkChannel(env: Pick<Env, "WP_ANDROID_BETA">): keyof typeof APPS | undefined {
  if (env.WP_ANDROID_BETA === undefined) return "production";
  return env.WP_ANDROID_BETA === "true" ? "beta" : undefined;
}

/** The name people see on public pages. */
export const appName = (env: Pick<Env, "WP_ANDROID_BETA">) => APPS[linkChannel(env) ?? "production"].name;

/** Party codes: 8 chars, the server's alphabet (no 0/O, 1/I/L). */
const CODE = /^[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{8}$/;

const SHA256_COLONS = /^([0-9A-F]{2}:){31}[0-9A-F]{2}$/;
const SHA256_HEX = /^[0-9A-F]{64}$/;
const TEAM_ID = /^[A-Z0-9]{10}$/;

/**
 * Signing cert fingerprints from a comma-separated var, normalised to
 * "AA:BB:..." form. Malformed entries are dropped.
 */
export function certFingerprints(raw: string | undefined): string[] {
  return (raw ?? "")
    .split(",")
    .map((s) => s.trim().toUpperCase())
    .map((s) => (SHA256_HEX.test(s) ? s.match(/../g)!.join(":") : s))
    .filter((s) => SHA256_COLONS.test(s));
}

/** Digital Asset Links statement list; empty until a cert is configured. */
export function assetLinks(env: Pick<Env, "WP_ANDROID_BETA" | "ANDROID_CERT_SHA256" | "ANDROID_BETA_CERT_SHA256">) {
  const channel = linkChannel(env);
  if (!channel) return [];
  const fingerprints = certFingerprints(channel === "beta" ? env.ANDROID_BETA_CERT_SHA256 : env.ANDROID_CERT_SHA256);
  if (fingerprints.length === 0) return [];
  return [
    {
      relation: ["delegate_permission/common.handle_all_urls"],
      target: { namespace: "android_app", package_name: APPS[channel].androidPackage, sha256_cert_fingerprints: fingerprints },
    },
  ];
}

/** apple-app-site-association; no app details until a team id is configured. */
export function appleAppSiteAssociation(env: Pick<Env, "WP_ANDROID_BETA" | "APPLE_TEAM_ID">) {
  const team = (env.APPLE_TEAM_ID ?? "").trim().toUpperCase();
  const details = linkChannel(env) === "production" && TEAM_ID.test(team)
    ? [
        {
          // iOS 13+ form, plus the older appID/paths keys for earlier versions.
          appIDs: [`${team}.${IOS_BUNDLE_ID}`],
          components: [{ "/": "/j/*", comment: "Party invites" }],
          appID: `${team}.${IOS_BUNDLE_ID}`,
          paths: ["/j/*"],
        },
      ]
    : [];
  return { applinks: { apps: [], details } };
}

const ESCAPES: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
export const escapeHtml = (s: string) => s.replace(/[&<>"']/g, (ch) => ESCAPES[ch]);

/** Android Chrome: open the app for this https link, or fall back to [fallback]. */
export function androidIntentUrl(link: URL, fallback: string, channel: keyof typeof APPS = "production"): string {
  return (
    `intent://${link.host}${link.pathname}${link.search}#Intent;scheme=https;package=${APPS[channel].androidPackage};` +
    `S.browser_fallback_url=${encodeURIComponent(fallback)};end`
  );
}

interface Landing {
  appName: string;
  heading: string;
  subtitle: string;
  ogTitle: string;
  ogDescription: string;
  code?: string;
  openHref?: string;
  noApp?: boolean;
}

export const STYLE = `
:root{color-scheme:dark;--bg:#120b30;--card:rgba(255,255,255,.06);--ring:rgba(255,255,255,.12);--fg:#fff8ec;--muted:#c6bdea;--ink:#2a1247;--accent:#ff9db6;--butter:#ffd8a0}
*{box-sizing:border-box}
html,body{margin:0;min-height:100%}body{min-height:100dvh}
body{font:16px/1.5 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;background:radial-gradient(120% 80% at 10% 0%,#4a22cc 0%,transparent 60%),radial-gradient(100% 70% at 100% 100%,#3a1aba 0%,transparent 55%),var(--bg);color:var(--fg);display:flex;align-items:center;justify-content:center;padding:clamp(12px,5vw,24px)}
main{width:100%;max-width:420px;background:var(--card);border:1px solid var(--ring);border-radius:28px;padding:28px 24px;backdrop-filter:blur(18px);-webkit-backdrop-filter:blur(18px)}
.brand{display:flex;align-items:center;gap:10px;font-weight:700;letter-spacing:-.02em;margin-bottom:24px}
.logo{width:44px;height:44px;flex:none}
h1{font-size:26px;line-height:1.2;letter-spacing:-.02em;margin:0 0 8px}
p{margin:0 0 16px;color:var(--muted)}
.title{color:var(--fg);font-weight:600}
.code{font:600 22px/1 ui-monospace,"Roboto Mono",monospace;letter-spacing:clamp(.09em,1vw,.3em);overflow-wrap:anywhere;text-align:center;padding:16px 0 16px .3em;border-radius:18px;border:1px solid var(--ring);background:rgba(0,0,0,.25);margin:20px 0}
.btn{display:block;text-align:center;text-decoration:none;font-weight:700;color:var(--ink);background:linear-gradient(135deg,#ffb59a,#ff8db6);border-radius:999px;padding:14px 20px;margin:8px 0 16px}
.note{font-size:14px}
.note b{color:var(--butter)}
`;

/** The two popcorn friends from docs/icon/friends.svg, simplified for a small inline mark. */
const LOGO = `<svg class="logo" aria-hidden="true" viewBox="21 26 66 56"><defs><linearGradient id="i" x2=".6" y2="1"><stop stop-color="#fff"/><stop offset="1" stop-color="#ffd8a0"/></linearGradient><linearGradient id="k" y1="1" x2="1" y2="0"><stop stop-color="#ff7480"/><stop offset="1" stop-color="#d9b0ff"/></linearGradient><clipPath id="c"><path d="M33.76,44.42a9.87,9.87 0 1,0 19.74,0a9.87,9.87 0 1,0 -19.74,0zM23.03,52.54a9.03,9.03 0 1,0 18.06,0a9.03,9.03 0 1,0 -18.06,0zM28.20,64.39a9.35,9.35 0 1,0 18.69,0a9.35,9.35 0 1,0 -18.69,0zM37.26,58.04a11.55,11.55 0 1,0 23.10,0a11.55,11.55 0 1,0 -23.10,0zM32.48,54.95a9.45,9.45 0 1,0 18.90,0a9.45,9.45 0 1,0 -18.90,0z"/></clipPath></defs><path d="M54.50,44.42a9.87,9.87 0 1,0 19.74,0a9.87,9.87 0 1,0 -19.74,0zM66.91,52.54a9.03,9.03 0 1,0 18.06,0a9.03,9.03 0 1,0 -18.06,0zM61.11,64.39a9.35,9.35 0 1,0 18.69,0a9.35,9.35 0 1,0 -18.69,0zM47.64,58.04a11.55,11.55 0 1,0 23.10,0a11.55,11.55 0 1,0 -23.10,0zM56.62,54.95a9.45,9.45 0 1,0 18.90,0a9.45,9.45 0 1,0 -18.90,0z" fill="url(#k)"/><path d="M33.76,44.42a9.87,9.87 0 1,0 19.74,0a9.87,9.87 0 1,0 -19.74,0zM23.03,52.54a9.03,9.03 0 1,0 18.06,0a9.03,9.03 0 1,0 -18.06,0zM28.20,64.39a9.35,9.35 0 1,0 18.69,0a9.35,9.35 0 1,0 -18.69,0zM37.26,58.04a11.55,11.55 0 1,0 23.10,0a11.55,11.55 0 1,0 -23.10,0zM32.48,54.95a9.45,9.45 0 1,0 18.90,0a9.45,9.45 0 1,0 -18.90,0z" fill="url(#i)"/><path d="M54.50,44.42a9.87,9.87 0 1,0 19.74,0a9.87,9.87 0 1,0 -19.74,0zM66.91,52.54a9.03,9.03 0 1,0 18.06,0a9.03,9.03 0 1,0 -18.06,0zM61.11,64.39a9.35,9.35 0 1,0 18.69,0a9.35,9.35 0 1,0 -18.69,0zM47.64,58.04a11.55,11.55 0 1,0 23.10,0a11.55,11.55 0 1,0 -23.10,0zM56.62,54.95a9.45,9.45 0 1,0 18.90,0a9.45,9.45 0 1,0 -18.90,0z" clip-path="url(#c)" fill="#ff8f86"/><path d="M33.66,53.81a1.35,1.35 0 1,0 2.70,0a1.35,1.35 0 1,0 -2.70,0zM41.04,54.19a1.35,1.35 0 1,0 2.70,0a1.35,1.35 0 1,0 -2.70,0z" fill="#2a1247"/><path d="M37.10,56.12A1.6,1.52 3 0,0 40.30,56.28" stroke="#2a1247" stroke-width="1.6" fill="none" stroke-linecap="round"/><path d="M64.26,54.19a1.35,1.35 0 1,0 2.70,0a1.35,1.35 0 1,0 -2.70,0zM71.64,53.81a1.35,1.35 0 1,0 2.70,0a1.35,1.35 0 1,0 -2.70,0z" fill="#2a1247"/><path d="M67.70,56.28A1.6,1.52 -3 0,0 70.90,56.12" stroke="#2a1247" stroke-width="1.6" fill="none" stroke-linecap="round"/></svg>`;

function renderPage(p: Landing): string {
  const e = escapeHtml;
  const code = p.code
    ? `<div class="code" aria-label="Room code">${e(p.code)}</div>`
    : "";
  const open = p.openHref ? `<a class="btn" href="${e(p.openHref)}">Open in ${p.appName}</a>` : "";
  const note = p.code
    ? `<p class="note">${p.noApp ? `<b>Don’t have ${p.appName} yet?</b> ` : ""}Get the ${p.appName} app from the host, then tap <b>Join with code</b> and enter the code above.</p>`
    : `<p class="note">Ask the host for a fresh invite link.</p>`;
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>${e(p.ogTitle)}</title>
<meta name="description" content="${e(p.ogDescription)}">
<meta name="robots" content="noindex">
<meta name="theme-color" content="#120b30">
<meta property="og:type" content="website">
<meta property="og:site_name" content="${p.appName}">
<meta property="og:title" content="${e(p.ogTitle)}">
<meta property="og:description" content="${e(p.ogDescription)}">
<meta name="twitter:card" content="summary">
<meta name="twitter:title" content="${e(p.ogTitle)}">
<meta name="twitter:description" content="${e(p.ogDescription)}">
<style>${STYLE}</style>
</head>
<body>
<main>
<div class="brand">${LOGO}${p.appName}</div>
<h1>${e(p.heading)}</h1>
<p>${p.subtitle}</p>
${code}
${open}
${note}
</main>
</body>
</html>`;
}

export const HTML_HEADERS = {
  "content-type": "text/html; charset=utf-8",
  "content-security-policy":
    "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
  "cache-control": "no-store",
  vary: "User-Agent",
};

const JSON_HEADERS = { "content-type": "application/json", "cache-control": "public, max-age=300" };

export const links = new Hono<{ Bindings: Env }>();

links.get("/.well-known/assetlinks.json", (c) => new Response(JSON.stringify(assetLinks(c.env)), { headers: JSON_HEADERS }));

links.get(
  "/.well-known/apple-app-site-association",
  (c) => new Response(JSON.stringify(appleAppSiteAssociation(c.env)), { headers: JSON_HEADERS }),
);

// Match the app parser’s accepted trailing slash without relaxing other routes.
links.on("GET", ["/j/:code", "/j/:code/"], async (c) => {
  const channel = linkChannel(c.env);
  if (!channel) return new Response("Invite links are unavailable.", { status: 503, headers: HTML_HEADERS });
  const appName = APPS[channel].name;
  const req = new URL(c.req.url);
  const code = c.req.param("code").trim().toUpperCase();
  const url = `${req.origin}/j/${encodeURIComponent(code)}`;
  const notFound = (heading: string, subtitle: string) =>
    new Response(
      renderPage({ appName, heading, subtitle: escapeHtml(subtitle), ogTitle: `${appName}: ${heading}`, ogDescription: subtitle }),
      { status: 404, headers: HTML_HEADERS },
    );

  if (!CODE.test(code)) return notFound("This invite link isn’t valid", "Check the link, or ask the host to send it again.");
  const row = await c.env.DB.prepare(
    "SELECT ended_at AS endedAt FROM party WHERE id = ?",
  )
    .bind(code)
    .first<{ endedAt: number | null }>();
  if (!row) return notFound("We couldn’t find that party", "The code may be mistyped, or the party is gone.");
  if (row.endedAt != null) return notFound("This watch party has ended", "The host wrapped it up. Ask them to start a new one.");

  const isAndroid = /android/i.test(c.req.header("user-agent") ?? "");
  const noApp = req.searchParams.has("noapp");
  const page = renderPage({
    appName,
    heading: "Join a watch party",
    subtitle: `Open ${appName} to join a watch party.`,
    ogTitle: `${appName} watch party invite`,
    ogDescription: `Open ${appName} to join a watch party.`,
    code,
    // Chrome on Android opens the app, or comes back here with ?noapp when it's missing.
    openHref: isAndroid && !noApp ? androidIntentUrl(new URL(url), `${url}?noapp=1`, channel) : undefined,
    noApp,
  });
  return new Response(page, { headers: HTML_HEADERS });
});
