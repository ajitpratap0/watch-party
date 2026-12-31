import type { Context } from "hono";
import { Hono } from "hono";
import { getServerByName } from "partyserver";
import type { Env } from "./env";
import type { PartyRoom } from "./party";
import { MAX_CHAT_LENGTH, type Member } from "./protocol";

/**
 * Safety controls: block and report people, remove someone from a room, end a
 * room. Every route is mounted behind requireUser.
 */

type App = { Bindings: Env; Variables: { user: Member } };

const USER_ID = /^[A-Za-z0-9_-]{1,128}$/;
export const MAX_BLOCKS = 500;
export const MAX_REPORTS_PER_DAY = 20;
export const MAX_REPORT_DETAILS = 1000;
/** Also shown on /privacy and /delete-account. */
export const REPORT_RETENTION_DAYS = 180;
export const REPORT_RETENTION_MS = REPORT_RETENTION_DAYS * 86_400_000;
export const REPORT_REASONS = ["harassment", "hate", "sexual", "child_safety", "violence", "spam", "other"] as const;

/** Newest open rooms checked per block, well inside the Worker's subrequest limit. */
const ROOMS_PER_BLOCK = 400;

/** SQL condition: the creator of `party` has blocked the user bound at `param`. */
export const blockedByCreator = (param: string) =>
  `EXISTS (SELECT 1 FROM block WHERE block.blocker_id = party.host_user_id AND block.blocked_id = ${param})`;

/** Call `act` on each room, a few at a time. */
export async function inRooms(env: Env, rooms: { id: string }[], act: (room: DurableObjectStub<PartyRoom>) => Promise<unknown>) {
  for (let i = 0; i < rooms.length; i += 20) {
    await Promise.all(
      rooms.slice(i, i + 20).map(async ({ id }) => act(await getServerByName<Env, PartyRoom>(env.PartyRoom, id))),
    );
  }
}

const partyCode = (x: unknown) => (typeof x === "string" && x.length <= 32 ? x.toUpperCase() : null);

export const blocks = new Hono<App>();

blocks.get("/", async (c) => {
  const rows = await c.env.DB.prepare(
    `SELECT u.id, u.name, u.image FROM block b JOIN user u ON u.id = b.blocked_id
     WHERE b.blocker_id = ? ORDER BY u.name COLLATE NOCASE`,
  )
    .bind(c.get("user").id)
    .all<{ id: string; name: string; image: string | null }>();
  return c.json({ blocked: rows.results.map((r) => ({ ...r, name: r.name || "Guest" })) });
});

/**
 * Block someone. Ends any friendship or request, and turns them away from the
 * open rooms the caller created. Safe to repeat after a failure.
 */
blocks.put("/:userId", async (c) => {
  const me = c.get("user").id;
  const other = c.req.param("userId");
  if (!USER_ID.test(other) || other === me) return c.json({ error: "not_found" }, 404);
  const body = await c.req.json<{ partyId?: unknown }>().catch(() => null);
  const db = c.env.DB;
  const [inserted, existing] = await db.batch<{ blocked: number; known: number }>([
    db.prepare(
      `INSERT INTO block (blocker_id, blocked_id, created_at)
       SELECT ?1, id, ?3 FROM user
       WHERE id = ?2 AND (SELECT COUNT(*) FROM block WHERE blocker_id = ?1) < ?4
       ON CONFLICT DO NOTHING`,
    ).bind(me, other, Date.now(), MAX_BLOCKS),
    db.prepare(
      `SELECT EXISTS (SELECT 1 FROM block WHERE blocker_id = ?1 AND blocked_id = ?2) AS blocked,
              EXISTS (SELECT 1 FROM user WHERE id = ?2) AS known`,
    ).bind(me, other),
  ]);
  const { blocked, known } = existing.results[0];
  if (!known) return c.json({ error: "not_found" }, 404);
  if (!blocked) return c.json({ error: "block_limit" }, 409);
  const [a, b] = me < other ? [me, other] : [other, me];
  await db.prepare("DELETE FROM friendship WHERE user_a = ? AND user_b = ?").bind(a, b).run();
  // Presence holds one room per person and can lag, so ask every open room.
  // The named room and the one in presence come first.
  const rooms = await db.prepare(
    `SELECT id FROM party WHERE host_user_id = ?1 AND ended_at IS NULL
     ORDER BY id IS ?2 DESC, id IS (SELECT party_id FROM presence WHERE user_id = ?3) DESC, created_at DESC
     LIMIT ?4`,
  )
    .bind(me, partyCode(body?.partyId), other, ROOMS_PER_BLOCK)
    .all<{ id: string }>();
  await inRooms(c.env, rooms.results, (room) => room.turnAway(other));
  return c.body(null, inserted.meta.changes ? 201 : 200);
});

