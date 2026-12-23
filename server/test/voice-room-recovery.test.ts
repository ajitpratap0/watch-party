import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";

import type { PartyRoom } from "../src/party";
import type { VoicePeer } from "../src/protocol";
import type { SessionDescription, TrackObject } from "../src/sfu";
import { api, emulatorToken, join } from "./helpers";

type Socket = Awaited<ReturnType<typeof join>>;
type PublishMode = "combined" | "legacy";
type TrackRequest = { tracks: TrackObject[]; sessionDescription?: SessionDescription };
type TrackReply = { tracks: TrackObject[]; sessionDescription: SessionDescription; requiresImmediateRenegotiation?: boolean };
type Roster = Pick<VoicePeer, "userId" | "sessionId" | "track" | "muted">[];

/** Simulate media service responses; the Worker, D1 and room sockets remain real. */
function fakeSfu() {
  const counters = { sessions: 0, published: 0, pulled: 0, renegotiated: 0 };
  const published = new Set<string>();
  const pendingAnswers = new Set<string>();
  const requests: { sessionId: string; tracks: TrackObject[] }[] = [];
  const fetcher: typeof fetch = async (input, init) => {
    const path = new URL(String(input)).pathname.replace(/^\/v1\/apps\/[^/]+/, "");
    if (path === "/sessions/new") {
      expect(init?.method).toBe("POST");
      return Response.json({ sessionId: `room-session-${++counters.sessions}` }, { status: 201 });
    }
    const route = /^\/sessions\/([^/]+)\/(tracks\/new|renegotiate)$/.exec(path);
    if (!route) throw new Error(`Unexpected SFU route ${path}`);
    const sessionId = route[1];
    if (route[2] === "renegotiate") {
      expect(init?.method).toBe("PUT");
      expect(pendingAnswers.delete(sessionId)).toBe(true);
      const body = JSON.parse(String(init?.body)) as { sessionDescription: SessionDescription };
      expect(body.sessionDescription.type).toBe("answer");
      counters.renegotiated++;
      return Response.json({});
    }
    expect(init?.method).toBe("POST");
    const body = JSON.parse(String(init?.body)) as TrackRequest;
    expect(body.tracks.length).toBeGreaterThan(0);
    requests.push({ sessionId, tracks: body.tracks });
    const remote = body.tracks[0].location === "remote";
    if (remote) {
      expect(published.has(sessionId)).toBe(true);
      expect(pendingAnswers.has(sessionId)).toBe(false);
      for (const track of body.tracks) {
        expect(track.location).toBe("remote");
        expect(published.has(track.sessionId!)).toBe(true);
        expect(track.sessionId).not.toBe(sessionId);
      }
      counters.pulled += body.tracks.length;
      pendingAnswers.add(sessionId);
    } else {
      expect(body.sessionDescription?.type).toBe("offer");
      expect(body.tracks).toEqual([{ location: "local", mid: "0", trackName: "mic" }]);
      published.add(sessionId);
      counters.published++;
    }
    return Response.json({
      tracks: body.tracks.map((track, i) => ({ ...track, mid: remote ? String(i + 1) : "0" })),
      sessionDescription: { type: remote ? "offer" : "answer", sdp: "v=0 fake media response" },
      requiresImmediateRenegotiation: remote,
    });
  };
  return { counters, requests, pendingAnswers, fetcher };
}

function sortedRoster(peers: Roster) {
  return peers.map(({ userId, sessionId, track, muted }) => ({ userId, sessionId, track, muted }))
    .sort((a, b) => a.userId.localeCompare(b.userId));
}

