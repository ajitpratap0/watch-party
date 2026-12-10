import { env, exports } from "cloudflare:workers";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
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

  it("relays allow-listed reactions to everyone and rate-limits them silently", async () => {
    const { id } = await (await api("/api/parties", alice, { method: "POST", body: "{}" })).json<{ id: string }>();
    const a = await join(id, alice);
    await a.next("welcome");
    const b = await join(id, bob);
    await b.next("welcome");

    b.send({ t: "react", e: "🔥" });
    const seen = await a.next("react");
    expect(seen).toMatchObject({ t: "react", from: "bob", e: "🔥" });
    expect(typeof seen.at).toBe("number");
    // The sender gets its own reaction back.
    expect(await b.next("react")).toMatchObject({ from: "bob", e: "🔥" });

    b.send({ t: "react", e: "💩" });
    expect((await b.next("err")).code).toBe("bad_message");

    // A burst well over the budget: only about REACT_BURST get through, and no error is sent.
    for (let i = 0; i < 30; i++) b.send({ t: "react", e: "👍" });
    b.send({ t: "ping", c: 7 });
    await b.next("pong");
    let got = 0;
    for (;;) {
      const m = await Promise.race([a.next("react"), new Promise<null>((r) => setTimeout(() => r(null), 200))]);
      if (!m) break;
      got++;
    }
    expect(got).toBeGreaterThanOrEqual(9);
    expect(got).toBeLessThan(15);
    a.ws.close();
    b.ws.close();
  });

  it("caps a party at 8 people, but lets members reconnect", async () => {
    const { id } = await (await api("/api/parties", alice, { method: "POST", body: "{}" })).json<{ id: string }>();
    const socks = [];
    for (let i = 0; i < 8; i++) {
      const s = await join(id, i === 0 ? alice : emulatorToken(`cap-${i}`));
      await s.next("welcome");
      socks.push(s);
    }

    // A ninth person is turned away with room_full and the dedicated close code.
    const res = await openSocket(id, `ticket=${await ticketFor(id, emulatorToken("cap-9"))}`);
    expect(res.status).toBe(101);
    const ws = res.webSocket!;
    const inbox: any[] = [];
    const closed = new Promise<number>((r) => ws.addEventListener("close", (e) => r(e.code)));
    ws.addEventListener("message", (e) => {
      inbox.push(JSON.parse(e.data as string));
    });
    ws.accept();
    expect(await closed).toBe(4002);
    expect(inbox).toEqual([{ t: "err", code: "room_full", msg: expect.any(String) }]);

    // Someone already in the room can open a second socket (a reconnect, another device).
    const again = await join(id, emulatorToken("cap-3"));
    const w = await again.next("welcome");
    expect(w.members).toHaveLength(8);

    // Once someone leaves, there is room again.
    socks[7].ws.close(4000, "leaving");
    for (;;) {
      const m = await socks[0].next("members");
      if (m.members.length === 7) break;
    }
    const tenth = await join(id, emulatorToken("cap-10"));
    expect((await tenth.next("welcome")).members).toHaveLength(8);

    for (const s of [...socks.slice(0, 7), again, tenth]) s.ws.close();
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

describe("voice (prototype)", () => {
  let alice: string;
  let bob: string;
  let party: string;
  const calls: Array<{ url: string; method: string; auth: string | null; body: unknown }> = [];

  beforeEach(async () => {
    alice = emulatorToken("alice", { name: "Alice", firebase: { sign_in_provider: "google.com" } });
    bob = emulatorToken("bob");
    party = (await (await api("/api/parties", alice, { method: "POST", body: "{}" })).json<{ id: string }>()).id;
    calls.length = 0;
    // Stand-in for the Cloudflare Realtime API.
    const realFetch = globalThis.fetch;
    vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
      if (!url.startsWith("https://rtc.live.cloudflare.com/")) return realFetch(input, init);
      const body = typeof init?.body === "string" ? JSON.parse(init.body) : undefined;
      calls.push({ url, method: init?.method ?? "GET", auth: new Headers(init?.headers).get("authorization"), body });
      // Storage outlives each test, so every fake session id must be new.
      if (url.endsWith("/sessions/new")) return Response.json({ sessionId: `sess${crypto.randomUUID().replace(/-/g, "")}` });
      return Response.json({ sessionDescription: { type: "answer", sdp: "v=0" }, tracks: [] });
    });
  });
  afterEach(() => vi.restoreAllMocks());

  it("reports that voice is configured", async () => {
    expect(await (await exports.default.fetch(`${BASE}/api/voice`)).json()).toEqual({ enabled: true });
  });

  it("opens a session and forwards track requests with the secret", async () => {
    const res = await api(`/api/parties/${party}/voice/sessions`, alice, { method: "POST" });
    expect(res.status).toBe(201);
    const { sessionId } = await res.json<{ sessionId: string }>();
    const push = await api(`/api/parties/${party}/voice/sessions/${sessionId}/tracks`, alice, {
      method: "POST",
      body: JSON.stringify({
        sessionDescription: { type: "offer", sdp: "v=0" },
        tracks: [{ location: "local", mid: "0", trackName: "mic-alice" }],
      }),
    });
    expect(push.status).toBe(200);
    expect(await push.json()).toMatchObject({ sessionDescription: { type: "answer" } });
    expect(calls.at(-1)).toMatchObject({
      url: `https://rtc.live.cloudflare.com/v1/apps/test-app/sessions/${sessionId}/tracks/new`,
      method: "POST",
      auth: "Bearer test-secret",
      body: { tracks: [{ location: "local", trackName: "mic-alice" }] },
    });
  });

  it("only lets the owner use a session, and checks the request", async () => {
    const { sessionId } = await (await api(`/api/parties/${party}/voice/sessions`, alice, { method: "POST" })).json<{
      sessionId: string;
    }>();
    const pull = { tracks: [{ location: "remote", sessionId: "other", trackName: "mic-x" }] };
    const asBob = await api(`/api/parties/${party}/voice/sessions/${sessionId}/tracks`, bob, {
      method: "POST",
      body: JSON.stringify(pull),
    });
    expect(asBob.status).toBe(404);
    for (const tracks of [[{ location: "remote", trackName: "mic-x" }], [null]]) {
      const bad = await api(`/api/parties/${party}/voice/sessions/${sessionId}/tracks`, alice, {
        method: "POST",
        body: JSON.stringify({ tracks }),
      });
      expect(bad.status).toBe(400);
    }
    const offer = await api(`/api/parties/${party}/voice/sessions/${sessionId}/renegotiate`, alice, {
      method: "PUT",
      body: JSON.stringify({ sessionDescription: { type: "offer", sdp: "v=0" } }),
    });
    expect(offer.status).toBe(400);
  });

  const openSession = async (token: string) =>
    (await (await api(`/api/parties/${party}/voice/sessions`, token, { method: "POST" })).json<{ sessionId: string }>())
      .sessionId;

  it("shares who is in voice, and only accepts a member's own session", async () => {
    const a = await join(party, alice);
    await a.next("welcome");
    const b = await join(party, bob);
    await b.next("welcome");
    expect((await b.next("voice")).peers).toEqual([]);
    const sid = await openSession(alice);

    // Someone else's session, a made-up one, or another member's track name: rejected.
    b.send({ t: "voice", session: sid, track: "mic-bob" });
    expect((await b.next("err")).code).toBe("voice_rejected");
    a.send({ t: "voice", session: "madeup", track: "mic-alice" });
    expect((await a.next("err")).code).toBe("voice_rejected");
    a.send({ t: "voice", session: sid, track: "mic-bob" });
    expect((await a.next("err")).code).toBe("voice_rejected");

    a.send({ t: "voice", session: sid, track: "mic-alice" });
    expect((await b.next("voice")).peers).toEqual([{ userId: "alice", session: sid, track: "mic-alice" }]);
    a.send({ t: "voice", session: null, track: null });
    expect((await b.next("voice")).peers).toEqual([]);
    a.ws.close();
    b.ws.close();
  });

  it("only lets members in voice in the same room pull tracks", async () => {
    const a = await join(party, alice);
    await a.next("welcome");
    const b = await join(party, bob);
    await b.next("welcome");
    const sa = await openSession(alice);
    const sb = await openSession(bob);
    a.send({ t: "voice", session: sa, track: "mic-alice" });
    await b.next("voice");
    const pull = (from: string) => ({ tracks: [{ location: "remote", sessionId: from, trackName: "mic-alice" }] });
    const tryPull = (sid: string, from: string) =>
      api(`/api/parties/${party}/voice/sessions/${sid}/tracks`, bob, { method: "POST", body: JSON.stringify(pull(from)) });

    // Bob hasn't joined voice: no listening in unseen.
    expect((await tryPull(sb, sa)).status).toBe(403);
    b.send({ t: "voice", session: sb, track: "mic-bob" });
    await b.next("voice");
    await b.next("voice");
    expect((await tryPull(sb, sa)).status).toBe(200);
    // A session that isn't live in this room can't be pulled.
    expect((await tryPull(sb, "elsewhere")).status).toBe(403);
    a.ws.close();
    b.ws.close();
  });
});
