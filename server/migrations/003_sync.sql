-- fini Pro backup and sync. The server keeps a copy of every row a Pro
-- account's devices send (an entry, a card, a rule) as JSON, and hands back
-- whatever changed since a device last asked. It never does sums on this
-- data; it only stores it and returns it.

-- One counter per account. Every stored change takes the next number, which
-- is what "changes since X" is ordered by. Numbers are only taken while this
-- row is locked, so they are handed out and committed strictly in order.
create table sync_accounts (
  user_id uuid    primary key references users (id) on delete cascade,
  seq     bigint  not null default 0,
  -- The newest version of the record format any of the account's devices
  -- has used. An older app is turned away so it can't drop fields it doesn't
  -- know about.
  schema  integer not null default 1
);

create table sync_records (
  user_id    uuid   not null references users (id) on delete cascade,
  collection text   not null check (collection in
               ('profile', 'category', 'persona', 'card', 'trip', 'rule', 'entry')),
  id         uuid   not null,
  -- The account's counter when this copy was stored.
  seq        bigint not null,
  -- The device's stamps, in milliseconds since 1970.
  updated_at bigint not null,
  -- Deleted records are kept in full: entries still point at a deleted card
  -- or person, and a new device needs them to get the same balances.
  deleted_at bigint,
  data       jsonb  not null,
  primary key (user_id, collection, id)
);

create unique index sync_records_feed_idx on sync_records (user_id, seq);
