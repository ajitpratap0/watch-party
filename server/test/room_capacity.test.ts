import { describe, expect, it } from "vitest";

import { api, emulatorToken, join, openSocket, ticketFor } from "./helpers";

type Joined = Awaited<ReturnType<typeof join>>;

async function fullRoom() {
  const owner = emulatorToken(crypto.randomUUID());
  const created = await api("/api/parties", owner, { method: "POST", body: "{}" });
  expect(created.status).toBe(201);
  const { id, hostUserId } = await created.json<{ id: string; hostUserId: string }>();
  const tokens = [owner, ...Array.from({ length: 7 }, () => emulatorToken(crypto.randomUUID()))];
  const sockets: Joined[] = [];
  for (const token of tokens) {
    const socket = await join(id, token);
    expect((await socket.next("welcome")).members).toHaveLength(sockets.length + 1);
    sockets.push(socket);
  }
  return { id, hostUserId, tokens, sockets };
}

async function expectFull(id: string) {
  const token = emulatorToken(crypto.randomUUID());
  const response = await openSocket(id, `ticket=${await ticketFor(id, token)}`);
  expect(response.status).toBe(101);
  const ws = response.webSocket!;
  const messages: unknown[] = [];
  const closed = new Promise<number>((resolve) => ws.addEventListener("close", (event) => resolve(event.code)));
  ws.addEventListener("message", (event) => {
    messages.push(JSON.parse(event.data as string));
  });
  ws.accept();
  try {
    expect(await closed).toBe(4002);
    expect(messages).toEqual([{ t: "err", code: "room_full", msg: "This party is full" }]);
  } finally {
    ws.close();
  }
}

describe("capacity with multiple sockets per member", () => {
  it("keeps a guest's place until their last socket leaves", async () => {
    const { id, tokens, sockets } = await fullRoom();
    try {
      const again = await join(id, tokens[7]);
      sockets.push(again);
      const welcome = await again.next("welcome");
      expect(welcome.members).toHaveLength(8);
      const guest = welcome.you.id;
      sockets[7].ws.close(4000, "leaving one device");
      // The duplicate's welcome emptied its queue. The next members event
      // therefore confirms that the close has been processed.
      const members = await again.next("members");
      expect(members.members).toHaveLength(8);
      expect(members.members.some((member) => member.id === guest)).toBe(true);
      await expectFull(id);
      again.ws.close(4000, "leaving last device");
      for (;;) {
        // The penultimate guest's first membership update is the eighth
        // person's arrival. Earlier sockets still have smaller rosters queued.
        const remaining = await sockets[6].next("members");
        if (!remaining.members.some((member) => member.id === guest)) {
          expect(remaining.members).toHaveLength(7);
          break;
        }
      }
      const replacement = await join(id, emulatorToken(crypto.randomUUID()));
      sockets.push(replacement);
      expect((await replacement.next("welcome")).members).toHaveLength(8);
    } finally {
      for (const socket of sockets) socket.ws.close();
    }
  });

  it("retains host control on the second device and transfers it after the last leaves", async () => {
    const { id, tokens, sockets, hostUserId } = await fullRoom();
    try {
      const again = await join(id, tokens[0]);
      sockets.push(again);
      expect((await again.next("welcome")).host).toBe(hostUserId);
      sockets[0].ws.close(4000, "leaving one device");
      const members = await again.next("members");
      expect(members.host).toBe(hostUserId);
      expect(members.members).toHaveLength(8);
      again.send({ t: "ctl", op: "load", mediaId: "abcdefghijk" });
      expect((await again.next("state")).state.mediaId).toBe("abcdefghijk");
      await expectFull(id);
      again.ws.close(4000, "leaving last device");
      let successor: string | null;
      for (;;) {
        const next = await sockets[1].next("members");
        if (!next.members.some((member) => member.id === hostUserId)) {
          expect(next.members).toHaveLength(7);
          successor = next.host;
          expect(next.members.some((member) => member.id === successor)).toBe(true);
          break;
        }
      }
      const newcomer = await join(id, emulatorToken(crypto.randomUUID()));
      sockets.push(newcomer);
      const welcome = await newcomer.next("welcome");
      expect(welcome.members).toHaveLength(8);
      expect(welcome.host).toBe(successor);
    } finally {
      for (const socket of sockets) socket.ws.close();
    }
  });
});
