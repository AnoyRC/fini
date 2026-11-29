import { appleTokensFromConfig } from "../auth/apple.js";
import { billingFromConfig } from "../billing/plan.js";
import { ConfigError, loadEnvFiles, readConfig } from "../config.js";
import { createPool } from "../db.js";
import { runRetention } from "../retention.js";

// Runs the retention job once, for hosts that prefer a scheduled task to the
// timer in the server itself. Safe to run at any time, and more than once.

loadEnvFiles();

let config;
try {
  config = readConfig();
} catch (error) {
  if (error instanceof ConfigError) {
    console.error(error.message);
    process.exit(1);
  }
  throw error;
}

const db = createPool(config.databaseUrl);
try {
  const result = await runRetention({
    db,
    billing: billingFromConfig(config.revenueCat),
    apple: appleTokensFromConfig(config.appleKey),
    secret: config.jwtSecret,
    log: (message, error) => console.error(message, error ?? ""),
  });
  console.log(JSON.stringify(result, null, 2));
} finally {
  await db.end();
}
