import { env, exports } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { beforeEach, describe, expect, it, onTestFinished, vi } from "vitest";
import type { PartyRoom } from "../src/party";

import { BASE, api, emulatorToken, join, openSocket, ticketFor } from "./helpers";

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

  it("keeps identities, membership and playback out of the signed-in preview", async () => {
    const res = await api("/api/parties", alice, { method: "POST", body: JSON.stringify({ title: "Movie night" }) });
    expect(res.status).toBe(201);
    const party = await res.json<{ id: string }>();
    expect(party.id).toMatch(/^[2-9A-HJ-NP-Z]{8}$/);
    expect(party).toMatchObject({ hostUserId: "alice" });
    const path = `/api/parties/${party.id}`;
    expect((await api(path, undefined)).status).toBe(401);
    const missing = await api("/api/parties/ZZZZZZZZ", bob);
    expect(missing.status).toBe(404);
    const a = await join(party.id, alice);
    try {
      expect((await a.next("welcome")).state.version).toBe(0);
      a.send({ t: "ctl", op: "load", mediaId: "nf:80100172", title: "Private episode" });
      await a.next("state");
      for (const token of [bob, alice]) {
        const preview = await api(path.toLowerCase(), token);
        expect(preview.status).toBe(200);
        expect(await preview.json()).toEqual({
          id: party.id, title: "Movie night", hostUserId: "", appId: "netflix", chatOn: true, voiceOn: true,
        });
        expect(preview.headers.get("Cache-Control")).toBe("private, no-store");
      }
      expect(missing.headers.get("Cache-Control")).toBe("private, no-store");
      const b = await join(party.id, bob);
      try {
        expect(await b.next("welcome")).toMatchObject({
          host: "alice",
          members: expect.arrayContaining([expect.objectContaining({ id: "alice", name: "Alice" })]),
          state: { mediaId: "nf:80100172", mediaTitle: "Private episode" },
        });
      } finally {
        b.ws.close();
      }
    } finally {
      a.ws.close();
    }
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

  it("companion mode: titled load, countdown, and rate-limited \"I'm at\" reports", async () => {
    const { id } = await (await api("/api/parties", alice, { method: "POST", body: "{}" })).json<{ id: string }>();
    const a = await join(id, alice);
    await a.next("welcome");
    const b = await join(id, bob);
    await b.next("welcome");

    a.send({ t: "ctl", op: "load", mediaId: "nf:80100172", title: "Stranger Things" });
    expect((await b.next("state")).state).toMatchObject({ mediaId: "nf:80100172", mediaTitle: "Stranger Things", playing: false });

    const before = Date.now();
    a.send({ t: "ctl", op: "countdown", pos: 754 });
    const cd = (await b.next("state")).state;
    expect(cd).toMatchObject({ playing: true, position: 754 });
    expect(cd.refTime).toBeGreaterThanOrEqual(before + 3500);
    // A host heartbeat during the countdown changes nothing.
    a.send({ t: "hb", pos: 0, playing: false });
    // Guests can't start one.
    b.send({ t: "ctl", op: "countdown" });
    expect((await b.next("err")).code).toBe("not_host");

    b.send({ t: "at", pos: 758 });
    const at = await a.next("at");
    expect(at).toMatchObject({ t: "at", from: "bob", pos: 758 });
    expect(typeof at.at).toBe("number");
    // Burst of 3, then slowed down.
    b.send({ t: "at", pos: 759 });
    b.send({ t: "at", pos: 760 });
    b.send({ t: "at", pos: 761 });
    expect((await b.next("err")).code).toBe("rate_limited");

    // The heartbeat sent during the countdown never produced a state change.
    a.send({ t: "ping", c: 1 });
    await a.next("pong");
    const reconnect = await join(id, alice);
    expect((await reconnect.next("welcome")).state).toMatchObject({ playing: true, version: cd.version });
    reconnect.ws.close();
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

describe("Netflix shared signals", () => {
  async function setup() {
    const body = JSON.stringify({ appId: "netflix", chatOn: false, voiceOn: false });
    const { id } = await (await api("/api/parties", emulatorToken("host"), { method: "POST", body })).json<{ id: string }>();
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(id));
    const connect = async (user: string) => {
      const socket = await join(id, emulatorToken(user));
      onTestFinished(() => socket.ws.close());
      return { ...socket, welcome: await socket.next("welcome") };
    };
    const host = await connect("host");
    expect(host.welcome).toMatchObject({ watchTogether: true, chatOn: false, voiceOn: false });
    const guest = await connect("guest");
    host.send({ t: "ctl", op: "load", mediaId: "nf:episode-1" });
    await Promise.all([host.next("state"), guest.next("state")]);
    const play = async () => {
      host.send({ t: "ctl", op: "play", pos: 50 });
      await Promise.all([host.next("state"), guest.next("state")]);
    };
    return { host, guest, connect, play, stub };
  }
  const ready = { t: "watch", version: 1, op: "ready", status: "ready" };
  const ask = { t: "watch", version: 2, op: "ask", host: "host" };
  const countdown = { t: "watch", version: 1, op: "countdown", pos: 44, delayMs: 15000 };

  async function expectNoWatch(socket: Awaited<ReturnType<typeof join>>) {
    socket.send({ t: "ping", c: 1 });
    await socket.next("pong");
    expect(socket.hasPending("watch")).toBe(false);
  }

  it("advertises the off switch and enforces it even for clients ignoring welcome", async () => {
    const { host, connect, stub } = await setup();
    const configure = (enabled: boolean) => runInDurableObject(stub, (room: PartyRoom) => {
      const bindings = (room as unknown as { env: { WATCH_TOGETHER?: string } }).env;
      if (enabled) delete bindings.WATCH_TOGETHER;
      else bindings.WATCH_TOGETHER = "false";
    });
    await configure(false);
    try {
      const newcomer = await connect("new");
      expect(newcomer.welcome.watchTogether).toBe(false);
      host.send(countdown);
      expect((await host.next("err")).code).toBe("bad_message");
      host.send({ t: "ctl", op: "countdown", pos: 45 });
      expect((await newcomer.next("state")).state).toMatchObject({ version: 2, position: 45, playing: true });
    } finally {
      await configure(true);
    }
  });

  it("keeps one voluntary status across devices and storage reload, clearing on last departure", async () => {
    const { host, guest, connect, stub } = await setup();
    const before = Date.now();
    guest.send({ ...ready, from: "host", expiresAt: 0 });
    const snapshot = await host.next("watch");
    expect(snapshot).toMatchObject({ host: "host", version: 1, ready: [{ from: "guest", status: "ready" }], requests: [] });
    expect(snapshot.ready[0].expiresAt).toBeGreaterThanOrEqual(before + 120000);
    expect(snapshot.ready[0].expiresAt).toBeLessThanOrEqual(Date.now() + 120000);
    await runInDurableObject(stub, (room: PartyRoom) => room.onStart());
    const second = await connect("guest");
    expect(await second.next("watch")).toEqual(snapshot);
    guest.send(ready);
    guest.send({ t: "ping", c: 1 });
    await guest.next("pong");
    second.send({ ...ready, status: "wait" });
    expect((await host.next("watch")).ready).toMatchObject([{ from: "guest", status: "wait" }]);
    second.ws.close(4000);
    host.send(ready);
    expect((await host.next("watch")).ready).toHaveLength(2);
    guest.ws.close(4000);
    expect((await host.next("watch")).ready).toMatchObject([{ from: "host" }]);
    host.send({ ...ready, status: "clear" });
    expect((await host.next("watch")).ready).toEqual([]);
  });

  it("schedules expiry from the server clock and removes expired signals even without client writes", async () => {
    const { host, guest, stub } = await setup();
    guest.send(ready);
    const { expiresAt } = (await host.next("watch")).ready[0];
    await runInDurableObject(stub, async (room: PartyRoom, state) => {
      expect(await state.storage.getAlarm()).toBe(expiresAt);
      const clock = vi.spyOn(Date, "now").mockReturnValue(expiresAt);
      try { await room.onAlarm(); } finally { clock.mockRestore(); }
    });
    expect((await host.next("watch")).ready).toEqual([]);
  });

  it("requires a loaded Netflix title, the current host and version for playback changes", async () => {
    const { host, guest } = await setup();
    guest.send(countdown);
    expect((await guest.next("err")).code).toBe("not_host");
    for (const action of [
      { ...countdown, version: 0 }, { ...countdown, delayMs: 2000 },
      { t: "ctl", op: "countdown", version: 0 }, { t: "ctl", op: "countdown", delayMs: 15000 },
    ]) {
      host.send(action);
      expect((await host.next("err")).code).toBe("bad_message");
    }
    guest.send(ready);
    await host.next("watch");
    const start = Date.now();
    host.send(countdown);
    const result = (await host.next("state")).state;
    expect(result).toMatchObject({ position: 44, playing: true, version: 2 });
    expect(result.refTime).toBeGreaterThanOrEqual(start + 15000);
    expect(result.refTime).toBeLessThanOrEqual(Date.now() + 15000);
    expect(await host.next("watch")).toMatchObject({ version: 2, ready: [] });
    guest.send(ask);
    expect((await guest.next("err")).code).toBe("bad_message");
    host.send({ ...countdown, version: 2 });
    expect((await host.next("err")).code).toBe("bad_message");
    host.send({ t: "watch", op: "pause", pos: 44, version: 2 });
    expect((await host.next("state")).state).toMatchObject({ playing: false, position: 44, version: 3 });
    host.send({ ...countdown, version: 3, delayMs: 3500 });
    expect((await host.next("state")).state.refTime).toBeLessThanOrEqual(Date.now() + 3500);
    host.send({ t: "ctl", op: "load", mediaId: "pv:episode" });
    const { version } = (await host.next("state")).state;
    for (const message of [countdown, ready]) {
      host.send({ ...message, version });
      expect((await host.next("err")).code).toBe("bad_message");
    }
  });

  it("filters stale reports and preserves the distinction between legacy and versioned reports", async () => {
    const { host, guest } = await setup();
    guest.send({ t: "at", pos: 20, version: 0 });
    guest.send({ t: "at", pos: 21, version: 1 });
    expect(await host.next("at")).toMatchObject({ from: "guest", pos: 21, version: 1 });
    guest.send({ t: "at", pos: 22 });
    expect(await host.next("at")).not.toHaveProperty("version");
  });

  it.each([20_000, 180_000])("clears asks on host drop and services expiry and %ims host grace in order", async (grace) => {
    const { host, guest, connect, play, stub } = await setup();
    await play();
    const setGrace = (ms: string) => runInDurableObject(stub, (room: PartyRoom) => {
      (room as unknown as { env: { HOST_GRACE_MS: string } }).env.HOST_GRACE_MS = ms;
    });
    await setGrace(String(grace));
    try {
      guest.send(ask);
      const { id } = (await guest.next("watch")).requests[0];
      host.ws.close(1000);
      expect((await guest.next("members")).members).toHaveLength(1);
      expect(await guest.next("watch")).toMatchObject({ host: "host", requests: [] });
      guest.send(ask);
      expect((await guest.next("err")).code).toBe("bad_message");
      const back = await connect("host");
      expect((await guest.next("members")).members).toHaveLength(2);
      back.send({ ...ask, op: "accept", id });
      expect((await back.next("err")).code).toBe("bad_message");
      back.send({ t: "watch", version: 2, op: "pause", pos: 1 });
      await guest.next("state");
      guest.send({ ...ready, version: 3 });
      const { expiresAt } = (await back.next("watch")).ready[0];
      back.ws.close(1000);
      expect((await guest.next("members")).members).toHaveLength(1);
      expect((await guest.next("watch")).ready).toMatchObject([{ from: "guest" }]);
      await runInDurableObject(stub, async (room: PartyRoom, state) => {
        const away = await state.storage.get<number>("hostAwaySince");
        const deadlines = [away! + grace, expiresAt].sort((a, b) => a - b);
        for (const deadline of deadlines) {
          expect(await state.storage.getAlarm()).toBe(deadline);
          const clock = vi.spyOn(Date, "now").mockReturnValue(deadline);
          try { await room.onAlarm(); } finally { clock.mockRestore(); }
        }
      });
      if (grace < 120_000) {
        expect(await guest.next("watch")).toMatchObject({ host: "guest", ready: [{ from: "guest" }] });
      }
      expect((await guest.next("watch")).ready).toEqual([]);
      expect((await guest.next("members")).host).toBe("guest");
    } finally {
      await setGrace("0");
    }
  });

  it("deduplicates private requests and accepts only the live id at the authoritative position", async () => {
    const { host, guest, connect, play } = await setup();
    const other = await connect("other");
    await play();
    const second = await connect("guest");
    const before = Date.now();
    guest.send({ ...ask, from: "other" });
    const request = await host.next("watch");
    expect(request.requests).toMatchObject([{ from: "guest", id: expect.any(String) }]);
    const { id, expiresAt } = request.requests[0];
    expect(expiresAt).toBeGreaterThanOrEqual(before + 30000);
    expect(expiresAt).toBeLessThanOrEqual(Date.now() + 30000);
    expect(await second.next("watch")).toEqual(request);
    await expectNoWatch(other);
    second.send(ask);
    second.send({ ...ask, op: "accept", id });
    expect((await second.next("err")).code).toBe("not_host");
    host.send({ ...ask, op: "accept", id, version: 1 });
    expect((await host.next("err")).code).toBe("bad_message");
    host.send({ ...ask, op: "accept", id, pos: 9999 });
    const paused = await host.next("state");
    expect(paused).toMatchObject({ by: "host", state: { version: 3, playing: false } });
    expect(paused.state.position).toBeGreaterThanOrEqual(50);
    expect(paused.state.position).toBeLessThan(55);
    expect(await host.next("watch")).toMatchObject({ version: 3, requests: [] });
    await expectNoWatch(other);
  });

  it("keeps requests private at join and on expiry, including when a second guest requests a pause", async () => {
    const { host, guest, connect, play, stub } = await setup();
    await play();
    guest.send(ask);
    const first = (await host.next("watch")).requests[0];
    expect((await guest.next("watch")).requests).toEqual([first]);
    const other = await connect("other");
    await expectNoWatch(other);
    other.send(ask);
    const second = (await other.next("watch")).requests[0];
    expect(second.from).toBe("other");
    expect((await host.next("watch")).requests).toHaveLength(2);
    await expectNoWatch(guest);
    host.send({ ...ask, op: "decline", id: second.id });
    expect((await host.next("watch")).requests).toEqual([first]);
    expect((await other.next("watch")).requests).toEqual([]);
    await expectNoWatch(guest);
    await runInDurableObject(stub, async (room: PartyRoom) => {
      const clock = vi.spyOn(Date, "now").mockReturnValue(first.expiresAt);
      try { await room.onAlarm(); } finally { clock.mockRestore(); }
    });
    expect((await host.next("watch")).requests).toEqual([]);
    expect((await guest.next("watch")).requests).toEqual([]);
    await expectNoWatch(other);
  });

  it("supports withdrawal and decline, shares the request budget across devices and rejects old ids", async () => {
    const { host, guest, connect, play } = await setup();
    await play();
    const second = await connect("guest");
    const observer = await connect("observer");
    guest.send(ask);
    const first = (await host.next("watch")).requests[0];
    second.send({ ...ask, op: "withdraw", id: first.id });
    expect((await host.next("watch")).requests).toEqual([]);
    await expectNoWatch(observer);
    host.send({ ...ask, op: "accept", id: first.id });
    expect((await host.next("err")).code).toBe("bad_message");
    second.send(ask);
    const pending = (await host.next("watch")).requests[0];
    expect(pending.id).not.toBe(first.id);
    guest.send({ ...ask, op: "withdraw", id: first.id });
    expect((await guest.next("err")).code).toBe("bad_message");
    await expectNoWatch(host);
    host.send({ ...ask, op: "decline", id: pending.id });
    expect(await host.next("watch")).toMatchObject({ requests: [], version: 2 });
    await expectNoWatch(observer);
    const fresh = await connect("guest");
    guest.ws.close(4000);
    second.ws.close(4000);
    fresh.send(ask);
    expect((await fresh.next("err")).code).toBe("rate_limited");
  });

  it("clears requests on handover, departure and episode change without replay", async () => {
    const { host, guest, connect, play } = await setup();
    const other = await connect("other");
    await play();
    guest.send(ask);
    const { id } = (await host.next("watch")).requests[0];
    host.send({ t: "host", to: "other" });
    expect(await host.next("watch")).toMatchObject({ host: "other", requests: [] });
    other.send({ ...ask, op: "accept", id });
    expect((await other.next("err")).code).toBe("bad_message");
    guest.send(ask);
    expect((await guest.next("err")).code).toBe("bad_message");
    await expectNoWatch(other);
    guest.send({ ...ask, host: "other" });
    expect((await other.next("watch")).requests).toMatchObject([{ from: "guest" }]);
    guest.ws.close(4000);
    expect((await other.next("watch")).requests).toEqual([]);
    await expectNoWatch(host);
    const returned = await connect("guest");
    expect(returned.welcome.state.playing).toBe(true);
    host.send({ ...ask, host: "other" });
    expect((await host.next("watch")).requests).toMatchObject([{ from: "host" }]);
    await expectNoWatch(returned);
    other.send({ t: "ctl", op: "load", mediaId: "nf:episode-2" });
    expect(await host.next("watch")).toMatchObject({ version: 3, requests: [] });
  });
});
