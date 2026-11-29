import { type Billing, needsRecheck, RECHECK_INTERVAL_MS, refreshPlan } from "../billing/plan.js";
import type { Db } from "../db.js";
import { findUser, type UserView } from "./repo.js";

export interface CurrentUserDeps {
  db: Db;
  billing: Billing | undefined;
  log: (message: string, error?: unknown) => void;
}

/**
 * Claims the next automatic re-check of a lapsed plan, if one is due. The
 * claim is written before RevenueCat is asked, so a check that fails still
 * counts, and two requests at once don't both ask.
 */
async function claimRecheck(db: Db, userId: string, now: Date): Promise<boolean> {
  const { rows } = await db.query<{ plan: string; plan_expires_at: Date | null }>(
    `update users
        set plan_rechecked_at = $2
      where id = $1
        and plan = 'pro'
        and plan_expires_at is not null
        and plan_expires_at <= $2
        and (plan_rechecked_at is null or plan_rechecked_at <= $3)
      returning plan, plan_expires_at`,
    [userId, now, new Date(now.getTime() - RECHECK_INTERVAL_MS)],
  );
  const row = rows[0];
  return row !== undefined && needsRecheck(row.plan, row.plan_expires_at, now.getTime());
}

/**
 * The account as it stands now, with its plan. `GET /v1/me` and the sync
 * routes' Pro check both use this, so they always agree.
 *
 * If a paid period has run out since the last look, RevenueCat is asked
 * whether it was renewed first, at most once every few minutes per account.
 * If it can't be reached, the recorded plan is used, and `findUser` still
 * honours it for the grace period.
 */
export async function currentUser(deps: CurrentUserDeps, userId: string): Promise<UserView | null> {
  if (deps.billing && (await claimRecheck(deps.db, userId, new Date()))) {
    await refreshPlan(deps.db, deps.billing, userId).catch((error) => {
      deps.log("couldn't re-check a plan with RevenueCat", error);
    });
  }
  return findUser(deps.db, userId);
}
