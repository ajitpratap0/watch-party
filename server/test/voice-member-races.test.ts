import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import type { PartyRoom } from "../src/party";
import { api, emulatorToken, join } from "./helpers";

const offer = {
  sessionDescription: { type: "offer", sdp: "v=0 microphone offer" },
  tracks: [{ location: "local", mid: "0", trackName: "mic" }],
};

describe.each(["session", "publish", "tracks"] as const)("membership during %s", op => {
  for (const otherDevice of [false, true]) {
    it(otherDevice ? "completes when another socket keeps the user in the room" : "rejects completion after the last socket leaves", async () => {
      const hostToken = emulatorToken(crypto.randomUUID());
      const userId = crypto.randomUUID();
      const token = emulatorToken(userId);
      const created = await api("/api/parties", hostToken, { method: "POST", body: "{}" });
      expect(created.status).toBe(201);
      const { id: code } = await created.json<{ id: string }>();
      const host = await join(code, hostToken);
      await host.next("welcome");
      const guest = await join(code, token);
      await guest.next("welcome");
      await host.next("members");
      const sibling = otherDevice ? await join(code, token) : null;
      if (sibling) {
        await sibling.next("welcome");
        await host.next("members");
      }
      const paths: string[] = [];
      const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
      await runInDurableObject(stub, (room: PartyRoom) => {
        (room as unknown as { sfuFetch: typeof fetch }).sfuFetch = async input => {
          const path = new URL(String(input)).pathname;
          paths.push(path);
          const allocation = path.endsWith("/sessions/new");
          if ((op === "session" && allocation) || (op !== "session" && !allocation)) {
            const connection = [...room.getConnections<{ user: { id: string } }>()]
              .find(connection => connection.state?.user.id === userId);
            expect(connection).toBeDefined();
            connection!.close(4000, "test departure");
            // Wait for the actual close event inside the room context.
            for (let i = 0; i < 100; i++) {
              if (![...room.getConnections()].some(current => current.id === connection!.id)) break;
              await new Promise(resolve => setTimeout(resolve, 1));
            }
            expect([...room.getConnections()].some(current => current.id === connection!.id)).toBe(false);
          }
          return Response.json(allocation ? { sessionId: "pending-session" } : {
            sessionDescription: { type: "answer", sdp: "v=0 answer" }, tracks: offer.tracks,
          });
        };
      });
      if (op === "tracks") {
        const allocated = await api(`/api/parties/${code}/voice/session`, token, { method: "POST", body: "{}" });
        expect(allocated.status).toBe(201);
        expect(await allocated.json()).toEqual({ sessionId: "pending-session" });
      }
      const pending = api(`/api/parties/${code}/voice/${op}`, token, {
        method: "POST", body: JSON.stringify(op === "tracks" ? { ...offer, sessionId: "pending-session" } : op === "publish" ? offer : {}),
      });
      try {
        const response = await pending;
        const result = await response.json();
        expect(response.status).toBe(otherDevice ? (op === "session" ? 201 : 200) : 403);
        if (otherDevice) {
          expect(result).toMatchObject(op === "tracks" ? { sessionDescription: { type: "answer" } } : { sessionId: "pending-session" });
        } else {
          expect(result).toEqual({ error: "not_in_party" });
        }
        if (op === "session") {
          const owner = await runInDurableObject(stub, (_room: PartyRoom, state) =>
            state.storage.get<string>("sfu:pending-session"));
          expect(owner).toBe(otherDevice ? userId : undefined);
        }
        expect(paths).toHaveLength(op === "session" ? 1 : 2);
        const usage = await env.DB.prepare("SELECT COUNT(*) AS n FROM voice_session_log WHERE user_id = ?")
          .bind(userId).first<{ n: number }>();
        expect(usage?.n).toBe(1);
      } finally {
        guest.ws.close();
        sibling?.ws.close();
        host.ws.close();
      }
    }, 10000);
  }
});
