import { Hono } from "hono";
import { getServerByName } from "partyserver";
import type { Env } from "./env";
import { hasPushSigningKey, pushToUsers, type Fetch, type PushMessage } from "./fcm";
import type { PartyRoom } from "./party";
import type { Member } from "./protocol";

/**
 * Push notifications: device registration, party invites to friends, and the
 * optional "a friend started a party" ping. Registration works without a sender.
 * Explicit invites then return 503 and automatic alerts are skipped.
 */

/** Devices kept per user; registering another drops the least recently refreshed. */
export const MAX_DEVICES_PER_USER = 5;
/** Invites (one per recipient) a user may send per rolling window. */
export const MAX_INVITES_PER_WINDOW = 20;
export const INVITE_WINDOW_MS = 10 * 60_000;
/** Recipients in one invite request. */
export const MAX_INVITE_TARGETS = 20;
/** At most one "friend started a party" push per host per this long. */
export const START_NOTIFY_INTERVAL_MS = 30 * 60_000;

const PLATFORMS = new Set(["android", "ios", "web", "other"]);
const USER_ID = /^[A-Za-z0-9_-]{1,128}$/;
/** FCM tokens are ~150-200 chars of [A-Za-z0-9_:-]; allow headroom. */
const DEVICE_TOKEN = /^[A-Za-z0-9_:.\-]{16,4096}$/;

/** Swappable in tests so no request leaves the Worker. */
export const pushDeps: { fetch: Fetch } = { fetch: (input, init) => fetch(input, init) };

type App = { Bindings: Env; Variables: { user: Member } };

export const devices = new Hono<App>();

/** Register (or refresh) this device's FCM token for the signed-in user. */
devices.put("/", async (c) => {
  const me = c.get("user").id;
  const body = await c.req.json<{ token?: unknown; platform?: unknown }>().catch(() => null);
  const token = typeof body?.token === "string" ? body.token.trim() : "";
  if (!DEVICE_TOKEN.test(token)) return c.json({ error: "bad_token" }, 400);
  const platform = typeof body?.platform === "string" && PLATFORMS.has(body.platform) ? body.platform : "other";
  const now = Date.now();
  await c.env.DB.batch([
    // A token follows whoever signed in on the device last.
    c.env.DB.prepare(
      `INSERT INTO device_token (token, user_id, platform, updated_at) VALUES (?1, ?2, ?3, ?4)
       ON CONFLICT(token) DO UPDATE SET user_id = ?2, platform = ?3, updated_at = ?4`,
    ).bind(token, me, platform, now),
    c.env.DB.prepare(
      `DELETE FROM device_token WHERE user_id = ?1 AND token NOT IN (
         SELECT token FROM device_token WHERE user_id = ?1 ORDER BY updated_at DESC, token LIMIT ?2)`,
    ).bind(me, MAX_DEVICES_PER_USER),
  ]);
  return c.json({ ok: true });
});

/** Forget a device (sign-out). Only the token's owner can remove it. */
devices.delete("/:token", async (c) => {
  const token = c.req.param("token");
  const res = await c.env.DB.prepare("DELETE FROM device_token WHERE token = ? AND user_id = ?").bind(token, c.get("user").id).run();
  if (res.meta.changes === 0) return c.json({ error: "not_found" }, 404);
  return c.body(null, 204);
});

export const inviteUrl = (reqUrl: string, partyId: string) => `${new URL(reqUrl).origin}/j/${partyId}`;

/** Whether `userId` hosts or is currently in the party. */
async function isInParty(env: Env, userId: string, party: { id: string; host_user_id: string }): Promise<boolean> {
  if (party.host_user_id === userId) return true;
  // Friends-list presence is written asynchronously and can outlive a guest's
  // socket. Only the room can confirm that a guest is still a member.
  const room = await getServerByName<Env, PartyRoom>(env.PartyRoom, party.id);
  const snap = await room.snapshot();
  return snap.members.some((m) => m.id === userId);
}

/**
 * POST /api/parties/:id/invite {userIds} — push an invite to accepted friends.
 * The caller must host or be in the party, the party must not have ended, and
 * every target must be an accepted friend (otherwise nothing is sent).
 */
