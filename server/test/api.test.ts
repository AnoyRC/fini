import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import type { Server } from "node:http";
import type { AddressInfo } from "node:net";
import { after, before, describe, it } from "node:test";
import { createFakeIssuer, type FakeIssuer } from "../dev/fake-identity.js";
import { type AppleTokens, openToken, revokeQueued } from "../src/auth/apple.js";
import { createApp } from "../src/app.js";
import { loadEnvFiles, readConfig } from "../src/config.js";
import { createPool, type Db } from "../src/db.js";

// The whole sign-in flow over HTTP against the real database, with identity
// tokens from the fake issuer. Every account it makes has a subject starting
// with this run's ID and is removed at the end.

loadEnvFiles();
const hasDatabase = Boolean(process.env.DATABASE_URL);

const RUN = `test-${randomUUID()}`;
// Its own audience, so the Apple revocation rows these tests make are theirs alone.
const APPLE_AUDIENCE = `app.fini.test.${RUN}`;
const SECRET = "test-only-secret-that-is-long-enough-123456";

/**
 * Stands in for Apple's token service. A code is "code:<subject>", and
 * swaps for a token naming that person.
 */
const appleState = {
  revoked: [] as { token: string; clientId: string }[],
  exchangeFails: false,
  revokeFails: false,
};
const apple: AppleTokens & typeof appleState = Object.assign(appleState, {
  async exchangeCode(code: string, clientId: string) {
    if (appleState.exchangeFails) throw new Error("Apple is down");
    return { refreshToken: `apple-refresh-${code}-${clientId}`, subject: code.replace(/^code:/, "") };
  },
  async revoke(token: string, clientId: string) {
    if (appleState.revokeFails) throw new Error("Apple is down");
    appleState.revoked.push({ token, clientId });
  },
});
const GOOGLE_AUDIENCE = "test.fini.google-client";

interface Session {
  accessToken: string;
  accessTokenExpiresIn: number;
  refreshToken: string;
  user: { id: string; displayName: string; email: string | null; plan: string; providers: string[] };
}

