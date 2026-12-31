/**
 * Coarse presence for the friends list. The party's Durable Object calls
 * these only when a user's first socket opens and their last one closes, so
 * D1 sees two writes per visit, never one per message or heartbeat.
 */

/**
 * Compare against the current visit, or the last leave when offline. A leave
 * from a different room can advance last_seen_at without ending this visit.
 * Equal timestamps keep the recorded join or leave. One row per user cannot
 * reconstruct the history of overlapping visits to several different rooms.
 */
export async function presenceJoin(db: D1Database, userId: string, partyId: string, now = Date.now()) {
  await db
    .prepare(
      `INSERT INTO presence (user_id, party_id, since, last_seen_at) VALUES (?1, ?2, ?3, ?3)
       ON CONFLICT(user_id) DO UPDATE SET
         party_id = ?2, since = ?3, last_seen_at = MAX(presence.last_seen_at, ?3)
       WHERE COALESCE(presence.since, presence.last_seen_at) < ?3`,
    )
    .bind(userId, partyId, now)
    .run();
}

/**
 * The user left `partyId`. Only clears the party if they haven't moved to
 * another one meanwhile (a later join elsewhere wins). A leave wins a tie
 * with a join in that room, so an equally timed delayed join cannot revive it.
 */
export async function presenceLeave(db: D1Database, userId: string, partyId: string, now = Date.now()) {
  await db
    .prepare(
      `INSERT INTO presence (user_id, party_id, since, last_seen_at) VALUES (?1, NULL, NULL, ?3)
       ON CONFLICT(user_id) DO UPDATE SET
         party_id = CASE WHEN party_id = ?2 THEN NULL ELSE party_id END,
         since = CASE WHEN party_id = ?2 THEN NULL ELSE since END,
         last_seen_at = MAX(presence.last_seen_at, ?3)
       WHERE presence.last_seen_at <= ?3 OR (presence.party_id = ?2 AND presence.since <= ?3)`,
    )
    .bind(userId, partyId, now)
    .run();
}

/** A restarted room never sees its people leave, so a visit this long no longer counts as watching. */
export const MAX_VISIT_MS = 12 * 3_600_000;

/** Run a presence write without letting a failure touch the room. */
export function presenceSafely(write: Promise<unknown>): Promise<void> {
  return write.then(
    () => undefined,
    (e) => console.error("presence write failed", e),
  );
}
