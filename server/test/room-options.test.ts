import { runInDurableObject } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import type { PartyRoom } from "../src/party";
import { parseClientMessage } from "../src/protocol";
import { api, emulatorToken, join, openSocket, ticketFor } from "./helpers";

const alice = emulatorToken("options-alice", { name: "Alice" });
const bob = emulatorToken("options-bob");
const create = (body?: string) => api("/api/parties", alice, { method: "POST", body });
const settings = { appId: "netflix", chatOn: false, voiceOn: false };

describe("room options", () => {
  it.each(["netflix", "youtube"])("holds initial %s control for the creator across guest-first joins and storage reload", async (appId) => {
    const { id } = await (await create(JSON.stringify({ appId }))).json<{ id: string }>();
    const b = await join(id, bob);
    expect((await b.next("welcome")).host).toBeNull();
    b.send({ t: "ctl", op: "load", mediaId: "nf:guest" });
    expect((await b.next("err")).code).toBe("not_host");
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(id));
    await runInDurableObject(stub, (room: PartyRoom) => room.onStart());
    const c = await join(id, emulatorToken("options-charlie"));
    expect((await c.next("welcome")).host).toBeNull();
    const a = await join(id, alice);
    expect((await a.next("welcome")).host).toBe("options-alice");
    // Once the creator arrives, an explicit handoff works even before any media loads.
    a.send({ t: "host", to: "options-bob" });
    for (;;) {
      if ((await b.next("members")).host === "options-bob") break;
    }
    await runInDurableObject(stub, (room: PartyRoom) => room.onStart());
    const reconnect = await join(id, alice);
    expect((await reconnect.next("welcome")).host).toBe("options-bob");
    b.send({ t: "ctl", op: "load", mediaId: "nf:creator-approved" });
    expect((await reconnect.next("state")).state.mediaId).toBe("nf:creator-approved");
    // Normal succession remains active after the initial creator arrival.
    b.ws.close(4000, "leaving");
    for (;;) {
      if ((await c.next("members")).host === "options-alice") break;
    }
    a.ws.close();
    c.ws.close();
    reconnect.ws.close();
  });

  it.each([["youtube", "options-bob"], ["netflix", null]])("gives a %s room's remote to waiting guests after five minutes: %s", async (appId, host) => {
    const { id } = await (await create(JSON.stringify({ appId }))).json<{ id: string }>();
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(id));
    const wait = (ms: number) => runInDurableObject(stub, async (room: PartyRoom, state) => {
      const meta = (await state.storage.get<{ creatorBy?: number }>("meta"))!;
      if (meta.creatorBy) await state.storage.put("meta", { ...meta, creatorBy: meta.creatorBy - ms });
      await room.onStart();
      await room.onAlarm();
      return (await room.snapshot()).host;
    });
    // A guest who looks in and leaves doesn't use up the creator's time.
    const early = await join(id, bob);
    expect((await early.next("welcome")).host).toBeNull();
    early.ws.close(4000, "leaving");
    await expect.poll(() => runInDurableObject(stub, async (room: PartyRoom) => (await room.snapshot()).members.length)).toBe(0);
    expect(await wait(6 * 60_000)).toBeNull();
    const b = await join(id, bob);
    expect((await b.next("welcome")).host).toBeNull();
    expect(await wait(4 * 60_000)).toBeNull();
    expect(await wait(60_000)).toBe(host);
    // Arriving late no longer takes the remote from whoever has it.
    const a = await join(id, alice);
    expect((await a.next("welcome")).host).toBe(host ?? "options-alice");
    a.ws.close();
    b.ws.close();
  });

  it.each(["prime", "youtube"])("reserves a %s creator's slot while allowing seven invitees and their reconnects", async (appId) => {
    const { id } = await (await create(JSON.stringify({ appId }))).json<{ id: string }>();
    const sockets = [];
    for (let i = 0; i < 7; i++) {
      const guest = await join(id, emulatorToken(`reserved-${i}`));
      expect((await guest.next("welcome")).host).toBeNull();
      sockets.push(guest);
    }
    const reconnect = await join(id, emulatorToken("reserved-0"));
    expect((await reconnect.next("welcome")).members).toHaveLength(7);
    const response = await openSocket(id, `ticket=${await ticketFor(id, emulatorToken("reserved-extra"))}`);
    expect(response.status).toBe(101);
    const ws = response.webSocket!;
    const closed = new Promise<number>((resolve) => ws.addEventListener("close", (event) => resolve(event.code)));
    ws.accept();
    expect(await closed).toBe(4002);
    const creator = await join(id, alice);
    const welcome = await creator.next("welcome");
    expect(welcome.host).toBe("options-alice");
    expect(welcome.members).toHaveLength(8);
    for (const socket of [...sockets, reconnect, creator]) socket.ws.close();
  });

  it.each(["youtube", "netflix"])("preserves guest-first host election for %s rooms made before the reservation", async (appId) => {
    const { id } = await (await create(JSON.stringify({ appId }))).json<{ id: string }>();
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(id));
    await runInDurableObject(stub, async (room: PartyRoom, state) => {
      await state.storage.put("meta", { hostUserId: "options-alice", title: "Legacy", appId });
      await room.onStart();
    });
    const b = await join(id, bob);
    expect((await b.next("welcome")).host).toBe("options-bob");
    const a = await join(id, alice);
    expect((await a.next("welcome")).host).toBe("options-bob");
    a.ws.close();
    b.ws.close();
  });

  it.each([{ chatOn: false, voiceOn: true }, { chatOn: true, voiceOn: false }])(
    "enforces chat and voice independently for %j", async (options) => {
      const { id } = await (await create(JSON.stringify(options))).json<{ id: string }>();
      const a = await join(id, alice);
      expect(await a.next("welcome")).toMatchObject(options);
      a.send({ t: "chat", text: "independent policy" });
      if (options.chatOn) expect((await a.next("chat")).text).toBe("independent policy");
      else expect((await a.next("err")).code).toBe("chat_disabled");
      const ice = await api(`/api/parties/${id}/voice/ice`, alice, { method: "POST", body: "{}" });
      expect(ice.status).toBe(options.voiceOn ? 200 : 403);
      a.ws.close();
    },
  );

  it("keeps non-default settings across create, preview, join, host transfer and storage reload", async () => {
    const res = await create(JSON.stringify({ title: "Quiet Netflix", ...settings }));
    expect(res.status).toBe(201);
    const made = await res.json<{ id: string }>();
    expect(made).toMatchObject(settings);
    expect(await (await api(`/api/parties/${made.id}`, bob)).json()).toMatchObject(settings);
    const a = await join(made.id, alice);
    expect(await a.next("welcome")).toMatchObject(settings);
    const b = await join(made.id, bob);
    expect(await b.next("welcome")).toMatchObject(settings);
    a.send({ t: "host", to: "options-bob" });
    expect((await b.next("members")).host).toBe("options-bob");
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(made.id));
    await runInDurableObject(stub, async (room: PartyRoom, state) => {
      expect(await state.storage.get("meta")).toMatchObject(settings);
      await room.onStart();
    });
    const reconnect = await join(made.id, alice);
    expect(await reconnect.next("welcome")).toMatchObject({ ...settings, host: "options-bob" });
    expect(await (await api(`/api/parties/${made.id}`, alice)).json()).toMatchObject(settings);
    a.ws.close();
    b.ws.close();
    reconnect.ws.close();
  });

  it.each([undefined, "", "{}"])("keeps legacy empty create body %j compatible", async (body) => {
    const res = await create(body);
    expect(res.status).toBe(201);
    const made = await res.json<{ id: string }>();
    expect(made).toMatchObject({ appId: "youtube", chatOn: true, voiceOn: true });
    expect(await (await api(`/api/parties/${made.id}`, alice)).json()).toMatchObject({ appId: "youtube", chatOn: true, voiceOn: true });
    const a = await join(made.id, alice);
    expect(await a.next("welcome")).toMatchObject({ appId: "youtube", chatOn: true, voiceOn: true });
    a.ws.close();
  });

  it.each([
    "null", "[]", "true", "42", '"room"', "{", " ",
    '{"title":12}', '{"title":null}', '{"appId":"unknown"}', '{"appId":"nf"}',
    '{"appId":null}', '{"chatOn":0}', '{"chatOn":null}', '{"voiceOn":"false"}', '{"voiceOn":null}',
  ])("rejects malformed create body %s without creating a room", async (body) => {
    const before = await env.DB.prepare("SELECT COUNT(*) AS n FROM party").first<{ n: number }>();
    const res = await create(body);
    expect(res.status).toBe(400);
    const count = await env.DB.prepare("SELECT COUNT(*) AS n FROM party").first<{ n: number }>();
    expect(count?.n).toBe(before?.n);
  });

  it("recognizes registry app ids and uses loaded media for the effective app", async () => {
    const res = await create(JSON.stringify({ appId: "prime" }));
    expect(res.status).toBe(201);
    const { id } = await res.json<{ id: string }>();
    const a = await join(id, alice);
    expect(await a.next("welcome")).toMatchObject({ appId: "prime" });
    for (const [mediaId, appId] of [["nf:80100172", "netflix"], ["dQw4w9WgXcQ", "youtube"], ["jc:title", "jiohotstar"]]) {
      a.send({ t: "ctl", op: "load", mediaId });
      await a.next("state");
      expect(await (await api(`/api/parties/${id}`, alice)).json()).toMatchObject({ appId });
      const b = await join(id, bob);
      expect(await b.next("welcome")).toMatchObject({ appId });
      b.ws.close();
    }
    a.ws.close();
  });

  it("defaults old durable metadata while deriving its app from stored playback", async () => {
    const { id } = await (await create("{}")).json<{ id: string }>();
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(id));
    await runInDurableObject(stub, async (room: PartyRoom, state) => {
      await state.storage.put("meta", { hostUserId: "options-alice", title: "Legacy" });
      await state.storage.put("state", {
        mediaId: "pv:B000000000", playing: false, position: 0, refTime: Date.now(), rate: 1, version: 1,
      });
      await room.onStart();
    });
    expect(await (await api(`/api/parties/${id}`, alice)).json()).toMatchObject({ appId: "prime", chatOn: true, voiceOn: true });
    const a = await join(id, alice);
    expect(await a.next("welcome")).toMatchObject({ appId: "prime", chatOn: true, voiceOn: true });
    a.send({ t: "chat", text: "Legacy chat" });
    expect((await a.next("chat")).text).toBe("Legacy chat");
    a.ws.close();
  });

  it("blocks chat and voice announcements, permits voice leave cleanup, and blocks every HTTP voice op", async () => {
    const { id } = await (await create(JSON.stringify(settings))).json<{ id: string }>();
    const a = await join(id, alice);
    await a.next("welcome");
    a.send({ t: "chat", text: "should not relay" });
    expect((await a.next("err")).code).toBe("chat_disabled");
    a.send({ t: "voice", sessionId: "fake", track: "mic", muted: false });
    expect((await a.next("err")).code).toBe("voice_disabled");
    // Seed an old connection's announcement to exercise cleanup after policy is disabled.
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(id));
    await runInDurableObject(stub, (room: PartyRoom) => {
      for (const conn of room.getConnections()) {
        const state = conn.state as Record<string, unknown>;
        conn.setState({ ...state, voice: { sessionId: "old", track: "mic", muted: false } });
      }
    });
    a.send({ t: "voice", leave: true });
    expect((await a.next("voice")).peers).toEqual([]);
    for (const op of ["ice", "session", "tracks", "renegotiate", "close"]) {
      const response = await api(`/api/parties/${id}/voice/${op}`, alice, { method: "POST", body: "{}" });
      expect(response.status).toBe(403);
      expect(await response.json()).toEqual({ error: "voice_disabled" });
    }
    await runInDurableObject(stub, async (room: PartyRoom) => {
      // Test bindings are synthetic: temporarily model a deployment with no SFU configured.
      const bindings = (room as unknown as { env: { REALTIME_APP_ID?: string } }).env;
      const configured = bindings.REALTIME_APP_ID;
      bindings.REALTIME_APP_ID = "";
      try {
        const member = await room.voice("options-alice", "session", "{}");
        expect(member).toEqual({ status: 403, json: JSON.stringify({ error: "voice_disabled" }) });
        const outsider = await room.voice("not-a-member", "session", "{}");
        expect(outsider).toEqual({ status: 403, json: JSON.stringify({ error: "not_in_party" }) });
      } finally {
        bindings.REALTIME_APP_ID = configured;
      }
    });
    a.send({ t: "ping", c: 5 });
    expect((await a.next("pong")).c).toBe(5);
    a.ws.close();
  });

  it("keeps the clock for a room where everyone opens their own copy of a file", async () => {
    const { id } = await (await create(JSON.stringify({ appId: "file" }))).json<{ id: string }>();
    const a = await join(id, alice);
    expect((await a.next("welcome")).appId).toBe("file");
    const b = await join(id, bob);
    await b.next("welcome");
    a.send({ t: "ctl", op: "load", mediaId: "file:5400000-abc123", title: "Holiday film" });
    const loaded = (await b.next("state")).state;
    expect(loaded).toMatchObject({ mediaId: "file:5400000-abc123", mediaTitle: "Holiday film", playing: false, position: 0 });
    // An ad hold is only for YouTube: a file never makes the others wait.
    a.send({ t: "ctl", op: "play", pos: 0 });
    const playing = (await b.next("state")).state;
    expect(playing.playing).toBe(true);
    b.send({ t: "hold", on: true, version: playing.version });
    // A guest says their copy is open; everyone hears it.
    b.send({ t: "at", pos: 1 });
    expect(await a.next("at")).toMatchObject({ from: "options-bob", pos: 1 });
    const c = await join(id, emulatorToken("options-file-late"));
    const welcome = await c.next("welcome");
    expect(welcome.appId).toBe("file");
    expect(welcome.state.playing).toBe(true);
    for (const member of [a, b, c]) member.ws.close();
  });

  it("refuses file ids that carry anything but a length and a token", () => {
    const load = (mediaId: string) => parseClientMessage(JSON.stringify({ t: "ctl", op: "load", mediaId }));
    expect(load("file:5400000-abc123")).not.toBeNull();
    for (const bad of ["file:", "file:abc", "file:0-abc", "file:5400000", "file:5400000-", "file:1234567890-a", "file:54-A_b", "files:54-a"]) {
      expect(load(bad), bad).toBeNull();
    }
  });
});
