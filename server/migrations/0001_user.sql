-- People who have signed in. id = Firebase Auth uid.
CREATE TABLE user (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  image TEXT,
  provider TEXT NOT NULL,              -- anonymous, google.com, apple.com
  created_at INTEGER NOT NULL,         -- ms since epoch
  updated_at INTEGER NOT NULL
);
