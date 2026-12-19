import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import type { Env } from "../src/env";
import type { PartyRoom } from "../src/party";
import { reserveVoiceSession, voiceRetryAfterSeconds } from "../src/voice-session-limit";
import { api, emulatorToken, join } from "./helpers";

const HOUR = 3_600_000;

beforeEach(async () => {
  await env.DB.prepare("DELETE FROM voice_session_log").run();
});

async function addUser(id: string) {
  await env.DB.prepare("INSERT INTO user (id, name, provider, created_at, updated_at) VALUES (?, ?, 'anonymous', 0, 0) ON CONFLICT(id) DO NOTHING")
    .bind(id, id).run();
}

async function reservations(userId: string) {
  return (await env.DB.prepare("SELECT COUNT(*) AS n FROM voice_session_log WHERE user_id = ?")
    .bind(userId).first<{ n: number }>())!.n;
}

async function reserveMany(userId: string, count: number, now = Date.now()) {
  return Promise.all(Array.from({ length: count }, () => reserveVoiceSession(env.DB, userId, now)));
}

describe("D1 voice session reservations", () => {
  it("reports the next slot with ceiling seconds and keeps account windows independent", async () => {
    await addUser("alice");
    await addUser("bob");
    await reserveMany("alice", 30, 10_000);
    await reserveMany("bob", 30, 20_000);
    expect(await voiceRetryAfterSeconds(env.DB, "alice", 10_001)).toBe(3600);
    expect(await voiceRetryAfterSeconds(env.DB, "alice", 11_000)).toBe(3599);
    expect(await voiceRetryAfterSeconds(env.DB, "alice", 10_000 + HOUR - 1)).toBe(1);
    expect(await voiceRetryAfterSeconds(env.DB, "alice", 10_000 + HOUR)).toBeUndefined();
    expect(await voiceRetryAfterSeconds(env.DB, "bob", 20_000)).toBe(3600);
    expect(await voiceRetryAfterSeconds(env.DB, "missing", 20_000)).toBeUndefined();
  });

  it("omits a wait when capacity reopened or timestamps are invalid", async () => {
    await addUser("alice");
    await reserveMany("alice", 29, 10_000);
    expect(await voiceRetryAfterSeconds(env.DB, "alice", 10_001)).toBeUndefined();
    await reserveVoiceSession(env.DB, "alice", 20_000);
    expect(await voiceRetryAfterSeconds(env.DB, "alice", 10_001)).toBeUndefined();
    expect(await voiceRetryAfterSeconds(env.DB, "alice", Number.NaN)).toBeUndefined();
  });

  it("omits a wait when the denied-path lookup fails", async () => {
    const db = { prepare() { throw new Error("private database diagnostic"); } } as unknown as D1Database;
    expect(await voiceRetryAfterSeconds(db, "alice", 10_000)).toBeUndefined();
  });

  it("atomically permits exactly 30 concurrent attempts even at the same millisecond", async () => {
    await addUser("alice");
    const results = await reserveMany("alice", 80, 10_000);
    expect(results.filter(Boolean)).toHaveLength(30);
    expect(await reservations("alice")).toBe(30);
    expect(await reserveVoiceSession(env.DB, "alice", 10_000)).toBe(false);
  });

  it("expires attempts at precisely one hour and uses a rolling window", async () => {
    await addUser("alice");
    const start = 10_000;
    expect(await reserveVoiceSession(env.DB, "alice", start)).toBe(true);
    expect(await reserveVoiceSession(env.DB, "alice", start + 1)).toBe(true);
    expect((await reserveMany("alice", 28, start + 2)).every(Boolean)).toBe(true);
    expect(await reserveVoiceSession(env.DB, "alice", start + HOUR - 1)).toBe(false);
    expect(await reserveVoiceSession(env.DB, "alice", start + HOUR)).toBe(true);
    expect(await reserveVoiceSession(env.DB, "alice", start + HOUR)).toBe(false);
    expect(await reserveVoiceSession(env.DB, "alice", start + HOUR + 1)).toBe(true);
    expect(await reservations("alice")).toBe(30);
  });

  it("keeps users' limits independent", async () => {
    await addUser("alice");
    await addUser("bob");
    expect((await reserveMany("alice", 30)).every(Boolean)).toBe(true);
    expect((await reserveMany("bob", 30)).every(Boolean)).toBe(true);
    expect(await reserveVoiceSession(env.DB, "alice")).toBe(false);
    expect(await reservations("bob")).toBe(30);
  });

  it("cleans expired attempts for inactive users as other users reserve", async () => {
    await addUser("inactive");
    await addUser("active");
    expect(await reserveVoiceSession(env.DB, "inactive", 10_000)).toBe(true);
    expect(await reserveVoiceSession(env.DB, "active", 10_001)).toBe(true);
    expect(await reserveVoiceSession(env.DB, "active", 10_000 + HOUR)).toBe(true);
    expect(await reservations("inactive")).toBe(0);
    expect(await reservations("active")).toBe(2);
  });
});

