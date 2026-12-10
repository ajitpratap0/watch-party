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
