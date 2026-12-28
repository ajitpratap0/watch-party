import { createExecutionContext, waitOnExecutionContext } from "cloudflare:test";
import { env, exports } from "cloudflare:workers";
import { beforeAll, describe, expect, it } from "vitest";
import worker from "../src/index";
import type { Env } from "../src/env";
import { androidIntentUrl, appleAppSiteAssociation, assetLinks, certFingerprints, escapeHtml } from "../src/links";

const BASE = "https://watch-party.example";
const get = (path: string, headers: Record<string, string> = {}) => exports.default.fetch(`${BASE}${path}`, { headers });
const ANDROID_UA = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 Chrome/131 Mobile Safari/537.36";
const CERT = Array(32).fill("AB").join(":");
const BETA_BASE = "https://beta.watch-party.example";
const BETA_CERT = Array(32).fill("CD").join(":");

async function getBeta(path: string, overrides: Partial<Env> = {}, userAgent = ANDROID_UA) {
  const ctx = createExecutionContext();
  const res = await worker.fetch(
    new Request(`${BETA_BASE}${path}`, { headers: { "user-agent": userAgent } }),
    // Deliberately leave the production cert and iOS team configured too.
    { ...env, WP_ANDROID_BETA: "true", ...overrides },
    ctx,
  );
  await waitOnExecutionContext(ctx);
  return res;
}

describe("Android beta link isolation", () => {
  it("associates only the beta package and its own configured signers", async () => {
    const next = "ef".repeat(32);
    const res = await getBeta("/.well-known/assetlinks.json", {
      ANDROID_BETA_CERT_SHA256: `${BETA_CERT}, malformed, ${next}`,
    });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual([{
      relation: ["delegate_permission/common.handle_all_urls"],
      target: {
        namespace: "android_app",
        package_name: "app.watchparty.watch_party.beta",
        sha256_cert_fingerprints: [BETA_CERT, Array(32).fill("EF").join(":")],
      },
    }]);
  });

  it("never falls back to production certs or iOS when beta certs are absent or invalid", async () => {
    for (const cert of [undefined, "", "invalid"]) {
      const res = await getBeta("/.well-known/assetlinks.json", { ANDROID_BETA_CERT_SHA256: cert });
      expect(await res.json()).toEqual([]);
    }
    const apple = await getBeta("/.well-known/apple-app-site-association");
    expect(await apple.json()).toEqual({ applinks: { apps: [], details: [] } });
  });

  it("does not treat an invalid channel as production or as a package name", async () => {
    const invalid = { WP_ANDROID_BETA: "com.example.other", ANDROID_BETA_CERT_SHA256: BETA_CERT };
    expect(await (await getBeta("/.well-known/assetlinks.json", invalid)).json()).toEqual([]);
    expect(await (await getBeta("/.well-known/apple-app-site-association", invalid)).json()).toEqual({
      applinks: { apps: [], details: [] },
    });
    const invite = await getBeta("/j/ABCDEFGH", invalid);
    expect(invite.status).toBe(503);
    expect(await invite.text()).not.toContain("intent://");
  });
});

describe("assetlinks.json", () => {
  it("serves the Digital Asset Links statement for the Android app", async () => {
    const res = await get("/.well-known/assetlinks.json");
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("application/json");
    expect(res.headers.get("cache-control")).toMatch(/max-age=\d+/);
    // The malformed second entry in the test var is dropped; hex is normalised to AA:BB form.
    expect(await res.json()).toEqual([
      {
        relation: ["delegate_permission/common.handle_all_urls"],
        target: { namespace: "android_app", package_name: "app.watchparty.watch_party", sha256_cert_fingerprints: [CERT] },
      },
    ]);
  });

  it("keeps both the previous and replacement Android signers on the same app during rotation", async () => {
    const previous = Array(32).fill("FE").join(":");
    const ctx = createExecutionContext();
    const res = await worker.fetch(
      new Request(`${BASE}/.well-known/assetlinks.json`),
      { ...env, ANDROID_CERT_SHA256: `${previous},${CERT.toLowerCase()}` },
      ctx,
    );
    await waitOnExecutionContext(ctx);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("application/json");
    expect(await res.json()).toEqual([
      {
        relation: ["delegate_permission/common.handle_all_urls"],
        target: {
          namespace: "android_app",
          package_name: "app.watchparty.watch_party",
          sha256_cert_fingerprints: [previous, CERT],
        },
      },
    ]);
  });

  it("is a valid empty list when no cert is configured", () => {
    expect(assetLinks({})).toEqual([]);
    expect(assetLinks({ ANDROID_CERT_SHA256: "" })).toEqual([]);
    expect(assetLinks({ ANDROID_CERT_SHA256: " , junk" })).toEqual([]);
  });

  it("accepts several certs, with or without colons", () => {
    const hex = "0123456789abcdef".repeat(4);
    expect(certFingerprints(`${CERT}, ${hex}`)).toEqual([CERT, hex.toUpperCase().match(/../g)!.join(":")]);
  });
});

