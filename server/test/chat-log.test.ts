import { env } from "cloudflare:workers";
import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { expect, it, vi } from "vitest";

import { CHAT_KEEP_MS, ChatLog, MAX_REPLAY } from "../src/chat-log";
import type { PartyRoom } from "../src/party";
import { api, emulatorToken, join } from "./helpers";

type Socket = Awaited<ReturnType<typeof join>>;

const LEFT = 4000;
const DROPPED = 3001;

async function room(options: object = {}) {
  const token = emulatorToken(crypto.randomUUID());
  const res = await api("/api/parties", token, { method: "POST", body: JSON.stringify(options) });
  expect(res.status).toBe(201);
  const { id: code } = await res.json<{ id: string }>();
  const host = await join(code, token);
  await host.next("welcome");
  return { code, host, stub: env.PartyRoom.get(env.PartyRoom.idFromName(code)) };
}

async function person(code: string) {
  const id = crypto.randomUUID();
  const token = emulatorToken(id);
  return { id, enter: () => join(code, token) };
}

async function say(from: Socket, text: string) {
  from.send({ t: "chat", text });
  while ((await from.next("chat")).text !== text);
}

/** Wait until the room no longer lists this person. */
async function gone(host: Socket, id: string) {
  while ((await host.next("members")).members.some((m) => m.id === id));
}

const settle = async (socket: Socket) => {
  socket.send({ t: "ping", c: 1 });
  await socket.next("pong");
};

const kept = (stub: DurableObjectStub<PartyRoom>) =>
  runInDurableObject(stub, async (_, ctx) => [...(await ctx.storage.list<{ text: string }>({ prefix: "chat:" })).values()].map((m) => m.text));

it("shows someone whose phone dropped out what they missed, and nobody else", async () => {
  const { code, host } = await room();
  await say(host, "before you came");
  const guest = await person(code);
  const first = await guest.enter();
  expect((await first.next("welcome")).chatSince).toBeUndefined();
  await settle(first);
  expect(first.hasPending("missed")).toBe(false);

  await say(host, "hello");
  first.ws.close(DROPPED, "lost");
  await gone(host, guest.id);
  await say(host, "are you there?");

  const back = await guest.enter();
  expect((await back.next("welcome")).chatSince).toEqual(expect.any(Number));
  expect((await back.next("missed")).messages.map((m) => m.text)).toEqual(["hello", "are you there?"]);

  const stranger = await (await person(code)).enter();
  expect((await stranger.next("welcome")).chatSince).toBeUndefined();
  await settle(stranger);
  expect(stranger.hasPending("missed")).toBe(false);
  for (const s of [host, back, stranger]) s.ws.close(LEFT);
});

it("replays while the old connection still looks alive", async () => {
  const { code, host } = await room();
  const guest = await person(code);
  const frozen = await guest.enter();
  await frozen.next("welcome");
  await say(host, "still there?");
  const back = await guest.enter();
  expect((await back.next("missed")).messages.map((m) => m.text)).toEqual(["still there?"]);
  for (const s of [host, frozen, back]) s.ws.close(LEFT);
});

it("shows nothing after leaving on purpose", async () => {
  const { code, host } = await room();
  const guest = await person(code);
  const first = await guest.enter();
  await first.next("welcome");
  first.ws.close(LEFT, "leaving");
  await gone(host, guest.id);
  await say(host, "just us");
  const back = await guest.enter();
  expect((await back.next("welcome")).chatSince).toBeUndefined();
  for (const s of [host, back]) s.ws.close(LEFT);
});

it("deletes chat within ten minutes by itself", async () => {
  const { host, stub } = await room();
  await say(host, "old");
  expect(await kept(stub)).toEqual(["old"]);
  const alarm = await runInDurableObject(stub, (_, ctx) => ctx.storage.getAlarm());
  const now = Date.now();
  expect(alarm! - now).toBeLessThanOrEqual(CHAT_KEEP_MS);

  vi.spyOn(Date, "now").mockReturnValue(now + CHAT_KEEP_MS);
  try {
    expect(await runDurableObjectAlarm(stub)).toBe(true);
  } finally {
    vi.restoreAllMocks();
  }
  expect(await kept(stub)).toEqual([]);
  host.ws.close(LEFT);
});

