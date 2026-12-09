import { env, exports } from "cloudflare:workers";
import { beforeEach, describe, expect, it } from "vitest";
import type { ServerMessage } from "../src/protocol";

const BASE = "http://localhost";
const PROJECT = "demo-watch-party";

/** An unsigned token shaped like the Firebase Auth emulator's. */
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

const api = (path: string, token?: string, init: RequestInit = {}, base = BASE) =>
  exports.default.fetch(`${base}${path}`, {
    ...init,
    headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), "content-type": "application/json", ...(init.headers ?? {}) },
  });

async function ticketFor(code: string, token: string): Promise<string> {
  const res = await api(`/api/parties/${code}/ticket`, token, { method: "POST" });
  expect(res.status).toBe(201);
  return (await res.json<{ ticket: string }>()).ticket;
}

const openSocket = (code: string, query: string) =>
  exports.default.fetch(`${BASE}/parties/party-room/${code}?${query}`, { headers: { upgrade: "websocket" } });

/** Open a party socket and collect messages. */
async function join(code: string, token: string) {
  const res = await openSocket(code, `ticket=${await ticketFor(code, token)}`);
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
    alice = emulatorToken("alice", { name: "Alice", firebase: { sign_in_provider: "google.com" } });
    bob = emulatorToken("bob");
    expect((await api("/api/me", bob, { method: "PUT", body: JSON.stringify({ name: "Bob" }) })).status).toBe(200);
  });

  it("creates the user row from the token and lets guests pick a name", async () => {
    expect(await (await api("/api/me", alice)).json()).toMatchObject({ id: "alice", name: "Alice" });
    expect(await (await api("/api/me", bob)).json()).toMatchObject({ id: "bob", name: "Bob" });
    const blank = await api("/api/me", bob, { method: "PUT", body: JSON.stringify({ name: "   " }) });
    expect(blank.status).toBe(400);
  });

  it("never accepts emulator tokens off localhost", async () => {
    expect((await api("/api/me", alice, {}, "https://wp.example")).status).toBe(401);
  });

  it("rejects tokens for another project or expired", async () => {
    expect((await api("/api/me", emulatorToken("x", { aud: "other" }))).status).toBe(401);
    expect((await api("/api/me", emulatorToken("x", { exp: 1 }))).status).toBe(401);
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

  it("rejects sockets without a ticket, and tickets for unknown parties", async () => {
    expect((await openSocket("ABCDEFGH", "")).status).toBe(401);
    expect((await api("/api/parties/ZZZZZZZZ/ticket", alice, { method: "POST" })).status).toBe(404);
  });

  it("never takes an ID token from the URL", async () => {
    const { id } = await (await api("/api/parties", alice, { method: "POST", body: "{}" })).json<{ id: string }>();
    expect((await openSocket(id, `token=${alice}`)).status).toBe(401);
    expect((await exports.default.fetch(`${BASE}/api/me?token=${alice}`)).status).toBe(401);
  });

  it("socket tickets work once, and only for their own party", async () => {
    const mk = async () => (await (await api("/api/parties", alice, { method: "POST", body: "{}" })).json<{ id: string }>()).id;
    const p1 = await mk();
    const p2 = await mk();
    const t = await ticketFor(p1, alice);
    expect((await openSocket(p2, `ticket=${t}`)).status).toBe(401);
    const ok = await openSocket(p1, `ticket=${t}`);
    expect(ok.status).toBe(101);
    ok.webSocket!.accept();
    ok.webSocket!.close();
    expect((await openSocket(p1, `ticket=${t}`)).status).toBe(401);
  });

  it("limits how many parties one user creates an hour", async () => {
    const carol = emulatorToken("carol");
    for (let i = 0; i < 20; i++) {
      expect((await api("/api/parties", carol, { method: "POST", body: "{}" })).status).toBe(201);
    }
    expect((await api("/api/parties", carol, { method: "POST", body: "{}" })).status).toBe(429);
  });

  it("drops a flood of messages from one connection", async () => {
    const { id } = await (await api("/api/parties", alice, { method: "POST", body: "{}" })).json<{ id: string }>();
    const a = await join(id, alice);
    await a.next("welcome");
    for (let i = 0; i < 60; i++) a.send({ t: "ping", c: i });
    expect((await a.next("err")).code).toBe("rate_limited");
    a.ws.close();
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