describe("accounts API", { skip: hasDatabase ? false : "DATABASE_URL is not set" }, () => {
  let db: Db;
  let server: Server;
  let base: string;
  let issuer: FakeIssuer;

  async function call(method: string, path: string, options: { body?: unknown; token?: string } = {}) {
    const response = await fetch(base + path, {
      method,
      headers: {
        ...(options.body !== undefined ? { "content-type": "application/json" } : {}),
        ...(options.token ? { authorization: `Bearer ${options.token}` } : {}),
      },
      ...(options.body !== undefined ? { body: JSON.stringify(options.body) } : {}),
    });
    const text = await response.text();
    return { status: response.status, json: text ? JSON.parse(text) : null };
  }

  async function signIn(provider: "apple" | "google", person: string, extra: Record<string, unknown> = {}) {
    const identityToken = await issuer.mint(provider, {
      subject: `${RUN}-${person}`,
      audience: provider === "apple" ? APPLE_AUDIENCE : GOOGLE_AUDIENCE,
      email: `${person}@example.com`,
    });
    const reply = await call("POST", `/v1/auth/${provider}`, { body: { identityToken, ...extra } });
    assert.equal(reply.status, 200, JSON.stringify(reply.json));
    return reply.json as Session;
  }

  const countRows = async () => {
    const { rows } = await db.query<{ users: string; identities: string; sessions: string }>(
      `select count(distinct u.id)  as users,
              count(distinct i.id)  as identities,
              count(distinct s.id)  as sessions
         from identities i
         join users u on u.id = i.user_id
         left join sessions s on s.user_id = u.id
        where i.subject like $1`,
      [`${RUN}-%`],
    );
    return { users: Number(rows[0]!.users), identities: Number(rows[0]!.identities), sessions: Number(rows[0]!.sessions) };
  };

  before(async () => {
    const config = readConfig({
      ...process.env,
      NODE_ENV: "test",
      JWT_SECRET: SECRET,
      APPLE_AUDIENCES: APPLE_AUDIENCE,
      GOOGLE_AUDIENCES: GOOGLE_AUDIENCE,
    });
    db = createPool(config.databaseUrl);
    issuer = await createFakeIssuer();
    const app = createApp({ config, db, keys: issuer.keys, authRequestsPerMinute: 0, apple, log: () => undefined });
    server = app.listen(0, "127.0.0.1");
    await new Promise<void>((resolve) => server.once("listening", resolve));
    base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  });

  after(async () => {
    // Remove anything a failed test left behind, then prove nothing remains.
    await db.query("delete from users where id in (select user_id from identities where subject like $1)", [`${RUN}-%`]);
    await db.query("delete from apple_revocations where client_id = $1", [APPLE_AUDIENCE]);
    const left = await countRows();
    await new Promise<void>((resolve) => server.close(() => resolve()));
    await db.end();
    assert.deepEqual(left, { users: 0, identities: 0, sessions: 0 }, "test accounts were left in the database");
  });

  it("reports health with the database reachable", async () => {
    const reply = await call("GET", "/health");
    assert.equal(reply.status, 200);
    assert.equal(reply.json.ok, true);
    assert.equal(reply.json.database, true);
  });

  it("answers unknown addresses and bad input with JSON errors", async () => {
    assert.equal((await call("GET", "/nope")).json.error.code, "not_found");
    const empty = await call("POST", "/v1/auth/apple", { body: {} });
    assert.equal(empty.status, 400);
    assert.equal(empty.json.error.code, "bad_request");
  });

  it("refuses a sign-in whose token doesn't verify", async () => {
    const reply = await call("POST", "/v1/auth/apple", { body: { identityToken: "junk" } });
    assert.equal(reply.status, 401);
    assert.equal(reply.json.error.code, "invalid_identity_token");
  });

  it("creates an account on first sign-in and returns the same one after", async () => {
    const first = await signIn("apple", "ana", { name: "Ana", device: { name: "Ana's iPhone", platform: "ios" } });
    assert.equal(first.user.displayName, "Ana");
    assert.equal(first.user.email, "ana@example.com");
    assert.equal(first.user.plan, "free");
    assert.deepEqual(first.user.providers, ["apple"]);
    assert.ok(first.accessTokenExpiresIn > 0);

    const again = await signIn("apple", "ana");
    assert.equal(again.user.id, first.user.id);
    assert.equal(again.user.displayName, "Ana", "the name from the first sign-in is kept");
    assert.notEqual(again.refreshToken, first.refreshToken);

    const me = await call("GET", "/v1/me", { token: first.accessToken });
    assert.equal(me.status, 200);
    assert.equal(me.json.user.id, first.user.id);
  });

  it("requires an access token for the profile", async () => {
    assert.equal((await call("GET", "/v1/me")).json.error.code, "missing_access_token");
    assert.equal((await call("GET", "/v1/me", { token: "junk" })).json.error.code, "invalid_access_token");
  });

  it("never lets a client choose its own plan", async () => {
    const session = await signIn("apple", "bo", { plan: "pro", user: { plan: "pro" } });
    assert.equal(session.user.plan, "free");
    assert.equal((await call("PATCH", "/v1/me", { token: session.accessToken, body: { plan: "pro" } })).status, 404);
    assert.equal((await call("GET", "/v1/me", { token: session.accessToken })).json.user.plan, "free");
  });

  it("keeps Apple and Google accounts apart, even with the same email", async () => {
    const apple = await signIn("apple", "cy");
    const google = await signIn("google", "cy");
    assert.equal(apple.user.email, google.user.email);
    assert.notEqual(apple.user.id, google.user.id);
    assert.deepEqual(google.user.providers, ["google"]);
  });

  const swap = (refreshToken: string) => call("POST", "/v1/auth/refresh", { body: { refreshToken } });

  it("rotates refresh tokens, and refuses an earlier one once its replacement has been used", async () => {
    const start = await signIn("apple", "dee");
    const refreshed = await swap(start.refreshToken);
    assert.equal(refreshed.status, 200);
    const next = refreshed.json as Session;
    assert.notEqual(next.refreshToken, start.refreshToken);
    assert.equal(next.user.id, start.user.id);
    assert.equal((await call("GET", "/v1/me", { token: next.accessToken })).status, 200);

    const third = (await swap(next.refreshToken)).json as Session;
    const replay = await swap(start.refreshToken);
    assert.equal(replay.status, 401);
    assert.equal(replay.json.error.code, "invalid_refresh_token");
    // The device holding the newest token carries on.
    assert.equal((await swap(third.refreshToken)).status, 200);
  });

  it("lets a device whose swap reply was lost use its earlier token again", async () => {
    const start = await signIn("apple", "dan");
    // This reply "never arrives": the device still holds the starting token.
    assert.equal((await swap(start.refreshToken)).status, 200);

    const again = await swap(start.refreshToken);
    assert.equal(again.status, 200, JSON.stringify(again.json));
    const resumed = again.json as Session;
    assert.equal(resumed.user.id, start.user.id);
    assert.equal((await call("GET", "/v1/me", { token: resumed.accessToken })).status, 200);
    assert.equal((await swap(resumed.refreshToken)).status, 200);
  });

  it("ends the session when a set-aside token comes back, since two devices hold copies", async () => {
    const start = await signIn("apple", "dot");
    const lost = (await swap(start.refreshToken)).json as Session;
    const resumed = (await swap(start.refreshToken)).json as Session;

    // The reply that "never arrived" turns up after all, in other hands.
    const stolen = await swap(lost.refreshToken);
    assert.equal(stolen.status, 401);
    assert.equal(stolen.json.error.code, "invalid_refresh_token");

    // That ended the session for everyone holding a copy.
    assert.equal((await swap(resumed.refreshToken)).status, 401);
    assert.equal((await call("GET", "/v1/me", { token: resumed.accessToken })).status, 401);
  });

  it("gives access tokens that last an hour", async () => {
    const session = await signIn("apple", "dax");
    assert.equal(session.accessTokenExpiresIn, 3600);
  });

  it("signs a device out", async () => {
    const session = await signIn("apple", "eli");
    const other = await signIn("apple", "eli");
    assert.equal((await call("POST", "/v1/auth/logout", { body: { refreshToken: session.refreshToken } })).status, 204);
    assert.equal((await call("POST", "/v1/auth/refresh", { body: { refreshToken: session.refreshToken } })).status, 401);
    assert.equal((await call("GET", "/v1/me", { token: session.accessToken })).status, 401);
    // Another device on the same account stays signed in.
    assert.equal((await call("GET", "/v1/me", { token: other.accessToken })).status, 200);
  });

  it("deletes an account and everything tied to it", async () => {
    const session = await signIn("google", "fay");
    const before = await db.query("select 1 from identities where subject = $1", [`${RUN}-fay`]);
    assert.equal(before.rowCount, 1);

    assert.equal((await call("DELETE", "/v1/me", { token: session.accessToken })).status, 204);
    assert.equal((await call("GET", "/v1/me", { token: session.accessToken })).status, 401);
    assert.equal((await call("POST", "/v1/auth/refresh", { body: { refreshToken: session.refreshToken } })).status, 401);

    const gone = await db.query(
      `select (select count(*) from users where id = $1)      as users,
              (select count(*) from identities where user_id = $1) as identities,
              (select count(*) from sessions where user_id = $1)   as sessions`,
      [session.user.id],
    );
    assert.deepEqual(gone.rows[0], { users: "0", identities: "0", sessions: "0" });

    // Signing in again starts a fresh account.
    const fresh = await signIn("google", "fay");
    assert.notEqual(fresh.user.id, session.user.id);
  });

  // ----- Apple sign-in revocation -----

  const appleToken = async (person: string) => {
    const { rows } = await db.query<{ apple_refresh_token: string | null; apple_client_id: string | null }>(
      "select apple_refresh_token, apple_client_id from identities where provider = 'apple' and subject = $1",
      [`${RUN}-${person}`],
    );
    return rows[0]!;
  };

  it("keeps Apple's token from a sign-in, sealed, and revokes it when the account is deleted", async () => {
    apple.revoked.length = 0;
    const session = await signIn("apple", "gus", { authorizationCode: `code:${RUN}-gus` });
    const stored = await appleToken("gus");
    const expected = `apple-refresh-code:${RUN}-gus-${APPLE_AUDIENCE}`;
    assert.ok(stored.apple_refresh_token, "the token was kept");
    assert.ok(!stored.apple_refresh_token.includes("apple-refresh"), "never stored as it is");
    assert.equal(openToken(new TextEncoder().encode(SECRET), stored.apple_refresh_token), expected);
    assert.equal(stored.apple_client_id, APPLE_AUDIENCE);

    assert.equal((await call("DELETE", "/v1/me", { token: session.accessToken })).status, 204);
    assert.deepEqual(apple.revoked, [{ token: expected, clientId: APPLE_AUDIENCE }]);
    const queued = await db.query("select 1 from apple_revocations where client_id = $1", [APPLE_AUDIENCE]);
    assert.equal(queued.rowCount, 0, "nothing left to retry");
  });

  it("still signs in when Apple's code can't be swapped, or belongs to someone else", async () => {
    apple.exchangeFails = true;
    try {
      await signIn("apple", "hal", { authorizationCode: `code:${RUN}-hal` });
    } finally {
      apple.exchangeFails = false;
    }
    assert.equal((await appleToken("hal")).apple_refresh_token, null);

    await signIn("apple", "hoa", { authorizationCode: `code:${RUN}-somebody-else` });
    assert.equal((await appleToken("hoa")).apple_refresh_token, null);

    // A Google sign-in's code means nothing to Apple and is ignored.
    await signIn("google", "hoa", { authorizationCode: `code:${RUN}-hoa` });
  });

  it("deletes the account even when Apple can't be reached, and revokes the sign-in later", async () => {
    apple.revoked.length = 0;
    const session = await signIn("apple", "ike", { authorizationCode: `code:${RUN}-ike` });
    apple.revokeFails = true;
    try {
      assert.equal((await call("DELETE", "/v1/me", { token: session.accessToken })).status, 204);
    } finally {
      apple.revokeFails = false;
    }
    assert.equal((await countRowsFor(session.user.id)), 0, "the account is gone");

    const { rows } = await db.query<{ id: string; attempts: number; last_error: string }>(
      "select id, attempts, last_error from apple_revocations where client_id = $1",
      [APPLE_AUDIENCE],
    );
    assert.equal(rows.length, 1);
    assert.equal(rows[0]!.attempts, 1);
    assert.match(rows[0]!.last_error, /down/);

    // A run with a different JWT secret can't unseal it, and leaves it queued.
    const wrongSecret = await revokeQueued(
      { db, apple, secret: new TextEncoder().encode("another-secret-that-is-long-enough-000000"), log: () => undefined },
      [rows[0]!.id],
    );
    assert.deepEqual(wrongSecret, { revoked: 0, failed: 1 });
    assert.equal(apple.revoked.length, 0);

    const retry = await revokeQueued(
      { db, apple, secret: new TextEncoder().encode(SECRET), log: () => undefined },
      [rows[0]!.id],
    );
    assert.deepEqual(retry, { revoked: 1, failed: 0 });
    assert.equal(apple.revoked.length, 1);
    assert.equal((await db.query("select 1 from apple_revocations where id = $1", [rows[0]!.id])).rowCount, 0);
  });

  const countRowsFor = async (userId: string) =>
    Number((await db.query<{ count: string }>("select count(*) from users where id = $1", [userId])).rows[0]!.count);
});
