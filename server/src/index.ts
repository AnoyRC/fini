import { createApp } from "./app.js";
import { appleTokensFromConfig } from "./auth/apple.js";
import { remoteProviderKeys } from "./auth/providers.js";
import { billingFromConfig } from "./billing/plan.js";
import { type Config, ConfigError, loadEnvFiles, readConfig } from "./config.js";
import { createPool } from "./db.js";
import { runRetention } from "./retention.js";

// The production entry point. It only ever trusts Apple's and Google's own
// published keys; the fake identities used for local testing live in dev/.

loadEnvFiles();

let config: Config;
try {
  config = readConfig();
} catch (error) {
  if (error instanceof ConfigError) {
    console.error(`fini server can't start: ${error.message}`);
    process.exit(1);
  }
  throw error;
}

const db = createPool(config.databaseUrl);
const billing = billingFromConfig(config.revenueCat);
const apple = appleTokensFromConfig(config.appleKey);
const app = createApp({ config, db, keys: remoteProviderKeys(), billing, ...(apple ? { apple } : {}) });

// The retention job (see retention.ts): a minute after starting, then every
// six hours. It lives here and nowhere else, so tests and the dev server,
// which share the database, never run it by accident.
const RETENTION_EVERY_MS = 6 * 60 * 60 * 1000;
async function retention(): Promise<void> {
  const log = (message: string, error?: unknown) => console.error(message, error ?? "");
  const result = await runRetention({ db, billing, apple, secret: config.jwtSecret, log });
  console.log(`retention: ${JSON.stringify(result)}`);
}
setTimeout(() => void retention(), 60_000).unref();
setInterval(() => void retention(), RETENTION_EVERY_MS).unref();

const server = app.listen(config.port, () => {
  const providers = [
    config.appleAudiences.length > 0 ? "Apple" : null,
    config.googleAudiences.length > 0 ? "Google" : null,
  ].filter(Boolean);
  console.log(`fini server listening on port ${config.port} (${config.env})`);
  console.log(providers.length > 0 ? `sign-in enabled for: ${providers.join(", ")}` : "no sign-in provider is configured");

  const rc = config.revenueCat;
  console.log(
    billing
      ? `fini Pro: plans are verified with RevenueCat (entitlement "${rc.entitlement}")`
      : "fini Pro: not configured, so every account stays on the free plan",
  );
  console.log(rc.webhookAuth ? "RevenueCat webhook: ready" : "RevenueCat webhook: not configured");
  console.log(
    apple
      ? "Apple sign-in revocation: ready"
      : "Apple sign-in revocation: no Apple key, so deleted accounts' Apple sign-ins are not revoked",
  );
  if (rc.allowTestStore && config.env === "production") {
    console.warn("WARNING: Test Store purchases count as Pro on this server. They cost nothing to make. Turn REVENUECAT_ALLOW_TEST_STORE off before real users arrive.");
  }
});

function shutDown(signal: string): void {
  console.log(`${signal} received, shutting down`);
  server.close(() => {
    void db.end().finally(() => process.exit(0));
  });
  // Don't hang forever on a connection that won't close.
  setTimeout(() => process.exit(1), 10_000).unref();
}

process.on("SIGTERM", () => shutDown("SIGTERM"));
process.on("SIGINT", () => shutDown("SIGINT"));
