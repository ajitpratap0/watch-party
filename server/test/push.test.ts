import { createExecutionContext, waitOnExecutionContext } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { decodeJwt, importSPKI, jwtVerify } from "jose";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import {
  buildMessage,
  FCM_SCOPE,
  getAccessToken,
  isDeadToken,
  MAX_SENDS_PER_PUSH,
  parseServiceAccount,
  pushToUsers,
  resetFcmState,
  type Fetch,
  type ServiceAccount,
} from "../src/fcm";
import worker from "../src/index";
import { MAX_DEVICES_PER_USER, MAX_INVITES_PER_WINDOW, notifyFriendsOfStart, pushDeps } from "../src/push";
import { emulatorToken, join } from "./helpers";

const BASE = "http://localhost";

// ---------------------------------------------------------------- fixtures

const pem = (label: string, der: ArrayBuffer) =>
  `-----BEGIN ${label}-----\n${btoa(String.fromCharCode(...new Uint8Array(der)))
    .match(/.{1,64}/g)!
    .join("\n")}\n-----END ${label}-----\n`;

let sa: ServiceAccount;
let saJson: string;
let publicPem: string;

beforeAll(async () => {
  const keys = (await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"],
  )) as CryptoKeyPair;
  sa = {
    project_id: "push-test",
    client_email: "fcm@push-test.iam.gserviceaccount.com",
    private_key: pem("PRIVATE KEY", (await crypto.subtle.exportKey("pkcs8", keys.privateKey)) as ArrayBuffer),
  };
  publicPem = pem("PUBLIC KEY", (await crypto.subtle.exportKey("spki", keys.publicKey)) as ArrayBuffer);
  saJson = JSON.stringify({ type: "service_account", ...sa });
});

interface Sent {
  token: string;
  auth: string | null;
  message: ReturnType<typeof buildMessage>["message"];
}

// Lock-screen copy is generic. Only routing and grouping metadata carry the code.
function expectPrivateAlert({ message }: Sent, code: string, type: "invite" | "party_started") {
  const title = type === "invite" ? "You’re invited to a watch party" : "A watch party has started";
  expect(message.notification).toEqual({ title, body: "Open SyncRoom to join." });
  expect(message.data).toEqual({ type, partyId: code, url: `${BASE}/j/${code}` });
  // Platform overrides must not reintroduce display text.
  expect(message.android.notification).toEqual({ channel_id: "party_invites", tag: `party-${code}` });
  expect(message.android.collapse_key).toBe(`party-${code}`);
  expect(message.apns).toEqual({ headers: { "apns-collapse-id": `party-${code}` } });
}

/** Stands in for oauth2.googleapis.com and fcm.googleapis.com. */
function fakeGoogle(expiresIn = 3600) {
  const oauth: string[] = [];
  const sent: Sent[] = [];
  let n = 0;
  const fetcher: Fetch = async (input, init) => {
    const url = String(input);
    const json = (x: unknown, status = 200) => new Response(JSON.stringify(x), { status, headers: { "content-type": "application/json" } });
    if (url === "https://oauth2.googleapis.com/token") {
      const form = new URLSearchParams(String(init?.body));
      expect(form.get("grant_type")).toBe("urn:ietf:params:oauth:grant-type:jwt-bearer");
      oauth.push(form.get("assertion")!);
      return json({ access_token: `access-${++n}`, expires_in: expiresIn, token_type: "Bearer" });
    }
    expect(url).toBe(`https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`);
    const body = JSON.parse(String(init?.body));
    const token: string = body.message.token;
    sent.push({ token, auth: new Headers(init?.headers).get("authorization"), message: body.message });
    if (token.startsWith("dead")) {
      return json(
        {
          error: {
            code: 404,
            status: "NOT_FOUND",
            message: "Requested entity was not found.",
            details: [{ "@type": "type.googleapis.com/google.firebase.fcm.v1.FcmError", errorCode: "UNREGISTERED" }],
          },
        },
        404,
      );
    }
    if (token.startsWith("bad")) {
      return json(
        {
          error: {
            code: 400,
            status: "INVALID_ARGUMENT",
            message: "The registration token is not a valid FCM registration token",
            details: [{ "@type": "type.googleapis.com/google.firebase.fcm.v1.FcmError", errorCode: "INVALID_ARGUMENT" }],
          },
        },
        400,
      );
    }
    if (token.startsWith("flaky")) return json({ error: { code: 503, status: "UNAVAILABLE", message: "try later" } }, 503);
    return json({ name: `projects/${sa.project_id}/messages/${sent.length}` });
  };
  return { oauth, sent, fetcher };
}

