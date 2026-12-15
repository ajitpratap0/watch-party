const MAX_SESSIONS_PER_HOUR = 30;
const HOUR_MS = 3_600_000;

/** Reserve an upstream session attempt across all rooms; failures keep their slot. */
export async function reserveVoiceSession(db: D1Database, userId: string, now = Date.now()): Promise<boolean> {
  const cutoff = now - HOUR_MS;
  const [, inserted] = await db.batch([
    // Use the time index to remove expired attempts, including inactive users'.
    db.prepare("DELETE FROM voice_session_log WHERE created_at <= ?").bind(cutoff),
    // Count and insert atomically so concurrent requests cannot exceed the cap.
    db.prepare(
      `INSERT INTO voice_session_log (user_id, created_at)
       SELECT ?1, ?2
       WHERE (SELECT COUNT(*) FROM voice_session_log WHERE user_id = ?1 AND created_at > ?3) < ?4`,
    ).bind(userId, now, cutoff, MAX_SESSIONS_PER_HOUR),
  ]);
  return inserted.meta.changes === 1;
}
