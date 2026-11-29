import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { after, before, beforeEach, describe, it } from "node:test";
import { createFakeIssuer, type FakeIssuer } from "../dev/fake-identity.js";
import { createApp } from "../src/app.js";
import { type Billing, type BillingPolicy, decidePlan, PLAN_GRACE_MS } from "../src/billing/plan.js";
import { RevenueCatError, revenueCatReader, type Subscription } from "../src/billing/revenuecat.js";
import { ConfigError, loadEnvFiles, readConfig } from "../src/config.js";
import { createPool, type Db } from "../src/db.js";

// fini Pro, end to end: the real RevenueCat reader and the real routes,
// pointed at a stand-in for RevenueCat that answers in the shape its v2 API
// documents. Accounts and events made here carry this run's ID and are
// removed at the end.

loadEnvFiles();
const hasDatabase = Boolean(process.env.DATABASE_URL);

const RUN = `test-${randomUUID()}`;
const KEY = "sk_test_stand_in_key";
const PROJECT = "proj_stand_in";
const WEBHOOK_AUTH = "stand-in-webhook-auth-0123456789";
const DAY = 24 * 60 * 60 * 1000;

const policy: BillingPolicy = { entitlement: "fini_pro", allowSandbox: true, allowTestStore: false };

/** A subscription as RevenueCat's v2 API returns it (only the fields that matter here, plus a few that don't). */
function rcSubscription(options: {
  access?: boolean;
  store?: string;
  environment?: string;
  endsAt?: number | null;
  entitlement?: string;
  product?: string;
}) {
  return {
    object: "subscription",
    id: `sub${randomUUID().slice(0, 8)}`,
    customer_id: "ignored",
    product_id: options.product ?? "prod_monthly",
    gives_access: options.access ?? true,
    status: "active",
    auto_renewal_status: "will_renew",
    store: options.store ?? "app_store",
    environment: options.environment ?? "production",
    current_period_ends_at: options.endsAt === undefined ? Date.now() + 30 * DAY : options.endsAt,
    entitlements: {
      object: "list",
      items: [{ object: "entitlement", id: "entl1a2b3c4d5", lookup_key: options.entitlement ?? "fini_pro" }],
      next_page: null,
    },
  };
}

/** What the reader makes of one of those. */
function held(options: Partial<Subscription> = {}): Subscription {
  return {
    givesAccess: true,
    store: "app_store",
    environment: "production",
    periodEndsAt: new Date(Date.now() + 30 * DAY),
    productId: "prod_monthly",
    entitlements: ["fini_pro"],
    ...options,
  };
}

describe("deciding a plan", () => {
  it("is free with no subscriptions", () => {
    assert.equal(decidePlan([], policy).plan, "free");
  });

  it("is pro with a subscription that gives access to the entitlement", () => {
    const ends = new Date(Date.now() + 5 * DAY);
    assert.deepEqual(decidePlan([held({ periodEndsAt: ends })], policy), {
      plan: "pro",
      expiresAt: ends,
      store: "app_store",
      product: "prod_monthly",
    });
  });

  it("ignores a subscription RevenueCat says gives no access", () => {
    assert.equal(decidePlan([held({ givesAccess: false })], policy).plan, "free");
  });

  it("ignores a subscription to something else", () => {
    assert.equal(decidePlan([held({ entitlements: ["other"] })], policy).plan, "free");
  });

  it("counts Test Store purchases only when told to", () => {
    const test = held({ store: "test_store", environment: "sandbox" });
    assert.equal(decidePlan([test], policy).plan, "free");
    assert.equal(decidePlan([test], { ...policy, allowTestStore: true }).plan, "pro");
    // Turning sandbox off doesn't let the Test Store in by another door.
    assert.equal(decidePlan([test], { ...policy, allowSandbox: false }).plan, "free");
  });

  it("counts sandbox purchases from a real store unless told not to", () => {
    const sandbox = held({ environment: "sandbox" });
    assert.equal(decidePlan([sandbox], policy).plan, "pro");
    assert.equal(decidePlan([sandbox], { ...policy, allowSandbox: false }).plan, "free");
  });

  it("lasts as long as the longest subscription", () => {
    const sooner = new Date(Date.now() + 2 * DAY);
    const later = new Date(Date.now() + 200 * DAY);
    const decision = decidePlan(
      [held({ periodEndsAt: sooner, productId: "monthly" }), held({ periodEndsAt: later, productId: "yearly" })],
      policy,
    );
    assert.deepEqual([decision.expiresAt, decision.product], [later, "yearly"]);
    // No end date outlasts any date.
    assert.equal(decidePlan([held({ periodEndsAt: later }), held({ periodEndsAt: null })], policy).expiresAt, null);
  });
});

