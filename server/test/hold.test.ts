import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { describe, expect, it, onTestFinished, vi } from "vitest";
import type { PartyRoom } from "../src/party";
import { HOLD_MAX_MS, canStartHold, pauseForHold, resumeFromHold } from "../src/hold";
import { applyControl, initialState, parseClientMessage } from "../src/protocol";
import { api, emulatorToken, join } from "./helpers";

const VIDEO = "aqz-KE-bpKQ";
const T0 = 1_800_000_000_000;
const playing = { ...initialState(T0), mediaId: VIDEO, playing: true, position: 100, version: 4 };

describe("hold rules", () => {
  it("steps back to the waiting phone, but only a little", () => {
    expect(pauseForHold(playing, 101, T0 + 4000)).toMatchObject({ playing: false, position: 101, version: 5 });
    expect(pauseForHold(playing, 0, T0 + 4000).position).toBe(104);
    expect(pauseForHold(playing, 500, T0 + 4000).position).toBe(104);
    expect(pauseForHold(playing, undefined, T0 + 4000).position).toBe(104);
  });

  it("resumes where the finished phone already is, if that is close", () => {
    const held = pauseForHold(playing, 101, T0 + 4000);
    expect(resumeFromHold(held, T0 + 30_000, { pos: 102, at: T0 + 29_500 })).toMatchObject({ playing: true, position: 102.5, refTime: T0 + 30_000 });
    expect(resumeFromHold(held, T0 + 30_000, { pos: 900 }).position).toBe(101);
    expect(resumeFromHold(held, T0 + 30_000, { pos: 900 }, true).position).toBe(900);
    expect(resumeFromHold(held, T0 + 30_000).position).toBe(101);
  });

  it("only holds a running YouTube video", () => {
    expect(canStartHold(playing, T0)).toBe(true);
    expect(canStartHold({ ...playing, playing: false }, T0)).toBe(false);
    expect(canStartHold({ ...playing, mediaId: "nf:80100172" }, T0)).toBe(false);
    expect(canStartHold(applyControl(playing, { op: "countdown" }, T0), T0)).toBe(false);
  });

  it("parses hold messages strictly", () => {
    const parse = (m: object) => parseClientMessage(JSON.stringify({ t: "hold", ...m }));
    expect(parse({ on: true, version: 2, pos: 1.5, x: 1 })).toEqual({ t: "hold", on: true, version: 2, pos: 1.5 });
    expect(parse({ on: false, pos: 3, at: 9 })).toEqual({ t: "hold", on: false, pos: 3, at: 9 });
    for (const bad of [{}, { on: true }, { on: 1, version: 1 }, { on: true, version: 1, pos: -1 }, { on: false, at: "x" }]) {
      expect(parse(bad)).toBeNull();
    }
  });
});

