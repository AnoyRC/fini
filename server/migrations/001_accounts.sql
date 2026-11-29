-- Accounts for fini: who a person is, how they signed in, and which devices
-- are signed in. The app's own data (entries, cards, trips) is not here yet;
-- it stays on the device until fini Pro sync is built.

create table users (
  id              uuid primary key default gen_random_uuid(),
  display_name    text not null default '',
  -- The latest address a provider gave us. Shown in the app; never used to
  -- identify someone, because Apple may hand out a relay address and only
  -- sends it on the first sign-in.
  email           text,
  -- Set only by the server (later, from the payment provider). A client can
  -- read its plan but has no way to change it.
  plan            text not null default 'free' check (plan in ('free', 'pro')),
  plan_expires_at timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

-- One row per way of signing in. A person is identified by the provider and
-- the provider's own stable ID for them (the token's `sub`).
create table identities (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid not null references users (id) on delete cascade,
  provider       text not null check (provider in ('apple', 'google')),
  subject        text not null,
  email          text,
  email_verified boolean not null default false,
  created_at     timestamptz not null default now(),
  last_used_at   timestamptz not null default now(),
  unique (provider, subject)
);

create index identities_user_id_idx on identities (user_id);

-- One row per signed-in device. Only hashes of refresh tokens are stored, so
-- a copy of this table cannot be used to sign in.
create table sessions (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references users (id) on delete cascade,
  refresh_hash  bytea not null unique,
  -- The token this one replaced. Seeing it again means a copy is in someone
  -- else's hands, and the session is ended.
  previous_hash bytea,
  device_name   text not null default '',
  platform      text not null default '',
  created_at    timestamptz not null default now(),
  last_used_at  timestamptz not null default now(),
  expires_at    timestamptz not null,
  revoked_at    timestamptz
);

create index sessions_user_id_idx on sessions (user_id);
create unique index sessions_previous_hash_idx on sessions (previous_hash) where previous_hash is not null;
