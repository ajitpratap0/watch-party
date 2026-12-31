import { env } from "cloudflare:workers";
import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { describe, expect, it, onTestFinished, vi } from "vitest";
import type { PartyRoom } from "../src/party";
import { LINE_UP_MS, applyMatch, emptyMatch, isLiveMatch, matchSnapshot, withoutPerson, type MatchRoom } from "../src/match";
import { parseClientMessage } from "../src/protocol";
import { api, emulatorToken, join } from "./helpers";

const T0 = 1_800_000_000_000;
const MATCH = "hs:live-abc";
const all = ["ann", "bob", "cat"];

describe("match rules", () => {
  const start = (delays: Record<string, number> = {}): MatchRoom =>
    applyMatch({ ...emptyMatch(), delays }, { t: "match", op: "line", over: 15 }, "ann", null, all, T0)!;
  const tap = (room: MatchRoom, user: string, s: number, present = all) =>
    applyMatch(room, { t: "match", op: "tap", id: room.line!.id }, user, null, present, T0 + s * 1000)!;

  it("knows a live match by its media id", () => {
    expect(isLiveMatch(MATCH)).toBe(true);
    for (const id of [null, "hs:q-live-1", "live-abcdefg", "zz:live-1"]) expect(isLiveMatch(id)).toBe(false);
  });

  it("measures everyone from the earliest tap and then finishes", () => {
    let room = tap(start(), "bob", 100);
    expect(room.delays).toEqual({});
    room = tap(room, "ann", 104.26);
    expect(room.delays).toEqual({ bob: 0, ann: 4.3 });
    room = tap(room, "cat", 131);
    expect(room).toEqual({ delays: { bob: 0, ann: 4.3, cat: 31 }, line: null });
  });

  it("keeps guarding against someone ahead who hasn't tapped", () => {
    const room = tap(tap(start({ ann: 0, bob: 20 }), "bob", 100), "cat", 110);
    expect(room.delays).toEqual({ ann: 0, bob: 20, cat: 30 });
    // Once they all have, the numbers start at zero again.
    expect(tap(room, "ann", 112).delays).toEqual({ bob: 0, cat: 10, ann: 12 });
  });

  it("lets a typed delay replace a tap", () => {
    let room = tap(tap(start(), "bob", 100), "ann", 105);
    room = applyMatch(room, { t: "match", op: "delay", s: 9 }, "ann", null, all, T0 + 106_000)!;
    expect(room.delays).toEqual({ bob: 0, ann: 9 });
    expect(tap(room, "cat", 107).delays).toEqual({ bob: 0, ann: 9, cat: 7 });
    expect(applyMatch(room, { t: "match", op: "delay", s: null }, "ann", null, all, T0)!.delays).toEqual({ bob: 0 });
  });

  it("credits network time, but not without limit", () => {
    const at = (s: number) => {
      const first = tap(start(), "bob", 100);
      return applyMatch(first, { t: "match", op: "tap", id: first.line!.id, at: T0 + s * 1000 }, "ann", null, all, T0 + 110_000)!.delays.ann;
    };
    expect(at(108)).toBe(8);
    expect(at(0)).toBe(5);
    expect(at(999)).toBe(10);
  });

  it("waits for someone who just dropped before finishing", () => {
    const room = tap(start(), "bob", 100);
    const dropped = { ...room, line: { ...room.line!, recheck: T0 + 120_000 } };
    const here = ["ann", "bob"];
    expect(tap(dropped, "ann", 101, here).line).not.toBeNull();
    expect(tap(dropped, "ann", 121, here).line).toBeNull();
  });

  it("runs one line-up at a time, until stopped or out of time", () => {
    const room = start();
    const again = { t: "match", op: "line", over: 16 } as const;
    expect(applyMatch(room, again, "bob", null, all, T0 + 1)).toBeNull();
    expect(applyMatch(room, again, "bob", null, all, T0 + LINE_UP_MS)!.line!.over).toBe(16);
    expect(matchSnapshot(room, T0 + LINE_UP_MS).line).toBeNull();
    const stop = { t: "match", op: "stop", id: room.line!.id } as const;
    expect(applyMatch(room, stop, "bob", "cat", all, T0)).toBeNull();
    expect(applyMatch(room, stop, "cat", "cat", all, T0)!.line).toBeNull();
    expect(applyMatch(room, stop, "ann", "cat", all, T0)!.line).toBeNull();
  });

  it("ignores a second tap, a wrong round and a late tap", () => {
    const room = tap(start(), "bob", 1);
    const id = room.line!.id;
    expect(applyMatch(room, { t: "match", op: "tap", id }, "bob", null, all, T0 + 2000)).toBeNull();
    expect(applyMatch(room, { t: "match", op: "tap", id: "other" }, "ann", null, all, T0 + 2000)).toBeNull();
    expect(applyMatch(room, { t: "match", op: "tap", id }, "ann", null, all, T0 + LINE_UP_MS)).toBeNull();
  });

  it("forgets a person and caps how many it remembers", () => {
    const room = tap(tap(start({ ann: 3 }), "ann", 1), "bob", 2);
    expect(JSON.stringify(withoutPerson(room, "ann").delays)).not.toContain("ann");
    expect(withoutPerson(room, "ann").line).toMatchObject({ before: {}, taps: { bob: T0 + 2000 } });
    let many = emptyMatch();
    for (let i = 0; i < 60; i++) many = applyMatch(many, { t: "match", op: "delay", s: 1 }, `u${i}`, null, [], T0)!;
    expect(Object.keys(many.delays)).toHaveLength(50);
    expect(many.delays.u59).toBe(1);
  });

  it("parses strictly", () => {
    const parse = (m: object) => parseClientMessage(JSON.stringify({ t: "match", ...m }));
    expect(parse({ op: "delay", s: 12.5, x: 1 })).toEqual({ t: "match", op: "delay", s: 12.5 });
    expect(parse({ op: "delay", s: null })).toEqual({ t: "match", op: "delay", s: null });
    expect(parse({ op: "line", over: 20 })).toEqual({ t: "match", op: "line", over: 20 });
    expect(parse({ op: "tap", id: "a-1", at: 5 })).toEqual({ t: "match", op: "tap", id: "a-1", at: 5 });
    expect(parse({ op: "stop", id: "a-1" })).toEqual({ t: "match", op: "stop", id: "a-1" });
    for (const bad of [
      {}, { op: "delay" }, { op: "delay", s: -1 }, { op: "delay", s: 181 }, { op: "line", over: 0 }, { op: "line", over: 1.5 },
      { op: "line", over: 21 }, { op: "tap" }, { op: "tap", id: "a b" }, { op: "tap", id: "a", at: "x" }, { op: "stop" }, { op: "x" },
    ]) expect(parse(bad)).toBeNull();
  });
});

