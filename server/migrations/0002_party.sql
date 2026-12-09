-- One row per party. Live playback state lives in the party's Durable Object.
CREATE TABLE party (
  id TEXT PRIMARY KEY,                 -- 8-char join code
  host_user_id TEXT NOT NULL REFERENCES "user"(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  created_at INTEGER NOT NULL,         -- ms since epoch
  ended_at INTEGER
);
CREATE INDEX party_host_idx ON party (host_user_id, created_at DESC);