describe("ad holds in a room", () => {
  async function setup() {
    const tokens = { host: emulatorToken("host"), ann: emulatorToken("ann"), bob: emulatorToken("bob") };
    const { id } = await (await api("/api/parties", tokens.host, { method: "POST", body: "{}" })).json<{ id: string }>();
    const connect = async (who: keyof typeof tokens) => {
      const c = await join(id, tokens[who]);
      onTestFinished(() => { try { c.ws.close(1000); } catch { /* closed by the test */ } });
      expect((await c.next("welcome")).holds).toBe(true);
      return c;
    };
    const host = await connect("host");
    const ann = await connect("ann");
    const bob = await connect("bob");
    const all = [host, ann, bob];
    const states = async () => {
      const got = await Promise.all(all.map((c) => c.next("state")));
      return got[0].state;
    };
    host.send({ t: "ctl", op: "load", mediaId: VIDEO });
    await states();
    host.send({ t: "ctl", op: "play", pos: 0 });
    const { version } = await states();
    const stub = env.PartyRoom.get(env.PartyRoom.idFromName(id));
    return { host, ann, bob, connect, states, version, stub };
  }

  it("pauses for a guest's ad and plays again when it ends", async () => {
    const { host, ann, states, version } = await setup();
    ann.send({ t: "hold", on: true, version, pos: 0 });
    expect(await host.next("hold")).toEqual({ t: "hold", version: version + 1, from: ["ann"] });
    expect(await states()).toMatchObject({ playing: false, position: 0, version: version + 1 });
    // A heartbeat sent before the host heard about the hold changes nothing.
    host.send({ t: "hb", pos: 3, playing: true });
    ann.send({ t: "hold", on: false, pos: 0.5 });
    expect(await states()).toMatchObject({ playing: true, position: 0.5, version: version + 2 });
  });

  it("waits for everyone, and tells a late joiner who that is", async () => {
    const { host, ann, bob, connect, states, version } = await setup();
    ann.send({ t: "hold", on: true, version, pos: 0 });
    await states();
    bob.send({ t: "hold", on: true, version: version + 1, pos: 0 });
    await host.next("hold");
    expect((await host.next("hold")).from).toEqual(["ann", "bob"]);
    const again = await connect("host");
    expect((await again.next("hold")).from).toEqual(["ann", "bob"]);
    ann.send({ t: "hold", on: false, pos: 0 });
    expect((await host.next("hold")).from).toEqual(["bob"]);
    expect(host.hasPending("state")).toBe(false);
    bob.ws.close(1000);
    expect((await host.next("state")).state).toMatchObject({ playing: true });
  });

  it("lets the host carry on, and a scrub keeps the room waiting", async () => {
    const { host, ann, states, version } = await setup();
    ann.send({ t: "hold", on: true, version });
    await states();
    await host.next("hold");
    host.send({ t: "ctl", op: "seek", pos: 50 });
    expect(await host.next("hold")).toMatchObject({ version: version + 2, from: ["ann"] });
    expect(await states()).toMatchObject({ playing: false, position: 50 });
    host.send({ t: "ctl", op: "play" });
    expect(await states()).toMatchObject({ playing: true, version: version + 3 });
    // The ad ends later; nothing is held any more.
    ann.send({ t: "hold", on: false, pos: 50 });
    host.send({ t: "ctl", op: "pause", pos: 60 });
    expect(await states()).toMatchObject({ playing: false, version: version + 4 });
  });

  it("keeps the room paused if the host pauses during a hold", async () => {
    const { host, ann, states, version } = await setup();
    ann.send({ t: "hold", on: true, version });
    await states();
    host.send({ t: "ctl", op: "pause", pos: 5 });
    await states();
    ann.send({ t: "hold", on: false, pos: 5 });
    ann.send({ t: "ping", c: 1 });
    await ann.next("pong");
    expect(host.hasPending("state")).toBe(false);
  });

  it("ignores stale holds and limits how often one phone can hold", async () => {
    const { host, ann, states, version } = await setup();
    ann.send({ t: "hold", on: true, version: version - 1 });
    let v = version;
    for (let i = 0; i < 3; i++) {
      ann.send({ t: "hold", on: true, version: v });
      await states();
      ann.send({ t: "hold", on: false });
      v = (await states()).version;
    }
    ann.send({ t: "hold", on: true, version: v });
    ann.send({ t: "ping", c: 1 });
    await ann.next("pong");
    expect(host.hasPending("state")).toBe(false);
  });

  it("stops waiting after the limit", async () => {
    const { ann, states, version, stub } = await setup();
    ann.send({ t: "hold", on: true, version });
    await states();
    ann.send({ t: "ping", c: 1 });
    await ann.next("pong");
    await runInDurableObject(stub, async (room: PartyRoom, state) => {
      const alarm = await state.storage.getAlarm();
      expect(alarm).toBeGreaterThan(Date.now());
      expect(alarm).toBeLessThanOrEqual(Date.now() + HOLD_MAX_MS);
      const clock = vi.spyOn(Date, "now").mockReturnValue(alarm!);
      try { await room.onAlarm(); } finally { clock.mockRestore(); }
    });
    expect(await states()).toMatchObject({ playing: true, version: version + 2 });
  });
});
