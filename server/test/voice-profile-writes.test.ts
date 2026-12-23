import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { afterEach, expect, it } from "vitest";
import type { PartyRoom } from "../src/party";
import { api, emulatorToken, join } from "./helpers";

const uid = "voice-profile-member";
const member = emulatorToken(uid, { name: "Original" });

async function room(voiceOn = true) {
  const result = await api("/api/parties", member, {
    method: "POST", body: JSON.stringify({ voiceOn }),
  });
  expect(result.status).toBe(201);
  return (await result.json<{ id: string }>()).id;
}

// Observe actual profile writes without replacing D1 or authentication.
async function auditProfiles() {
  await env.DB.exec("CREATE TABLE IF NOT EXISTS test_voice_profile_audit (user_id TEXT)");
  for (const event of ["INSERT", "UPDATE"]) {
    await env.DB.exec(`CREATE TRIGGER IF NOT EXISTS test_voice_profile_${event} AFTER ${event} ON user WHEN NEW.id LIKE 'voice-profile-%' BEGIN INSERT INTO test_voice_profile_audit (user_id) VALUES (NEW.id); END`);
  }
  await env.DB.prepare("DELETE FROM test_voice_profile_audit").run();
}

async function writes() {
  return (await env.DB.prepare("SELECT COUNT(*) AS n FROM test_voice_profile_audit").first<{ n: number }>())!.n;
}

afterEach(async () => {
  for (const event of ["INSERT", "UPDATE"]) {
    await env.DB.exec(`DROP TRIGGER IF EXISTS test_voice_profile_${event}`);
  }
  await env.DB.exec("DROP TABLE IF EXISTS test_voice_profile_audit");
});

it("ICE and initial publication do no profile writes while charging one reservation", async () => {
  const code = await room();
  const socket = await join(code, member);
  await socket.next("welcome");
  const calls: string[] = [];
  await runInDurableObject(env.PartyRoom.get(env.PartyRoom.idFromName(code)), (party: PartyRoom) => {
    (party as unknown as { sfuFetch: typeof fetch }).sfuFetch = async (input) => {
      const path = new URL(String(input)).pathname;
      calls.push(path);
      return path.endsWith("/sessions/new")
        ? Response.json({ sessionId: "profile-session" }, { status: 201 })
        : Response.json({ sessionDescription: { type: "answer", sdp: "v=0 answer" } });
    };
  });
  await env.DB.prepare("DELETE FROM voice_session_log WHERE user_id = ?").bind(uid).run();
  await auditProfiles();
  try {
    const renamed = emulatorToken(uid, { name: "Changed" });
    const ice = await api(`/api/parties/${code}/voice/ice`, renamed, { method: "POST" });
    expect(ice.status).toBe(200);
    expect(await ice.json()).toMatchObject({ supportsPublish: true });
    const published = await api(`/api/parties/${code}/voice/publish`, renamed, {
      method: "POST", body: JSON.stringify({
        sessionDescription: { type: "offer", sdp: "v=0 offer" },
        tracks: [{ location: "local", mid: "0", trackName: "mic" }],
      }),
    });
    expect(published.status).toBe(200);
    expect(await published.json()).toMatchObject({ sessionId: "profile-session" });
    expect(calls).toHaveLength(2);
    const reservations = await env.DB.prepare("SELECT COUNT(*) AS n FROM voice_session_log WHERE user_id = ?").bind(uid).first<{ n: number }>();
    expect(reservations?.n).toBe(1);
    expect(await writes()).toBe(0);
    const name = () => env.DB.prepare("SELECT name FROM user WHERE id = ?").bind(uid).first<string>("name");
    expect(await name()).toBe("Original");
    expect((await api("/api/me", renamed)).status).toBe(200);
    expect(await name()).toBe("Changed");
  } finally { socket.ws.close(); }
});

it("invalid credentials remain unauthorized without profile writes", async () => {
  const code = await room();
  await auditProfiles();
  for (const token of [undefined, emulatorToken(uid, { exp: 0 }), emulatorToken(uid, { aud: "another-project" }), emulatorToken(uid, { iss: "https://invalid.test" })]) {
    const denied = await api(`/api/parties/${code}/voice/ice`, token, { method: "POST" });
    expect(denied.status).toBe(401);
    expect(await denied.json()).toEqual({ error: "unauthenticated" });
  }
  expect(await writes()).toBe(0);
});

it("a valid outsider cannot use voice or create a profile as a side effect", async () => {
  const code = await room();
  await auditProfiles();
  const outsiderId = "voice-profile-outsider";
  const denied = await api(`/api/parties/${code}/voice/ice`, emulatorToken(outsiderId), { method: "POST" });
  expect(denied.status).toBe(403);
  expect(await denied.json()).toEqual({ error: "not_in_party" });
  expect(await writes()).toBe(0);
  expect(await env.DB.prepare("SELECT id FROM user WHERE id = ?").bind(outsiderId).first()).toBeNull();
});

it("disabled voice and request validation still reject without profile writes", async () => {
  const code = await room(false);
  const socket = await join(code, member);
  await socket.next("welcome");
  await auditProfiles();
  try {
    const denied = await api(`/api/parties/${code}/voice/ice`, member, { method: "POST" });
    expect(denied.status).toBe(403);
    expect(await denied.json()).toEqual({ error: "voice_disabled" });
    expect((await api(`/api/parties/${code}/voice/unknown`, member, { method: "POST" })).status).toBe(404);
    expect((await api("/api/parties/NO-ROOM/voice/ice", member, { method: "POST" })).status).toBe(404);
    expect((await api(`/api/parties/${code}/voice/ice`, member, { method: "POST", body: "x".repeat(100_001) })).status).toBe(413);
    expect(await writes()).toBe(0);
  } finally { socket.ws.close(); }
});

it("other authenticated routes still upsert the verified profile", async () => {
  const code = await room();
  await auditProfiles();
  const routes = [
    ["GET", "/api/me", 200],
    ["GET", "/api/friends", 200],
    ["GET", `/api/parties/${code}`, 200],
    ["POST", `/api/parties/${code}/ticket`, 201],
  ] as const;
  for (const [i, [method, path, status]] of routes.entries()) {
    const before = await writes();
    const name = `Current ${i}`;
    const response = await api(path, emulatorToken(uid, { name }), { method });
    expect(response.status).toBe(status);
    expect(await writes()).toBeGreaterThan(before);
    const user = await env.DB.prepare("SELECT name FROM user WHERE id = ?").bind(uid).first<{ name: string }>();
    expect(user?.name).toBe(name);
  }
});