/** Call the Worker with extra env (the FCM secret, flags) and wait for waitUntil work. */
async function call(path: string, token: string | undefined, init: RequestInit = {}, extraEnv: Record<string, string> = {}) {
  const ctx = createExecutionContext();
  const res = await worker.fetch(
    new Request(`${BASE}${path}`, {
      ...init,
      headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), "content-type": "application/json" },
    }),
    { ...env, ...extraEnv } as any,
    ctx,
  );
  await waitOnExecutionContext(ctx);
  return res;
}

const withFcm = (extra: Record<string, string> = {}) => ({ FCM_SERVICE_ACCOUNT: saJson, ...extra });

function invalidPushConfigurations(): Array<string | undefined> {
  return [
    undefined, "", " ", "{not json", "null", "[]", "{}",
    ...["project_id", "client_email", "private_key"].flatMap((field) =>
      ["", " ", 42].map((value) => JSON.stringify({ ...sa, [field]: value })),
    ),
    ...["not a signing key", publicPem, "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----"].map((private_key) =>
      JSON.stringify({ ...sa, private_key }),
    ),
  ];
}
const put = (token: string, body: unknown) => call("/api/devices", token, { method: "PUT", body: JSON.stringify(body) });
const device = (name: string) => `${name}-${"x".repeat(40)}`;

async function tokensOf(userId: string): Promise<string[]> {
  const rows = await env.DB.prepare("SELECT token FROM device_token WHERE user_id = ? ORDER BY token").bind(userId).all<{ token: string }>();
  return rows.results.map((r) => r.token);
}

async function befriend(a: string, b: string) {
  const [x, y] = a < b ? [a, b] : [b, a];
  await env.DB.prepare(
    "INSERT INTO friendship (user_a, user_b, status, requested_by, created_at, accepted_at) VALUES (?, ?, 'accepted', ?, 0, 0)",
  )
    .bind(x, y, x)
    .run();
}

async function newParty(token: string, extraEnv: Record<string, string> = {}, title = "Dune") {
  const res = await call("/api/parties", token, { method: "POST", body: JSON.stringify({ title }) }, extraEnv);
  expect(res.status).toBe(201);
  return (await res.json<{ id: string }>()).id;
}

const invite = (code: string, token: string, userIds: unknown, extraEnv: Record<string, string> = withFcm()) =>
  call(`/api/parties/${code}/invite`, token, { method: "POST", body: JSON.stringify({ userIds }) }, extraEnv);

let google: ReturnType<typeof fakeGoogle>;
const alice = emulatorToken("alice", { name: "Alice", firebase: { sign_in_provider: "google.com" } });
const bob = emulatorToken("bob", { name: "Bob", firebase: { sign_in_provider: "google.com" } });
const carol = emulatorToken("carol", { name: "Carol", firebase: { sign_in_provider: "google.com" } });
const dave = emulatorToken("dave", { name: "Dave", firebase: { sign_in_provider: "google.com" } });

beforeEach(async () => {
  resetFcmState();
  google = fakeGoogle();
  pushDeps.fetch = google.fetcher;
  await env.DB.batch(
    ["device_token", "invite_log", "push_throttle", "friendship", "presence"].map((t) => env.DB.prepare(`DELETE FROM ${t}`)),
  );
  for (const t of [alice, bob, carol, dave]) await call("/api/me", t);
});

afterEach(() => vi.restoreAllMocks());

// ---------------------------------------------------------------- devices

