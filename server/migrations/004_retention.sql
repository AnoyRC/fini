-- How long things are kept, Apple sign-in revocation, and gentler refresh
-- tokens. Everything here adds to what is there; nothing is dropped.

-- When the account last stopped being Pro. Set when a plan check finds it
-- free after it was Pro, cleared when it is Pro again. A month after this,
-- the account's synced copy is deleted (devices keep their own data).
alter table users add column plan_ended_at timestamptz;

-- When the server last asked RevenueCat about a plan without being asked to
-- by the app. A failed check writes nothing else, so without this a lapsed
-- plan would be re-checked on every sync request.
alter table users add column plan_rechecked_at timestamptz;

-- Accounts that already hold a synced copy and are free start their month now.
update users set plan_ended_at = now()
 where plan = 'free' and id in (select user_id from sync_accounts);

-- Goes up by one each time an account's synced copy is deleted. A device that
-- synced under an older number sends everything it has again.
alter table sync_accounts add column epoch integer not null default 1;

-- Apple's refresh token for this sign-in, encrypted. It is only ever used to
-- tell Apple to forget fini's access when the account is deleted, which the
-- App Store requires.
alter table identities add column apple_refresh_token text;
-- Which app the token was issued to (Apple's client_id for the revocation).
alter table identities add column apple_client_id text;

-- Tokens still to be revoked with Apple. Deliberately not tied to users: the
-- account is gone by the time a retry runs, and deleting an account must not
-- wait on Apple. Rows go once Apple confirms.
create table apple_revocations (
  id          uuid primary key default gen_random_uuid(),
  -- Encrypted, as in identities.
  token       text not null,
  client_id   text not null,
  created_at  timestamptz not null default now(),
  attempts    integer not null default 0,
  last_error  text
);

-- The refresh token a session had before the last time an earlier token was
-- accepted again (see rotateSession). Seeing it means two holders.
alter table sessions add column replaced_hash bytea;
create index sessions_replaced_hash_idx on sessions (replaced_hash) where replaced_hash is not null;