const voice = (code: string, op: string, token: string, body: unknown = {}) =>
  api(`/api/parties/${code}/voice/${op}`, token, { method: "POST", body: JSON.stringify(body) });

async function createParty(token: string, options: Record<string, unknown> = {}) {
  const response = await api("/api/parties", token, { method: "POST", body: JSON.stringify(options) });
  expect(response.status).toBe(201);
  return (await response.json<{ id: string }>()).id;
}

async function enterParty(code: string, token: string) {
  const socket = await join(code, token);
  await socket.next("welcome");
  return socket;
}

async function installSfu(code: string, failSessions = false) {
  const calls: string[] = [];
  const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
  await runInDurableObject(stub, (room: PartyRoom) => {
    const boundary = room as unknown as { sfuFetch: typeof fetch };
    boundary.sfuFetch = async (input) => {
      const path = new URL(String(input)).pathname;
      calls.push(path);
      if (path.endsWith("/sessions/new")) {
        return Response.json(failSessions ? { errorCode: "upstream_failed" } : { sessionId: crypto.randomUUID() },
          { status: failSessions ? 500 : 201 });
      }
      return Response.json({});
    };
  });
  return calls;
}

describe("voice session quota through Workers REST", () => {
  it("reports bounded wait metadata for both denied allocation paths without contacting the media service", async () => {
    const token = emulatorToken("alice");
    const code = await createParty(token);
    const socket = await enterParty(code, token);
    const calls = await installSfu(code);
    try {
      await reserveMany("alice", 30);
      for (const op of ["session", "publish"]) {
        const response = await voice(code, op, token, op === "session" ? {} : {
          sessionDescription: { type: "offer", sdp: "v=0" },
          tracks: [{ location: "local", mid: "0", trackName: "mic" }],
        });
        expect(response.status).toBe(429);
        const body = await response.json<{ error: string; retryAfterSeconds: number }>();
        expect(Object.keys(body).sort()).toEqual(["error", "retryAfterSeconds"]);
        expect(body.error).toBe("rate_limited");
        expect(Number.isInteger(body.retryAfterSeconds)).toBe(true);
        expect(body.retryAfterSeconds).toBeGreaterThanOrEqual(1);
        expect(body.retryAfterSeconds).toBeLessThanOrEqual(3600);
      }
      expect(calls).toHaveLength(0);
      expect(await reservations("alice")).toBe(30);
    } finally {
      socket.ws.close();
    }
  });

  it("shares one atomic quota across concurrent requests in different rooms", async () => {
    const alice = emulatorToken("alice");
    const bob = emulatorToken("bob");
    const first = await createParty(alice);
    const second = await createParty(alice);
    const sockets = await Promise.all([enterParty(first, alice), enterParty(second, alice), enterParty(second, bob)]);
    const firstCalls = await installSfu(first);
    const secondCalls = await installSfu(second);
    try {
      const replies = await Promise.all(Array.from({ length: 50 }, (_, index) =>
        voice(index % 2 === 0 ? first : second, "session", alice)));
      expect(replies.filter((reply) => reply.status === 201)).toHaveLength(30);
      const denied = replies.filter((reply) => reply.status === 429);
      expect(denied).toHaveLength(20);
      for (const reply of denied) expect(await reply.json()).toMatchObject({ error: "rate_limited", retryAfterSeconds: expect.any(Number) });
      expect(firstCalls.length + secondCalls.length).toBe(30);
      expect(await reservations("alice")).toBe(30);
      expect((await voice(second, "session", bob)).status).toBe(201);
      expect(await reservations("bob")).toBe(1);
    } finally {
      for (const socket of sockets) socket.ws.close();
    }
  });

  it("does not charge nonmembers or requests in voice-disabled rooms", async () => {
    const alice = emulatorToken("alice");
    const eve = emulatorToken("eve");
    const enabled = await createParty(alice);
    const disabled = await createParty(alice, { appId: "netflix", chatOn: true, voiceOn: false });
    const socket = await enterParty(disabled, alice);
    const enabledCalls = await installSfu(enabled);
    const disabledCalls = await installSfu(disabled);
    try {
      expect((await voice(enabled, "session", eve)).status).toBe(403);
      const denied = await voice(disabled, "session", alice);
      expect(denied.status).toBe(403);
      expect(await denied.json()).toEqual({ error: "voice_disabled" });
      expect(await reservations("alice")).toBe(0);
      expect(await reservations("eve")).toBe(0);
      expect(enabledCalls).toHaveLength(0);
      expect(disabledCalls).toHaveLength(0);
    } finally {
      socket.ws.close();
    }
  });

  it("does not charge when voice configuration is absent", async () => {
    const alice = emulatorToken("alice");
    const code = await createParty(alice);
    const socket = await enterParty(code, alice);
    const calls = await installSfu(code);
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
    await runInDurableObject(stub, (room: PartyRoom) => {
      const configuration = room as unknown as { env: Env };
      configuration.env = { ...configuration.env, REALTIME_APP_ID: "" };
    });
    try {
      expect((await voice(code, "session", alice)).status).toBe(503);
      expect(await reservations("alice")).toBe(0);
      expect(calls).toHaveLength(0);
    } finally {
      socket.ws.close();
    }
  });

  it("leaves existing-session operations available after session creation is limited", async () => {
    const alice = emulatorToken("alice");
    const code = await createParty(alice);
    const socket = await enterParty(code, alice);
    const calls = await installSfu(code);
    try {
      const response = await voice(code, "session", alice);
      expect(response.status).toBe(201);
      const { sessionId } = await response.json<{ sessionId: string }>();
      expect((await reserveMany("alice", 29)).every(Boolean)).toBe(true);
      expect((await voice(code, "session", alice)).status).toBe(429);
      expect((await voice(code, "ice", alice)).status).toBe(200);
      expect((await voice(code, "tracks", alice, {
        sessionId, sessionDescription: { type: "offer", sdp: "v=0" },
        tracks: [{ location: "local", mid: "0", trackName: "mic" }],
      })).status).toBe(200);
      expect((await voice(code, "renegotiate", alice, {
        sessionId, sessionDescription: { type: "answer", sdp: "v=0" },
      })).status).toBe(200);
      expect((await voice(code, "close", alice, { sessionId, mids: ["0"] })).status).toBe(200);
      expect(await reservations("alice")).toBe(30);
      expect(calls.filter((path) => path.endsWith("/sessions/new"))).toHaveLength(1);
      expect(calls).toHaveLength(4);
    } finally {
      socket.ws.close();
    }
  });

  it("retains a reservation when session creation fails upstream", async () => {
    const alice = emulatorToken("alice");
    const code = await createParty(alice);
    const socket = await enterParty(code, alice);
    const calls = await installSfu(code, true);
    try {
      expect((await reserveMany("alice", 29)).every(Boolean)).toBe(true);
      expect((await voice(code, "session", alice)).status).toBe(502);
      const denied = await voice(code, "session", alice);
      expect(denied.status).toBe(429);
      expect(await denied.json()).toMatchObject({ error: "rate_limited", retryAfterSeconds: expect.any(Number) });
      expect(await reservations("alice")).toBe(30);
      expect(calls).toHaveLength(1);
    } finally {
      socket.ws.close();
    }
  });

  it("fails closed without exposing database details when quota storage is unavailable", async () => {
    const alice = emulatorToken("alice");
    const code = await createParty(alice);
    const socket = await enterParty(code, alice);
    const calls = await installSfu(code);
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
    await runInDurableObject(stub, (room: PartyRoom) => {
      const configuration = room as unknown as { env: Env };
      const database = configuration.env.DB;
      // Substitute only this room's external DB boundary; leave real storage intact.
      const unavailableDatabase = {
        prepare: database.prepare.bind(database),
        batch: async () => { throw new Error("D1_ERROR: internal quota database details"); },
      } as unknown as D1Database;
      configuration.env = { ...configuration.env, DB: unavailableDatabase };
    });
    try {
      const response = await voice(code, "session", alice);
      expect(calls).toHaveLength(0);
      expect(response.status).toBe(503);
      expect(await response.json()).toEqual({ error: "voice_unavailable" });
      expect(await reservations("alice")).toBe(0);
    } finally {
      await runInDurableObject(stub, (room: PartyRoom) => {
        const configuration = room as unknown as { env: Env };
        configuration.env = { ...configuration.env, DB: env.DB };
      });
      socket.ws.close();
    }
  });
});
