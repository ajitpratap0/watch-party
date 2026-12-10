-- One-time tickets for opening a party WebSocket. The app trades its
-- Firebase ID token (sent in a header) for a ticket, so the long-lived
-- token never appears in a socket URL or in request logs.
CREATE TABLE socket_ticket (
  id TEXT PRIMARY KEY,                 -- random, base64url
  user_id TEXT NOT NULL REFERENCES user(id) ON DELETE CASCADE,
  party_id TEXT NOT NULL REFERENCES party(id) ON DELETE CASCADE,
  expires_at INTEGER NOT NULL          -- ms since epoch
);
CREATE INDEX socket_ticket_expiry_idx ON socket_ticket (expires_at);
