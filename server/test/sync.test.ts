import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { after, before, beforeEach, describe, it } from "node:test";
import { createFakeIssuer, type FakeIssuer } from "../dev/fake-identity.js";
import { createApp } from "../src/app.js";
import type { Billing } from "../src/billing/plan.js";
import { RevenueCatError, type Subscription } from "../src/billing/revenuecat.js";
import { loadEnvFiles, readConfig } from "../src/config.js";
import { createPool, type Db } from "../src/db.js";
import { RETENTION_MS, runRetention, stripDeletedEntries } from "../src/retention.js";
import { clampStamps, deviceWins, MAX_CLOCK_LEAD_MS, type Stamps } from "../src/sync/merge.js";

// fini Pro sync, over HTTP against the real database. Plans come from an
// in-memory stand-in for RevenueCat. Every account this makes has a subject
// starting with this run's ID and is removed at the end, along with its
// sync records.

loadEnvFiles();
const hasDatabase = Boolean(process.env.DATABASE_URL);

const RUN = `test-${randomUUID()}`;
const DAY = 24 * 60 * 60 * 1000;

/** The merge cases shared with the app's tests. */
interface MergeCase {
  name: string;
  server: Stamps | null;
  device: Stamps;
  winner: "device" | "server";
}
const MERGE_CASES: MergeCase[] = JSON.parse(
  readFileSync(
    new URL("../../main-app/Packages/FiniCore/Tests/FiniCoreTests/Fixtures/sync-merge-cases.json", import.meta.url),
    "utf8",
  ),
).cases;

interface Change {
  collection: string;
  id: string;
  updatedAt: number;
  deletedAt: number | null;
  data: Record<string, unknown>;
}

describe("the sync merge rule", () => {
  it("has the shared cases to run", () => {
    assert.ok(MERGE_CASES.length >= 8);
  });

  for (const testCase of MERGE_CASES) {
    it(testCase.name, () => {
      assert.equal(deviceWins(testCase.server, testCase.device) ? "device" : "server", testCase.winner);
    });
  }

  it("pulls stamps from the future back to five minutes ahead", () => {
    const now = 1_800_000_000_000;
    const far = now + 365 * DAY;
    const clamped = clampStamps({ collection: "entry", id: "x", updatedAt: far, deletedAt: far, data: {} }, now);
    assert.equal(clamped.updatedAt, now + MAX_CLOCK_LEAD_MS);
    assert.equal(clamped.deletedAt, now + MAX_CLOCK_LEAD_MS);
    const fine = clampStamps({ collection: "entry", id: "x", updatedAt: now - 1, deletedAt: null, data: {} }, now);
    assert.equal(fine.updatedAt, now - 1);
    assert.equal(fine.deletedAt, null);
  });
});