blocks.delete("/:userId", async (c) => {
  await c.env.DB.prepare("DELETE FROM block WHERE blocker_id = ? AND blocked_id = ?")
    .bind(c.get("user").id, c.req.param("userId"))
    .run();
  return c.body(null, 204);
});

export const reports = new Hono<App>();

reports.post("/", async (c) => {
  const me = c.get("user").id;
  const body = await c.req.json<Record<string, unknown>>().catch(() => null);
  const { userId, reason, partyId } = body ?? {};
  const text = (x: unknown, max: number) =>
    x === undefined || x === null ? null : typeof x === "string" && x.length <= max ? x.trim() || null : undefined;
  const details = text(body?.details, MAX_REPORT_DETAILS);
  const message = text(body?.message, MAX_CHAT_LENGTH);
  if (typeof userId !== "string" || !USER_ID.test(userId) || userId === me ||
      !(REPORT_REASONS as readonly unknown[]).includes(reason) || details === undefined || message === undefined) {
    return c.json({ error: "bad_request" }, 400);
  }
  const now = Date.now();
  const db = c.env.DB;
  const [inserted, known] = await db.batch([
    db.prepare(
      `INSERT INTO report (id, reporter_id, reported_id, reported_name, party_id, reason, details, message, created_at)
       SELECT ?1, ?2, id, name, (SELECT id FROM party WHERE id = ?4), ?5, ?6, ?7, ?8 FROM user
       WHERE id = ?3 AND (SELECT COUNT(*) FROM report WHERE reporter_id = ?2 AND created_at > ?9) < ?10`,
    ).bind(crypto.randomUUID(), me, userId, partyCode(partyId), reason, details, message, now, now - 86_400_000, MAX_REPORTS_PER_DAY),
    db.prepare("SELECT 1 FROM user WHERE id = ?").bind(userId),
  ]);
  if (inserted.meta.changes) return c.json({ ok: true }, 201);
  return known.results.length ? c.json({ error: "rate_limited" }, 429) : c.json({ error: "not_found" }, 404);
});

/** POST /api/parties/:id/remove {userId}: the room's creator or current host. */
export async function removeFromRoom(c: Context<App>) {
  const id = c.req.param("id")!.toUpperCase();
  const body = await c.req.json<{ userId?: unknown }>().catch(() => null);
  if (typeof body?.userId !== "string" || !USER_ID.test(body.userId)) return c.json({ error: "bad_request" }, 400);
  const party = await c.env.DB.prepare("SELECT ended_at FROM party WHERE id = ?").bind(id).first<{ ended_at: number | null }>();
  if (!party) return c.json({ error: "not_found" }, 404);
  if (party.ended_at !== null) return c.json({ error: "party_ended" }, 410);
  const room = await getServerByName<Env, PartyRoom>(c.env.PartyRoom, id);
  if (!(await room.removeMember(c.get("user").id, body.userId))) return c.json({ error: "not_allowed" }, 403);
  return c.body(null, 204);
}

/** POST /api/parties/:id/end: only the person who created the room. */
export async function endRoom(c: Context<App>) {
  const id = c.req.param("id")!.toUpperCase();
  const party = await c.env.DB.prepare("SELECT host_user_id FROM party WHERE id = ?").bind(id).first<{ host_user_id: string }>();
  if (!party) return c.json({ error: "not_found" }, 404);
  if (party.host_user_id !== c.get("user").id) return c.json({ error: "not_allowed" }, 403);
  await c.env.DB.prepare("UPDATE party SET ended_at = COALESCE(ended_at, ?) WHERE id = ?").bind(Date.now(), id).run();
  // Repeat this even for an ended row, in case an earlier request stopped here.
  const room = await getServerByName<Env, PartyRoom>(c.env.PartyRoom, id);
  await room.end();
  return c.body(null, 204);
}