export async function inviteFriends(c: import("hono").Context<App>) {
  const me = c.get("user");
  const id = c.req.param("id")!.toUpperCase();
  const body = await c.req.json<{ userIds?: unknown }>().catch(() => null);
  const raw = body?.userIds;
  if (!Array.isArray(raw) || raw.length === 0 || raw.length > MAX_INVITE_TARGETS) return c.json({ error: "bad_user_ids" }, 400);
  if (!raw.every((u) => typeof u === "string" && USER_ID.test(u))) return c.json({ error: "bad_user_ids" }, 400);
  const targets = [...new Set(raw as string[])];

  const party = await c.env.DB.prepare("SELECT id, host_user_id, ended_at FROM party WHERE id = ?")
    .bind(id)
    .first<{ id: string; host_user_id: string; ended_at: number | null }>();
  if (!party) return c.json({ error: "not_found" }, 404);
  if (party.ended_at != null) return c.json({ error: "party_ended" }, 410);
  if (!(await isInParty(c.env, me.id, party))) return c.json({ error: "not_in_party" }, 403);

  const placeholders = targets.map((_, i) => `?${i + 2}`).join(",");
  const friendRows = await c.env.DB.prepare(
    `SELECT CASE WHEN user_a = ?1 THEN user_b ELSE user_a END AS id FROM friendship
     WHERE status = 'accepted' AND (user_a = ?1 OR user_b = ?1)
       AND (CASE WHEN user_a = ?1 THEN user_b ELSE user_a END) IN (${placeholders})`,
  )
    .bind(me.id, ...targets)
    .all<{ id: string }>();
  const friendIds = new Set(friendRows.results.map((r) => r.id));
  const notFriends = targets.filter((t) => !friendIds.has(t));
  if (notFriends.length) return c.json({ error: "not_friends", userIds: notFriends }, 403);

  // Validate access first, then reject known-disabled sending before quota is reserved.
  if (!(await hasPushSigningKey(c.env))) return c.json({ error: "push_unavailable" }, 503);

  const now = Date.now();
  const since = now - INVITE_WINDOW_MS;
  // Reserve every recipient in one statement. A simultaneous invite from a
  // different room must see the whole reservation before it can send.
  const recipients = targets.map((_, i) => `(?${i + 5})`).join(",");
  const [, reserved] = await c.env.DB.batch([
    c.env.DB.prepare("DELETE FROM invite_log WHERE sender_id = ? AND sent_at <= ?").bind(me.id, since),
    c.env.DB.prepare(
      `WITH recipients(id) AS (VALUES ${recipients})
       INSERT INTO invite_log (sender_id, recipient_id, party_id, sent_at)
       SELECT ?1, id, ?2, ?3 FROM recipients
       WHERE (SELECT COUNT(*) FROM invite_log WHERE sender_id = ?1) <= ?4`,
    ).bind(me.id, id, now, MAX_INVITES_PER_WINDOW - targets.length, ...targets),
  ]);
  if (reserved.meta.changes !== targets.length) return c.json({ error: "rate_limited" }, 429);

  const url = inviteUrl(c.req.url, id);
  const msg: PushMessage = {
    title: "You’re invited to a watch party",
    body: "Open SyncRoom to join.",
    data: { type: "invite", partyId: id, url },
    collapseKey: `party-${id}`,
  };
  c.executionCtx.waitUntil(pushToUsers(c.env, targets, msg, pushDeps.fetch));
  return c.json({ invited: targets.length });
}

/**
 * After a party is created: tell the host's accepted friends, at most once per
 * host per START_NOTIFY_INTERVAL_MS. Off unless NOTIFY_FRIENDS_ON_START="true".
 */
export async function notifyFriendsOfStart(
  env: Env,
  host: Pick<Member, "id">,
  party: { id: string; url: string },
  now = Date.now(),
  fetcher: Fetch = pushDeps.fetch,
): Promise<number> {
  if (env.NOTIFY_FRIENDS_ON_START !== "true") return 0;
  try {
    if (!(await hasPushSigningKey(env))) return 0;
    // Claim the slot atomically: no row back means we pushed too recently.
    const claimed = await env.DB.prepare(
      `INSERT INTO push_throttle (user_id, kind, last_at) VALUES (?1, 'party_start', ?2)
       ON CONFLICT(user_id, kind) DO UPDATE SET last_at = ?2 WHERE last_at <= ?3
       RETURNING last_at`,
    )
      .bind(host.id, now, now - START_NOTIFY_INTERVAL_MS)
      .first();
    if (!claimed) return 0;
    const rows = await env.DB.prepare(
      `SELECT CASE WHEN user_a = ?1 THEN user_b ELSE user_a END AS id FROM friendship
       WHERE status = 'accepted' AND (user_a = ?1 OR user_b = ?1)`,
    )
      .bind(host.id)
      .all<{ id: string }>();
    const ids = rows.results.map((r) => r.id);
    if (!ids.length) return 0;
    await pushToUsers(
      env,
      ids,
      {
        title: "A watch party has started",
        body: "Open SyncRoom to join.",
        data: { type: "party_started", partyId: party.id, url: party.url },
        collapseKey: `party-${party.id}`,
      },
      fetcher,
    );
    return ids.length;
  } catch {
    console.error("party start notify failed");
    return 0;
  }
}