describe("device routes", () => {
  it("require auth and a plausible token", async () => {
    expect((await put("", { token: device("a") })).status).toBe(401);
    expect((await call(`/api/devices/${device("a")}`, undefined, { method: "DELETE" })).status).toBe(401);
    expect((await put(alice, { token: "short" })).status).toBe(400);
    expect((await put(alice, {})).status).toBe(400);
    expect((await put(alice, { token: "has spaces in it, not a token" })).status).toBe(400);
  });

  it("registers, refreshes and moves a token to whoever signed in last", async () => {
    expect((await put(alice, { token: device("phone"), platform: "android" })).status).toBe(200);
    expect((await put(alice, { token: device("phone"), platform: "android" })).status).toBe(200);
    expect(await tokensOf("alice")).toEqual([device("phone")]);
    const row = await env.DB.prepare("SELECT platform FROM device_token WHERE token = ?").bind(device("phone")).first();
    expect(row).toEqual({ platform: "android" });
    // Same device, different account.
    expect((await put(bob, { token: device("phone"), platform: "weird" })).status).toBe(200);
    expect(await tokensOf("alice")).toEqual([]);
    expect(await tokensOf("bob")).toEqual([device("phone")]);
    expect(await env.DB.prepare("SELECT platform FROM device_token").first()).toEqual({ platform: "other" });
  });

  it(`keeps at most ${MAX_DEVICES_PER_USER} tokens per user, dropping the oldest`, async () => {
    for (let i = 0; i < MAX_DEVICES_PER_USER + 2; i++) {
      expect((await put(alice, { token: device(`d${i}`), platform: "ios" })).status).toBe(200);
      await new Promise((r) => setTimeout(r, 3));
    }
    const kept = await tokensOf("alice");
    expect(kept).toHaveLength(MAX_DEVICES_PER_USER);
    expect(kept).not.toContain(device("d0"));
    expect(kept).not.toContain(device("d1"));
    expect(kept).toContain(device(`d${MAX_DEVICES_PER_USER + 1}`));
  });

  it("handles real FCM token characters (colons) in the path", async () => {
    const real = `fXk2:APA91b${"Hq-_".repeat(30)}`;
    expect((await put(alice, { token: real, platform: "android" })).status).toBe(200);
    expect((await call(`/api/devices/${encodeURIComponent(real)}`, alice, { method: "DELETE" })).status).toBe(204);
    expect(await tokensOf("alice")).toEqual([]);
  });

  it("deletes only the caller's own token", async () => {
    await put(alice, { token: device("phone"), platform: "android" });
    expect((await call(`/api/devices/${device("phone")}`, bob, { method: "DELETE" })).status).toBe(404);
    expect(await tokensOf("alice")).toEqual([device("phone")]);
    expect((await call(`/api/devices/${device("phone")}`, alice, { method: "DELETE" })).status).toBe(204);
    expect(await tokensOf("alice")).toEqual([]);
    expect((await call(`/api/devices/${device("phone")}`, alice, { method: "DELETE" })).status).toBe(404);
  });
});

// ---------------------------------------------------------------- invites

