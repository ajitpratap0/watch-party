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
export const APP_NAME = "SyncRoom";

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
export function assetLinks(env: Pick<Env, "ANDROID_CERT_SHA256">) {
  const fingerprints = certFingerprints(env.ANDROID_CERT_SHA256);
  if (fingerprints.length === 0) return [];
  return [
    {
      relation: ["delegate_permission/common.handle_all_urls"],
      target: { namespace: "android_app", package_name: ANDROID_PACKAGE, sha256_cert_fingerprints: fingerprints },
    },
  ];
}

/** apple-app-site-association; no app details until a team id is configured. */
export function appleAppSiteAssociation(env: Pick<Env, "APPLE_TEAM_ID">) {
  const team = (env.APPLE_TEAM_ID ?? "").trim().toUpperCase();
  const details = TEAM_ID.test(team)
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

/** "Asha's", "James'": a possessive that reads naturally. */
const possessive = (name: string) => (/s$/i.test(name) ? `${name}’` : `${name}’s`);

/** Android Chrome: open the app for this https link, or fall back to [fallback]. */
export function androidIntentUrl(link: URL, fallback: string): string {
  return (
    `intent://${link.host}${link.pathname}${link.search}#Intent;scheme=https;package=${ANDROID_PACKAGE};` +
    `S.browser_fallback_url=${encodeURIComponent(fallback)};end`
  );
}

interface Landing {
  heading: string;
  subtitle: string;
  ogTitle: string;
  ogDescription: string;
  url: string;
  code?: string;
  openHref?: string;
  noApp?: boolean;
}

const STYLE = `
:root{color-scheme:dark;--bg:#0b0d14;--card:rgba(255,255,255,.06);--ring:rgba(255,255,255,.12);--fg:#f2f3f8;--muted:#a3a8bd;--accent:#7c6cff;--mint:#5ee6b8}
*{box-sizing:border-box}
html,body{margin:0;min-height:100%}
body{font:16px/1.5 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;background:radial-gradient(120% 80% at 10% 0%,#2a1f5c 0%,transparent 60%),radial-gradient(100% 70% at 100% 100%,#0f3b3a 0%,transparent 55%),var(--bg);color:var(--fg);display:flex;align-items:center;justify-content:center;padding:24px}
main{width:100%;max-width:420px;background:var(--card);border:1px solid var(--ring);border-radius:28px;padding:28px 24px;backdrop-filter:blur(18px);-webkit-backdrop-filter:blur(18px)}
.brand{display:flex;align-items:center;gap:10px;font-weight:700;letter-spacing:-.02em;margin-bottom:24px}
.logo{width:36px;height:36px;border-radius:12px;background:var(--accent);display:grid;place-items:center;font-size:16px}
h1{font-size:26px;line-height:1.2;letter-spacing:-.02em;margin:0 0 8px}
p{margin:0 0 16px;color:var(--muted)}
.title{color:var(--fg);font-weight:600}
.code{font:600 22px/1 ui-monospace,"Roboto Mono",monospace;letter-spacing:.3em;text-align:center;padding:16px 0 16px .3em;border-radius:18px;border:1px solid var(--ring);background:rgba(0,0,0,.25);margin:20px 0}
.btn{display:block;text-align:center;text-decoration:none;font-weight:700;color:#fff;background:var(--accent);border-radius:999px;padding:14px 20px;margin:8px 0 16px}
.note{font-size:14px}
.note b{color:var(--mint)}
`;

function renderPage(p: Landing): string {
  const e = escapeHtml;
  const code = p.code
    ? `<div class="code" aria-label="Room code">${e(p.code)}</div>`
    : "";
  const open = p.openHref ? `<a class="btn" href="${e(p.openHref)}">Open in ${APP_NAME}</a>` : "";
  const note = p.code
    ? `<p class="note">${p.noApp ? `<b>Don’t have ${APP_NAME} yet?</b> ` : ""}Get the ${APP_NAME} app from the host, then tap <b>Jump in</b> and enter the code above.</p>`
    : `<p class="note">Ask the host for a fresh invite link.</p>`;
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>${e(p.ogTitle)}</title>
<meta name="description" content="${e(p.ogDescription)}">
<meta name="robots" content="noindex">
<meta name="theme-color" content="#0b0d14">
<meta property="og:type" content="website">
<meta property="og:site_name" content="${APP_NAME}">
<meta property="og:title" content="${e(p.ogTitle)}">
<meta property="og:description" content="${e(p.ogDescription)}">
<meta property="og:url" content="${e(p.url)}">
<meta name="twitter:card" content="summary">
<meta name="twitter:title" content="${e(p.ogTitle)}">
<meta name="twitter:description" content="${e(p.ogDescription)}">
<style>${STYLE}</style>
</head>
<body>
<main>
<div class="brand"><span class="logo" aria-hidden="true">▶</span>${APP_NAME}</div>
<h1>${e(p.heading)}</h1>
<p>${p.subtitle}</p>
${code}
${open}
${note}
</main>
</body>
</html>`;
}

const HTML_HEADERS = {
  "content-type": "text/html; charset=utf-8",
  "content-security-policy":
    "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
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
  const req = new URL(c.req.url);
  const code = c.req.param("code").trim().toUpperCase();
  const url = `${req.origin}/j/${encodeURIComponent(code)}`;
  const notFound = (heading: string, subtitle: string) =>
    new Response(
      renderPage({ heading, subtitle: escapeHtml(subtitle), ogTitle: `${APP_NAME}: ${heading}`, ogDescription: subtitle, url }),
      { status: 404, headers: { ...HTML_HEADERS, "cache-control": "public, max-age=30" } },
    );

  if (!CODE.test(code)) return notFound("This invite link isn’t valid", "Check the link, or ask the host to send it again.");
  const row = await c.env.DB.prepare(
    `SELECT p.title AS title, p.ended_at AS endedAt, u.name AS hostName
     FROM party p LEFT JOIN user u ON u.id = p.host_user_id WHERE p.id = ?`,
  )
    .bind(code)
    .first<{ title: string; endedAt: number | null; hostName: string | null }>();
  if (!row) return notFound("We couldn’t find that party", "The code may be mistyped, or the party is gone.");
  if (row.endedAt != null) return notFound("This watch party has ended", "The host wrapped it up. Ask them to start a new one.");

  const host = row.hostName?.trim() || "A friend";
  const heading = `Join ${possessive(host)} watch party`;
  const title = row.title.trim() || "Watch party";
  const isAndroid = /android/i.test(c.req.header("user-agent") ?? "");
  const noApp = req.searchParams.has("noapp");
  const page = renderPage({
    heading,
    subtitle: `<span class="title">${escapeHtml(title)}</span>`,
    ogTitle: `${heading}: ${title}`,
    ogDescription: `Watch “${title}” together in sync on ${APP_NAME}. Room code ${code}.`,
    url,
    code,
    // Chrome on Android opens the app, or comes back here with ?noapp when it's missing.
    openHref: isAndroid && !noApp ? androidIntentUrl(new URL(url), `${url}?noapp=1`) : undefined,
    noApp,
  });
  return new Response(page, { headers: { ...HTML_HEADERS, "cache-control": "public, max-age=60" } });
});
