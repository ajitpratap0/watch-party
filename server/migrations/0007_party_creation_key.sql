-- Older clients omit the key. SQLite permits multiple NULL values in a
-- unique index, so existing rooms and unkeyed requests stay independent.
ALTER TABLE party ADD COLUMN creation_key TEXT;
-- Store the original service and mode flags for retry comparisons. The
-- live service can change after a host loads another title.
ALTER TABLE party ADD COLUMN creation_options TEXT;
CREATE UNIQUE INDEX party_creation_key_idx ON party (host_user_id, creation_key);