describe("POST /api/parties/:id/invite", () => {
  it("pushes to every device of an accepted friend", async () => {
    await befriend("alice", "bob");
    await put(bob, { token: device("bob-phone"), platform: "android" });
    await put(bob, { token: device("bob-tablet"), platform: "android" });
    const code = await newParty(alice);
    const res = await invite(code, alice, ["bob"]);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ invited: 1 });
    expect(google.oauth).toHaveLength(1); // one access token for both sends
    expect(google.sent.map((s) => s.token).sort()).toEqual([device("bob-phone"), device("bob-tablet")]);
    const m = google.sent[0];
    expect(m.auth).toBe("Bearer access-1");
    expect(m.message.android.priority).toBe("high");
    for (const sent of google.sent) expectPrivateAlert(sent, code, "invite");
  });

  it("validates the body", async () => {
    const code = await newParty(alice);
    expect((await invite(code, alice, [])).status).toBe(400);
    expect((await invite(code, alice, "bob")).status).toBe(400);
    expect((await invite(code, alice, ["bad id!"])).status).toBe(400);
    expect((await invite(code, alice, Array.from({ length: 21 }, (_, i) => `u${i}`))).status).toBe(400);
    expect((await call(`/api/parties/${code}/invite`, undefined, { method: "POST", body: "{}" })).status).toBe(401);
  });

  it("rejects non-friends and pending requests without sending anything", async () => {
    await befriend("alice", "bob");
    await env.DB.prepare(
      "INSERT INTO friendship (user_a, user_b, status, requested_by, created_at) VALUES ('alice', 'carol', 'pending', 'alice', 0)",
    ).run();
    await put(bob, { token: device("bob-phone") });
    await put(carol, { token: device("carol-phone") });
    const code = await newParty(alice);
    const res = await invite(code, alice, ["bob", "carol", "dave"]);
    expect(res.status).toBe(403);
    expect(await res.json()).toEqual({ error: "not_friends", userIds: ["carol", "dave"] });
    expect((await invite(code, alice, ["alice"])).status).toBe(403);
    expect(google.sent).toHaveLength(0);
  });

  it("rejects unknown and ended parties", async () => {
    await befriend("alice", "bob");
    expect((await invite("ZZZZZZZZ", alice, ["bob"])).status).toBe(404);
    const code = await newParty(alice);
    await env.DB.prepare("UPDATE party SET ended_at = ? WHERE id = ?").bind(Date.now(), code).run();
    const res = await invite(code, alice, ["bob"]);
    expect(res.status).toBe(410);
    expect(await res.json()).toEqual({ error: "party_ended" });
  });

  it("requires current room membership even when a friend's presence is stale", async () => {
    await befriend("bob", "carol");
    await put(carol, { token: device("carol-phone") });
    const code = await newParty(alice);
    // A delayed presence update can outlive the last connection.
    await env.DB.prepare(
      "INSERT INTO presence (user_id, party_id, since, last_seen_at) VALUES ('bob', ?, 1, 1)",
    ).bind(code).run();
    const res = await invite(code, bob, ["carol"]);
    expect(res.status).toBe(403);
    expect(await res.json()).toEqual({ error: "not_in_party" });
    expect(google.sent).toHaveLength(0);
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM invite_log WHERE sender_id = 'bob'").first("n")).toBe(0);
  });

  it("allows members (not just the host) and rejects outsiders", async () => {
    await befriend("bob", "carol");
    await befriend("dave", "carol");
    await put(carol, { token: device("carol-phone") });
    const code = await newParty(alice);
    // Dave is a friend of Carol's but not in the party.
    const outsider = await invite(code, dave, ["carol"]);
    expect(outsider.status).toBe(403);
    expect(await outsider.json()).toEqual({ error: "not_in_party" });
    // Bob joins the room: now he may invite his friends.
    const b = await join(code, bob);
    await b.next("welcome");
    expect((await invite(code, bob, ["carol"])).status).toBe(200);
    expect(google.sent.map((s) => s.token)).toEqual([device("carol-phone")]);
    expectPrivateAlert(google.sent[0], code, "invite");
    b.ws.close();
  });

  it("reserves whole recipient batches across simultaneous invites in different rooms", async () => {
    await befriend("alice", "bob");
    await befriend("alice", "carol");
    await put(bob, { token: device("bob-phone") });
    await put(carol, { token: device("carol-phone") });
    const codes = [await newParty(alice), await newParty(alice)];
    // Leave three slots. Only one two-person request can fit, even with duplicates.
    const now = Date.now();
    await env.DB.batch(Array.from({ length: MAX_INVITES_PER_WINDOW - 3 }, () =>
      env.DB.prepare("INSERT INTO invite_log VALUES ('alice', 'bob', ?, ?)").bind(codes[0], now)));
    const results = await Promise.all(codes.map((code) => invite(code, alice, ["bob", "carol", "bob"])));
    expect(results.map((r) => r.status).sort()).toEqual([200, 429]);
    expect(await results.find((r) => r.status === 200)!.json()).toEqual({ invited: 2 });
    expect(await results.find((r) => r.status === 429)!.json()).toEqual({ error: "rate_limited" });
    expect(google.sent.map((s) => s.token).sort()).toEqual([device("bob-phone"), device("carol-phone")]);
    expect((await invite(codes[1], alice, ["carol"])).status).toBe(200);
    expect((await invite(codes[0], alice, ["bob"])).status).toBe(429);
    expect(google.sent).toHaveLength(3);
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM invite_log WHERE sender_id = 'alice'").first("n"))
      .toBe(MAX_INVITES_PER_WINDOW);
  });

  it(`rate-limits each sender to ${MAX_INVITES_PER_WINDOW} invites per window`, async () => {
    await befriend("alice", "bob");
    await befriend("alice", "carol");
    const code = await newParty(alice);
    for (let i = 0; i < MAX_INVITES_PER_WINDOW / 2; i++) {
      expect((await invite(code, alice, ["bob", "carol"])).status).toBe(200);
    }
    const limited = await invite(code, alice, ["bob"]);
    expect(limited.status).toBe(429);
    expect(await limited.json()).toEqual({ error: "rate_limited" });
    // Another sender has their own budget.
    await befriend("bob", "carol");
    expect((await invite(code, bob, ["carol"], withFcm())).status).toBe(403); // not in the party yet
    const b = await join(code, bob);
    await b.next("welcome");
    expect((await invite(code, bob, ["carol"])).status).toBe(200);
    b.ws.close();
    // Once the window has passed, Alice can invite again.
    await env.DB.prepare("UPDATE invite_log SET sent_at = sent_at - 11 * 60000 WHERE sender_id = 'alice'").run();
    expect((await invite(code, alice, ["bob"])).status).toBe(200);
  });

  it("rejects unavailable push configuration without consuming quota and permits a configured retry", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    await befriend("alice", "bob");
    await put(bob, { token: device("bob-phone") });
    const code = await newParty(alice);
    for (const invalid of invalidPushConfigurations()) {
      const res = await invite(code, alice, ["bob"], invalid === undefined ? {} : { FCM_SERVICE_ACCOUNT: invalid });
      expect(res.status).toBe(503);
      expect(await res.json()).toEqual({ error: "push_unavailable" });
      expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM invite_log").first("n")).toBe(0);
    }
    expect(google.oauth).toHaveLength(0);
    expect(google.sent).toHaveLength(0);
    expect(await tokensOf("bob")).toEqual([device("bob-phone")]);
    expect(log.mock.calls).toEqual([["push notifications disabled: service account configuration unavailable"]]);
    const retry = await invite(code, alice, ["bob"]);
    expect(retry.status).toBe(200);
    expect(await retry.json()).toEqual({ invited: 1 });
    expect(google.sent).toHaveLength(1);
  });

  it("preserves validation and authorization errors when push is unavailable", async () => {
    const code = await newParty(alice);
    expect((await invite(code, "", ["bob"], {})).status).toBe(401);
    expect((await invite(code, alice, [], {})).status).toBe(400);
    expect((await invite("ZZZZZZZZ", alice, ["bob"], {})).status).toBe(404);
    expect((await invite(code, bob, ["alice"], {})).status).toBe(403);
    const res = await invite(code, alice, ["bob"], {});
    expect(res.status).toBe(403);
    expect(await res.json()).toMatchObject({ error: "not_friends" });
    await env.DB.prepare("UPDATE party SET ended_at = 1 WHERE id = ?").bind(code).run();
    expect((await invite(code, alice, ["bob"], {})).status).toBe(410);
  });
});

