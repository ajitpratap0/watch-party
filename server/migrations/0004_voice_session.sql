-- Cloudflare Realtime (SFU) sessions opened for party voice. Lets the Worker
-- check that only the member who opened a session can add or change its tracks.
CREATE TABLE voice_session (
  id TEXT PRIMARY KEY,                 -- Realtime session id
  user_id TEXT NOT NULL REFERENCES user(id) ON DELETE CASCADE,
  party_id TEXT NOT NULL REFERENCES party(id) ON DELETE CASCADE,
  created_at INTEGER NOT NULL          -- ms since epoch
);
CREATE INDEX voice_session_party_idx ON voice_session (party_id, created_at);
