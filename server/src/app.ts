import express, { type Express, type Router } from "express";
import { rateLimit } from "express-rate-limit";
import helmet from "helmet";
import type { AppleTokens } from "./auth/apple.js";
import type { ProviderKeys } from "./auth/providers.js";
import { authRouter } from "./auth/routes.js";
import type { Billing } from "./billing/plan.js";
import { webhookRouter } from "./billing/webhook.js";
import type { Config } from "./config.js";
import type { Db } from "./db.js";
import { errorHandler, notFound } from "./errors.js";
import { syncRouter } from "./sync/routes.js";
import { meRouter } from "./users/routes.js";

export interface AppDeps {
  config: Config;
  db: Db;
  /** Apple's and Google's signing keys. Tests and the dev server pass their own. */
  keys: ProviderKeys;
  /** Sign-in attempts allowed per address each minute. 0 turns the limit off. */
  authRequestsPerMinute?: number;
  /** How plans are verified with RevenueCat. Without it, everyone stays on the free plan. */
  billing?: Billing;
  /** Apple's token service, for revoking Apple sign-ins when an account is deleted. */
  apple?: AppleTokens;
  /** Plan checks one account may ask for each minute. 0 turns the limit off. */
  planChecksPerMinute?: number;
  /** Sync requests one account may make each minute. 0 turns the limit off. */
  syncRequestsPerMinute?: number;
  /** The most sync records one account may hold. */
  syncRecordLimit?: number;
  /** Extra routes for the local dev server. Never set by the production entry. */
  mount?: (router: Router) => void;
  log?: (message: string, error?: unknown) => void;
}

/** Builds the API. It listens on nothing until the caller starts it. */
export function createApp(deps: AppDeps): Express {
  const log = deps.log ?? ((message, error) => console.error(message, error ?? ""));
  const app = express();

  app.disable("x-powered-by");
  if (deps.config.trustProxy !== false) app.set("trust proxy", deps.config.trustProxy);
  app.use(helmet());

  // RevenueCat's events can be larger than anything an app sends, so they get
  // their own, roomier reader ahead of the general one.
  app.use(
    "/v1/webhooks",
    express.json({ limit: "256kb" }),
    webhookRouter({ db: deps.db, billing: deps.billing, webhookAuth: deps.config.revenueCat.webhookAuth }),
  );

  // Sync batches are large too; the router brings its own 1 MB reader.
  app.use(
    "/v1/sync",
    syncRouter({
      config: deps.config,
      db: deps.db,
      billing: deps.billing,
      requestsPerMinute: deps.syncRequestsPerMinute ?? 120,
      recordLimit: deps.syncRecordLimit ?? 100_000,
      log,
    }),
  );

  app.use(express.json({ limit: "16kb" }));

  // Only native apps call this API, so there are no CORS headers: a web page
  // on another origin gets no access.

  app.get("/health", async (_request, response) => {
    try {
      const { rows } = await deps.db.query<{ now: Date }>("select now() as now");
      response.json({ ok: true, database: true, time: rows[0]!.now.toISOString() });
    } catch (error) {
      log("health check could not reach the database", error);
      response.status(503).json({ ok: false, database: false });
    }
  });

  const perMinute = deps.authRequestsPerMinute ?? 30;
  const auth = express.Router();
  if (perMinute > 0) {
    auth.use(
      rateLimit({
        windowMs: 60_000,
        limit: perMinute,
        standardHeaders: "draft-8",
        legacyHeaders: false,
        message: { error: { code: "too_many_requests", message: "Too many attempts. Wait a minute and try again." } },
      }),
    );
  }
  auth.use(authRouter({ ...deps, log }));
  app.use("/v1/auth", auth);
  app.use(
    "/v1/me",
    meRouter({
      config: deps.config,
      db: deps.db,
      billing: deps.billing,
      planChecksPerMinute: deps.planChecksPerMinute ?? 12,
      apple: deps.apple,
      log,
    }),
  );

  if (deps.mount) {
    const extra = express.Router();
    deps.mount(extra);
    app.use(extra);
  }

  app.use(notFound);
  app.use(errorHandler(log));
  return app;
}
