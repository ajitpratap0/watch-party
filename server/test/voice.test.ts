import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import type { PartyRoom } from "../src/party";
import { api, emulatorToken, join } from "./helpers";

interface Call {
  method: string;
  path: string;
  auth: string | null;
  body: any;
}

/** Stands in for rtc.live.cloudflare.com and records every call. */
function fakeSfu() {
  const calls: Call[] = [];
  let n = 0;
  const fetcher = async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input));
    const body = init?.body ? JSON.parse(String(init.body)) : undefined;
    const path = url.pathname.replace(/^\/v1\/apps\/[^/]+/, "");
    calls.push({ method: init?.method ?? "GET", path, auth: new Headers(init?.headers).get("authorization"), body });
    const json = (x: unknown, status = 200) => new Response(JSON.stringify(x), { status, headers: { "content-type": "application/json" } });
    if (path === "/sessions/new") return json({ sessionId: `sess-${++n}` }, 201);
    if (path.endsWith("/tracks/new")) {
      if (body.tracks[0].location === "local") {
        return json({ sessionDescription: { type: "answer", sdp: "v=0 answer" }, tracks: body.tracks });
      }
      return json({ requiresImmediateRenegotiation: true, sessionDescription: { type: "offer", sdp: "v=0 offer" }, tracks: body.tracks });
    }
    if (path.endsWith("/renegotiate")) return json({});
    if (path.endsWith("/tracks/close")) return json({ tracks: body.tracks });
    return json({ errorCode: "not_found" }, 404);
  };
  return { calls, fetcher };
}

async function newParty(token: string) {
  const res = await api("/api/parties", token, { method: "POST", body: "{}" });
  return (await res.json<{ id: string }>()).id;
}

async function withFakeSfu(code: string) {
  const sfu = fakeSfu();
  const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
  await runInDurableObject(stub, (room: PartyRoom) => {
    (room as any).sfuFetch = sfu.fetcher;
  });
  return sfu;
}

const voice = (code: string, op: string, token: string, body: unknown = {}) =>
  api(`/api/parties/${code}/voice/${op}`, token, { method: "POST", body: JSON.stringify(body) });

