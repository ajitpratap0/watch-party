import { env } from "cloudflare:workers";
import { beforeEach, describe, expect, it } from "vitest";
import { presenceJoin, presenceLeave } from "../src/presence";

let user: string;

beforeEach(async () => {
  user = `presence-${crypto.randomUUID()}`;
  await env.DB.prepare(
    "INSERT INTO user (id, name, provider, created_at, updated_at) VALUES (?, 'Presence', 'anonymous', 0, 0)",
  ).bind(user).run();
});

const row = () => env.DB.prepare("SELECT party_id, since, last_seen_at FROM presence WHERE user_id = ?")
  .bind(user).first();

describe("presence event ordering", () => {
  it("keeps the newer room when an older join completes late", async () => {
    await presenceJoin(env.DB, user, "NEW", 2000);
    await presenceJoin(env.DB, user, "OLD", 1000);
    expect(await row()).toEqual({ party_id: "NEW", since: 2000, last_seen_at: 2000 });
  });

  it("keeps a same-room reconnect when an older leave completes late", async () => {
    await presenceJoin(env.DB, user, "ROOM", 3000);
    await presenceLeave(env.DB, user, "ROOM", 2000);
    expect(await row()).toEqual({ party_id: "ROOM", since: 3000, last_seen_at: 3000 });
  });

  it("does not resurrect a room when its join completes after its leave", async () => {
    await presenceLeave(env.DB, user, "ROOM", 2000);
    await presenceJoin(env.DB, user, "ROOM", 1000);
    expect(await row()).toEqual({ party_id: null, since: null, last_seen_at: 2000 });
    await presenceJoin(env.DB, user, "ROOM", 3000);
    expect(await row()).toEqual({ party_id: "ROOM", since: 3000, last_seen_at: 3000 });
  });

  it("preserves the active room on another room's leave without moving last seen backward", async () => {
    await presenceJoin(env.DB, user, "NEW", 2000);
    await presenceLeave(env.DB, user, "OLD", 3000);
    await presenceLeave(env.DB, user, "OLD", 1000);
    expect(await row()).toEqual({ party_id: "NEW", since: 2000, last_seen_at: 3000 });
    await presenceLeave(env.DB, user, "NEW", 4000);
    await presenceLeave(env.DB, user, "OLD", 3500);
    expect(await row()).toEqual({ party_id: null, since: null, last_seen_at: 4000 });
  });

  it("clears a visit that ended before another room's leave finished writing", async () => {
    await presenceJoin(env.DB, user, "OLD", 1000);
    await presenceJoin(env.DB, user, "NEW", 2000);
    await presenceLeave(env.DB, user, "OLD", 3000);
    await presenceLeave(env.DB, user, "NEW", 2500);
    expect(await row()).toEqual({ party_id: null, since: null, last_seen_at: 3000 });
  });

  it("allows a more recent visit even if another room advanced last seen", async () => {
    await presenceJoin(env.DB, user, "OLD", 1000);
    await presenceJoin(env.DB, user, "NEW", 2000);
    await presenceLeave(env.DB, user, "OLD", 3000);
    await presenceJoin(env.DB, user, "THIRD", 2500);
    expect(await row()).toEqual({ party_id: "THIRD", since: 2500, last_seen_at: 3000 });
  });

  it.each([true, false])("same-millisecond leave wins when join completes first = %s", async (joinFirst) => {
    if (joinFirst) await presenceJoin(env.DB, user, "ROOM", 1000);
    await presenceLeave(env.DB, user, "ROOM", 1000);
    if (!joinFirst) await presenceJoin(env.DB, user, "ROOM", 1000);
    expect(await row()).toEqual({ party_id: null, since: null, last_seen_at: 1000 });
  });

  it("retains the recorded room for ambiguous same-millisecond joins", async () => {
    await presenceJoin(env.DB, user, "FIRST", 1000);
    await presenceJoin(env.DB, user, "SECOND", 1000);
    expect(await row()).toEqual({ party_id: "FIRST", since: 1000, last_seen_at: 1000 });
  });

  it("makes duplicate joins idempotent and preserves a newer offline timestamp", async () => {
    await presenceJoin(env.DB, user, "ROOM", 1000);
    await presenceJoin(env.DB, user, "ROOM", 1000);
    await presenceLeave(env.DB, user, "ROOM", 2000);
    await presenceLeave(env.DB, user, "ROOM", 3000);
    await presenceJoin(env.DB, user, "ROOM", 2500);
    expect(await row()).toEqual({ party_id: null, since: null, last_seen_at: 3000 });
  });
});
