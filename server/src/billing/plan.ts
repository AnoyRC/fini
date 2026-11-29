import type { RevenueCatConfig } from "../config.js";
import type { Queryable } from "../db.js";
import { type RevenueCatReader, revenueCatReader, type Subscription } from "./revenuecat.js";

/** Which purchases count towards fini Pro on this server. */
export interface BillingPolicy {
  /** The entitlement's identifier in RevenueCat. */
  entitlement: string;
  /**
   * Count sandbox purchases from real stores. Apple reviews apps, and
   * TestFlight testers buy, in the sandbox, so this is normally on.
   */
  allowSandbox: boolean;
  /**
   * Count purchases from RevenueCat's Test Store. Anyone holding the app's
   * Test Store key can make these for free, so this is for development only.
   */
  allowTestStore: boolean;
}

export interface Billing {
  reader: RevenueCatReader;
  policy: BillingPolicy;
}

/** The real thing, when the server has been given a key; otherwise nothing. */
export function billingFromConfig(config: RevenueCatConfig): Billing | undefined {
  if (!config.secretKey || !config.projectId) return undefined;
  return {
    reader: revenueCatReader({ secretKey: config.secretKey, projectId: config.projectId }),
    policy: {
      entitlement: config.entitlement,
      allowSandbox: config.allowSandbox,
      allowTestStore: config.allowTestStore,
    },
  };
}

export interface PlanDecision {
  plan: "free" | "pro";
  /** When the paid period ends, if RevenueCat gave a date. */
  expiresAt: Date | null;
  store: string | null;
  product: string | null;
}

const FREE: PlanDecision = { plan: "free", expiresAt: null, store: null, product: null };

function counts(subscription: Subscription, policy: BillingPolicy): boolean {
  if (!subscription.givesAccess) return false;
  if (!subscription.entitlements.includes(policy.entitlement)) return false;
  if (subscription.store === "test_store") return policy.allowTestStore;
  if (subscription.environment !== "production") return policy.allowSandbox;
  return true;
}

/** Works out the plan from what RevenueCat says the customer holds. */
export function decidePlan(subscriptions: Subscription[], policy: BillingPolicy): PlanDecision {
  const active = subscriptions.filter((subscription) => counts(subscription, policy));
  if (active.length === 0) return FREE;

  // With more than one, the plan lasts as long as the longest of them.
  // A subscription with no end date outlasts any that has one.
  const longest = active.reduce((best, candidate) => {
    if (best.periodEndsAt === null) return best;
    if (candidate.periodEndsAt === null) return candidate;
    return candidate.periodEndsAt > best.periodEndsAt ? candidate : best;
  });
  return { plan: "pro", expiresAt: longest.periodEndsAt, store: longest.store, product: longest.productId };
}

/**
 * Reads the user's subscriptions from RevenueCat and records the plan that
 * follows from them. This is the only place a plan is written.
 *
 * If RevenueCat can't be read this throws and writes nothing, so an outage
 * never takes a plan away (or gives one).
 */
export async function refreshPlan(db: Queryable, billing: Billing, userId: string): Promise<PlanDecision> {
  // The fini account ID is the customer ID in RevenueCat.
  const subscriptions = await billing.reader.subscriptions(userId);
  const decision = decidePlan(subscriptions, billing.policy);
  await db.query(
    `update users
        set plan            = $2,
            plan_expires_at = $3,
            plan_store      = $4,
            plan_product    = $5,
            plan_checked_at = now(),
            -- When Pro stopped: the end of the last paid period, set by the
            -- first check that finds it gone and cleared the moment it is
            -- back. The month of keeping a synced copy counts from here.
            plan_ended_at   = case when $2 = 'pro' then null
                                   when plan = 'pro' then least(now(), coalesce(plan_expires_at, now()))
                                   else plan_ended_at end,
            updated_at      = now()
      where id = $1`,
    [userId, decision.plan, decision.expiresAt, decision.store, decision.product],
  );
  return decision;
}

/**
 * How long a plan is still honoured after its recorded period has ended.
 * Renewals arrive by webhook a little after the period turns over, and a
 * missed one is picked up at the next check; this covers the gap.
 */
export const PLAN_GRACE_MS = 3 * 24 * 60 * 60 * 1000;

/**
 * How long after one automatic re-check the next may run. The app's own
 * "check my plan" (after a purchase or restore) is never held back by this.
 */
export const RECHECK_INTERVAL_MS = 5 * 60 * 1000;

/** True when a paid period has ended and RevenueCat should be asked again. */
export function needsRecheck(plan: string, expiresAt: Date | null, now = Date.now()): boolean {
  return plan === "pro" && expiresAt !== null && expiresAt.getTime() <= now;
}