describe("server settings for fini Pro", () => {
  const base = { DATABASE_URL: "postgres://x/y", JWT_SECRET: "a".repeat(40) };

  it("is off by default, counting sandbox but not the Test Store", () => {
    const { revenueCat } = readConfig(base);
    assert.deepEqual(revenueCat, {
      secretKey: null,
      projectId: null,
      webhookAuth: null,
      entitlement: "fini_pro",
      allowSandbox: true,
      allowTestStore: false,
    });
  });

  it("wants the key and the project together", () => {
    assert.throws(() => readConfig({ ...base, REVENUECAT_SECRET_KEY: "sk_x" }), ConfigError);
    assert.throws(() => readConfig({ ...base, REVENUECAT_PROJECT_ID: "proj_x" }), ConfigError);
    const { revenueCat } = readConfig({ ...base, REVENUECAT_SECRET_KEY: " sk_x ", REVENUECAT_PROJECT_ID: "proj_x" });
    assert.deepEqual([revenueCat.secretKey, revenueCat.projectId], ["sk_x", "proj_x"]);
  });

  it("refuses a short webhook secret and an unreadable switch", () => {
    assert.throws(() => readConfig({ ...base, REVENUECAT_WEBHOOK_AUTH: "short" }), ConfigError);
    assert.throws(() => readConfig({ ...base, REVENUECAT_ALLOW_TEST_STORE: "maybe" }), ConfigError);
    assert.equal(readConfig({ ...base, REVENUECAT_ALLOW_TEST_STORE: "TRUE" }).revenueCat.allowTestStore, true);
  });
});

interface Session {
  accessToken: string;
  user: { id: string; plan: string; planExpiresAt: string | null };
}

