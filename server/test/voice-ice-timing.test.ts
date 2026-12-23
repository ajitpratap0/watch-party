import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { expect, it } from "vitest";
import type { PartyRoom } from "../src/party";
import { api, emulatorToken, join } from "./helpers";

const member = emulatorToken("ice-timing-member");
const call = (id: string, op = "ice", token: string | undefined = member) =>
  api(`/api/parties/${id}/voice/${op}`, token, { method: "POST", body: "{}" });

async function setup(voiceOn = true) {
  const made = await api("/api/parties", member, {
    method: "POST", body: JSON.stringify({ voiceOn }),
  });
  expect(made.status).toBe(201);
  const { id } = await made.json<{ id: string }>();
  const socket = await join(id, member);
  await socket.next("welcome");
  return { id, socket };
}

it("adds only monotonic elapsed measurements to a member's successful ICE response", async () => {
  const { id, socket } = await setup();
  try {
    const response = await call(id);
    expect(response.status).toBe(200);
    const body = await response.json<{ iceServers: unknown[]; supportsPublish: boolean; iceTimingMs: Record<string, number> }>();
    expect(Object.keys(body).sort()).toEqual(["iceServers", "iceTimingMs", "supportsPublish"]);
    expect(Array.isArray(body.iceServers)).toBe(true);
    expect(body.supportsPublish).toBe(true);
    expect(Object.keys(body.iceTimingMs).sort()).toEqual(["authMs", "lookupMs", "roomMs"]);
    for (const value of Object.values(body.iceTimingMs)) {
      expect(Number.isSafeInteger(value)).toBe(true);
      expect(value).toBeGreaterThanOrEqual(0);
    }
  } finally { socket.ws.close(); }
});

it("preserves error responses without disclosing ICE timing to rejected requests", async () => {
  const { id, socket } = await setup(false);
  try {
    for (const [code, token, status, error] of [
      [id, "", 401, "unauthenticated"],
      [id, emulatorToken("ice-timing-outsider"), 403, "not_in_party"],
      [id, member, 403, "voice_disabled"],
      ["NO-ROOM", member, 404, "not_found"],
    ] as const) {
      const response = await call(code, "ice", token);
      expect(response.status).toBe(status);
      expect(await response.json()).toEqual({ error });
    }
  } finally { socket.ws.close(); }
});

it("does not add ICE measurements to other successful voice operations", async () => {
  const { id, socket } = await setup();
  await runInDurableObject(env.PartyRoom.get(env.PartyRoom.idFromName(id)), (room: PartyRoom) => {
    (room as unknown as { sfuFetch: typeof fetch }).sfuFetch = async () =>
      Response.json({ sessionId: "ice-timing-session" }, { status: 201 });
  });
  try {
    const response = await call(id, "session");
    expect(response.status).toBe(201);
    expect(await response.json()).toEqual({ sessionId: "ice-timing-session" });
  } finally { socket.ws.close(); }
});
