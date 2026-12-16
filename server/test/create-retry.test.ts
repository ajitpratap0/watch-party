import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import { api, emulatorToken, join } from "./helpers";

const key = "original-attempt-123456";
const settings = { title: "Movie", appId: "netflix", voiceOn: false, chatOn: false };
const create = (token: string | undefined, requestKey?: string, body: object = settings) =>
  api("/api/parties", token, {
    method: "POST",
    headers: requestKey === undefined ? {} : { "Idempotency-Key": requestKey },
    body: JSON.stringify(body),
  });

type Room = typeof settings & { id: string; hostUserId: string };

async function created(response: Response): Promise<Room> {
  expect(response.status).toBe(201);
  return response.json<Room>();
}

describe("room creation retries", () => {
  it("collapses simultaneous attempts and returns only the original room and settings", async () => {
    const owner = emulatorToken("retry-parallel");
    const attempts = await Promise.all(Array.from({ length: 6 }, () => create(owner, key).then(created)));
    const original = attempts[0];
    expect(original).toEqual({ ...settings, id: expect.any(String), hostUserId: "retry-parallel" });
    for (const room of attempts) expect(room).toEqual(original);
    const row = await env.DB.prepare("SELECT COUNT(*) AS n FROM party WHERE host_user_id = ?")
      .bind(original.hostUserId).first<{ n: number }>();
    expect(row?.n).toBe(1);
    expect(await (await api(`/api/parties/${original.id}`, owner)).text()).not.toContain(key);
  });

  it("scopes the key to the authenticated creator and keeps ordinary creates independent", async () => {
    const alice = emulatorToken("retry-alice");
    const bob = emulatorToken("retry-bob");
    expect((await create(undefined, key)).status).toBe(401);
    const a = await created(await create(alice, key));
    const b = await created(await create(bob, key));
    expect(b.hostUserId).toBe("retry-bob");
    const other = await created(await create(alice, key + "-other"));
    const legacy1 = await created(await create(alice));
    const legacy2 = await created(await create(alice));
    expect(new Set([a.id, b.id, other.id, legacy1.id, legacy2.id]).size).toBe(5);
    expect(await created(await create(alice, key))).toEqual(a);
  });

  it("rejects a changed title or room mode without altering the original", async () => {
    const owner = emulatorToken("retry-different");
    const original = await created(await create(owner, key));
    for (const change of [{ title: "New" }, { appId: "youtube" }, { voiceOn: true }, { chatOn: true }]) {
      const conflict = await create(owner, key, { ...settings, ...change });
      expect(conflict.status).toBe(409);
      expect(await conflict.json()).toEqual({ error: "idempotency_conflict" });
    }
    expect(await created(await create(owner, key))).toEqual(original);
    expect(await (await api(`/api/parties/${original.id}`, owner)).json()).toMatchObject(settings);
  });

  it("recognizes equivalent defaults regardless of JSON field order", async () => {
    const owner = emulatorToken("retry-defaults");
    const room = await created(await create(owner, key, { title: "House" }));
    expect(await created(await create(owner, key, {
      voiceOn: true, title: "House", chatOn: true, appId: "youtube",
    }))).toEqual(room);
  });

  it("finishes room setup when an earlier request stopped after reserving its database row", async () => {
    const owner = emulatorToken("retry-interrupted");
    const source = await created(await create(owner, key));
    // Seed the same normalized options on a room that has never received the init RPC.
    const interruptedKey = key + "-interrupted";
    await env.DB.prepare(
      `INSERT INTO party (id, title, host_user_id, creation_key, creation_options, created_at)
       SELECT ?, title, host_user_id, ?, creation_options, created_at FROM party WHERE id = ?`,
    ).bind("BCDEFGHJ", interruptedKey, source.id).run();
    const recovered = await created(await create(owner, interruptedKey));
    expect(recovered.id).toBe("BCDEFGHJ");
    const guest = await join(recovered.id, emulatorToken("early-invitee"));
    try {
      expect(await guest.next("welcome")).toMatchObject({ host: null, chatOn: false, voiceOn: false, appId: "netflix" });
    } finally {
      guest.ws.close();
    }
  });

  it("rejects malformed keys before creating a room", async () => {
    const owner = emulatorToken("retry-malformed");
    for (const badKey of ["", "short", "contains spaces in key", "a".repeat(65), "no/slash/in/this/key"]) {
      expect((await create(owner, badKey)).status).toBe(400);
    }
    expect(await env.DB.prepare("SELECT 1 FROM party WHERE host_user_id = ?").bind("retry-malformed").first()).toBeNull();
  });

  it("replays at the hourly limit without allowing another new room", async () => {
    const owner = emulatorToken("retry-limit");
    const first = await created(await create(owner, key));
    for (let i = 1; i < 20; i++) await created(await create(owner, key + i));
    expect(await created(await create(owner, key))).toEqual(first);
    expect((await create(owner, key + "-new")).status).toBe(429);
    expect((await create(owner)).status).toBe(429);
  });

  it("does not reserve the creator's seat again after control has passed to a guest", async () => {
    const owner = emulatorToken("retry-handover");
    const room = await created(await create(owner, key));
    const a = await join(room.id, owner);
    expect((await a.next("welcome")).host).toBe("retry-handover");
    const b = await join(room.id, emulatorToken("retry-guest"));
    await b.next("welcome");
    try {
      a.send({ t: "host", to: "retry-guest" });
      expect((await b.next("members")).host).toBe("retry-guest");
      expect(await created(await create(owner, key))).toEqual(room);
      b.ws.close(4000, "leaving");
      // Drain join and handover events before checking the post-retry succession.
      while ((await a.next("members")).members.length > 1) { /* drain */ }
      const live = await (await api(`/api/parties/${room.id}`, owner)).json<{ live: { host: string } }>();
      expect(live.live.host).toBe("retry-handover");
    } finally {
      a.ws.close();
      b.ws.close();
    }
  });
});
