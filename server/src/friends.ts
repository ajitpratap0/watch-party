import { Hono } from "hono";
import type { Env } from "./env";
import type { Member } from "./protocol";

/**
 * Friends: add by short code, accept, remove, and see where friends are
 * watching. Mounted under /api/friends by index.ts behind requireUser.
 */

/** Friend codes: 7 chars from the party-code alphabet (no 0/O, 1/I/L). */
export const FRIEND_CODE_ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
export const FRIEND_CODE_LENGTH = 7;
const FRIEND_CODE = new RegExp(`^[${FRIEND_CODE_ALPHABET}]{${FRIEND_CODE_LENGTH}}$`);
/** Accepted friends per user. */
export const MAX_FRIENDS = 200;
/** Outgoing requests a user may have waiting at once. */
export const MAX_PENDING_OUT = 50;
/** Firebase uids are at most 128 chars; anything else can't be a user. */
const USER_ID = /^[A-Za-z0-9_-]{1,128}$/;

export function newFriendCode(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(FRIEND_CODE_LENGTH));
  return [...bytes].map((b) => FRIEND_CODE_ALPHABET[b % FRIEND_CODE_ALPHABET.length]).join("");
}

/** Uppercases and drops spaces/dashes; null if it can't be a friend code. */
export function normalizeFriendCode(raw: unknown): string | null {
  if (typeof raw !== "string" || raw.length > 32) return null;
  const code = raw.toUpperCase().replace(/[\s-]/g, "");
  return FRIEND_CODE.test(code) ? code : null;
}

/**
 * The user's friend code, created on first use. Retries on the rare
 * collision with another user's code.
 */
export async function ensureFriendCode(db: D1Database, userId: string, gen = newFriendCode): Promise<string> {
  for (let attempt = 0; attempt < 8; attempt++) {
    const row = await db.prepare("SELECT friend_code FROM user WHERE id = ?").bind(userId).first<{ friend_code: string | null }>();
    if (row?.friend_code) return row.friend_code;
    try {
      await db.prepare("UPDATE user SET friend_code = ? WHERE id = ? AND friend_code IS NULL").bind(gen(), userId).run();
    } catch (e) {
      if (!String(e).includes("UNIQUE")) throw e;
    }
  }
  throw new Error("could not allocate a friend code");
}

const pair = (x: string, y: string): [string, string] => (x < y ? [x, y] : [y, x]);

interface Row {
  status: "pending" | "accepted";
  requested_by: string;
  created_at: number;
  id: string;
  name: string;
  image: string | null;
  party_id: string | null;
  since: number | null;
  last_seen_at: number | null;
  party_title: string | null;
}

export type Presence =
  | { state: "watching"; partyId: string; partyTitle: string; since: number }
  | { state: "offline"; lastSeenAt: number | null };

export interface Friend {
  id: string;
  name: string;
  image: string | null;
  presence: Presence;
}

export interface FriendRequest {
  id: string;
  name: string;
  image: string | null;
  createdAt: number;
}

async function counts(db: D1Database, me: string) {
  const row = await db
    .prepare(
      `SELECT
         SUM(CASE WHEN status = 'accepted' THEN 1 ELSE 0 END) AS friends,
         SUM(CASE WHEN status = 'pending' AND requested_by = ?1 THEN 1 ELSE 0 END) AS outgoing
       FROM friendship WHERE user_a = ?1 OR user_b = ?1`,
    )
    .bind(me)
    .first<{ friends: number | null; outgoing: number | null }>();
  return { friends: row?.friends ?? 0, outgoing: row?.outgoing ?? 0 };
}

/** Accept a request the other side sent; checks both friend caps. */
async function accept(db: D1Database, me: string, other: string): Promise<"accepted" | "limit" | "none"> {
  const [mine, theirs] = await Promise.all([counts(db, me), counts(db, other)]);
  if (mine.friends >= MAX_FRIENDS || theirs.friends >= MAX_FRIENDS) return "limit";
  const [a, b] = pair(me, other);
  const res = await db
    .prepare(
      `UPDATE friendship SET status = 'accepted', accepted_at = ?
       WHERE user_a = ? AND user_b = ? AND status = 'pending' AND requested_by = ?`,
    )
    .bind(Date.now(), a, b, other)
    .run();
  return res.meta.changes > 0 ? "accepted" : "none";
}

const publicUser = (r: { id: string; name: string; image: string | null }) => ({
  id: r.id,
  name: r.name || "Guest",
  image: r.image,
});

export const friends = new Hono<{ Bindings: Env; Variables: { user: Member } }>();