/** Ignore queued intermediate rosters and bound a missing broadcast's wait. */
async function expectRoster(socket: Socket, expected: Roster) {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    await Promise.race([
      (async () => {
        for (;;) {
          const { peers } = await socket.next("voice");
          if (JSON.stringify(sortedRoster(peers)) === JSON.stringify(sortedRoster(expected))) return;
        }
      })(),
      new Promise<never>((_, reject) => {
        timer = setTimeout(() => reject(new Error(`Missing voice roster for ${expected.length} microphones`)), 3000);
      }),
    ]);
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

describe.each<PublishMode>(["combined", "legacy"])("eight-person voice recovery with %s publication", (mode) => {
  it("keeps all seven subscriptions and restores the reconnecting listener's mute", async () => {
    const users = Array.from({ length: 8 }, () => crypto.randomUUID());
    const tokens = users.map(id => emulatorToken(id));
    const created = await api("/api/parties", tokens[0], { method: "POST", body: "{}" });
    expect(created.status).toBe(201);
    const { id: code } = await created.json<{ id: string }>();
    const sockets: Socket[] = [];
    const sfu = fakeSfu();
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
    await runInDurableObject(stub, (room: PartyRoom) => {
      (room as unknown as { sfuFetch: typeof fetch }).sfuFetch = sfu.fetcher;
    });
    const call = (index: number, op: string, body: unknown = {}) =>
      api(`/api/parties/${code}/voice/${op}`, tokens[index], { method: "POST", body: JSON.stringify(body) });

    async function publish(index: number) {
      const offer: TrackRequest = {
        sessionDescription: { type: "offer", sdp: "v=0 fake microphone offer" },
        tracks: [{ location: "local", mid: "0", trackName: "mic" }],
      };
      if (mode === "combined") {
        expect(await (await call(index, "ice")).json()).toMatchObject({ supportsPublish: true });
        const response = await call(index, "publish", offer);
        expect(response.status).toBe(200);
        const result = await response.json<TrackReply & { sessionId: string }>();
        expect(result.sessionDescription.type).toBe("answer");
        return result.sessionId;
      }
      const response = await call(index, "session");
      expect(response.status).toBe(201);
      const { sessionId } = await response.json<{ sessionId: string }>();
      const result = await call(index, "tracks", { ...offer, sessionId });
      expect(result.status).toBe(200);
      expect((await result.json<TrackReply>()).sessionDescription.type).toBe("answer");
      return sessionId;
    }

    async function pull(index: number, mine: string, others: string[]) {
      const response = await call(index, "tracks", {
        sessionId: mine,
        tracks: others.map(sessionId => ({ location: "remote", sessionId, trackName: "mic" })),
      });
      expect(response.status).toBe(200);
      const result = await response.json<TrackReply>();
      expect(result.requiresImmediateRenegotiation).toBe(true);
      expect(result.sessionDescription.type).toBe("offer");
      expect(result.tracks.map(track => track.sessionId)).toEqual(others);
      expect(new Set(result.tracks.map(track => track.mid)).size).toBe(others.length);
      const answered = await call(index, "renegotiate", {
        sessionId: mine, sessionDescription: { type: "answer", sdp: "v=0 fake listener answer" },
      });
      expect(answered.status).toBe(200);
    }

    try {
      for (const token of tokens) {
        const socket = await join(code, token);
        sockets.push(socket);
        await socket.next("welcome");
      }
      const sessions = await Promise.all(tokens.map((_, i) => publish(i)));
      expect(new Set(sessions).size).toBe(8);
      let expected = sessions.map((sessionId, i) => ({ userId: users[i], sessionId, track: "mic", muted: false }));
      sockets.forEach((socket, i) => socket.send({ t: "voice", sessionId: sessions[i], track: "mic", muted: false }));
      await Promise.all(sockets.map(socket => expectRoster(socket, expected)));
      await Promise.all(sessions.map((mine, i) => pull(i, mine, sessions.filter(other => other !== mine))));
      expect(sfu.counters).toEqual({ sessions: 8, published: 8, pulled: 56, renegotiated: 8 });

      const returning = 3;
      expected = expected.map((peer, i) => ({ ...peer, muted: i === returning }));
      sockets[returning].send({ t: "voice", sessionId: sessions[returning], track: "mic", muted: true });
      await Promise.all(sockets.map(socket => expectRoster(socket, expected)));
      sockets[returning].ws.close();
      await Promise.all(sockets.filter((_, i) => i !== returning)
        .map(socket => expectRoster(socket, expected.filter(peer => peer.userId !== users[returning]))));

      sockets[returning] = await join(code, tokens[returning]);
      const welcome = await sockets[returning].next("welcome");
      expect(sortedRoster(welcome.voice)).toEqual(sortedRoster(expected.filter(peer => peer.userId !== users[returning])));
      const replacement = await publish(returning);
      expect(sessions).not.toContain(replacement);
      const oldSession = sessions[returning];
      sessions[returning] = replacement;
      expected = expected.map((peer, i) => i === returning ? { ...peer, sessionId: replacement } : peer);
      sockets[returning].send({ t: "voice", sessionId: replacement, track: "mic", muted: true });
      await Promise.all(sockets.map(socket => expectRoster(socket, expected)));
      const beforeRecovery = sfu.requests.length;
      await Promise.all(sessions.map((mine, i) =>
        pull(i, mine, i === returning ? sessions.filter(other => other !== mine) : [replacement])));
      expect(sfu.requests.slice(beforeRecovery).flatMap(request => request.tracks.map(track => track.sessionId))).not.toContain(oldSession);
      expect(sfu.counters).toEqual({ sessions: 9, published: 9, pulled: 70, renegotiated: 16 });
      expect(sfu.pendingAnswers.size).toBe(0);

      // Restoring a session never transfers its ownership to a listener.
      const denied = await call(0, "renegotiate", {
        sessionId: replacement, sessionDescription: { type: "answer", sdp: "v=0 fake" },
      });
      expect(denied.status).toBe(403);
      expect(await denied.json()).toEqual({ error: "not_your_session" });
    } finally {
      for (const socket of sockets) socket.ws.close();
    }
  }, 15000);
});
