-- Owner web page sign-ins. Only the SHA-256 of the cookie token is stored.
CREATE TABLE owner_sessions (
  token_hash  text PRIMARY KEY,
  user_id     text NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at  timestamptz NOT NULL DEFAULT now(),
  expires_at  timestamptz NOT NULL
);
CREATE INDEX owner_sessions_user ON owner_sessions (user_id);
