-- Push notifications (FCM): device tokens, an invite log for rate limiting,
-- and a per-user throttle for "friend started a party".

-- FCM registration tokens. A token belongs to one user at a time (signing in
-- as someone else on the same device moves it). Capped per user by the API.
CREATE TABLE device_token (
  token TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES user(id) ON DELETE CASCADE,
  platform TEXT NOT NULL,              -- android, ios, web, other
  updated_at INTEGER NOT NULL          -- ms since epoch, last register/refresh
);
CREATE INDEX device_token_user_idx ON device_token (user_id, updated_at DESC);

-- One row per invite sent (POST /api/parties/:id/invite). Only the last
-- few minutes matter; rows older than the window are pruned on each send.
CREATE TABLE invite_log (
  sender_id TEXT NOT NULL REFERENCES user(id) ON DELETE CASCADE,
  recipient_id TEXT NOT NULL,
  party_id TEXT NOT NULL,
  sent_at INTEGER NOT NULL             -- ms since epoch
);
CREATE INDEX invite_log_sender_idx ON invite_log (sender_id, sent_at);

-- Last time a kind of broadcast push went out for a user ("party_start").
CREATE TABLE push_throttle (
  user_id TEXT NOT NULL REFERENCES user(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  last_at INTEGER NOT NULL,            -- ms since epoch
  PRIMARY KEY (user_id, kind)
);