describe("voice", () => {
  let alice: string;
  let bob: string;
  let eve: string;
  beforeEach(() => {
    alice = emulatorToken("alice", { name: "Alice", firebase: { sign_in_provider: "google.com" } });
    bob = emulatorToken("bob", { name: "Bob" });
    eve = emulatorToken("eve", { name: "Eve" });
  });

  it("reports that voice is configured", async () => {
    expect(await (await api("/api/voice")).json()).toEqual({ enabled: true });
  });

  it("publishes the first mic with one owned session reservation", async () => {
    const code = await newParty(alice);
    const socket = await join(code, alice);
    await socket.next("welcome");
    const listener = await join(code, bob);
    await listener.next("welcome");
    const sfu = await withFakeSfu(code);
    await env.DB.prepare("DELETE FROM voice_session_log WHERE user_id = ?").bind("alice").run();
    try {
      const ice = await (await voice(code, "ice", alice)).json<{ supportsPublish: boolean }>();
      expect(ice.supportsPublish).toBe(true);
      const reply = await voice(code, "publish", alice, {
        sessionDescription: { type: "offer", sdp: "v=0 offer" },
        tracks: [{ location: "local", mid: "0", trackName: "mic" }],
      });
      expect(reply.status).toBe(200);
      expect(await reply.json()).toMatchObject({ sessionId: "sess-1", sessionDescription: { type: "answer" } });
      expect(sfu.calls.map(c => c.path)).toEqual(["/sessions/new", "/sessions/sess-1/tracks/new"]);
      const count = await env.DB.prepare("SELECT COUNT(*) AS n FROM voice_session_log WHERE user_id = 'alice'").first<{ n: number }>();
      expect(count?.n).toBe(1);
      const denied = await voice(code, "tracks", bob, {
        sessionId: "sess-1", tracks: [{ location: "local", mid: "0", trackName: "mic" }],
      });
      expect(denied.status).toBe(403);
      expect(await denied.json()).toEqual({ error: "not_your_session" });
      socket.send({ t: "voice", sessionId: "sess-1", track: "mic", muted: false });
      expect((await listener.next("voice")).peers).toEqual([
        expect.objectContaining({ userId: "alice", sessionId: "sess-1", track: "mic" }),
      ]);
      const own = await (await voice(code, "session", bob)).json<{ sessionId: string }>();
      const pull = await voice(code, "tracks", bob, {
        sessionId: own.sessionId,
        tracks: [{ location: "remote", sessionId: "sess-1", trackName: "mic" }],
      });
      expect(pull.status).toBe(200);
      expect(await pull.json()).toMatchObject({ sessionDescription: { type: "offer" } });
    } finally {
      listener.ws.close();
      socket.ws.close();
    }
  });

  it("answers voice calls over the room socket with the same checks as HTTP", async () => {
    const code = await newParty(alice);
    const socket = await join(code, alice);
    expect((await socket.next("welcome")).sfu).toBe(true);
    const listener = await join(code, bob);
    await listener.next("welcome");
    const sfu = await withFakeSfu(code);
    await env.DB.prepare("DELETE FROM voice_session_log WHERE user_id = ?").bind("alice").run();
    const publish = { sessionDescription: { type: "offer", sdp: "v=0 offer" }, tracks: [{ location: "local", mid: "0", trackName: "mic" }] };
    try {
      socket.send({ t: "sfu", id: 1, op: "ice", body: {} });
      expect(await socket.next("sfu")).toMatchObject({ id: 1, status: 200, body: { supportsPublish: true } });
      socket.send({ t: "sfu", id: 2, op: "publish", body: publish });
      expect(await socket.next("sfu")).toMatchObject({ id: 2, status: 200, body: { sessionId: "sess-1", sessionDescription: { type: "answer" } } });
      expect(sfu.calls.map(c => c.path)).toEqual(["/sessions/new", "/sessions/sess-1/tracks/new"]);
      const count = await env.DB.prepare("SELECT COUNT(*) AS n FROM voice_session_log WHERE user_id = 'alice'").first<{ n: number }>();
      expect(count?.n).toBe(1);
      // Bob can't drive Alice's session, and never sees her replies.
      listener.send({ t: "sfu", id: 7, op: "renegotiate", body: { sessionId: "sess-1", sessionDescription: { type: "answer", sdp: "v=0" } } });
      expect(await listener.next("sfu")).toMatchObject({ id: 7, status: 403, body: { error: "not_your_session" } });
      expect(listener.hasPending("sfu")).toBe(false);
      for (const bad of [{ id: 1, op: "ice" }, { id: -1, op: "ice", body: {} }, { id: 1, op: "delete", body: {} }, { id: 1, op: "ice", body: [] },
        { id: 1, op: "ice", body: { pad: "x".repeat(100_000) } }]) {
        socket.send({ t: "sfu", ...bad });
        expect((await socket.next("err")).code).toBe("bad_message");
      }
    } finally {
      listener.ws.close();
      socket.ws.close();
    }
  });

  it("rejects malformed initial publication before quota or allocation", async () => {
    const code = await newParty(alice);
    const socket = await join(code, alice);
    await socket.next("welcome");
    const sfu = await withFakeSfu(code);
    await env.DB.prepare("DELETE FROM voice_session_log WHERE user_id = ?").bind("alice").run();
    const offer = { type: "offer", sdp: "v=0 offer" };
    const mic = { location: "local", mid: "0", trackName: "mic" };
    try {
      for (const body of [{}, { sessionDescription: offer, tracks: [mic], sessionId: "injected" },
        { sessionDescription: { ...offer, type: "answer" }, tracks: [mic] },
        { sessionDescription: offer, tracks: [mic, mic] },
        { sessionDescription: offer, tracks: [{ location: "remote", sessionId: "x", trackName: "mic" }] },
        { sessionDescription: offer, tracks: [{ ...mic, trackName: "camera" }] }]) {
        expect((await voice(code, "publish", alice, body)).status).toBe(400);
      }
      expect(sfu.calls).toHaveLength(0);
      const count = await env.DB.prepare("SELECT COUNT(*) AS n FROM voice_session_log WHERE user_id = 'alice'").first<{ n: number }>();
      expect(count?.n).toBe(0);
    } finally { socket.ws.close(); }
  });

  it("combined publication preserves admission and hourly quota", async () => {
    const code = await newParty(alice);
    const socket = await join(code, alice);
    await socket.next("welcome");
    const sfu = await withFakeSfu(code);
    const body = { sessionDescription: { type: "offer", sdp: "v=0 offer" }, tracks: [{ location: "local", mid: "0", trackName: "mic" }] };
    try {
      expect((await voice(code, "publish", eve, body)).status).toBe(403);
      await env.DB.prepare("DELETE FROM voice_session_log WHERE user_id = ?").bind("alice").run();
      const { reserveVoiceSession } = await import("../src/voice-session-limit");
      for (let i = 0; i < 30; i++) await reserveVoiceSession(env.DB, "alice");
      expect((await voice(code, "publish", alice, body)).status).toBe(429);
      expect(sfu.calls).toHaveLength(0);
    } finally { socket.ws.close(); }
  });

  it("rejects invalid upstream allocation before publication", async () => {
    const code = await newParty(alice);
    const socket = await join(code, alice);
    await socket.next("welcome");
    await env.DB.prepare("DELETE FROM voice_session_log WHERE user_id = ?").bind("alice").run();
    let calls = 0;
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
    await runInDurableObject(stub, (room: PartyRoom) => {
      (room as unknown as { sfuFetch: typeof fetch }).sfuFetch = async () => {
        calls++;
        return Response.json({ sessionId: "unsafe/session", secret: "private" });
      };
    });
    try {
      const response = await voice(code, "publish", alice, { sessionDescription: { type: "offer", sdp: "v=0 offer" }, tracks: [{ location: "local", mid: "0", trackName: "mic" }] });
      expect(response.status).toBe(502);
      expect(await response.json()).toEqual({ error: "sfu_error" });
      expect(calls).toBe(1);
    } finally { socket.ws.close(); }
  });

  it("stops publication when membership ends during allocation", async () => {
    const code = await newParty(alice);
    const socket = await join(code, alice);
    await socket.next("welcome");
    await env.DB.prepare("DELETE FROM voice_session_log WHERE user_id = ?").bind("alice").run();
    let calls = 0;
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
    await runInDurableObject(stub, (room: PartyRoom) => {
      const boundary = room as unknown as { sfuFetch: typeof fetch; presentUserIds(): string[] };
      boundary.sfuFetch = async () => {
        calls++;
        boundary.presentUserIds = () => [];
        return Response.json({ sessionId: "allocated" });
      };
    });
    try {
      const response = await voice(code, "publish", alice, { sessionDescription: { type: "offer", sdp: "v=0 offer" }, tracks: [{ location: "local", mid: "0", trackName: "mic" }] });
      expect(response.status).toBe(403);
      expect(await response.json()).toEqual({ error: "not_in_party" });
      expect(calls).toBe(1);
    } finally { socket.ws.close(); }
  });

  it("does not allocate for voice-disabled rooms", async () => {
    const created = await api("/api/parties", alice, { method: "POST", body: JSON.stringify({ voiceOn: false }) });
    const { id: code } = await created.json<{ id: string }>();
    const socket = await join(code, alice);
    await socket.next("welcome");
    const sfu = await withFakeSfu(code);
    try {
      expect((await voice(code, "publish", alice, { sessionDescription: { type: "offer", sdp: "v=0 offer" }, tracks: [{ location: "local", mid: "0", trackName: "mic" }] })).status).toBe(403);
      expect(sfu.calls).toHaveLength(0);
    } finally { socket.ws.close(); }
  });

  it("keeps failed allocations charged and hides upstream details", async () => {
    const code = await newParty(alice);
    const socket = await join(code, alice);
    await socket.next("welcome");
    await env.DB.prepare("DELETE FROM voice_session_log WHERE user_id = ?").bind("alice").run();
    let calls = 0;
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
    await runInDurableObject(stub, (room: PartyRoom) => {
      (room as unknown as { sfuFetch: typeof fetch }).sfuFetch = async () => {
        calls++;
        return Response.json({ errorDescription: "private upstream details" }, { status: 503 });
      };
    });
    try {
      const response = await voice(code, "publish", alice, { sessionDescription: { type: "offer", sdp: "v=0 offer" }, tracks: [{ location: "local", mid: "0", trackName: "mic" }] });
      expect(response.status).toBe(502);
      expect(await response.json()).toEqual({ error: "sfu_error" });
      expect(calls).toBe(1);
      const count = await env.DB.prepare("SELECT COUNT(*) AS n FROM voice_session_log WHERE user_id = 'alice'").first<{ n: number }>();
      expect(count?.n).toBe(1);
    } finally { socket.ws.close(); }
  });

  for (const op of ["session", "tracks", "renegotiate", "close"]) {
    it(`hides upstream details for legacy ${op} and permits a manual retry`, async () => {
      const code = await newParty(alice);
      const socket = await join(code, alice);
      await socket.next("welcome");
      await env.DB.prepare("DELETE FROM voice_session_log WHERE user_id = ?").bind("alice").run();
      const sfu = await withFakeSfu(code);
      const { sessionId } = await (await voice(code, "session", alice)).json<{ sessionId: string }>();
      const body = {
        sessionId,
        sessionDescription: { type: op === "renegotiate" ? "answer" : "offer", sdp: "v=0 fake" },
        tracks: [{ location: "local", mid: "0", trackName: "mic" }],
        mids: ["0"],
      };
      let failedCalls = 0;
      const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
      await runInDurableObject(stub, (room: PartyRoom) => {
        (room as unknown as { sfuFetch: typeof fetch }).sfuFetch = async () => {
          failedCalls++;
          return Response.json({ errorDescription: "private upstream diagnostics" }, { status: 503 });
        };
      });
      try {
        const response = await voice(code, op, alice, body);
        expect(response.status).toBe(502);
        expect(await response.json()).toEqual({ error: "sfu_error" });
        expect(failedCalls).toBe(1);
        const count = await env.DB.prepare("SELECT COUNT(*) AS n FROM voice_session_log WHERE user_id = ?")
          .bind("alice").first<{ n: number }>();
        expect(count?.n).toBe(op === "session" ? 2 : 1);
        await runInDurableObject(stub, (room: PartyRoom) => {
          (room as unknown as { sfuFetch: typeof fetch }).sfuFetch = sfu.fetcher;
        });
        const retry = await voice(code, op, alice, body);
        expect(retry.status).toBe(op === "session" ? 201 : 200);
        expect(failedCalls).toBe(1);
      } finally {
        socket.ws.close();
      }
    });
  }

  it("publishes, announces and pulls a mic track through the party server", async () => {
    const code = await newParty(alice);
    const a = await join(code, alice);
    expect((await a.next("welcome")).voice).toEqual([]);
    const b = await join(code, bob);
    await b.next("welcome");
    const sfu = await withFakeSfu(code);

    // ICE servers: STUN only without a TURN key
    const ice = await (await voice(code, "ice", alice)).json<any>();
    expect(ice.iceServers[0].urls[0]).toBe("stun:stun.cloudflare.com:3478");

    // Alice opens a session and pushes her mic
    const s = await voice(code, "session", alice);
    expect(s.status).toBe(201);
    const { sessionId } = await s.json<{ sessionId: string }>();
    const push = await voice(code, "tracks", alice, {
      sessionId,
      sessionDescription: { type: "offer", sdp: "v=0 offer" },
      tracks: [{ location: "local", mid: "0", trackName: "mic" }],
    });
    expect(push.status).toBe(200);
    expect((await push.json<any>()).sessionDescription.type).toBe("answer");
    expect(sfu.calls.at(-1)).toMatchObject({ method: "POST", path: `/sessions/${sessionId}/tracks/new`, auth: "Bearer test-token" });

    // Announce on the socket; Bob hears about it
    a.send({ t: "voice", sessionId, track: "mic", muted: false });
    const peers = (await b.next("voice")).peers;
    expect(peers).toEqual([expect.objectContaining({ userId: "alice", sessionId, track: "mic", muted: false })]);

    // Bob pulls it: the SFU offers, Bob answers
    const bs = await (await voice(code, "session", bob)).json<{ sessionId: string }>();
    const pull = await voice(code, "tracks", bob, {
      sessionId: bs.sessionId,
      tracks: [{ location: "remote", sessionId, trackName: "mic" }],
    });
    const pulled = await pull.json<any>();
    expect(pulled).toMatchObject({ requiresImmediateRenegotiation: true, sessionDescription: { type: "offer" } });
    const ans = await voice(code, "renegotiate", bob, { sessionId: bs.sessionId, sessionDescription: { type: "answer", sdp: "v=0" } });
    expect(ans.status).toBe(200);

    // Mute, then leave by closing the socket
    a.send({ t: "voice", sessionId, track: "mic", muted: true });
    expect((await b.next("voice")).peers[0].muted).toBe(true);
    a.ws.close();
    expect((await b.next("voice")).peers).toEqual([]);
  });

  it("only lets members use their own sessions and this party's tracks", async () => {
    const code = await newParty(alice);
    const a = await join(code, alice);
    await a.next("welcome");
    const b = await join(code, bob);
    await b.next("welcome");
    await withFakeSfu(code);

    // Not in the room
    expect((await voice(code, "session", eve)).status).toBe(403);

    const { sessionId } = await (await voice(code, "session", alice)).json<{ sessionId: string }>();
    // Bob cannot drive Alice's session, nor announce it as his
    const hijack = await voice(code, "renegotiate", bob, { sessionId, sessionDescription: { type: "answer", sdp: "x" } });
    expect(hijack.status).toBe(403);
    b.send({ t: "voice", sessionId, track: "mic", muted: false });
    expect((await b.next("err")).code).toBe("not_your_session");

    // Bob cannot pull a session that was never opened in this party
    const bs = await (await voice(code, "session", bob)).json<{ sessionId: string }>();
    const foreign = await voice(code, "tracks", bob, { sessionId: bs.sessionId, tracks: [{ location: "remote", sessionId: "elsewhere", trackName: "mic" }] });
    expect(foreign.status).toBe(403);

    // Malformed input
    expect((await voice(code, "tracks", alice, { sessionId, tracks: [{ location: "local", mid: "0", trackName: "mic" }] })).status).toBe(400);
    expect((await voice(code, "tracks", alice, { sessionId, tracks: [] })).status).toBe(400);
    expect((await voice(code, "nope", alice)).status).toBe(404);
  });
});
