-- fini Pro. A user's plan is only ever written after the server itself has
-- read that user's subscriptions from RevenueCat; these columns record what
-- it found and when.

alter table users
  -- When the server last got an answer from RevenueCat for this user.
  add column plan_checked_at timestamptz,
  -- Where the subscription was bought: app_store, test_store, promotional...
  add column plan_store text,
  -- RevenueCat's ID for the product behind the plan.
  add column plan_product text;

-- Webhook events from RevenueCat, kept so a redelivered event isn't acted on
-- twice. An event is only a prompt to re-read RevenueCat, never the source of
-- a plan, so nothing from its body is stored beyond what identifies it.
create table billing_events (
  id           text primary key,
  type         text not null,
  environment  text,
  received_at  timestamptz not null default now(),
  -- Null while a re-read is still owed (the last attempt failed).
  processed_at timestamptz
);
