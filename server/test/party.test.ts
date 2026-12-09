import { env, exports } from "cloudflare:workers";
import { beforeEach, describe, expect, it } from "vitest";
import type { ServerMessage } from "../src/protocol";

const BASE = "https://wp.test";

async function seedUser(id: string, name: string) {
  const now = Date.now();
  await env.DB.batch([
    env.DB.prepare(
      `INSERT OR IGNORE INTO "user" (id, name, email, emailVerified, createdAt, updatedAt) VALUES (?, ?, ?, 1, ?, ?)`,
    ).bind(id, name, `${id}@example.com`, now, now),
    env.DB.prepare(
      `INSERT OR IGNORE INTO "session" (id, expiresAt, token, createdAt, updatedAt, userId) VALUES (?, ?, ?, ?, ?, ?)`,
    ).bind(`s-${id}`, now + 86_400_000, `tok-${id}`, now, now, id),
  ]);
  return `tok-${id}`;
}

const api = (path: string, token?: string, init: RequestInit = {}) =>
  exports.default.fetch(`${BASE}${path}`, {
    ...init,
    headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), "content-type": "application/json", ...(init.headers ?? {}) },
  });

/** Open a party socket and collect messages. */
async function join(code: string, token: string) {
  const res = await exports.default.fetch(`${BASE}/parties/party-room/${code}?token=${token}`, {
    headers: { upgrade: "websocket" },
  });
  expect(res.status).toBe(101);
  const ws = res.webSocket!;
  const inbox: ServerMessage[] = [];
  const waiters: Array<() => void> = [];
  ws.accept();
  ws.addEventListener("message", (e) => {
    inbox.push(JSON.parse(e.data as string));
    waiters.splice(0).forEach((w) => w());
  });
  const next = async <T extends ServerMessage["t"]>(t: T): Promise<Extract<ServerMessage, { t: T }>> => {
    for (;;) {
      const i = inbox.findIndex((m) => m.t === t);
      if (i >= 0) return inbox.splice(i, 1)[0] as any;
      await new Promise<void>((r) => waiters.push(r));
    }
  };
  return { ws, next, send: (m: unknown) => ws.send(JSON.stringify(m)) };
}

describe("party API", () => {
  let alice: string;
  let bob: string;
  beforeEach(async () => {
    alice = await seedUser("alice", "Alice");
    bob = await seedUser("bob", "Bob");
  });

  it("Better Auth resolves a bearer session", async () => {
    const res = await api("/api/auth/get-session", alice);
    expect(res.status).toBe(200);
    expect((await res.json<any>()).user).toMatchObject({ id: "alice", name: "Alice" });
  });

  it("lets a guest sign in with just a name and host a party", async () => {
    const res = await api("/api/auth/sign-in/anonymous", undefined, { method: "POST", body: "{}" });
    expect(res.status).toBe(200);
    const token = res.headers.get("set-auth-token")!;
    expect(token).toBeTruthy();
    const upd = await api("/api/auth/update-user", token, { method: "POST", body: JSON.stringify({ name: "Priya" }) });
    expect(upd.status).toBe(200);
    const party = await api("/api/parties", token, { method: "POST", body: "{}" });
    expect(party.status).toBe(201);
    expect((await party.json<any>()).title).toBe("Priya's party");
  });

  it("requires sign-in", async () => {
    expect((await api("/api/parties", undefined, { method: "POST", body: "{}" })).status).toBe(401);
  });

  it("creates a party and reads it back", async () => {
    const res = await api("/api/parties", alice, { method: "POST", body: JSON.stringify({ title: "Movie night" }) });
    expect(res.status).toBe(201);
    const party = await res.json<{ id: string }>();
    expect(party.id).toMatch(/^[2-9A-HJ-NP-Z]{8}$/);
    const got = await (await api(`/api/parties/${party.id}`, bob)).json<any>();
    expect(got).toMatchObject({ id: party.id, title: "Movie night", hostUserId: "alice" });
    expect(got.live.state.version).toBe(0);
  });

  it("rejects sockets without a session or for unknown parties", async () => {
    const noAuth = await exports.default.fetch(`${BASE}/parties/party-room/ABCDEFGH`, { headers: { upgrade: "websocket" } });
    expect(noAuth.status).toBe(401);
    const missing = await exports.default.fetch(`${BASE}/parties/party-room/ZZZZZZZZ?token=${alice}`, { headers: { upgrade: "websocket" } });
    expect(missing.status).toBe(404);
  });

  it("syncs playback from the host, blocks guests, relays chat", async () => {
    const { id } = await (await api("/api/parties", alice, { method: "POST", body: "{}" })).json<{ id: string }>();

    const a = await join(id, alice);
    const aw = await a.next("welcome");
    expect(aw.host).toBe("alice");

    const b = await join(id, bob);
    const bw = await b.next("welcome");
    expect(bw.members.map((m) => m.id)).toEqual(["alice", "bob"]);
    const am = await a.next("members");
    expect(am.members.map((m) => m.id)).toEqual(["alice", "bob"]);

    // clock sync
    b.send({ t: "ping", c: 42 });
    const pong = await b.next("pong");
    expect(pong.c).toBe(42);
    expect(typeof pong.s).toBe("number");

    // host loads + plays; both see it
    a.send({ t: "ctl", op: "load", mediaId: "dQw4w9WgXcQ" });
    expect((await b.next("state")).state).toMatchObject({ mediaId: "dQw4w9WgXcQ", version: 1 });
    a.send({ t: "ctl", op: "play" });
    const played = await b.next("state");
    expect(played.state.playing).toBe(true);
    expect(played.by).toBe("alice");

    // guest cannot control
    b.send({ t: "ctl", op: "pause" });
    expect((await b.next("err")).code).toBe("not_host");

    // chat
    b.send({ t: "chat", text: "  hi!  " });
    const chat = await a.next("chat");
    expect(chat).toMatchObject({ text: "hi!", from: { id: "bob" } });

    // host hands over, then bob can pause
    a.send({ t: "host", to: "bob" });
    expect((await b.next("members")).host).toBe("bob");
    b.send({ t: "ctl", op: "pause" });
    expect((await a.next("state")).state.playing).toBe(false);

    a.ws.close();
    b.ws.close();
  });

  it("promotes a guest when the host leaves", async () => {
    const { id } = await (await api("/api/parties", alice, { method: "POST", body: "{}" })).json<{ id: string }>();
    const a = await join(id, alice);
    await a.next("welcome");
    const b = await join(id, bob);
    await b.next("welcome");
    a.ws.close(1000, "bye");
    for (;;) {
      const m = await b.next("members");
      if (m.host === "bob") break;
    }
    b.ws.close();
  });
});