// ---------------------------------------------------------------- friend started a party

describe("friend started a party", () => {
  it("is off by default", async () => {
    await befriend("alice", "bob");
    await put(bob, { token: device("bob-phone") });
    await newParty(alice, withFcm());
    expect(google.sent).toHaveLength(0);
  });

  it("keeps creation available and the start interval free with unusable configuration, then permits a configured retry", async () => {
    await befriend("alice", "bob");
    await put(bob, { token: device("bob-phone") });
    const code = await newParty(alice, {
      FCM_SERVICE_ACCOUNT: JSON.stringify({ ...sa, private_key: "not a signing key" }),
      NOTIFY_FRIENDS_ON_START: "true",
    });
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM push_throttle").first("n")).toBe(0);
    for (const invalid of invalidPushConfigurations()) {
      const result = await notifyFriendsOfStart(
        { ...env, FCM_SERVICE_ACCOUNT: invalid, NOTIFY_FRIENDS_ON_START: "true" },
        { id: "alice" },
        { id: code, url: `${BASE}/j/${code}` },
        Date.now(),
        google.fetcher,
      );
      expect(result).toBe(0);
      expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM push_throttle").first("n")).toBe(0);
    }
    expect(google.oauth).toHaveLength(0);
    expect(google.sent).toHaveLength(0);
    await newParty(alice, withFcm({ NOTIFY_FRIENDS_ON_START: "true" }));
    expect(google.sent).toHaveLength(1);
  });

  it("notifies friends when enabled, at most once per host per 30 min", async () => {
    await befriend("alice", "bob");
    await befriend("alice", "carol");
    await put(bob, { token: device("bob-phone") });
    await put(carol, { token: device("carol-phone") });
    await put(dave, { token: device("dave-phone") }); // not a friend
    const on = withFcm({ NOTIFY_FRIENDS_ON_START: "true" });
    const code = await newParty(alice, on, "Arrival");
    expect(google.sent.map((s) => s.token).sort()).toEqual([device("bob-phone"), device("carol-phone")]);
    for (const sent of google.sent) expectPrivateAlert(sent, code, "party_started");
    await newParty(alice, on, "Arrival 2");
    expect(google.sent).toHaveLength(2); // throttled
    // After 30 minutes it may go out again.
    const host = { id: "alice" };
    const later = Date.now() + 31 * 60_000;
    const e = { ...env, ...on } as any;
    expect(await notifyFriendsOfStart(e, host, { id: code, url: "u" }, later, google.fetcher)).toBe(2);
    expect(await notifyFriendsOfStart(e, host, { id: code, url: "u" }, later + 1000, google.fetcher)).toBe(0);
  });
});

