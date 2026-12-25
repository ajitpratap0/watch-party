import { env, exports } from "cloudflare:workers";
import { beforeEach, describe, expect, it } from "vitest";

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
