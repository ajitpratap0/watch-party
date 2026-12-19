import { afterEach, expect, it, vi } from "vitest";
import { Sfu } from "../src/sfu";

const config = { appId: "test", token: "test" };
afterEach(() => vi.useRealTimers());

for (const stage of ["headers", "body"] as const) {
  for (const turn of [false, true]) {
    it(`bounds stalled ${turn ? "TURN" : "SFU"} ${stage}`, async () => {
      vi.useFakeTimers();
      let signal: AbortSignal | undefined;
      let cancelled = false;
      let calls = 0;
      const sfu = new Sfu({ ...config, ...(turn ? { turnKeyId: "test", turnToken: "test" } : {}) }, async (_, init) => {
        calls++;
        signal = init?.signal ?? undefined;
        if (stage === "headers") return new Promise<Response>(() => {});
        return new Response(new ReadableStream({
          cancel() { cancelled = true; return new Promise<void>(() => {}); },
        }));
      });
      const pending = turn ? sfu.iceServers() : sfu.newSession();
      const check = turn ? expect(pending).resolves.toEqual([{ urls: ["stun:stun.cloudflare.com:3478", "stun:stun.cloudflare.com:53"] }]) : expect(pending).rejects.toMatchObject({ status: 502 });
      await vi.advanceTimersByTimeAsync(6001);
      await check;
      expect(calls).toBe(1);
      expect(signal?.aborted).toBe(true);
      if (stage === "body") expect(cancelled).toBe(true);
    });
  }
}

it("shares the budget across session and tracks, with no calls after expiry", async () => {
  vi.useFakeTimers();
  let calls = 0;
  const sfu = new Sfu(config, async () => {
    calls++;
    if (calls === 1) {
      await new Promise(resolve => setTimeout(resolve, 4000));
      return Response.json({ sessionId: "session" });
    }
    return new Promise<Response>(() => {});
  });
  const session = sfu.newSession();
  await vi.advanceTimersByTimeAsync(4000);
  await session;
  const tracks = sfu.newTracks("session", { tracks: [] });
  const check = expect(tracks).rejects.toMatchObject({ status: 502 });
  await vi.advanceTimersByTimeAsync(2001);
  await check;
  await expect(sfu.newSession()).rejects.toMatchObject({ status: 502 });
  expect(calls).toBe(2);
});

it("does not wait for a stalled error-body cancellation", async () => {
  let cancelled = false;
  const sfu = new Sfu(config, async () => new Response(new ReadableStream({
    cancel() { cancelled = true; return new Promise<void>(() => {}); },
  }), { status: 503 }));
  await expect(sfu.newSession()).rejects.toMatchObject({ status: 503, message: "SFU request failed" });
  expect(cancelled).toBe(true);
});

it("disposes a response whose headers arrive after timeout", async () => {
  vi.useFakeTimers();
  let respond!: (response: Response) => void;
  let cancelled = false;
  const sfu = new Sfu(config, () => new Promise(resolve => { respond = resolve; }));
  const result = sfu.newSession();
  const rejected = expect(result).rejects.toMatchObject({ status: 502, message: "SFU unavailable" });
  await vi.advanceTimersByTimeAsync(6001);
  await rejected;
  respond(new Response(new ReadableStream({ cancel() { cancelled = true; } })));
  await vi.advanceTimersByTimeAsync(0);
  expect(cancelled).toBe(true);
});

it("clears its timer after a successful response", async () => {
  vi.useFakeTimers();
  let signal: AbortSignal | undefined;
  const sfu = new Sfu(config, async (_, init) => {
    signal = init?.signal ?? undefined;
    return Response.json({ sessionId: "session" });
  });
  expect(await sfu.newSession()).toEqual({ sessionId: "session" });
  await vi.advanceTimersByTimeAsync(6001);
  expect(signal?.aborted).toBe(false);
});
