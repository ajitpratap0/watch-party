import { env, exports } from "cloudflare:workers";
import { beforeAll, describe, expect, it } from "vitest";
import { androidIntentUrl, appleAppSiteAssociation, assetLinks, certFingerprints, escapeHtml } from "../src/links";

const BASE = "https://watch-party.example";
const get = (path: string, headers: Record<string, string> = {}) => exports.default.fetch(`${BASE}${path}`, { headers });
const ANDROID_UA = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 Chrome/131 Mobile Safari/537.36";
const CERT = Array(32).fill("AB").join(":");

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

  it("renders the invite with Open Graph tags, escaping everything", async () => {
    const res = await get("/j/abcdefgh");
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type")).toBe("text/html; charset=utf-8");
    expect(res.headers.get("cache-control")).toBe("public, max-age=60");
    expect(res.headers.get("content-security-policy")).toContain("default-src 'none'");
    const html = await res.text();
    expect(html).not.toContain("<script");
    expect(html).not.toContain("<b>chill");
    expect(html).toContain("Join Asha &lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;’s watch party");
    expect(html).toContain("Movie &quot;night&quot; &amp; &lt;b&gt;chill&lt;/b&gt; &#39;n&#39; stuff");
    expect(html).toMatch(/<meta property="og:title" content="Join Asha &lt;script&gt;[^"]*’s watch party: Movie &quot;night&quot;[^"]*">/);
    expect(html).toContain('<meta property="og:description"');
    expect(html).toContain(`<meta property="og:url" content="${BASE}/j/ABCDEFGH">`);
    expect(html).toContain("ABCDEFGH");
  });

  it("offers an Android intent link with a browser fallback", async () => {
    const html = await (await get("/j/K7Q2MXAB", { "user-agent": ANDROID_UA })).text();
    expect(html).toContain("Join James’ watch party");
    const href = escapeHtml(androidIntentUrl(new URL(`${BASE}/j/K7Q2MXAB`), `${BASE}/j/K7Q2MXAB?noapp=1`));
    expect(html).toContain(`href="${href}"`);
    expect(href).toContain("intent://watch-party.example/j/K7Q2MXAB#Intent;scheme=https;package=app.watchparty.watch_party;");
    expect(href).toContain(`S.browser_fallback_url=${encodeURIComponent(`${BASE}/j/K7Q2MXAB?noapp=1`)};end`);
  });

  it("accepts one trailing slash and keeps the canonical Android fallback", async () => {
    const res = await get("/j/K7Q2MXAB/", { "user-agent": ANDROID_UA });
    expect(res.status).toBe(200);
    const html = await res.text();
    expect(html).toContain(`<meta property="og:url" content="${BASE}/j/K7Q2MXAB">`);
    expect(html).toContain(`href="${escapeHtml(androidIntentUrl(new URL(`${BASE}/j/K7Q2MXAB`), `${BASE}/j/K7Q2MXAB?noapp=1`))}"`);
    const fallback = await get("/j/K7Q2MXAB/?noapp=1", { "user-agent": ANDROID_UA });
    expect(fallback.status).toBe(200);
    const fallbackHtml = await fallback.text();
    expect(fallbackHtml).not.toContain("intent://");
    expect(fallbackHtml).toContain("Don’t have SyncRoom yet?");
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
      expect(res.headers.get("cache-control")).toBe("public, max-age=30");
      const html = await res.text();
      expect(html).toContain(text);
      expect(html).not.toContain("<img");
      expect(html).not.toContain("intent://");
    }
  });
});
