import { type Billing, needsRecheck, refreshPlan } from "../billing/plan.js";
import type { Db } from "../db.js";
import { findUser, recordedPlan, type UserView } from "./repo.js";

export interface CurrentUserDeps {
  db: Db;
  billing: Billing | undefined;
  log: (message: string, error?: unknown) => void;
}

/**
 * The account as it stands now, with its plan. `GET /v1/me` and the sync
 * routes' Pro check both use this, so they always agree.
 *
 * If a paid period has run out since the last look, RevenueCat is asked
 * whether it was renewed first. If it can't be reached, the recorded plan is
 * used, and `findUser` still honours it for the grace period.
 */
export async function currentUser(deps: CurrentUserDeps, userId: string): Promise<UserView | null> {
  if (deps.billing) {
    const recorded = await recordedPlan(deps.db, userId);
    if (recorded && needsRecheck(recorded.plan, recorded.expiresAt)) {
      await refreshPlan(deps.db, deps.billing, userId).catch((error) => {
        deps.log("couldn't re-check a plan with RevenueCat", error);
      });
    }
  }
  return findUser(deps.db, userId);
}
