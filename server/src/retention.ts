import { type AppleTokens, revokeQueued } from "./auth/apple.js";
import { type Billing, PLAN_GRACE_MS, refreshPlan } from "./billing/plan.js";
import { type Db, withTransaction } from "./db.js";

// How long the server keeps things, run on a timer by the production entry
// point (src/index.ts) and by hand with `npm run retention`.
//
// - A month after an account stops being Pro, its synced copy is deleted.
//   Each device keeps its own data; if the person subscribes again, their
//   devices send it all back.
// - A month after an entry is deleted, what it said (amount, note, and so on)
//   is removed. Its ID and stamps stay, so every device still knows it is
//   gone. Deleted cards, people, trips, rules and categories are kept whole,
//   because entries the person still has point at them.
// - Apple sign-ins that couldn't be revoked when their account was deleted
//   are tried again.
// - Sessions that ended a month ago are forgotten.

export const RETENTION_MS = 30 * 24 * 60 * 60 * 1000;

export interface RetentionDeps {
  db: Db;
  billing: Billing | undefined;
  apple: AppleTokens | undefined;
  secret: Uint8Array;
  log: (message: string, error?: unknown) => void;
}

export interface RetentionOptions {
  now?: Date;
  /**
   * Only these accounts. Tests pass their own, because the tests and the
   * live server share one database.
   */
  userIds?: string[];
}

export interface RetentionResult {
  wipedAccounts: number;
  skippedAccounts: number;
  strippedEntries: number;
  revoked: number;
  revokeFailures: number;
  forgottenSessions: number;
}

/** A clause limiting a query to some accounts, or to none of them in particular. */
function scope(column: string, userIds: string[] | undefined, at: number): string {
  return userIds ? `and ${column} = any($${at}::uuid[])` : "";
}

/** The plan as recorded makes the synced copy due for deletion. */
const LAPSED = `(
  (u.plan = 'free' and u.plan_ended_at is not null and u.plan_ended_at <= $1)
  or (u.plan = 'pro' and u.plan_expires_at is not null and u.plan_expires_at <= $2)
)`;

/**
 * Deletes the synced copy of every account whose Pro ended more than a month
 * ago. Before deleting, RevenueCat is asked again, so a renewal whose news
 * never arrived can't cost a paying person their backup. If it can't be
 * asked, or the server has no RevenueCat key at all, nothing is deleted.
 */
export async function wipeLapsedAccounts(deps: RetentionDeps, options: RetentionOptions = {}) {
  const now = options.now ?? new Date();
  const endedBefore = new Date(now.getTime() - RETENTION_MS);
  // A recorded period still counts as Pro for the grace period after it.
  const expiredBefore = new Date(now.getTime() - RETENTION_MS - PLAN_GRACE_MS);
  const params = (extra: unknown[] = []) => [endedBefore, expiredBefore, ...extra];

  const { rows: candidates } = await deps.db.query<{ user_id: string; plan: string }>(
    `select s.user_id, u.plan
       from sync_accounts s
       join users u on u.id = s.user_id
      where ${LAPSED}
        and exists (select 1 from sync_records r where r.user_id = s.user_id)
        ${scope("s.user_id", options.userIds, 3)}`,
    params(options.userIds ? [options.userIds] : []),
  );

  let wiped = 0;
  let skipped = 0;
  for (const candidate of candidates) {
    if (deps.billing) {
      try {
        await refreshPlan(deps.db, deps.billing, candidate.user_id);
      } catch (error) {
        deps.log("couldn't confirm a lapsed plan with RevenueCat; its synced copy is kept for now", error);
        skipped += 1;
        continue;
      }
    } else {
      // No RevenueCat to ask (a server without its key, such as a developer's
      // machine pointed at the same database): never delete on a guess.
      skipped += 1;
      continue;
    }

    const done = await withTransaction(deps.db, async (client) => {
      await client.query("select 1 from sync_accounts where user_id = $1 for update", [candidate.user_id]);
      // Looked at again under the lock, after the fresh plan check.
      const { rowCount } = await client.query(
        `select 1 from users u where u.id = $3 and ${LAPSED}`,
        params([candidate.user_id]),
      );
      if (rowCount !== 1) return false;
      await client.query("delete from sync_records where user_id = $1", [candidate.user_id]);
      // The counter carries on from where it was, so no device mistakes a
      // new record for one it has already seen. The epoch tells devices
      // that synced before to send everything again.
      await client.query("update sync_accounts set epoch = epoch + 1 where user_id = $1", [candidate.user_id]);
      return true;
    });
    if (done) wiped += 1;
    else skipped += 1;
  }
  return { wiped, skipped };
}

/** Removes what deleted entries said, a month after they were deleted. */
export async function stripDeletedEntries(db: Db, options: RetentionOptions = {}): Promise<number> {
  const now = options.now ?? new Date();
  const { rowCount } = await db.query(
    `update sync_records
        set data = '{}'::jsonb
      where collection = 'entry'
        and deleted_at is not null
        and deleted_at <= $1
        and data <> '{}'::jsonb
        ${scope("user_id", options.userIds, 2)}`,
    [now.getTime() - RETENTION_MS, ...(options.userIds ? [options.userIds] : [])],
  );
  return rowCount ?? 0;
}

/** Forgets sessions that were signed out or ran out more than a month ago. */
export async function forgetEndedSessions(db: Db, options: RetentionOptions = {}): Promise<number> {
  const now = options.now ?? new Date();
  const { rowCount } = await db.query(
    `delete from sessions
      where (revoked_at <= $1 or expires_at <= $1)
        ${scope("user_id", options.userIds, 2)}`,
    [new Date(now.getTime() - RETENTION_MS), ...(options.userIds ? [options.userIds] : [])],
  );
  return rowCount ?? 0;
}

/** Everything above, in one go. Each part carries on if another fails. */
export async function runRetention(deps: RetentionDeps, options: RetentionOptions = {}): Promise<RetentionResult> {
  const result: RetentionResult = {
    wipedAccounts: 0,
    skippedAccounts: 0,
    strippedEntries: 0,
    revoked: 0,
    revokeFailures: 0,
    forgottenSessions: 0,
  };
  try {
    const { wiped, skipped } = await wipeLapsedAccounts(deps, options);
    result.wipedAccounts = wiped;
    result.skippedAccounts = skipped;
  } catch (error) {
    deps.log("retention: deleting lapsed synced copies failed", error);
  }
  try {
    result.strippedEntries = await stripDeletedEntries(deps.db, options);
  } catch (error) {
    deps.log("retention: clearing deleted entries failed", error);
  }
  // The revocation queue isn't tied to accounts, so a scoped run leaves it alone.
  if (!options.userIds) {
    try {
      const { revoked, failed } = await revokeQueued(deps);
      result.revoked = revoked;
      result.revokeFailures = failed;
    } catch (error) {
      deps.log("retention: revoking Apple sign-ins failed", error);
    }
  }
  try {
    result.forgottenSessions = await forgetEndedSessions(deps.db, options);
  } catch (error) {
    deps.log("retention: forgetting ended sessions failed", error);
  }
  return result;
}