describe("match rooms", () => {
  async function setup() {
    const tokens = { ann: emulatorToken("ann"), bob: emulatorToken("bob") };
    const { id } = await (
      await api("/api/parties", tokens.ann, { method: "POST", body: JSON.stringify({ appId: "jiohotstar" }) })
    ).json<{ id: string }>();
    const connect = async (who: keyof typeof tokens) => {
      const c = await join(id, tokens[who]);
      onTestFinished(() => { try { c.ws.close(1000); } catch { /* closed by the test */ } });
      expect((await c.next("welcome")).matches).toBe(true);
      return c;
    };
    const ann = await connect("ann");
    const bob = await connect("bob");
    return { id, ann, bob, connect, stub: env.PartyRoom.get(env.PartyRoom.idFromName(id)) };
  }

  it("shares delays, lines up, survives a reload and forgets a removed person", async () => {
    const { ann, bob, connect, stub } = await setup();
    ann.send({ t: "ctl", op: "load", mediaId: MATCH, title: "Mumbai v Chennai" });
    expect(await bob.next("match")).toEqual({ t: "match", delays: {}, line: null });
    await ann.next("match");
    // Anyone can start, not only the host.
    bob.send({ t: "match", op: "line", over: 3 });
    const line = (await ann.next("match")).line!;
    expect(line).toMatchObject({ over: 3, by: "bob", tapped: [] });
    ann.send({ t: "match", op: "tap", id: line.id });
    expect((await ann.next("match")).line!.tapped).toEqual(["ann"]);
    bob.send({ t: "match", op: "tap", id: line.id });
    const done = await ann.next("match");
    expect(done.line).toBeNull();
    expect(Object.keys(done.delays).sort()).toEqual(["ann", "bob"]);

    bob.send({ t: "match", op: "delay", s: 14 });
    expect((await ann.next("match")).delays.bob).toBe(14);
    await runInDurableObject(stub, (room: PartyRoom) => room.onStart());
    const again = await connect("bob");
    expect((await again.next("match")).delays.bob).toBe(14);

    await stub.removeMember("ann", "bob");
    expect((await ann.next("match")).delays).not.toHaveProperty("bob");
  });

  it("closes a line-up when the only person without a tap leaves", async () => {
    const { ann, bob, id, stub } = await setup();
    const enter = async () => {
      const c = await join(id, emulatorToken("cat"));
      await c.next("welcome");
      return c;
    };
    const line = async (open: boolean) => {
      for (;;) {
        const m = await ann.next("match");
        if ((m.line !== null) === open) return m;
      }
    };
    const tapped = async (over: number) => {
      ann.send({ t: "match", op: "line", over });
      const { id } = (await line(true)).line!;
      ann.send({ t: "match", op: "tap", id });
      bob.send({ t: "match", op: "tap", id });
      while ((await line(true)).line!.tapped.length < 2);
    };
    ann.send({ t: "ctl", op: "load", mediaId: MATCH });
    let cat = await enter();
    await tapped(3);
    cat.ws.close(4000, "leaving");
    expect(Math.min(...Object.values((await line(false)).delays))).toBe(0);

    // A dropped phone gets a moment to come back first.
    cat = await enter();
    await tapped(4);
    await runInDurableObject(stub, (room: PartyRoom) => { (room as any).env = { ...(room as any).env, HOST_GRACE_MS: "20000" }; });
    cat.ws.close(3001, "lost");
    while ((await ann.next("members")).members.length > 2);
    expect(ann.hasPending("match")).toBe(false);
    const due = (await runInDurableObject(stub, (_, state) => state.storage.getAlarm()))!;
    expect(due - Date.now()).toBeLessThan(21_000);
    vi.spyOn(Date, "now").mockReturnValue(due);
    onTestFinished(() => { vi.restoreAllMocks(); });
    await runDurableObjectAlarm(stub);
    await line(false);
  });

  it("keeps waiting for a dropped phone that came back", async () => {
    const { ann, bob, connect, stub } = await setup();
    ann.send({ t: "ctl", op: "load", mediaId: MATCH });
    ann.send({ t: "match", op: "line", over: 3 });
    let line = (await ann.next("match")).line;
    while (!line) line = (await ann.next("match")).line;
    ann.send({ t: "match", op: "tap", id: line.id });
    while (!(await ann.next("match")).line!.tapped.length);
    await runInDurableObject(stub, (room: PartyRoom) => { (room as any).env = { ...(room as any).env, HOST_GRACE_MS: "20000" }; });
    bob.ws.close(3001, "lost");
    while ((await ann.next("members")).members.length > 1);
    const again = await connect("bob");
    const now = Date.now();
    vi.spyOn(Date, "now").mockReturnValue(now + 20_000);
    onTestFinished(() => { vi.restoreAllMocks(); });
    await runDurableObjectAlarm(stub);
    again.send({ t: "match", op: "tap", id: line.id });
    expect((await ann.next("match")).line).toBeNull();
  });

  it("ends a line-up with the match and says nothing in other rooms", async () => {
    const { ann, bob, stub } = await setup();
    ann.send({ t: "match", op: "delay", s: 5 });
    ann.send({ t: "ctl", op: "load", mediaId: "hs:q-1", title: "Panchayat" });
    await bob.next("state");
    expect(bob.hasPending("match")).toBe(false);
    ann.send({ t: "ctl", op: "load", mediaId: MATCH });
    expect((await bob.next("match")).delays).toEqual({});
    ann.send({ t: "match", op: "line", over: 1 });
    expect((await bob.next("match")).line).not.toBeNull();
    ann.send({ t: "ctl", op: "load", mediaId: "hs:q-2", title: "Panchayat" });
    expect((await bob.next("match")).line).toBeNull();
    await stub.end();
    await runInDurableObject(stub, async (_room: PartyRoom, state) => expect(await state.storage.get("match")).toBeUndefined());
  });
});
