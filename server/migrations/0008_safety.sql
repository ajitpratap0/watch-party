-- Blocks: `blocker_id` no longer wants contact with `blocked_id`.
CREATE TABLE block (
  blocker_id TEXT NOT NULL REFERENCES user(id) ON DELETE CASCADE,
  blocked_id TEXT NOT NULL REFERENCES user(id) ON DELETE CASCADE,
  created_at INTEGER NOT NULL,         -- ms since epoch
  PRIMARY KEY (blocker_id, blocked_id),
  CHECK (blocker_id <> blocked_id)
);
CREATE INDEX block_blocked_idx ON block (blocked_id);

-- Reports of people and messages. Chat is kept for minutes only, so `message` is the
-- text as the reporter's phone sent it. A report outlives the reported
-- account (no foreign key), so deleting an account cannot hide abuse. The
-- daily cleanup removes every report after 180 days.
CREATE TABLE report (
  id TEXT PRIMARY KEY,
  reporter_id TEXT REFERENCES user(id) ON DELETE SET NULL,
  reported_id TEXT NOT NULL,
  reported_name TEXT NOT NULL,         -- as it was when reported
  party_id TEXT REFERENCES party(id) ON DELETE SET NULL,
  reason TEXT NOT NULL,                -- see REPORT_REASONS in src/safety.ts
  details TEXT,
  message TEXT,
  created_at INTEGER NOT NULL          -- ms since epoch
);
CREATE INDEX report_created_idx ON report (created_at);
CREATE INDEX report_reporter_idx ON report (reporter_id, created_at);
CREATE INDEX report_party_idx ON report (party_id);

-- Sign-ins from before a deletion stay valid for up to an hour. Remember the
-- id so they cannot recreate the profile. The daily cleanup removes it.
CREATE TABLE deleted_account (
  id TEXT PRIMARY KEY,
  deleted_at INTEGER NOT NULL          -- ms since epoch
);
