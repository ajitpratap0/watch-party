import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { expect, it } from "vitest";
import type { PartyRoom } from "../src/party";
import { Sfu, SfuError } from "../src/sfu";
import { api, emulatorToken, join } from "./helpers";

const config = { appId: "test-app", token: "test-token" };
const answer = { type: "answer", sdp: "v=0 fake" } as const;
const operations = {
  session: (sfu: Sfu) => sfu.newSession(),
  tracks: (sfu: Sfu) => sfu.newTracks("session", { tracks: [{ location: "local", mid: "0", trackName: "mic" }] }),
  renegotiate: (sfu: Sfu) => sfu.renegotiate("session", answer),
  close: (sfu: Sfu) => sfu.closeTracks("session", { tracks: [{ mid: "0" }], force: false }),
};

for (const [name, call] of Object.entries(operations)) {
  it(`${name} converts a transport rejection to a safe SFU error without retry`, async () => {
    let attempts = 0;
    const sfu = new Sfu(config, async () => {
      attempts++;
      throw new Error("private transport diagnostics");
    });
    const result = call(sfu);
    await expect(result).rejects.toBeInstanceOf(SfuError);
    await expect(result).rejects.toMatchObject({ status: 502, message: "SFU unavailable" });
    expect(attempts).toBe(1);
  });

  for (const body of ["{malformed", "null", "[]", "true"]) {
    it(`${name} rejects malformed successful response ${body}`, async () => {
      let attempts = 0;
      const sfu = new Sfu(config, async () => {
        attempts++;
        return new Response(body, { status: 200 });
      });
      await expect(call(sfu)).rejects.toMatchObject({ status: 502, message: "Invalid SFU response" });
      expect(attempts).toBe(1);
    });
  }
}

for (const name of ["renegotiate", "close"] as const) {
  for (const status of [200, 204]) {
    it(`${name} accepts an empty successful acknowledgement with status ${status}`, async () => {
      const sfu = new Sfu(config, async () => new Response(null, { status }));
      expect(await operations[name](sfu)).toEqual({});
    });
  }
  it(`${name} accepts an empty JSON object acknowledgement`, async () => {
    const sfu = new Sfu(config, async () => Response.json({}));
    expect(await operations[name](sfu)).toEqual({});
  });
}

it("successful session and track objects retain their response fields", async () => {
  const session = { sessionId: "session" };
  expect(await new Sfu(config, async () => Response.json(session)).newSession()).toEqual(session);
  const tracks = { sessionDescription: answer, tracks: [{ mid: "0" }] };
  expect(await operations.tracks(new Sfu(config, async () => Response.json(tracks)))).toEqual(tracks);
});

for (const sessionId of [undefined, null, "", "unsafe/session", "x".repeat(257), 42]) {
  it(`session allocation rejects an invalid session ID ${String(sessionId).slice(0, 20)}`, async () => {
    const sfu = new Sfu(config, async () => Response.json({ sessionId }));
    await expect(sfu.newSession()).rejects.toMatchObject({ status: 502, message: "Invalid SFU response" });
  });
}

it("an upstream HTTP failure releases its response body", async () => {
  let cancelled = false;
  const sfu = new Sfu(config, async () => new Response(new ReadableStream({
    cancel() { cancelled = true; },
  }), { status: 503 }));
  await expect(sfu.newSession()).rejects.toMatchObject({ status: 503, message: "SFU request failed" });
  expect(cancelled).toBe(true);
});

it("HTTP failures retain their status with a fixed safe message", async () => {
  const sfu = new Sfu(config, async () => Response.json({ errorDescription: "private upstream text" }, { status: 503 }));
  await expect(sfu.newSession()).rejects.toMatchObject({ status: 503, message: "SFU request failed" });
});

it("a failed response stream becomes a safe SFU error", async () => {
  const sfu = new Sfu(config, async () => new Response(new ReadableStream({
    start(controller) { controller.error(new Error("private response stream failure")); },
  })));
  await expect(sfu.newSession()).rejects.toMatchObject({ status: 502, message: "Invalid SFU response" });
});

for (const name of ["session", "tracks"] as const) {
  it(`${name} cannot succeed without its response body`, async () => {
    const sfu = new Sfu(config, async () => new Response(null, { status: 200 }));
    await expect(operations[name](sfu)).rejects.toMatchObject({ status: 502, message: "Invalid SFU response" });
  });
}

it("non-JSON upstream HTTP errors preserve status with safe text", async () => {
  const sfu = new Sfu(config, async () => new Response("private proxy diagnostics", { status: 502 }));
  await expect(sfu.newSession()).rejects.toMatchObject({ status: 502, message: "SFU request failed" });
});

for (const failure of ["transport", "malformed"] as const) {
  it(`publication fails safely after ${failure} failure without extra allocations`, async () => {
    const user = emulatorToken(`sfu-failure-${failure}`);
    const created = await api("/api/parties", user, { method: "POST", body: "{}" });
    const { id } = await created.json<{ id: string }>();
    const socket = await join(id, user);
    await socket.next("welcome");
    let attempts = 0;
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(id));
    await runInDurableObject(stub, (party: PartyRoom) => {
      (party as unknown as { sfuFetch: typeof fetch }).sfuFetch = async (input) => {
        attempts++;
        if (String(input).endsWith("/sessions/new")) return Response.json({ sessionId: "owned-session" });
        if (failure === "transport") throw new Error("private connection diagnostics");
        return new Response("{private malformed JSON", { status: 200 });
      };
    });
    try {
      const response = await api(`/api/parties/${id}/voice/publish`, user, {
        method: "POST",
        body: JSON.stringify({ sessionDescription: { type: "offer", sdp: "v=0 fake" }, tracks: [{ location: "local", mid: "0", trackName: "mic" }] }),
      });
      expect(response.status).toBe(502);
      expect(await response.json()).toEqual({ error: "sfu_error" });
      expect(attempts).toBe(2);
      const reservation = await env.DB.prepare("SELECT COUNT(*) AS n FROM voice_session_log WHERE user_id = ?")
        .bind(`sfu-failure-${failure}`).first<{ n: number }>();
      expect(reservation?.n).toBe(1);
    } finally { socket.ws.close(); }
  });
}