describe("fini Pro API", { skip: hasDatabase ? false : "DATABASE_URL is not set" }, () => {
  let db: Db;
  let issuer: FakeIssuer;
  let api: Server;
  let apiWithoutBilling: Server;
  let base: string;
  let baseWithoutBilling: string;

  // ----- The stand-in for RevenueCat -----
  let revenueCat: Server;
  let revenueCatUrl: string;
  /** What RevenueCat "knows": customer ID → what to answer. Unknown customers get a 404. */
  const customers = new Map<string, { status?: number; body?: unknown; subscriptions?: unknown[] }>();
  /** Every request it received. */
  const seen: { path: string; authorization: string | undefined }[] = [];

  const reads = (userId: string) => seen.filter((request) => request.path.includes(`/customers/${userId}/`)).length;

  async function listen(server: Server): Promise<string> {
    server.listen(0, "127.0.0.1");
    await new Promise<void>((resolve) => server.once("listening", resolve));
    return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  }

  async function call(method: string, url: string, options: { body?: unknown; token?: string; auth?: string } = {}) {
    const response = await fetch(url, {
      method,
      headers: {
        ...(options.body !== undefined ? { "content-type": "application/json" } : {}),
        ...(options.token ? { authorization: `Bearer ${options.token}` } : {}),
        ...(options.auth !== undefined ? { authorization: options.auth } : {}),
      },
      ...(options.body !== undefined ? { body: JSON.stringify(options.body) } : {}),
    });
    const text = await response.text();
    return { status: response.status, json: text ? JSON.parse(text) : null };
  }

  async function signIn(person: string, at = base): Promise<Session> {
    const identityToken = await issuer.mint("apple", { subject: `${RUN}-${person}`, audience: "app.fini.test" });
    const reply = await call("POST", `${at}/v1/auth/apple`, { body: { identityToken } });
    assert.equal(reply.status, 200, JSON.stringify(reply.json));
    return reply.json as Session;
  }

  const refresh = (session: Session, body?: unknown) =>
    call("POST", `${base}/v1/me/plan/refresh`, { token: session.accessToken, ...(body !== undefined ? { body } : {}) });

  const me = async (session: Session) =>
    (await call("GET", `${base}/v1/me`, { token: session.accessToken })).json.user as Session["user"];

  let eventNumber = 0;
  const event = (fields: Record<string, unknown>) => ({
    api_version: "1.0",
    event: { id: `${RUN}-event-${(eventNumber += 1)}`, type: "INITIAL_PURCHASE", environment: "PRODUCTION", ...fields },
  });

  const webhook = (body: unknown, auth: string | undefined = WEBHOOK_AUTH) =>
    call("POST", `${base}/v1/webhooks/revenuecat`, { body, ...(auth !== undefined ? { auth } : {}) });

  before(async () => {
    revenueCat = createServer((request, response) => {
      const url = new URL(request.url ?? "/", "http://stand-in");
      seen.push({ path: url.pathname + url.search, authorization: request.headers.authorization });
      const send = (status: number, body: unknown) => {
        response.writeHead(status, { "content-type": "application/json" });
        response.end(JSON.stringify(body));
      };

      if (request.headers.authorization !== `Bearer ${KEY}`) {
        send(401, { object: "error", type: "authentication_error", message: "bad key", retryable: false });
        return;
      }
      const match = url.pathname.match(/^\/v2\/projects\/([^/]+)\/customers\/([^/]+)\/subscriptions$/);
      if (!match || match[1] !== PROJECT) {
        send(403, { object: "error", type: "authorization_error", message: "wrong project", retryable: false });
        return;
      }
      const customer = customers.get(decodeURIComponent(match[2]!));
      if (!customer) {
        send(404, { object: "error", type: "resource_missing", message: "no such customer", retryable: false });
        return;
      }
      if (customer.status) {
        send(customer.status, customer.body ?? { object: "error", type: "server_error", message: "down", retryable: true });
        return;
      }
      if (customer.body !== undefined) {
        send(200, customer.body);
        return;
      }
      // Two per page, to exercise paging.
      const all = customer.subscriptions ?? [];
      const start = Number(url.searchParams.get("starting_after") ?? 0);
      const next = start + 2 < all.length ? `${url.pathname}?limit=100&starting_after=${start + 2}` : null;
      send(200, { object: "list", items: all.slice(start, start + 2), next_page: next, url: url.pathname });
    });
    revenueCatUrl = await listen(revenueCat);

    const config = readConfig({
      ...process.env,
      NODE_ENV: "test",
      JWT_SECRET: "test-only-secret-that-is-long-enough-123456",
      APPLE_AUDIENCES: "app.fini.test",
      GOOGLE_AUDIENCES: "",
      REVENUECAT_SECRET_KEY: "",
      REVENUECAT_PROJECT_ID: "",
      REVENUECAT_WEBHOOK_AUTH: WEBHOOK_AUTH,
    });
    db = createPool(config.databaseUrl);
    issuer = await createFakeIssuer();

    const billing: Billing = {
      reader: revenueCatReader({ secretKey: KEY, projectId: PROJECT, baseUrl: revenueCatUrl, timeoutMs: 1500 }),
      policy,
    };
    const shared = { config, db, keys: issuer.keys, authRequestsPerMinute: 0, planChecksPerMinute: 0, log: () => undefined };
    api = createServer(createApp({ ...shared, billing }));
    apiWithoutBilling = createServer(createApp(shared));
    base = await listen(api);
    baseWithoutBilling = await listen(apiWithoutBilling);
  });

  beforeEach(() => {
    customers.clear();
    seen.length = 0;
  });

  after(async () => {
    await db.query("delete from users where id in (select user_id from identities where subject like $1)", [`${RUN}-%`]);
    await db.query("delete from billing_events where id like $1", [`${RUN}-%`]);
    const left = await db.query<{ users: string; events: string }>(
      `select (select count(*) from identities where subject like $1) as users,
              (select count(*) from billing_events where id like $1) as events`,
      [`${RUN}-%`],
    );
    for (const server of [api, apiWithoutBilling, revenueCat]) {
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
    await db.end();
    assert.deepEqual(left.rows[0], { users: "0", events: "0" }, "test rows were left in the database");
  });

  // ----- Reading RevenueCat -----

  it("reads every page of a customer's subscriptions, with the key", async () => {
    const reader = revenueCatReader({ secretKey: KEY, projectId: PROJECT, baseUrl: revenueCatUrl });
    customers.set("someone", {
      subscriptions: [
        rcSubscription({ product: "a" }),
        rcSubscription({ product: "b", access: false }),
        rcSubscription({ product: "c", endsAt: null, store: "promotional" }),
      ],
    });
    const found = await reader.subscriptions("someone");
    assert.deepEqual(found.map((s) => [s.productId, s.givesAccess, s.store, s.entitlements]), [
      ["a", true, "app_store", ["fini_pro"]],
      ["b", false, "app_store", ["fini_pro"]],
      ["c", true, "promotional", ["fini_pro"]],
    ]);
    assert.equal(found[2]!.periodEndsAt, null);
    assert.equal(seen.length, 2, "three subscriptions at two a page is two requests");
    assert.ok(seen.every((request) => request.authorization === `Bearer ${KEY}`));
    assert.deepEqual(await reader.subscriptions("nobody"), [], "a customer RevenueCat has never seen holds nothing");
  });

  it("reports a bad key, an outage and a strange answer as failures, not as 'no subscriptions'", async () => {
    const wrongKey = revenueCatReader({ secretKey: "sk_wrong", projectId: PROJECT, baseUrl: revenueCatUrl });
    await assert.rejects(wrongKey.subscriptions("someone"), (error: unknown) => error instanceof RevenueCatError && error.status === 401);

    const reader = revenueCatReader({ secretKey: KEY, projectId: PROJECT, baseUrl: revenueCatUrl });
    customers.set("down", { status: 503 });
    await assert.rejects(reader.subscriptions("down"), (error: unknown) => error instanceof RevenueCatError && error.status === 503);
    customers.set("odd", { body: { items: [{ gives_access: "yes" }] } });
    await assert.rejects(reader.subscriptions("odd"), RevenueCatError);

    const nowhere = revenueCatReader({ secretKey: KEY, projectId: PROJECT, baseUrl: "http://127.0.0.1:9", timeoutMs: 500 });
    await assert.rejects(nowhere.subscriptions("someone"), (error: unknown) => error instanceof RevenueCatError && error.status === 0);
  });

  // ----- The plan check the app asks for -----

  it("needs sign-in, and says so when the server has no RevenueCat key", async () => {
    assert.equal((await call("POST", `${base}/v1/me/plan/refresh`)).status, 401);
    const session = await signIn("nokey", baseWithoutBilling);
    const reply = await call("POST", `${baseWithoutBilling}/v1/me/plan/refresh`, { token: session.accessToken });
    assert.equal(reply.status, 503);
    assert.equal(reply.json.error.code, "billing_not_configured");
  });

  it("makes an account pro only when RevenueCat says so, whatever the app sends", async () => {
    const session = await signIn("ana");
    assert.equal(session.user.plan, "free");

    // RevenueCat has never heard of this account. The app claims otherwise.
    const claimed = await refresh(session, { plan: "pro", user: { plan: "pro" }, entitlement: "fini_pro" });
    assert.equal(claimed.status, 200);
    assert.equal(claimed.json.user.plan, "free");

    const endsAt = Date.now() + 30 * DAY;
    customers.set(session.user.id, { subscriptions: [rcSubscription({ endsAt })] });
    const checked = await refresh(session);
    assert.equal(checked.json.user.plan, "pro");
    assert.equal(checked.json.user.planExpiresAt, new Date(endsAt).toISOString());
    assert.equal((await me(session)).plan, "pro");

    const stored = await db.query("select plan_store, plan_product, plan_checked_at from users where id = $1", [session.user.id]);
    assert.equal(stored.rows[0].plan_store, "app_store");
    assert.equal(stored.rows[0].plan_product, "prod_monthly");
    assert.ok(stored.rows[0].plan_checked_at instanceof Date);

    // The subscription lapses.
    customers.set(session.user.id, { subscriptions: [rcSubscription({ access: false, endsAt: Date.now() - DAY })] });
    assert.equal((await refresh(session)).json.user.plan, "free");
  });

  it("does not count a Test Store purchase on a server that hasn't allowed them", async () => {
    const session = await signIn("tess");
    customers.set(session.user.id, { subscriptions: [rcSubscription({ store: "test_store", environment: "sandbox" })] });
    assert.equal((await refresh(session)).json.user.plan, "free");
  });

  it("changes nothing when RevenueCat can't be read", async () => {
    const session = await signIn("bo");
    customers.set(session.user.id, { subscriptions: [rcSubscription({})] });
    assert.equal((await refresh(session)).json.user.plan, "pro");

    for (const broken of [{ status: 500 }, { status: 429 }, { body: { nonsense: true } }]) {
      customers.set(session.user.id, broken);
      const reply = await refresh(session);
      assert.equal(reply.status, 502);
      assert.equal(reply.json.error.code, "billing_unavailable");
      assert.equal((await me(session)).plan, "pro", "an outage must not take the plan away");
    }
  });

  // ----- Webhooks -----

  it("turns away webhook calls without the shared secret", async () => {
    const body = event({ app_user_id: "whoever" });
    assert.equal((await call("POST", `${base}/v1/webhooks/revenuecat`, { body })).status, 401);
    assert.equal((await webhook(body, "wrong-secret-wrong-secret-wrong")).status, 401);
    assert.equal((await webhook(body, `Basic ${WEBHOOK_AUTH}`)).json.error.code, "invalid_webhook_auth");
    assert.equal((await webhook({ not: "an event" })).status, 400);
    assert.equal(seen.length, 0);
  });

  it("re-reads RevenueCat for the account an event names, once per event", async () => {
    const session = await signIn("cy");
    customers.set(session.user.id, { subscriptions: [rcSubscription({})] });

    const purchase = event({ app_user_id: session.user.id });
    assert.deepEqual((await webhook(purchase)).json, { received: true });
    assert.equal((await me(session)).plan, "pro");
    assert.equal(reads(session.user.id), 1);

    // The same event again, sent as a bearer token this time: accepted, not acted on twice.
    assert.equal((await webhook(purchase, `Bearer ${WEBHOOK_AUTH}`)).status, 200);
    assert.equal(reads(session.user.id), 1);

    // An expiry event: RevenueCat is the judge of what it means.
    customers.set(session.user.id, { subscriptions: [rcSubscription({ access: false })] });
    assert.equal((await webhook(event({ type: "EXPIRATION", app_user_id: session.user.id }))).status, 200);
    assert.equal((await me(session)).plan, "free");
  });

  it("does not believe an event's own claims", async () => {
    const session = await signIn("dee");
    // RevenueCat itself knows of no purchase.
    const forged = event({
      app_user_id: session.user.id,
      entitlement_ids: ["fini_pro"],
      expiration_at_ms: Date.now() + 365 * DAY,
    });
    assert.equal((await webhook(forged)).status, 200);
    assert.equal((await me(session)).plan, "free");
  });

  it("asks to be sent an event again when RevenueCat can't be read, then handles the resend", async () => {
    const session = await signIn("eli");
    customers.set(session.user.id, { status: 503 });
    const purchase = event({ app_user_id: session.user.id });

    const failed = await webhook(purchase);
    assert.equal(failed.status, 503);
    assert.equal(failed.json.error.code, "billing_unavailable");
    assert.equal((await me(session)).plan, "free");

    customers.set(session.user.id, { subscriptions: [rcSubscription({})] });
    assert.equal((await webhook(purchase)).status, 200);
    assert.equal((await me(session)).plan, "pro");
  });

  it("updates both accounts when purchases move from one to the other", async () => {
    const from = await signIn("fay");
    const to = await signIn("gus");
    customers.set(from.user.id, { subscriptions: [rcSubscription({})] });
    assert.equal((await refresh(from)).json.user.plan, "pro");

    // RevenueCat has moved the subscription.
    customers.set(from.user.id, { subscriptions: [] });
    customers.set(to.user.id, { subscriptions: [rcSubscription({})] });
    const transfer = event({ type: "TRANSFER", transferred_from: [from.user.id], transferred_to: [to.user.id, "$RCAnonymousID:abc"] });
    assert.equal((await webhook(transfer)).status, 200);
    assert.equal((await me(from)).plan, "free");
    assert.equal((await me(to)).plan, "pro");
  });

  it("accepts events about people it doesn't know, test events, and large events", async () => {
    assert.equal((await webhook(event({ app_user_id: randomUUID() }))).status, 200);
    assert.equal((await webhook(event({ app_user_id: "$RCAnonymousID:0123456789abcdef" }))).status, 200);
    assert.equal((await webhook(event({ type: "TEST" }))).status, 200);
    assert.equal(seen.length, 0, "none of these is a fini account, so RevenueCat isn't asked");

    const session = await signIn("hal");
    customers.set(session.user.id, { subscriptions: [rcSubscription({})] });
    const large = event({ app_user_id: session.user.id, subscriber_attributes: { note: { value: "x".repeat(60_000) } } });
    assert.equal((await webhook(large)).status, 200);
    assert.equal((await me(session)).plan, "pro");
  });

  // ----- A period that has run out -----

  it("checks again by itself once a paid period has ended, and allows a late renewal some grace", async () => {
    const session = await signIn("ivy");
    // A new expiry also clears the last automatic check, as if minutes had passed.
    const setExpiry = (at: number) =>
      db.query("update users set plan = 'pro', plan_expires_at = $2, plan_rechecked_at = null where id = $1", [
        session.user.id,
        new Date(at),
      ]);

    // Ended an hour ago, and RevenueCat shows the renewal.
    await setExpiry(Date.now() - 60 * 60 * 1000);
    const renewedUntil = Date.now() + 30 * DAY;
    customers.set(session.user.id, { subscriptions: [rcSubscription({ endsAt: renewedUntil })] });
    const renewed = await me(session);
    assert.equal(renewed.plan, "pro");
    assert.equal(renewed.planExpiresAt, new Date(renewedUntil).toISOString());

    // Not yet ended: no need to ask.
    seen.length = 0;
    await me(session);
    assert.equal(seen.length, 0);

    // Ended an hour ago and RevenueCat is down: still pro for now.
    await setExpiry(Date.now() - 60 * 60 * 1000);
    customers.set(session.user.id, { status: 503 });
    assert.equal((await me(session)).plan, "pro");
    assert.equal(reads(session.user.id), 1);

    // Asked again at once: the failed check counts, so RevenueCat is left
    // alone for a few minutes instead of being asked on every request.
    assert.equal((await me(session)).plan, "pro");
    assert.equal(reads(session.user.id), 1);

    // Ended longer ago than the grace allows, and still no word: free.
    const endedAt = Date.now() - PLAN_GRACE_MS - 60 * 1000;
    await setExpiry(endedAt);
    assert.equal((await me(session)).plan, "free");

    // RevenueCat is back and says it lapsed: recorded as free, with the end
    // of the paid period as the day Pro ended.
    await db.query("update users set plan_rechecked_at = null where id = $1", [session.user.id]);
    customers.set(session.user.id, { subscriptions: [] });
    assert.equal((await me(session)).plan, "free");
    const stored = await db.query<{ plan: string; plan_ended_at: Date | null }>(
      "select plan, plan_ended_at from users where id = $1",
      [session.user.id],
    );
    assert.equal(stored.rows[0]!.plan, "free");
    assert.equal(stored.rows[0]!.plan_ended_at?.getTime(), endedAt);

    // Subscribing again clears it.
    customers.set(session.user.id, { subscriptions: [rcSubscription({ endsAt: Date.now() + 30 * DAY })] });
    assert.equal((await refresh(session)).json.user.plan, "pro");
    const back = await db.query("select plan_ended_at from users where id = $1", [session.user.id]);
    assert.equal(back.rows[0].plan_ended_at, null);
  });

  it("never holds back the app's own plan check", async () => {
    const session = await signIn("jay");
    await db.query(
      "update users set plan = 'pro', plan_expires_at = $2, plan_rechecked_at = now() where id = $1",
      [session.user.id, new Date(Date.now() - 60 * 60 * 1000)],
    );
    customers.set(session.user.id, { subscriptions: [rcSubscription({ endsAt: Date.now() + 30 * DAY })] });
    assert.equal((await refresh(session)).status, 200);
    assert.equal(reads(session.user.id), 1);
  });
});
