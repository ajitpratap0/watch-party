import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { expect, it } from "vitest";

import type { PartyRoom } from "../src/party";
import type { ServerMessage } from "../src/protocol";
import { api, emulatorToken, openSocket, ticketFor } from "./helpers";

type ObservedSocket = { ws: WebSocket; messages: ServerMessage[] };
type Chat = Extract<ServerMessage, { t: "chat" }>;

async function connect(code: string, token: string): Promise<ObservedSocket> {
  const reply = await openSocket(code, `ticket=${await ticketFor(code, token)}`);
  expect(reply.status).toBe(101);
  const socket: ObservedSocket = { ws: reply.webSocket!, messages: [] };
  // Retain any replay arriving with welcome, before the first client write.
  socket.ws.addEventListener("message", event => {
    socket.messages.push(JSON.parse(String(event.data)) as ServerMessage);
  });
  socket.ws.accept();
  await observe(socket, message => message.t === "welcome");
  return socket;
}

async function observe(socket: ObservedSocket, predicate: (message: ServerMessage) => boolean) {
  if (socket.messages.some(predicate)) return;
  await new Promise<void>((resolve, reject) => {
    const check = () => {
      if (!socket.messages.some(predicate)) return;
      clearTimeout(timer);
      socket.ws.removeEventListener("message", check);
      resolve();
    };
    const timer = setTimeout(() => {
      socket.ws.removeEventListener("message", check);
      reject(new Error("Chat observation timed out"));
    }, 3000);
    socket.ws.addEventListener("message", check);
    check();
  });
}

let ping = 0;
async function fence(socket: ObservedSocket) {
  const c = ++ping;
  socket.ws.send(JSON.stringify({ t: "ping", c }));
  await observe(socket, message => message.t === "pong" && message.c === c);
}

const chats = (socket: ObservedSocket) => socket.messages.filter((message): message is Chat => message.t === "chat");

for (const lostEcho of [false, true]) {
  it(lostEcho ? "does not replay an accepted chat whose sender echo was dropped" : "delivers chat sent immediately before an ordered close without replay on rejoin", async () => {
    const hostToken = emulatorToken(crypto.randomUUID());
    const guestId = crypto.randomUUID();
    const guestToken = emulatorToken(guestId);
    const created = await api("/api/parties", hostToken, { method: "POST", body: "{}" });
    expect(created.status).toBe(201);
    const { id: code } = await created.json<{ id: string }>();
    const sockets: ObservedSocket[] = [];
    try {
      const host = await connect(code, hostToken);
      sockets.push(host);
      const guest = await connect(code, guestToken);
      sockets.push(guest);
      let dropped = 0;
      if (lostEcho) {
        // Drop one outbound echo, leaving server acceptance and every other
        // recipient intact. This does not simulate a real network outage.
        const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
        await runInDurableObject(stub, (room: PartyRoom) => {
          const broadcast = room.broadcast.bind(room);
          room.broadcast = (raw, without = []) => {
            const message = typeof raw === "string" ? JSON.parse(raw) as ServerMessage : null;
            if (message?.t === "chat" && message.text === "before disconnect") {
              const sender = [...room.getConnections<{ user: { id: string } }>()]
                .find(connection => connection.state?.user.id === guestId);
              expect(sender).toBeDefined();
              dropped++;
              room.broadcast = broadcast;
              broadcast(raw, [...without, sender!.id]);
            } else {
              broadcast(raw, without);
            }
          };
        });
      }
      guest.ws.send(JSON.stringify({ t: "chat", text: "before disconnect" }));
      if (lostEcho) {
        await observe(host, message => message.t === "chat");
        await fence(guest);
        expect({ dropped, echoes: chats(guest).length }).toEqual({ dropped: 1, echoes: 0 });
      }
      // An ordered close after send preserves frame order. Abrupt radio or
      // TCP loss can have a different delivery outcome and needs device tests.
      guest.ws.close(4000, "leaving");
      await observe(host, message => message.t === "members" && !message.members.some(member => member.id === guestId));
      await fence(host);
      const [accepted] = chats(host);
      expect(chats(host).map(message => message.text)).toEqual(["before disconnect"]);

      const returned = await connect(code, guestToken);
      sockets.push(returned);
      returned.ws.send(JSON.stringify({ t: "chat", text: "after rejoin" }));
      await observe(host, message => message.t === "chat" && message.text === "after rejoin");
      await observe(returned, message => message.t === "chat" && message.text === "after rejoin");
      await Promise.all([fence(host), fence(returned)]);
      const [fresh] = chats(returned);
      expect(chats(returned).map(({ id, text }) => ({ id, text })))
        .toEqual([{ id: fresh.id, text: "after rejoin" }]);
      expect(chats(host).map(({ id, text }) => ({ id, text })))
        .toEqual([{ id: accepted.id, text: "before disconnect" }, { id: fresh.id, text: "after rejoin" }]);
      expect(fresh.id).not.toBe(accepted.id);
    } finally {
      for (const socket of sockets) socket.ws.close();
    }
  }, 10000);
}
