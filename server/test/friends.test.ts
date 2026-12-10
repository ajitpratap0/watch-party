import { env, exports } from "cloudflare:workers";
import { beforeEach, describe, expect, it } from "vitest";
import { ensureFriendCode, MAX_FRIENDS, normalizeFriendCode } from "../src/friends";
import { presenceJoin, presenceLeave } from "../src/presence";

const BASE = "http://localhost";
const PROJECT = "demo-watch-party";

function emulatorToken(uid: string, claims: Record<string, unknown> = {}) {
  const now = Math.floor(Date.now() / 1000);
  const enc = (o: unknown) => btoa(JSON.stringify(o)).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
  return `${enc({ alg: "none", typ: "JWT" })}.${enc({
    iss: `https://securetoken.google.com/${PROJECT}`,
    aud: PROJECT,
    sub: uid,
    user_id: uid,
    auth_time: now,
    iat: now,
    exp: now + 3600,
    firebase: { sign_in_provider: "anonymous", identities: {} },
    ...claims,
  })}.`;
}

const api = (path: string, token?: string, init: RequestInit = {}) =>
  exports.default.fetch(`${BASE}${path}`, {
    ...init,
    headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), "content-type": "application/json", ...(init.headers ?? {}) },
  });

const post = (path: string, token: string, body?: unknown) =>
  api(path, token, { method: "POST", body: body === undefined ? undefined : JSON.stringify(body) });

interface FriendsList {
  code: string;
  friends: Array<{ id: string; name: string; presence: any }>;
  incoming: Array<{ id: string; name: string; createdAt: number }>;
  outgoing: Array<{ id: string; name: string; createdAt: number }>;
}

async function list(token: string): Promise<FriendsList> {
  const res = await api("/api/friends", token);
  expect(res.status).toBe(200);
  return res.json();
}

async function codeOf(token: string): Promise<string> {
  const res = await api("/api/me", token);
  expect(res.status).toBe(200);
  return (await res.json<{ friendCode: string }>()).friendCode;
}

async function befriend(from: string, fromId: string, to: string) {
  expect((await post("/api/friends", from, { code: await codeOf(to) })).status).toBe(201);
  expect((await post(`/api/friends/${fromId}/accept`, to)).status).toBe(200);
}

async function eventually(check: () => Promise<boolean>) {
  for (let i = 0; i < 100; i++) {
    if (await check()) return;
    await new Promise((r) => setTimeout(r, 20));
  }
  throw new Error("condition never met");
}

describe("friend codes", () => {
  it("normalizes and rejects bad input", () => {
    expect(normalizeFriendCode("ab2-cd3 x")).toBe("AB2CD3X");
    expect(normalizeFriendCode("ABCDEF0")).toBeNull(); // 0 is not in the alphabet
    expect(normalizeFriendCode("ABC")).toBeNull();
    expect(normalizeFriendCode(42)).toBeNull();
    expect(normalizeFriendCode("A".repeat(40))).toBeNull();
  });

  it("is created once, stable, and unique across users (retries on collision)", async () => {
    const u1 = emulatorToken("code-u1");
    const c1 = await codeOf(u1);
    expect(c1).toMatch(/^[23456789A-HJKMNP-Z]{7}$/);
    expect(await codeOf(u1)).toBe(c1);
    // A user row without a code yet (GET /api/me would create one).
    await env.DB.prepare("INSERT INTO user (id, name, provider, created_at, updated_at) VALUES ('code-u2', 'U2', 'anonymous', 0, 0)").run();
    // A generator that first returns u1's code must not steal it.
    const seq = [c1, c1, "ZZZZZZZ"];
    const c2 = await ensureFriendCode(env.DB, "code-u2", () => seq.shift()!);
    expect(c2).toBe("ZZZZZZZ");
    expect(await codeOf(emulatorToken("code-u2"))).toBe("ZZZZZZZ");
  });
});

describe("friends API", () => {
  let alice: string;
  let bob: string;
  let carol: string;
  beforeEach(async () => {
    // D1 is shared across tests in this file; start each from no friendships.
    await env.DB.batch([env.DB.prepare("DELETE FROM friendship"), env.DB.prepare("DELETE FROM presence")]);
    alice = emulatorToken("alice", { name: "Alice", firebase: { sign_in_provider: "google.com" } });
    bob = emulatorToken("bob", { name: "Bob", firebase: { sign_in_provider: "google.com" } });
    carol = emulatorToken("carol", { name: "Carol", firebase: { sign_in_provider: "google.com" } });
    for (const t of [alice, bob, carol]) await api("/api/me", t);
  });

  it("requires auth", async () => {
    expect((await api("/api/friends")).status).toBe(401);
    expect((await api("/api/friends/bob", undefined, { method: "DELETE" })).status).toBe(401);
  });

  it("validates codes, unknown codes and adding yourself", async () => {
    expect((await post("/api/friends", alice, { code: "nope" })).status).toBe(400);
    expect((await post("/api/friends", alice, {})).status).toBe(400);
    expect((await api("/api/friends", alice, { method: "POST", body: "not json" })).status).toBe(400);
    expect((await post("/api/friends", alice, { code: "2222222" })).status).toBe(404);
    const self = await post("/api/friends", alice, { code: await codeOf(alice) });
    expect(self.status).toBe(400);
    expect(await self.json()).toEqual({ error: "self" });
  });

  it("request, see it both ways, accept", async () => {
    const res = await post("/api/friends", alice, { code: (await codeOf(bob)).toLowerCase() });
    expect(res.status).toBe(201);
    expect(await res.json()).toMatchObject({ status: "pending", user: { id: "bob", name: "Bob" } });
    // Asking again is idempotent.
    expect(await (await post("/api/friends", alice, { code: await codeOf(bob) })).json()).toMatchObject({ status: "pending" });

    const a = await list(alice);
    expect(a.code).toBe(await codeOf(alice));
    expect(a.outgoing.map((r) => r.id)).toEqual(["bob"]);
    expect(a.incoming).toEqual([]);
    expect(a.friends).toEqual([]);
    const b = await list(bob);
    expect(b.incoming.map((r) => r.id)).toEqual(["alice"]);

    // Alice can't accept her own request.
    expect((await post("/api/friends/bob/accept", alice)).status).toBe(404);
    expect((await post("/api/friends/alice/accept", bob)).status).toBe(200);

    const a2 = await list(alice);
    expect(a2.friends).toEqual([{ id: "bob", name: "Bob", image: null, presence: { state: "offline", lastSeenAt: null } }]);
    expect(a2.outgoing).toEqual([]);
    expect((await list(bob)).friends.map((f) => f.id)).toEqual(["alice"]);
  });

  it("auto-accepts when the other side already asked", async () => {
    expect((await post("/api/friends", alice, { code: await codeOf(carol) })).status).toBe(201);
    const res = await post("/api/friends", carol, { code: await codeOf(alice) });
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ status: "accepted", user: { id: "alice" } });
    expect((await list(alice)).friends.map((f) => f.id)).toEqual(["carol"]);
    expect((await list(carol)).friends.map((f) => f.id)).toEqual(["alice"]);
  });

  it("decline, cancel and remove", async () => {
    await post("/api/friends", alice, { code: await codeOf(bob) });
    expect((await api("/api/friends/alice", bob, { method: "DELETE" })).status).toBe(204);
    expect((await list(alice)).outgoing).toEqual([]);

    await post("/api/friends", alice, { code: await codeOf(bob) });
    expect((await api("/api/friends/bob", alice, { method: "DELETE" })).status).toBe(204);
    expect((await list(bob)).incoming).toEqual([]);

    await befriend(alice, "alice", bob);
    expect((await api("/api/friends/alice", bob, { method: "DELETE" })).status).toBe(204);
    expect((await list(alice)).friends).toEqual([]);
    expect((await api("/api/friends/alice", bob, { method: "DELETE" })).status).toBe(404);
    expect((await api(`/api/friends/${"x".repeat(200)}`, bob, { method: "DELETE" })).status).toBe(404);
  });

  it("caps the friend list", async () => {
    const now = Date.now();
    const stmts = [];
    for (let i = 0; i < MAX_FRIENDS; i++) {
      const id = `zz-filler-${String(i).padStart(3, "0")}`;
      stmts.push(
        env.DB.prepare("INSERT INTO user (id, name, provider, created_at, updated_at) VALUES (?, 'F', 'anonymous', ?, ?)").bind(id, now, now),
        env.DB.prepare("INSERT INTO friendship (user_a, user_b, status, requested_by, created_at) VALUES ('alice', ?, 'accepted', 'alice', ?)").bind(id, now),
      );
    }
    await env.DB.batch(stmts);
    const res = await post("/api/friends", alice, { code: await codeOf(bob) });
    expect(res.status).toBe(409);
    expect(await res.json()).toEqual({ error: "friend_limit" });
    // Bob asking alice works, but alice can't accept while full.
    expect((await post("/api/friends", bob, { code: await codeOf(alice) })).status).toBe(201);
    expect((await post("/api/friends/bob/accept", alice)).status).toBe(409);
  });

  it("shows where friends are watching only to accepted friends", async () => {
    await befriend(alice, "alice", bob);
    await post("/api/friends", carol, { code: await codeOf(bob) }); // pending only
    const party = await (await post("/api/parties", bob, { title: "Movie night" })).json<{ id: string }>();

    const ticket = (await (await post(`/api/parties/${party.id}/ticket`, bob)).json<{ ticket: string }>()).ticket;
    const res = await exports.default.fetch(`${BASE}/parties/party-room/${party.id}?ticket=${ticket}`, {
      headers: { upgrade: "websocket" },
    });
    expect(res.status).toBe(101);
    const ws = res.webSocket!;
    ws.accept();

    await eventually(async () => (await list(alice)).friends[0]?.presence.state === "watching");
    const p = (await list(alice)).friends[0].presence;
    expect(p).toMatchObject({ state: "watching", partyId: party.id, partyTitle: "Movie night" });
    expect(typeof p.since).toBe("number");
    // Carol's request is still pending: no presence for her.
    expect(JSON.stringify(await list(carol))).not.toContain(party.id);

    ws.close(1000, "bye");
    await eventually(async () => (await list(alice)).friends[0]?.presence.state === "offline");
    expect((await list(alice)).friends[0].presence.lastSeenAt).toBeGreaterThan(0);
  });

  it("a stale leave does not clear a newer party", async () => {
    await api("/api/me", emulatorToken("dave"));
    await presenceJoin(env.DB, "dave", "ROOM0001", 1000);
    await presenceJoin(env.DB, "dave", "ROOM0002", 2000);
    await presenceLeave(env.DB, "dave", "ROOM0001", 3000);
    const row = await env.DB.prepare("SELECT party_id, since, last_seen_at FROM presence WHERE user_id = 'dave'").first();
    expect(row).toEqual({ party_id: "ROOM0002", since: 2000, last_seen_at: 3000 });
    await presenceLeave(env.DB, "dave", "ROOM0002", 4000);
    expect(await env.DB.prepare("SELECT party_id, since FROM presence WHERE user_id = 'dave'").first()).toEqual({
      party_id: null,
      since: null,
    });
  });
});