/** Accepted friends with presence, plus pending requests both ways. */
friends.get("/", async (c) => {
  const me = c.get("user").id;
  const [code, rows] = await Promise.all([
    ensureFriendCode(c.env.DB, me),
    c.env.DB.prepare(
      `SELECT f.status, f.requested_by, f.created_at, u.id, u.name, u.image,
              p.party_id, p.since, p.last_seen_at, pt.title AS party_title
       FROM friendship f
       JOIN user u ON u.id = CASE WHEN f.user_a = ?1 THEN f.user_b ELSE f.user_a END
       LEFT JOIN presence p ON p.user_id = u.id AND f.status = 'accepted'
       LEFT JOIN party pt ON pt.id = p.party_id AND pt.ended_at IS NULL
       WHERE f.user_a = ?1 OR f.user_b = ?1
       ORDER BY u.name COLLATE NOCASE`,
    )
      .bind(me)
      .all<Row>(),
  ]);
  const list: Friend[] = [];
  const incoming: FriendRequest[] = [];
  const outgoing: FriendRequest[] = [];
  for (const r of rows.results) {
    if (r.status === "accepted") {
      // Presence is shared only between accepted friends (the join above).
      const watching = r.party_id && r.party_title !== null && r.since !== null;
      list.push({
        ...publicUser(r),
        presence: watching
          ? { state: "watching", partyId: r.party_id!, partyTitle: r.party_title!, since: r.since! }
          : { state: "offline", lastSeenAt: r.last_seen_at },
      });
    } else {
      (r.requested_by === me ? outgoing : incoming).push({ ...publicUser(r), createdAt: r.created_at });
    }
  }
  // Friends watching right now first; the rest keep alphabetical order.
  list.sort((x, y) => Number(y.presence.state === "watching") - Number(x.presence.state === "watching"));
  return c.json({ code, friends: list, incoming, outgoing });
});

/** Add a friend by code. If they already asked you, you're friends at once. */
friends.post("/", async (c) => {
  const me = c.get("user").id;
  const body = await c.req.json<{ code?: unknown }>().catch(() => null);
  const code = normalizeFriendCode(body?.code);
  if (!code) return c.json({ error: "bad_code" }, 400);
  const target = await c.env.DB.prepare("SELECT id, name, image FROM user WHERE friend_code = ?")
    .bind(code)
    .first<{ id: string; name: string; image: string | null }>();
  if (!target) return c.json({ error: "not_found" }, 404);
  if (target.id === me) return c.json({ error: "self" }, 400);
  const user = publicUser(target);
  const [a, b] = pair(me, target.id);
  const existing = await c.env.DB.prepare("SELECT status, requested_by FROM friendship WHERE user_a = ? AND user_b = ?")
    .bind(a, b)
    .first<{ status: string; requested_by: string }>();
  if (existing?.status === "accepted") return c.json({ status: "accepted", user });
  if (existing?.requested_by === me) return c.json({ status: "pending", user });
  if (existing) {
    // They asked first: accept.
    const result = await accept(c.env.DB, me, target.id);
    if (result === "limit") return c.json({ error: "friend_limit" }, 409);
    return c.json({ status: "accepted", user });
  }
  const mine = await counts(c.env.DB, me);
  if (mine.friends >= MAX_FRIENDS) return c.json({ error: "friend_limit" }, 409);
  if (mine.outgoing >= MAX_PENDING_OUT) return c.json({ error: "too_many_requests" }, 429);
  await c.env.DB.prepare(
    `INSERT INTO friendship (user_a, user_b, status, requested_by, created_at)
     VALUES (?, ?, 'pending', ?, ?) ON CONFLICT DO NOTHING`,
  )
    .bind(a, b, me, Date.now())
    .run();
  return c.json({ status: "pending", user }, 201);
});

friends.post("/:userId/accept", async (c) => {
  const me = c.get("user").id;
  const other = c.req.param("userId");
  if (!USER_ID.test(other) || other === me) return c.json({ error: "not_found" }, 404);
  const result = await accept(c.env.DB, me, other);
  if (result === "limit") return c.json({ error: "friend_limit" }, 409);
  if (result === "none") return c.json({ error: "not_found" }, 404);
  return c.json({ status: "accepted" });
});

/** Decline an incoming request, cancel an outgoing one, or unfriend. */
friends.delete("/:userId", async (c) => {
  const me = c.get("user").id;
  const other = c.req.param("userId");
  if (!USER_ID.test(other) || other === me) return c.json({ error: "not_found" }, 404);
  const [a, b] = pair(me, other);
  const res = await c.env.DB.prepare("DELETE FROM friendship WHERE user_a = ? AND user_b = ?").bind(a, b).run();
  if (res.meta.changes === 0) return c.json({ error: "not_found" }, 404);
  return c.body(null, 204);
});