describe("sync API", { skip: hasDatabase ? false : "DATABASE_URL is not set" }, () => {
  let db: Db;
  let issuer: FakeIssuer;
  const servers: Server[] = [];
  let base: string;
  let smallBase: string;

  /** What the stand-in for RevenueCat answers: subscriptions, or "down". */
  const plans = new Map<string, Subscription[] | "down">();
  const billing: Billing = {
    reader: {
      async subscriptions(customerId) {
        const answer = plans.get(customerId) ?? [];
        if (answer === "down") throw new RevenueCatError("stand-in is down", 503);
        return answer;
      },
    },
    policy: { entitlement: "fini_pro", allowSandbox: true, allowTestStore: false },
  };
  const pro = (endsAt: number | null = Date.now() + 30 * DAY): Subscription[] => [
    {
      givesAccess: true,
      store: "app_store",
      environment: "production",
      periodEndsAt: endsAt === null ? null : new Date(endsAt),
      productId: "pro_monthly",
      entitlements: ["fini_pro"],
    },
  ];

  async function listen(server: Server): Promise<string> {
    servers.push(server);
    server.listen(0, "127.0.0.1");
    await new Promise<void>((resolve) => server.once("listening", resolve));
    return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  }

  async function call(method: string, url: string, options: { body?: unknown; raw?: string; token?: string } = {}) {
    const response = await fetch(url, {
      method,
      headers: {
        ...(options.body !== undefined || options.raw !== undefined ? { "content-type": "application/json" } : {}),
        ...(options.token ? { authorization: `Bearer ${options.token}` } : {}),
      },
      ...(options.body !== undefined ? { body: JSON.stringify(options.body) } : {}),
      ...(options.raw !== undefined ? { body: options.raw } : {}),
    });
    const text = await response.text();
    return { status: response.status, json: text ? JSON.parse(text) : null };
  }

  interface Account {
    id: string;
    token: string;
  }

  async function signIn(person: string): Promise<Account> {
    const identityToken = await issuer.mint("apple", { subject: `${RUN}-${person}`, audience: "app.fini.test" });
    const reply = await call("POST", `${base}/v1/auth/apple`, { body: { identityToken } });
    assert.equal(reply.status, 200, JSON.stringify(reply.json));
    return { id: reply.json.user.id, token: reply.json.accessToken };
  }

  /** Signs in and makes the account Pro through the real plan check. */
  async function proAccount(person: string): Promise<Account> {
    const account = await signIn(person);
    plans.set(account.id, pro());
    const reply = await call("POST", `${base}/v1/me/plan/refresh`, { token: account.token });
    assert.equal(reply.json.user.plan, "pro");
    return account;
  }

  const push = (account: Account, changes: unknown[], schema = 1, at = base) =>
    call("POST", `${at}/v1/sync/changes`, { token: account.token, body: { schema, changes } });

  const pull = (account: Account, after = 0, limit = 1000, schema = 1) =>
    call("GET", `${base}/v1/sync/changes?after=${after}&limit=${limit}&schema=${schema}`, { token: account.token });

  /** Everything the account holds, following every page. */
  async function pullAll(account: Account, pageSize = 1000): Promise<{ changes: Change[]; cursor: number }> {
    const changes: Change[] = [];
    let cursor = 0;
    for (;;) {
      const reply = await pull(account, cursor, pageSize);
      assert.equal(reply.status, 200, JSON.stringify(reply.json));
      changes.push(...reply.json.changes);
      cursor = reply.json.cursor;
      if (!reply.json.more) return { changes, cursor };
    }
  }

  const entry = (fields: Partial<Change> = {}): Change => ({
    collection: "entry",
    id: randomUUID(),
    updatedAt: 1_000,
    deletedAt: null,
    data: { title: "Lunch", amountMinor: 45000, dayKey: 20261201 },
    ...fields,
  });

  before(async () => {
    const config = readConfig({
      ...process.env,
      NODE_ENV: "test",
      JWT_SECRET: "test-only-secret-that-is-long-enough-123456",
      APPLE_AUDIENCES: "app.fini.test",
      GOOGLE_AUDIENCES: "",
      REVENUECAT_SECRET_KEY: "",
      REVENUECAT_PROJECT_ID: "",
    });
    db = createPool(config.databaseUrl);
    issuer = await createFakeIssuer();
    const shared = {
      config,
      db,
      keys: issuer.keys,
      billing,
      authRequestsPerMinute: 0,
      planChecksPerMinute: 0,
      syncRequestsPerMinute: 0,
      log: () => undefined,
    };
    base = await listen(createServer(createApp(shared)));
    smallBase = await listen(createServer(createApp({ ...shared, syncRecordLimit: 5 })));
  });

  beforeEach(() => {
    plans.clear();
  });

  after(async () => {
    await db.query("delete from users where id in (select user_id from identities where subject like $1)", [`${RUN}-%`]);
    const { rows } = await db.query<{ users: string; records: string; accounts: string }>(
      `select (select count(*) from identities where subject like $1) as users,
              (select count(*) from sync_records r left join users u on u.id = r.user_id where u.id is null) as records,
              (select count(*) from sync_accounts a left join users u on u.id = a.user_id where u.id is null) as accounts`,
      [`${RUN}-%`],
    );
    for (const server of servers) await new Promise<void>((resolve) => server.close(() => resolve()));
    await db.end();
    assert.deepEqual(rows[0], { users: "0", records: "0", accounts: "0" }, "test rows were left in the database");
  });

  // ----- Who may sync -----

  it("turns away a request without a session", async () => {
    const reply = await call("GET", `${base}/v1/sync/changes`);
    assert.equal(reply.status, 401);
  });

  it("turns away a free account with pro_required, both ways", async () => {
    const account = await signIn("free");
    const read = await pull(account);
    assert.equal(read.status, 403);
    assert.equal(read.json.error.code, "pro_required");
    const write = await push(account, [entry()]);
    assert.equal(write.status, 403);
    assert.equal(write.json.error.code, "pro_required");
  });

  it("lets an account through inside its 3-day grace, and not after", async () => {
    const account = await signIn("grace");
    // Pro, with a paid period that ended a day ago and RevenueCat out of reach.
    plans.set(account.id, pro(Date.now() - DAY));
    assert.equal((await call("POST", `${base}/v1/me/plan/refresh`, { token: account.token })).json.user.plan, "pro");
    plans.set(account.id, "down");
    assert.equal((await pull(account)).status, 200);

    // Four days ago: past the grace, still unreachable.
    await db.query("update users set plan_expires_at = now() - interval '4 days' where id = $1", [account.id]);
    const late = await pull(account);
    assert.equal(late.status, 403);
    assert.equal(late.json.error.code, "pro_required");
  });

  it("follows a lapsed plan that RevenueCat says was renewed", async () => {
    const account = await signIn("renewed");
    plans.set(account.id, pro(Date.now() - 5 * DAY));
    await call("POST", `${base}/v1/me/plan/refresh`, { token: account.token });
    assert.equal((await pull(account)).status, 403, "lapsed and not renewed");
    plans.set(account.id, pro(Date.now() + 30 * DAY));
    assert.equal((await pull(account)).status, 403, "asked a moment ago, so RevenueCat is left alone for a few minutes");
    await db.query("update users set plan_rechecked_at = now() - interval '6 minutes' where id = $1", [account.id]);
    assert.equal((await pull(account)).status, 200, "the Pro check asked RevenueCat again and found the renewal");
  });

  // ----- The merge rule over HTTP -----

  for (const testCase of MERGE_CASES) {
    it(`merges over HTTP: ${testCase.name}`, async () => {
      const account = await proAccount(`merge-${MERGE_CASES.indexOf(testCase)}`);
      const id = randomUUID();
      const serverCopy = testCase.server && entry({ id, ...testCase.server, data: { from: "server" } });
      const deviceCopy = entry({ id, ...testCase.device, data: { from: "device" } });

      if (serverCopy) {
        const first = await push(account, [serverCopy]);
        assert.deepEqual(first.json, { conflicts: [] });
      }
      const reply = await push(account, [deviceCopy]);
      assert.equal(reply.status, 200);

      const kept = (await pullAll(account)).changes;
      assert.equal(kept.length, 1);
      if (testCase.winner === "device") {
        assert.deepEqual(reply.json.conflicts, []);
        assert.deepEqual(kept[0], deviceCopy);
      } else {
        assert.deepEqual(reply.json.conflicts, [serverCopy], "the server sends its copy back");
        assert.deepEqual(kept[0], serverCopy);
      }
    });
  }

  // ----- The change feed -----

  it("numbers changes with no gaps or repeats under concurrent pushes, and a reader never misses one", async () => {
    const account = await proAccount("race");
    const sent = new Set<string>();
    const seen = new Set<string>();
    let cursor = 0;
    let pushing = true;

    // A reader paging through in small steps the whole time.
    const reader = (async () => {
      while (pushing) {
        const reply = await pull(account, cursor, 7);
        for (const change of reply.json.changes as Change[]) seen.add(change.id);
        cursor = reply.json.cursor;
      }
    })();

    for (let round = 0; round < 3; round += 1) {
      await Promise.all(
        Array.from({ length: 8 }, async () => {
          const batch = Array.from({ length: 15 }, () => entry());
          for (const change of batch) sent.add(change.id);
          const reply = await push(account, batch);
          assert.equal(reply.status, 200, JSON.stringify(reply.json));
        }),
      );
    }
    pushing = false;
    await reader;
    // Catch up on whatever came after the reader's last page.
    for (;;) {
      const reply = await pull(account, cursor, 7);
      for (const change of reply.json.changes as Change[]) seen.add(change.id);
      cursor = reply.json.cursor;
      if (!reply.json.more) break;
    }
    assert.deepEqual([...seen].sort(), [...sent].sort(), "the reader saw every record");

    const { rows } = await db.query<{ seq: string }>("select seq from sync_records where user_id = $1 order by seq", [account.id]);
    const numbers = rows.map((row) => Number(row.seq));
    assert.deepEqual(
      numbers,
      Array.from({ length: sent.size }, (_, index) => index + 1),
      "numbers run 1, 2, 3... with nothing skipped or repeated",
    );
    assert.equal(cursor, sent.size);
  });

  it("pages with a cursor, and shows a changed record once, in its latest form", async () => {
    const account = await proAccount("paging");
    const first = [entry(), entry(), entry()];
    await push(account, first);

    const page = await pull(account, 0, 2);
    assert.equal(page.json.changes.length, 2);
    assert.equal(page.json.more, true);
    assert.equal(page.json.cursor, 2);
    const rest = await pull(account, 2, 2);
    assert.equal(rest.json.changes.length, 1);
    assert.equal(rest.json.more, false);
    assert.equal(rest.json.cursor, 3);

    const edited = { ...first[0]!, updatedAt: 2_000, data: { title: "Dinner" } };
    await push(account, [edited]);
    const since = await pull(account, 3);
    assert.deepEqual(since.json.changes, [edited]);
    assert.equal(since.json.cursor, 4);
    assert.equal((await pullAll(account)).changes.length, 3, "still three records");

    const nothing = await pull(account, 4);
    assert.deepEqual(nothing.json, { changes: [], cursor: 4, more: false, epoch: 1 });
  });

  it("changes nothing when the same batch is sent twice", async () => {
    const account = await proAccount("twice");
    const batch = [entry(), entry({ collection: "card", data: { name: "Gold", b: 1, a: 2 } }), entry({ deletedAt: 1_000 })];
    assert.deepEqual((await push(account, batch)).json, { conflicts: [] });
    const before = await pullAll(account);

    // Key order in `data` doesn't make a copy different.
    const again = batch.map((change) => ({ ...change, data: Object.fromEntries(Object.entries(change.data).reverse()) }));
    assert.deepEqual((await push(account, again)).json, { conflicts: [] });
    const later = await pullAll(account);
    assert.equal(later.cursor, before.cursor, "nothing took a new number");
    assert.deepEqual(later.changes, before.changes);
  });

  it("keeps a deleted record's data in full", async () => {
    const account = await proAccount("deleted");
    const card = entry({ collection: "card", data: { name: "Old card", last4: "4242" } });
    await push(account, [card]);
    await push(account, [{ ...card, updatedAt: 2_000, deletedAt: 2_000 }]);
    const [kept] = (await pullAll(account)).changes;
    assert.equal(kept!.deletedAt, 2_000);
    assert.deepEqual(kept!.data, { name: "Old card", last4: "4242" });
  });

  it("stores UUIDs in lower case and limits stamps from the future", async () => {
    const account = await proAccount("cases");
    const id = randomUUID();
    const future = Date.now() + 365 * DAY;
    await push(account, [entry({ id: id.toUpperCase(), updatedAt: future })]);
    const [kept] = (await pullAll(account)).changes;
    assert.equal(kept!.id, id);
    assert.ok(kept!.updatedAt <= Date.now() + MAX_CLOCK_LEAD_MS, "a stamp a year ahead is pulled back");
  });

  // ----- Accounts are kept apart -----

  it("never shows or changes one account's records for another", async () => {
    const ana = await proAccount("ana");
    const ben = await proAccount("ben");
    const record = entry({ data: { owner: "ana" } });
    await push(ana, [record]);

    assert.deepEqual((await pullAll(ben)).changes, []);
    // Ben sending the same ID makes his own record; Ana's stays as it was.
    await push(ben, [{ ...record, updatedAt: 9_000, data: { owner: "ben" } }]);
    assert.deepEqual((await pullAll(ana)).changes, [record]);
    assert.equal((await pullAll(ben)).changes[0]!.data.owner, "ben");
  });

  it("removes every sync row when the account is deleted", async () => {
    const account = await proAccount("leaving");
    await push(account, [entry(), entry()]);
    assert.equal((await call("DELETE", `${base}/v1/me`, { token: account.token })).status, 204);
    const { rows } = await db.query<{ records: string; accounts: string }>(
      `select (select count(*) from sync_records where user_id = $1) as records,
              (select count(*) from sync_accounts where user_id = $1) as accounts`,
      [account.id],
    );
    assert.deepEqual(rows[0], { records: "0", accounts: "0" });
  });

  // ----- Limits -----

  it("accepts a 300 kB batch and refuses one over 1 MB", async () => {
    const account = await proAccount("big");
    const filler = "x".repeat(1_000);
    const big = Array.from({ length: 300 }, () => entry({ data: { note: filler } }));
    const bytes = Buffer.byteLength(JSON.stringify({ schema: 1, changes: big }));
    assert.ok(bytes > 300_000, `the batch is ${bytes} bytes`);
    const accepted = await push(account, big);
    assert.equal(accepted.status, 200, JSON.stringify(accepted.json));
    assert.equal((await pullAll(account)).changes.length, 300);

    const huge = Array.from({ length: 450 }, () => entry({ data: { note: "y".repeat(2_500) } }));
    const refused = await push(account, huge);
    assert.equal(refused.status, 413);
    assert.equal((await pullAll(account)).changes.length, 300, "nothing from the refused batch was stored");
  });

  it("refuses a whole batch when one change is malformed, and stores nothing", async () => {
    const account = await proAccount("malformed");
    const bad: unknown[][] = [
      [entry(), { ...entry(), collection: "wallet" }],
      [entry(), { ...entry(), id: "not-a-uuid" }],
      [entry(), { ...entry(), updatedAt: -1 }],
      [entry(), { ...entry(), updatedAt: 1.5 }],
      [entry(), { ...entry(), data: "text" }],
      [entry(), { ...entry(), data: { note: "z".repeat(17 * 1024) } }],
      Array.from({ length: 501 }, () => entry({ data: {} })),
    ];
    for (const batch of bad) {
      const reply = await push(account, batch);
      assert.equal(reply.status, 400, JSON.stringify(reply.json));
      assert.equal(reply.json.error.code, "bad_request");
    }
    assert.equal((await call("POST", `${base}/v1/sync/changes`, { token: account.token, raw: "{nope" })).status, 400);
    assert.deepEqual((await pullAll(account)).changes, []);
  });

  it("refuses new records past the account's limit, but still takes edits", async () => {
    const account = await proAccount("full");
    const five = Array.from({ length: 5 }, () => entry());
    assert.equal((await push(account, five, 1, smallBase)).status, 200);
    const over = await push(account, [entry()], 1, smallBase);
    assert.equal(over.status, 403);
    assert.equal(over.json.error.code, "record_limit");
    const edit = await push(account, [{ ...five[0]!, updatedAt: 5_000 }], 1, smallBase);
    assert.equal(edit.status, 200);
  });

  it("turns away an app older than the account's record format", async () => {
    const account = await proAccount("versions");
    assert.equal((await push(account, [entry()], 2)).status, 200, "a newer app raises the account's version");
    const old = await push(account, [entry()], 1);
    assert.equal(old.status, 409);
    assert.equal(old.json.error.code, "upgrade_required");
    const oldRead = await pull(account, 0, 10, 1);
    assert.equal(oldRead.status, 409);
    assert.equal((await pull(account, 0, 10, 2)).status, 200);
  });

  // ----- How long things are kept -----

  const retention = (userIds: string[], withBilling: Billing | undefined = billing) =>
    runRetention(
      { db, billing: withBilling, apple: undefined, secret: new Uint8Array(32), log: () => undefined },
      { userIds },
    );
  const recordCount = async (account: Account) =>
    Number((await db.query<{ count: string }>("select count(*) from sync_records where user_id = $1", [account.id])).rows[0]!.count);
  const counter = async (account: Account) =>
    (await db.query<{ seq: string; epoch: number }>("select seq, epoch from sync_accounts where user_id = $1", [account.id])).rows[0]!;
  const monthAgo = (extraDays = 1) => new Date(Date.now() - RETENTION_MS - extraDays * DAY);

  it("deletes a synced copy a month after Pro ends, and tells devices to send everything again", async () => {
    const account = await proAccount("keep-a");
    assert.equal((await push(account, [entry(), entry()])).status, 200);
    const before = await pull(account);
    assert.equal(before.json.epoch, 1);

    // Pro ends, and a month and a day go by.
    plans.set(account.id, []);
    assert.equal((await call("POST", `${base}/v1/me/plan/refresh`, { token: account.token })).json.user.plan, "free");
    await db.query("update users set plan_ended_at = $2 where id = $1", [account.id, monthAgo()]);

    const result = await retention([account.id]);
    assert.equal(result.wipedAccounts, 1);
    assert.equal(await recordCount(account), 0);
    const after = await counter(account);
    assert.equal(after.epoch, 2);
    assert.equal(Number(after.seq), before.json.cursor, "the counter carries on");

    // Subscribing again: the new epoch tells the device to send everything,
    // and what it sends takes numbers after the old ones.
    plans.set(account.id, pro());
    await call("POST", `${base}/v1/me/plan/refresh`, { token: account.token });
    const again = await pull(account, before.json.cursor);
    assert.equal(again.json.epoch, 2);
    assert.deepEqual(again.json.changes, []);
    await push(account, [entry()]);
    const fresh = await pullAll(account);
    assert.equal(fresh.changes.length, 1);
    assert.ok(fresh.cursor > before.json.cursor);

    // Running again changes nothing.
    assert.equal((await retention([account.id])).wipedAccounts, 0);
  });

  it("keeps a synced copy within the month, after a renewal, or when the plan can't be confirmed", async () => {
    const within = await proAccount("keep-b");
    await push(within, [entry()]);
    plans.set(within.id, []);
    await call("POST", `${base}/v1/me/plan/refresh`, { token: within.token });
    await db.query("update users set plan_ended_at = $2 where id = $1", [within.id, new Date(Date.now() - 10 * DAY)]);

    // Recorded as Pro, but the period ended long ago with no word since.
    const quiet = await proAccount("keep-c");
    await push(quiet, [entry()]);
    await db.query("update users set plan = 'pro', plan_expires_at = $2 where id = $1", [quiet.id, monthAgo(10)]);

    // RevenueCat can't be read: kept.
    plans.set(quiet.id, "down");
    let result = await retention([within.id, quiet.id]);
    assert.equal(result.wipedAccounts, 0);
    assert.equal(result.skippedAccounts, 1);

    // No RevenueCat to ask at all: never deleted on a guess, whatever the
    // plan recorded says.
    result = await retention([quiet.id], undefined);
    assert.equal(result.wipedAccounts, 0);
    assert.equal(result.skippedAccounts, 1);
    const lapsed = await proAccount("keep-f");
    await push(lapsed, [entry()]);
    await db.query("update users set plan = 'free', plan_ended_at = $2 where id = $1", [lapsed.id, monthAgo()]);
    result = await retention([lapsed.id], undefined);
    assert.equal(result.wipedAccounts, 0);
    assert.equal(await recordCount(lapsed), 1);

    // RevenueCat shows the renewal that never reached the server: kept, and Pro.
    plans.set(quiet.id, pro());
    result = await retention([within.id, quiet.id]);
    assert.equal(result.wipedAccounts, 0);
    assert.equal(await recordCount(within), 1);
    assert.equal(await recordCount(quiet), 1);
    const stored = await db.query("select plan from users where id = $1", [quiet.id]);
    assert.equal(stored.rows[0].plan, "pro");
  });

  it("clears what deleted entries said after a month, and leaves everything else whole", async () => {
    const account = await proAccount("keep-d");
    const old = monthAgo().getTime();
    const recent = Date.now() - DAY;
    const gone = entry({ updatedAt: old, deletedAt: old });
    const lately = entry({ updatedAt: recent, deletedAt: recent });
    const live = entry({ updatedAt: old });
    const card = { collection: "card", id: randomUUID(), updatedAt: old, deletedAt: old, data: { name: "Old card" } };
    assert.equal((await push(account, [gone, lately, live, card])).status, 200);

    assert.equal(await stripDeletedEntries(db, { userIds: [account.id] }), 1);
    const { changes } = await pullAll(account);
    const byId = new Map(changes.map((change) => [change.id, change]));
    assert.deepEqual(byId.get(gone.id), { ...gone, data: {} }, "the stamps stay; what it said goes");
    assert.deepEqual(byId.get(lately.id)?.data, lately.data);
    assert.deepEqual(byId.get(live.id)?.data, live.data);
    assert.deepEqual(byId.get(card.id)?.data, card.data, "entries may still point at a deleted card");

    // A device that never heard of the delete sends its live copy: the delete
    // stands, and the device gets the cleared copy back.
    const stale = await push(account, [{ ...gone, updatedAt: Date.now(), deletedAt: null }]);
    assert.deepEqual(stale.json.conflicts, [{ ...gone, data: {} }]);

    // Clearing again finds nothing more to clear.
    assert.equal(await stripDeletedEntries(db, { userIds: [account.id] }), 0);
  });

  it("forgets sessions that ended a month ago", async () => {
    const account = await signIn("keep-e");
    const second = await signIn("keep-e");
    await db.query("update sessions set revoked_at = $2 where user_id = $1", [account.id, monthAgo()]);
    const result = await retention([account.id]);
    assert.equal(result.forgottenSessions, 2);
    assert.equal((await call("GET", `${base}/v1/me`, { token: second.token })).status, 401);
  });
});
