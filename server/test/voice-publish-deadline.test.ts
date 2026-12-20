import { env } from "cloudflare:workers";
import { runInDurableObject } from "cloudflare:test";
import { expect, it, vi } from "vitest";
import type { PartyRoom } from "../src/party";
import { api, emulatorToken, join } from "./helpers";

it("charges a timed-out publication once and permits an explicit retry without publishing the late session", async () => {
  const userId = crypto.randomUUID();
  const token = emulatorToken(userId);
  const made = await api("/api/parties", token, { method: "POST", body: "{}" });
  expect(made.status).toBe(201);
  const { id: code } = await made.json<{ id: string }>();
  const member = await join(code, token);
  await member.next("welcome");
  const stub = env.PartyRoom.get(env.PartyRoom.idFromName(code));
  const paths: string[] = [];
  let arrived!: () => void;
  const waiting = new Promise<void>(resolve => { arrived = resolve; });
  let release!: (response: Response) => void;
  let firstSignal: AbortSignal | null | undefined;
  let cancelled = false;
  try {
    await runInDurableObject(stub, async (room: PartyRoom, state) => {
      (room as unknown as { sfuFetch: typeof fetch }).sfuFetch = async (input, init) => {
        const path = new URL(String(input)).pathname;
        paths.push(path);
        if (paths.length === 1) {
          firstSignal = init?.signal;
          arrived();
          return new Promise<Response>(resolve => { release = resolve; });
        }
        return Response.json(path.endsWith("/sessions/new") ? { sessionId: "retry-session" } : {
          sessionDescription: { type: "answer", sdp: "v=0 answer" },
          tracks: [{ location: "local", mid: "0", trackName: "mic" }],
        });
      };
      const publication = {
        sessionDescription: { type: "offer", sdp: "v=0 offer" },
        tracks: [{ location: "local", mid: "0", trackName: "mic" }],
      };
      const publish = () => room.voice(userId, "publish", JSON.stringify(publication));
      const usage = async () => (await env.DB.prepare("SELECT COUNT(*) AS n FROM voice_session_log WHERE user_id = ?")
        .bind(userId).first<{ n: number }>())!.n;
      try {
        vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
        const pending = publish();
        await waiting;
        expect(await usage()).toBe(1);
        await vi.advanceTimersByTimeAsync(6001);
        const response = await pending;
        expect(response.status).toBe(502);
        expect(JSON.parse(response.json)).toEqual({ error: "sfu_error" });
        expect(firstSignal?.aborted).toBe(true);
        expect(paths).toHaveLength(1);

        // An upstream that ignores abort must not allocate ownership or tracks late.
        release(new Response(new ReadableStream({
          start(controller) { controller.enqueue(new TextEncoder().encode('{"sessionId":"late-session"}')); },
          cancel() { cancelled = true; },
        })));
        await vi.advanceTimersByTimeAsync(0);
        expect(cancelled).toBe(true);
        expect(await state.storage.get("sfu:late-session")).toBeUndefined();
        expect(paths).toHaveLength(1);
        expect(await usage()).toBe(1);

        const retried = await publish();
        expect(retried.status).toBe(200);
        expect(JSON.parse(retried.json)).toMatchObject({
          sessionId: "retry-session", sessionDescription: { type: "answer", sdp: "v=0 answer" },
        });
        expect(paths.map(path => path.endsWith("/sessions/new"))).toEqual([true, true, false]);
        expect(paths[2]).toContain("retry-session");
        expect(await usage()).toBe(2);
        expect(await state.storage.get("sfu:retry-session")).toBe(userId);
      } finally {
        vi.useRealTimers();
      }
    });
  } finally {
    member.ws.close();
  }
});
