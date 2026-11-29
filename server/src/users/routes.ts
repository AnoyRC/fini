import { Router } from "express";
import { rateLimit } from "express-rate-limit";
import { type AppleTokens, revokeQueued } from "../auth/apple.js";
import { caller, requireAuth } from "../auth/routes.js";
import { type Billing, refreshPlan } from "../billing/plan.js";
import { RevenueCatError } from "../billing/revenuecat.js";
import type { Config } from "../config.js";
import type { Db } from "../db.js";
import { ApiError } from "../errors.js";
import { currentUser } from "./current.js";
import { deleteUser, findUser } from "./repo.js";

export interface MeDeps {
  config: Config;
  db: Db;
  billing: Billing | undefined;
  /** Plan checks one account may ask for each minute. 0 turns the limit off. */
  planChecksPerMinute: number;
  /** Apple's token service, for revoking Apple sign-ins on delete. */
  apple: AppleTokens | undefined;
  log: (message: string, error?: unknown) => void;
}

export function meRouter(deps: MeDeps): Router {
  const router = Router();
  router.use(requireAuth(deps));

  /** The signed-in person's profile and plan. */
  router.get("/", async (request, response) => {
    const { userId } = caller(request);
    // Re-checks a plan whose paid period has run out before answering.
    const user = await currentUser(deps, userId);
    if (!user) throw ApiError.unauthorized("invalid_access_token", "This account no longer exists.");
    response.json({ user });
  });

  const planChecks =
    deps.planChecksPerMinute > 0
      ? [
          rateLimit({
            windowMs: 60_000,
            limit: deps.planChecksPerMinute,
            // Counted per account, since each check is a call to RevenueCat.
            keyGenerator: (request) => caller(request).userId,
            standardHeaders: "draft-8",
            legacyHeaders: false,
            message: { error: { code: "too_many_requests", message: "Too many plan checks. Wait a minute and try again." } },
          }),
        ]
      : [];

  /**
   * Checks the plan with RevenueCat now. The app calls this after a purchase
   * or a restore. Nothing the app sends is used: the server looks up the
   * signed-in account itself.
   */
  router.post("/plan/refresh", ...planChecks, async (request, response) => {
    const { userId } = caller(request);
    if (!deps.billing) {
      throw new ApiError(503, "billing_not_configured", "fini Pro isn't set up on this server yet.");
    }
    try {
      await refreshPlan(deps.db, deps.billing, userId);
    } catch (error) {
      if (error instanceof RevenueCatError) {
        deps.log("RevenueCat couldn't be read for a plan check", error);
        throw new ApiError(502, "billing_unavailable", "Couldn't check your plan just now. Nothing has changed; try again in a moment.");
      }
      throw error;
    }
    const user = await findUser(deps.db, userId);
    if (!user) throw ApiError.unauthorized("invalid_access_token", "This account no longer exists.");
    response.json({ user });
  });

  /**
   * Deletes the account, its sign-in methods, every session and its synced
   * data. Apple sign-ins are then revoked with Apple. If Apple can't be
   * reached the account is deleted all the same, and the revocation is
   * retried later by the retention job.
   */
  router.delete("/", async (request, response) => {
    const queued = await deleteUser(deps.db, caller(request).userId);
    if (queued.length > 0) {
      await revokeQueued({ db: deps.db, apple: deps.apple, secret: deps.config.jwtSecret, log: deps.log }, queued);
    }
    response.status(204).end();
  });

  return router;
}
