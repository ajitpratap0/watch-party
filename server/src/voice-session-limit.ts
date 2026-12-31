const MAX_SESSIONS_PER_HOUR = 30;
export const HOUR_MS = 3_600_000;

/** Best-effort wait for a denied account, without adding reads to successful joins. */
export async function voiceRetryAfterSeconds(db: D1Database, userId: string, now = Date.now()): Promise<number | undefined> {
  if (!Number.isSafeInteger(now) || now < 0) return undefined;
  try {
    const row = await db.prepare(
      `SELECT MIN(created_at) AS oldest, MAX(created_at) AS newest
       FROM voice_session_log WHERE user_id = ? AND created_at > ?
       HAVING COUNT(*) >= ?`,
    ).bind(userId, now - HOUR_MS, MAX_SESSIONS_PER_HOUR).first<{ oldest: number; newest: number }>();
    if (!row || !Number.isSafeInteger(row.oldest) || !Number.isSafeInteger(row.newest) ||
        row.oldest < 0 || row.oldest > now || row.newest > now) return undefined;
    const seconds = Math.ceil((row.oldest + HOUR_MS - now) / 1000);
    return seconds >= 1 && seconds <= 3600 ? seconds : undefined;
  } catch {
    return undefined;
  }
}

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