it("another room event never postpones the deletion", async () => {
  const { code, host, stub } = await room();
  await say(host, "old");
  const due = () => runInDurableObject(stub, (_, ctx) => ctx.storage.getAlarm());
  const before = await due();
  const guest = await person(code);
  const socket = await guest.enter();
  await socket.next("welcome");
  socket.ws.close(DROPPED, "lost");
  await gone(host, guest.id);
  expect(await due()).toBeLessThanOrEqual(before!);
  host.ws.close(LEFT);
});

it("forgets the chat of someone turned away, and all of it when the room ends", async () => {
  const { code, host, stub } = await room();
  const guest = await person(code);
  const socket = await guest.enter();
  await socket.next("welcome");
  await say(socket, "from the guest");
  await say(host, "from the host");
  await stub.turnAway(guest.id);
  expect(await kept(stub)).toEqual(["from the host"]);
  await stub.end();
  expect(await kept(stub)).toEqual([]);
});

it("keeps the newest messages of a busy chat, and says from when it is complete", async () => {
  const { host, stub } = await room();
  await runInDurableObject(stub, async (_, ctx) => {
    const log = new ChatLog(ctx.storage);
    await log.load([], Date.now());
    const now = Date.now();
    const from = { id: "a", name: "A" };
    for (let i = 0; i < MAX_REPLAY + 60; i++) await log.add({ id: `m${i}`, from, text: `${i}`, at: now - 1000 + i });
    const { since, messages } = await log.missed(now - 60_000, now);
    expect(messages).toHaveLength(MAX_REPLAY);
    expect(messages[0].text).toBe("60");
    expect(messages.at(-1)!.text).toBe(`${MAX_REPLAY + 59}`);
    expect(since).toBe(messages[0].at);
    await log.sweep(now + CHAT_KEEP_MS);
    expect(log.deadline).toBe(Infinity);
  });
  host.ws.close(LEFT);
});

it("shows someone what they missed after the room itself restarts", async () => {
  const { code, host, stub } = await room();
  const guest = await person(code);
  const leaver = await person(code);
  await (await guest.enter()).next("welcome");
  const second = await leaver.enter();
  await second.next("welcome");
  second.ws.close(LEFT, "leaving");
  await gone(host, leaver.id);
  await say(host, "before the restart");
  // Every socket goes, and the room never hears of it.
  await runInDurableObject(stub, (_, ctx) => ctx.abort("restart")).catch(() => {});

  const back = await guest.enter();
  expect((await back.next("missed")).messages.map((m) => m.text)).toEqual(["before the restart"]);
  const left = await leaver.enter();
  expect((await left.next("welcome")).chatSince).toBeUndefined();
  for (const s of [back, left]) s.ws.close(LEFT);
});

it("forgets who was here ten minutes after a restart", async () => {
  const { host, stub } = await room();
  await runInDurableObject(stub, async (_, ctx) => {
    const now = Date.now();
    await new ChatLog(ctx.storage).joined("ann", now, now);
    const log = new ChatLog(ctx.storage);
    await log.load(["ann"], now);
    expect(log.joinedBefore("ann", now + 2 * CHAT_KEEP_MS)).toBe(now);
    await log.load([], now);
    expect(log.joinedBefore("ann", now + 1000)).toBe(now);
    expect(log.joinedBefore("ann", now + CHAT_KEEP_MS)).toBeUndefined();
  });
  host.ws.close(LEFT);
});

it("keeps nothing when the room has no chat", async () => {
  const { host, stub } = await room({ appId: "netflix", chatOn: false });
  host.send({ t: "chat", text: "hi" });
  expect((await host.next("err")).code).toBe("chat_disabled");
  expect(await kept(stub)).toEqual([]);
  host.ws.close(LEFT);
});