describe("apple-app-site-association", () => {
  it("serves applinks for /j/* as JSON", async () => {
    const res = await get("/.well-known/apple-app-site-association");
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("application/json");
    const body = await res.json<any>();
    expect(body.applinks.details).toEqual([
      {
        appIDs: ["ABCDE12345.app.watchparty.watchParty"],
        components: [{ "/": "/j/*", comment: "Party invites" }],
        appID: "ABCDE12345.app.watchparty.watchParty",
        paths: ["/j/*"],
      },
    ]);
  });

  it("lists no apps without a valid team id", () => {
    expect(appleAppSiteAssociation({})).toEqual({ applinks: { apps: [], details: [] } });
    expect(appleAppSiteAssociation({ APPLE_TEAM_ID: "nope" }).applinks.details).toEqual([]);
  });
});

describe("/j/:code landing page", () => {
  beforeAll(async () => {
    const now = Date.now();
    await env.DB.batch([
      env.DB.prepare("INSERT OR REPLACE INTO user (id, name, image, provider, created_at, updated_at) VALUES (?, ?, NULL, 'google.com', ?, ?)").bind(
        "host1",
        `Asha <script>alert("x")</script>`,
        now,
        now,
      ),
      env.DB.prepare("INSERT OR REPLACE INTO user (id, name, image, provider, created_at, updated_at) VALUES ('host2', 'James', NULL, 'anonymous', ?, ?)").bind(now, now),
      env.DB.prepare("INSERT OR REPLACE INTO party (id, host_user_id, title, created_at, ended_at) VALUES (?, ?, ?, ?, NULL)").bind(
        "ABCDEFGH",
        "host1",
        `Movie "night" & <b>chill</b> 'n' stuff`,
        now,
      ),
      env.DB.prepare("INSERT OR REPLACE INTO party (id, host_user_id, title, created_at, ended_at) VALUES ('K7Q2MXAB', 'host2', 'Cricket', ?, NULL)").bind(now),
      env.DB.prepare("INSERT OR REPLACE INTO party (id, host_user_id, title, created_at, ended_at) VALUES ('ZZZZ2222', 'host2', 'Old', ?, ?)").bind(now, now),
    ]);
  });

  it("opens only the beta package and falls back to the canonical beta origin", async () => {
    const res = await getBeta("/j/abcdefgh/?package=com.example.other");
    expect(res.status).toBe(200);
    const html = await res.text();
    const head = html.slice(0, html.indexOf("</head>"));
    expect(head).toContain('<meta property="og:site_name" content="SyncRoom Beta">');
    expect(head).toContain("<title>SyncRoom Beta watch party invite</title>");
    expect(head).toContain('content="Open SyncRoom Beta to join a watch party."');
    expect(head).not.toContain("ABCDEFGH");
    expect(html).not.toMatch(/Asha|Movie|com\.example\.other|package=app\.watchparty\.watch_party;/);
    expect(html).toContain(
      'href="intent://beta.watch-party.example/j/ABCDEFGH#Intent;scheme=https;package=app.watchparty.watch_party.beta;' +
      `S.browser_fallback_url=${encodeURIComponent(`${BETA_BASE}/j/ABCDEFGH?noapp=1`)};end">Open in SyncRoom Beta</a>`,
    );
  });

  it("keeps manual, non-Android and unavailable invite pages in the beta channel", async () => {
    const fallback = await (await getBeta("/j/ABCDEFGH?noapp=1")).text();
    expect(fallback).toContain("Don’t have SyncRoom Beta yet?");
    expect(fallback).toContain("Get the SyncRoom Beta app");
    expect(fallback).toContain("Join with code");
    expect(fallback).not.toContain("intent://");
    const other = await (await getBeta("/j/ABCDEFGH", {}, "iPhone")).text();
    expect(other).toContain("Get the SyncRoom Beta app");
    expect(other).not.toContain("intent://");
    const ended = await getBeta("/j/ZZZZ2222");
    expect(ended.status).toBe(404);
    const html = await ended.text();
    expect(html).toContain("<title>SyncRoom Beta: This watch party has ended</title>");
    expect(html).not.toContain("intent://");
  });

  it("renders a generic private invite with an operational manual code", async () => {
    const res = await get("/j/abcdefgh");
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("text/html; charset=utf-8");
    expect(res.headers.get("cache-control")).toBe("no-store");
    expect(res.headers.get("referrer-policy")).toBe("no-referrer");
    expect(res.headers.get("content-security-policy")).toContain("default-src 'none'");
    const html = await res.text();
    expect(html).not.toContain("<script");
    expect(html).not.toContain("<b>chill");
    expect(html).not.toContain("Asha");
    expect(html).not.toContain("Movie");
    expect(html).not.toContain("chill");
    expect(html).toContain("Join a watch party");
    const head = html.slice(0, html.indexOf("</head>"));
    expect(head).toContain('<title>SyncRoom watch party invite</title>');
    expect(head).toContain('<meta property="og:title" content="SyncRoom watch party invite">');
    expect(head).toContain('<meta property="og:description" content="Open SyncRoom to join a watch party.">');
    expect(head).toContain('<meta name="twitter:title" content="SyncRoom watch party invite">');
    expect(head).toContain('<meta name="twitter:description" content="Open SyncRoom to join a watch party.">');
    expect(head).not.toContain("ABCDEFGH");
    expect(head).not.toContain(`${BASE}/j/`);
    expect(html).toContain('<div class="code" aria-label="Room code">ABCDEFGH</div>');
    expect(html).toContain("enter the code above");
    expect(html).toContain("Join with code");
  });

  it("offers an Android intent link with a browser fallback", async () => {
    const html = await (await get("/j/K7Q2MXAB", { "user-agent": ANDROID_UA })).text();
    expect(html).toContain("Join a watch party");
    expect(html).not.toContain("James");
    expect(html).not.toContain("Cricket");
    const href = escapeHtml(androidIntentUrl(new URL(`${BASE}/j/K7Q2MXAB`), `${BASE}/j/K7Q2MXAB?noapp=1`));
    expect(html).toContain(`href="${href}"`);
    expect(href).toContain("intent://watch-party.example/j/K7Q2MXAB#Intent;scheme=https;package=app.watchparty.watch_party;");
    expect(href).toContain(`S.browser_fallback_url=${encodeURIComponent(`${BASE}/j/K7Q2MXAB?noapp=1`)};end`);
  });

  it("accepts one trailing slash and keeps the canonical Android fallback", async () => {
    const res = await get("/j/K7Q2MXAB/", { "user-agent": ANDROID_UA });
    expect(res.status).toBe(200);
    const html = await res.text();
    expect(html.slice(0, html.indexOf("</head>"))).not.toContain("K7Q2MXAB");
    expect(html).toContain(`href="${escapeHtml(androidIntentUrl(new URL(`${BASE}/j/K7Q2MXAB`), `${BASE}/j/K7Q2MXAB?noapp=1`))}"`);
    const fallback = await get("/j/K7Q2MXAB/?noapp=1", { "user-agent": ANDROID_UA });
    expect(fallback.status).toBe(200);
    const fallbackHtml = await fallback.text();
    expect(fallbackHtml).not.toContain("intent://");
    expect(fallbackHtml).toContain("Don’t have SyncRoom yet?");
    expect(fallbackHtml).toContain("Join with code");
    expect((await get("/j/K7Q2MXAB//")).status).toBe(404);
  });

  it("shows the get-the-app note instead of the button after the fallback", async () => {
    const html = await (await get("/j/K7Q2MXAB?noapp=1", { "user-agent": ANDROID_UA })).text();
    expect(html).not.toContain("intent://");
    expect(html).toContain("Don’t have SyncRoom yet?");
  });

  it("has no intent button off Android", async () => {
    const html = await (await get("/j/K7Q2MXAB", { "user-agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)" })).text();
    expect(html).not.toContain("intent://");
    expect(html).toContain("K7Q2MXAB");
  });

  it("is a friendly 404 for unknown, ended and malformed codes", async () => {
    for (const [path, text] of [
      ["/j/ZZZZZZZZ", "couldn’t find that party"],
      ["/j/ZZZZ2222", "has ended"],
      ["/j/not-a-code", "isn’t valid"],
      [`/j/${encodeURIComponent('<img src=x onerror=alert(1)>')}`, "isn’t valid"],
    ]) {
      const res = await get(path);
      expect(res.status, path).toBe(404);
      expect(res.headers.get("content-type")).toBe("text/html; charset=utf-8");
      expect(res.headers.get("cache-control")).toBe("no-store");
      expect(res.headers.get("referrer-policy")).toBe("no-referrer");
      const html = await res.text();
      expect(html).toContain(text);
      const head = html.slice(0, html.indexOf("</head>"));
      expect(head).not.toContain(`${BASE}/j/`);
      expect(head).not.toContain("ZZZZ");
      expect(html).not.toContain("<img");
      expect(html).not.toContain("intent://");
    }
  });
});
