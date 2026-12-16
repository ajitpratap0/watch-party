-- Session creation attempts share one user budget across all party rooms.
-- A separate row ID preserves attempts made at the same millisecond.
CREATE TABLE voice_session_log (
  id INTEGER PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES user(id) ON DELETE CASCADE,
  created_at INTEGER NOT NULL
);
CREATE INDEX voice_session_log_user_time_idx ON voice_session_log (user_id, created_at);
CREATE INDEX voice_session_log_time_idx ON voice_session_log (created_at);
