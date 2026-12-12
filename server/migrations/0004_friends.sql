-- Friends: a short code to share, friendships, and coarse presence.

-- Short code others type to add you. Created lazily (GET /api/me or
-- GET /api/friends). SQLite unique indexes allow many NULLs.
ALTER TABLE user ADD COLUMN friend_code TEXT;
CREATE UNIQUE INDEX user_friend_code_idx ON user (friend_code);

-- One row per pair, normalized so user_a < user_b.
CREATE TABLE friendship (
  user_a TEXT NOT NULL REFERENCES user(id) ON DELETE CASCADE,
  user_b TEXT NOT NULL REFERENCES user(id) ON DELETE CASCADE,
  status TEXT NOT NULL CHECK (status IN ('pending', 'accepted')),
  requested_by TEXT NOT NULL,          -- user_a or user_b
  created_at INTEGER NOT NULL,         -- ms since epoch
  accepted_at INTEGER,
  PRIMARY KEY (user_a, user_b),
  CHECK (user_a < user_b),
  CHECK (requested_by IN (user_a, user_b))
);
CREATE INDEX friendship_b_idx ON friendship (user_b);

-- Which party a user is in right now. Written by the party's Durable Object
-- only on a user's first socket join and last socket leave (never per message).
CREATE TABLE presence (
  user_id TEXT PRIMARY KEY REFERENCES user(id) ON DELETE CASCADE,
  party_id TEXT,                       -- null when not in a party
  since INTEGER,                       -- when they joined party_id
  last_seen_at INTEGER NOT NULL        -- ms since epoch, last join or leave
);
