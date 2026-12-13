-- Store owners log in with email and password only to connect a till.
-- Each till then uses its own device key; keys are stored hashed.
CREATE TABLE users (
  id             text PRIMARY KEY,
  store_id       text NOT NULL REFERENCES stores(id),
  email          text NOT NULL,
  name           text NOT NULL,
  role           text NOT NULL DEFAULT 'owner' CHECK (role IN ('owner', 'manager')),
  password_hash  text NOT NULL,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX users_email ON users (lower(email));

CREATE TABLE devices (
  id            text PRIMARY KEY,
  store_id      text NOT NULL REFERENCES stores(id),
  name          text NOT NULL,
  key_hash      text NOT NULL UNIQUE,
  created_by    text REFERENCES users(id),
  created_at    timestamptz NOT NULL DEFAULT now(),
  last_seen_at  timestamptz,
  revoked_at    timestamptz
);
CREATE INDEX devices_store ON devices (store_id);
