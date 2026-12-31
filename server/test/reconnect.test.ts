import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { expect, it } from "vitest";

import type { PartyRoom } from "../src/party";
import { MAX_SOCKETS_PER_USER } from "../src/protocol";
import { api, emulatorToken, join } from "./helpers";

const VIDEO = "aqz-KE-bpKQ";
const PHONE = "phone-0123456789abcdef";
const TABLET = "tablet-0123456789abcdef";

async function room() {
  const people = { host: crypto.randomUUID(), guest: crypto.randomUUID() };
  const { id: code } = await (
    await api("/api/parties", emulatorToken(people.host), { method: "POST", body: "{}" })
  ).json<{ id: string }>();
  const enter = async (who: keyof typeof people, client?: string) => {
    const socket = await join(code, emulatorToken(people[who]), client);
    const closed = new Promise<number>((resolve) => socket.ws.addEventListener("close", (e) => resolve(e.code)));
    return { ...socket, closed, welcome: await socket.next("welcome") };
  };
  return { ...people, code, enter, stub: env.PartyRoom.get(env.PartyRoom.idFromName(code)) };
}

type Entered = Awaited<ReturnType<Awaited<ReturnType<typeof room>>["enter"]>>;

const settle = async (socket: Entered) => {
  socket.send({ t: "ping", c: 1 });
  await socket.next("pong");
};
const sockets = (stub: DurableObjectStub<PartyRoom>) =>
  runInDurableObject(stub, (r: PartyRoom) => [...r.getConnections()].filter((c) => c.state).length);

it("replaces the socket an app left behind, so leaving works at once", async () => {
  const { host, guest, enter, stub } = await room();
  const lost = await enter("host", PHONE);
  const friend = await enter("guest");
  const back = await enter("host", PHONE);
  expect(back.welcome).toMatchObject({ host, members: [{ id: host }, { id: guest }].reverse() });
  expect(await lost.closed).toBe(1000);
  expect(await sockets(stub)).toBe(2);
  back.ws.close(4000, "leaving");
  let m = await friend.next("members");
  while (m.members.length > 1) m = await friend.next("members");
  expect(m.host).toBe(guest);
  friend.ws.close();
});

it("keeps another device, and apps that send no id", async () => {
  const { enter, stub } = await room();
  const all = [await enter("host", PHONE), await enter("host", TABLET), await enter("host"), await enter("host"), await enter("guest", PHONE)];
  expect(await sockets(stub)).toBe(5);
  for (const s of all) await settle(s);
  for (const s of all) s.ws.close();
});

it("ends the ad hold and call of a replaced socket", async () => {
  const { guest, enter, stub } = await room();
  const h = await enter("host");
  const lost = await enter("guest", PHONE);
  h.send({ t: "ctl", op: "load", mediaId: VIDEO });
  h.send({ t: "ctl", op: "play", pos: 0 });
  let { state } = await h.next("state");
  while (!state.playing) ({ state } = await h.next("state"));
  await runInDurableObject(stub, (_, ctx) => ctx.storage.put("sfu:mic", guest));
  lost.send({ t: "voice", sessionId: "mic", track: "mic", muted: false });
  expect((await h.next("voice")).peers).toHaveLength(1);
  lost.send({ t: "hold", on: true, version: state.version });
  expect((await h.next("state")).state.playing).toBe(false);
  const back = await enter("guest", PHONE);
  expect(back.welcome.voice).toEqual([]);
  expect((await h.next("voice")).peers).toEqual([]);
  expect((await h.next("state")).state.playing).toBe(true);
  // The same call goes on once the app announces it again.
  back.send({ t: "voice", sessionId: "mic", track: "mic", muted: false });
  expect((await h.next("voice")).peers).toHaveLength(1);
  for (const s of [h, back]) s.ws.close();
});

it("closes an account's oldest socket past the limit, and stops only its own call", async () => {
  const { host, guest, enter, stub } = await room();
  const friend = await enter("guest");
  const calls: string[] = [];
  await runInDurableObject(stub, async (r: PartyRoom, ctx) => {
    await ctx.storage.put({ "sfu:own": host, "sfu:shared": host, "sfu:friend": guest });
    (r as any).sfuFetch = async (url: string) => {
      calls.push(url.split("/sessions/")[1]);
      return Response.json({ tracks: [] });
    };
  });
  const mine: Entered[] = [];
  for (let i = 0; i < MAX_SOCKETS_PER_USER; i++) {
    mine.push(await enter("host"));
    await new Promise((resolve) => setTimeout(resolve, 2));
  }
  const voice = (s: Entered, sessionId: string) => s.send({ t: "voice", sessionId, track: "mic", muted: false });
  voice(mine[0], "own");
  voice(mine[1], "shared");
  voice(mine[2], "shared");
  for (const s of mine) await settle(s);
  // The app stops on this code; an unknown one would bring it straight back.
  mine.push(await enter("host"));
  expect(await mine[0].closed).toBe(4002);
  await expect.poll(() => calls).toEqual(["own"]);
  await new Promise((resolve) => setTimeout(resolve, 2));
  mine.push(await enter("host"));
  expect(await mine[1].closed).toBe(4002);
  expect(await sockets(stub)).toBe(MAX_SOCKETS_PER_USER + 1);
  await settle(friend);
  expect(calls).toEqual(["own"]);
  for (const s of [friend, ...mine.slice(2)]) s.ws.close();
});
