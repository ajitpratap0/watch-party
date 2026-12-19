import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { expect, it } from "vitest";
import type { PartyRoom } from "../src/party";
import { api, emulatorToken, join } from "./helpers";

const token = emulatorToken("publish-timing-member");
const publication = {
  sessionDescription: { type: "offer", sdp: "v=0 offer" },
  tracks: [{ location: "local", mid: "0", trackName: "mic" }],
};
const call = (code: string, op: string, body: unknown = {}) =>
  api(`/api/parties/${code}/voice/${op}`, token, { method: "POST", body: JSON.stringify(body) });

async function setup(options: { delays?: boolean; fail?: boolean; spoof?: boolean } = {}) {
  const made = await api("/api/parties", token, { method: "POST", body: "{}" });
  expect(made.status).toBe(201);
  const { id: code } = await made.json<{ id: string }>();
  const socket = await join(code, token);
  await socket.next("welcome");
  const calls: string[] = [];
  await runInDurableObject(env.PartyRoom.get(env.PartyRoom.idFromName(code)), (room: PartyRoom) => {
    (room as unknown as { sfuFetch: typeof fetch }).sfuFetch = async (input) => {
      const path = new URL(String(input)).pathname;
      calls.push(path);
      if (options.fail) return Response.json({ errorDescription: "private upstream error" }, { status: 503 });
      const allocating = path.endsWith("/sessions/new");
      if (options.delays) await new Promise(resolve => setTimeout(resolve, allocating ? 25 : 45));
      if (allocating) return Response.json({ sessionId: "timed-session" }, { status: 201 });
      return Response.json({
        sessionDescription: { type: "answer", sdp: "v=0 answer" },
        tracks: [{ location: "local", mid: "0", trackName: "mic" }],
        ...(options.spoof ? { publishTimingMs: { quota: -1, session: -1, ownership: -1, tracks: -1, secret: "untrusted" } } : {}),
      });
    };
  });
  return { code, socket, calls };
}

it("reports elapsed publish phases and includes upstream waits", async () => {
  const { code, socket, calls } = await setup({ delays: true });
  try {
    const response = await call(code, "publish", publication);
    expect(response.status).toBe(200);
    const body = await response.json<{ publishTimingMs: Record<string, number> }>();
    expect(body).toMatchObject({ sessionId: "timed-session", sessionDescription: { type: "answer", sdp: "v=0 answer" } });
    expect(Object.keys(body.publishTimingMs).sort()).toEqual(["ownership", "quota", "session", "tracks"]);
    for (const elapsed of Object.values(body.publishTimingMs)) {
      expect(Number.isInteger(elapsed)).toBe(true);
      expect(elapsed).toBeGreaterThanOrEqual(0);
    }
    expect(body.publishTimingMs.session).toBeGreaterThanOrEqual(20);
    expect(body.publishTimingMs.tracks).toBeGreaterThanOrEqual(40);
    expect(calls).toHaveLength(2);
  } finally { socket.ws.close(); }
});

it("reserves timings for Worker measurements instead of upstream data", async () => {
  const { code, socket } = await setup({ spoof: true });
  try {
    const response = await call(code, "publish", { ...publication, publishTimingMs: { secret: "client-controlled" } });
    expect(response.status).toBe(200);
    const body = await response.json<{ publishTimingMs: Record<string, number> }>();
    expect(Object.keys(body.publishTimingMs).sort()).toEqual(["ownership", "quota", "session", "tracks"]);
    expect(Object.values(body.publishTimingMs).every(value => Number.isInteger(value) && value >= 0)).toBe(true);
    expect(JSON.stringify(body.publishTimingMs)).not.toContain("secret");
  } finally { socket.ws.close(); }
});

it("does not add publish timings to failures or legacy session and track responses", async () => {
  const { code, socket } = await setup();
  try {
    expect(await (await call(code, "publish")).json()).toEqual({ error: "bad_publication" });
    const allocated = await call(code, "session");
    expect(allocated.status).toBe(201);
    expect(await allocated.json()).toEqual({ sessionId: "timed-session" });
    const tracks = await call(code, "tracks", { ...publication, sessionId: "timed-session" });
    expect(tracks.status).toBe(200);
    expect(await tracks.json()).toEqual({
      sessionDescription: { type: "answer", sdp: "v=0 answer" },
      tracks: [{ location: "local", mid: "0", trackName: "mic" }],
    });
  } finally { socket.ws.close(); }
});

it("keeps upstream failures sanitized without timing fields", async () => {
  const { code, socket } = await setup({ fail: true });
  try {
    const response = await call(code, "publish", publication);
    expect(response.status).toBe(502);
    expect(await response.json()).toEqual({ error: "sfu_error" });
  } finally { socket.ws.close(); }
});