// ---------------------------------------------------------------- fcm.ts

describe("fcm", () => {
  it("parses the service account secret", () => {
    expect(parseServiceAccount(undefined)).toBeNull();
    expect(parseServiceAccount("")).toBeNull();
    expect(parseServiceAccount("{not json")).toBeNull();
    expect(parseServiceAccount(JSON.stringify({ project_id: "p" }))).toBeNull();
    expect(parseServiceAccount(saJson)).toMatchObject({ project_id: "push-test", client_email: sa.client_email });
  });

  it("signs an RS256 assertion for the FCM scope and caches the access token until 5 min before expiry", async () => {
    const now = Date.now();
    expect(await getAccessToken(sa, google.fetcher, now)).toBe("access-1");
    expect(await getAccessToken(sa, google.fetcher, now + 50 * 60_000)).toBe("access-1");
    expect(google.oauth).toHaveLength(1);
    // Inside the 5-minute margin: fetch a new one.
    expect(await getAccessToken(sa, google.fetcher, now + 56 * 60_000)).toBe("access-2");
    expect(google.oauth).toHaveLength(2);

    const assertion = google.oauth[0];
    const { payload, protectedHeader } = await jwtVerify(assertion, await importSPKI(publicPem, "RS256"), {
      issuer: sa.client_email,
      audience: "https://oauth2.googleapis.com/token",
      currentDate: new Date(now),
    });
    expect(protectedHeader.alg).toBe("RS256");
    expect(payload.scope).toBe(FCM_SCOPE);
    expect(payload.sub).toBe(sa.client_email);
    expect(payload.exp! - payload.iat!).toBe(3600);
  });

  it("shares one OAuth request between concurrent sends", async () => {
    await Promise.all([1, 2, 3].map(() => getAccessToken(sa, google.fetcher)));
    expect(google.oauth).toHaveLength(1);
  });

  it("does not cache a failed token request", async () => {
    let calls = 0;
    const failing: Fetch = async () => {
      calls++;
      return new Response("nope", { status: 400 });
    };
    await expect(getAccessToken(sa, failing)).rejects.toThrow(/oauth token request failed/);
    await expect(getAccessToken(sa, failing)).rejects.toThrow();
    expect(calls).toBe(2);
    expect(await getAccessToken(sa, google.fetcher)).toBe("access-1");
    expect(decodeJwt(google.oauth[0]).iss).toBe(sa.client_email);
  });

  it("keeps OAuth provider response text out of thrown errors", async () => {
    const failing: Fetch = async () => new Response("dummy-private-token-and-room-code", { status: 400 });
    await expect(getAccessToken(sa, failing)).rejects.toThrow(/^oauth token request failed: 400$/);
    const throwing: Fetch = async () => { throw new Error("dummy-private-token-and-room-code"); };
    await expect(getAccessToken(sa, throwing)).rejects.toThrow(/^oauth token request failed: request rejected$/);
    const malformed: Fetch = async () => new Response("dummy-private-token-and-room-code", { status: 200 });
    await expect(getAccessToken(sa, malformed)).rejects.toThrow(/^oauth token response invalid$/);
  });

  it("keeps provider response details and thrown payloads out of push logs", async () => {
    const err = vi.spyOn(console, "error").mockImplementation(() => {});
    await put(bob, { token: device("private-test") });
    const msg = { title: "t", body: "b", data: { type: "invite", partyId: "P", url: "u" } };
    const rejecting: Fetch = async (input, init) => {
      if (String(input).includes("oauth2.googleapis.com")) return google.fetcher(input, init);
      return new Response(JSON.stringify({ error: { status: "dummy-private-status", message: "dummy-private-token-and-room-code" } }), { status: 503 });
    };
    expect(await pushToUsers({ DB: env.DB, FCM_SERVICE_ACCOUNT: saJson }, ["bob"], msg, rejecting))
      .toEqual({ sent: 0, pruned: 0, failed: 1 });
    expect(err.mock.calls).toEqual([["fcm send failed", 503]]);
    err.mockClear();
    const throwing: Fetch = async () => { throw new Error("dummy-private-token-and-room-code"); };
    expect(await pushToUsers({ DB: env.DB, FCM_SERVICE_ACCOUNT: saJson }, ["bob"], msg, throwing))
      .toEqual({ sent: 0, pruned: 0, failed: 1 });
    expect(err.mock.calls).toEqual([["fcm send failed: request rejected"]]);
  });

  it("prunes tokens FCM reports as UNREGISTERED or invalid, keeps the rest", async () => {
    const err = vi.spyOn(console, "error").mockImplementation(() => {});
    const now = Date.now();
    await env.DB.batch(
      [device("ok"), device("dead"), device("bad"), device("flaky")].map((t, i) =>
        env.DB.prepare("INSERT INTO device_token (token, user_id, platform, updated_at) VALUES (?, 'bob', 'android', ?)").bind(t, now - i),
      ),
    );
    const out = await pushToUsers(
      { DB: env.DB, FCM_SERVICE_ACCOUNT: saJson },
      ["bob"],
      { title: "t", body: "b", data: { type: "invite", partyId: "P", url: "u" } },
      google.fetcher,
    );
    expect(out).toEqual({ sent: 1, pruned: 2, failed: 1 });
    expect(await tokensOf("bob")).toEqual([device("flaky"), device("ok")]);
    expect(err).toHaveBeenCalled();
  });

  it("caps sends per push, newest device of each user first", async () => {
    const now = Date.now();
    const users = Array.from({ length: 30 }, (_, i) => `cap${i}`);
    await env.DB.batch(
      users.map((u) => env.DB.prepare("INSERT OR IGNORE INTO user (id, name, provider, created_at, updated_at) VALUES (?, ?, 'anonymous', 0, 0)").bind(u, u)),
    );
    await env.DB.batch(
      users.flatMap((u) =>
        [0, 1].map((d) =>
          env.DB.prepare("INSERT INTO device_token (token, user_id, platform, updated_at) VALUES (?, ?, 'android', ?)").bind(
            device(`${u}-d${d}`),
            u,
            now - d,
          ),
        ),
      ),
    );
    const out = await pushToUsers({ DB: env.DB, FCM_SERVICE_ACCOUNT: saJson }, users, {
      title: "t",
      body: "b",
      data: { type: "invite", partyId: "P", url: "u" },
    }, google.fetcher);
    expect(out.sent).toBe(MAX_SENDS_PER_PUSH);
    // Every user's newest device got one before anyone's second device.
    for (const u of users) expect(google.sent.map((s) => s.token)).toContain(device(`${u}-d0`));
  });

  it("only treats token errors as dead tokens", () => {
    expect(isDeadToken(404, {})).toBe(true);
    expect(isDeadToken(400, { error: { status: "INVALID_ARGUMENT", message: "Invalid value at 'message.data'" } })).toBe(false);
    expect(
      isDeadToken(400, {
        error: { status: "INVALID_ARGUMENT", message: "bad", details: [{ fieldViolations: [{ field: "message.token" }] }] },
      }),
    ).toBe(true);
    expect(isDeadToken(403, { error: { status: "PERMISSION_DENIED", details: [{ errorCode: "SENDER_ID_MISMATCH" }] } })).toBe(false);
    expect(isDeadToken(500, {})).toBe(false);
  });

  it("builds the FCM v1 message", () => {
    const m = buildMessage("tok", { title: "T", body: "B", data: { type: "invite", partyId: "P", url: "U" }, collapseKey: "party-P" });
    expect(m.message).toMatchObject({
      token: "tok",
      notification: { title: "T", body: "B" },
      data: { type: "invite", partyId: "P", url: "U" },
      android: { priority: "high", collapse_key: "party-P", notification: { channel_id: "party_invites", tag: "party-P" } },
      apns: { headers: { "apns-collapse-id": "party-P" } },
    });
  });
});
