import { loadEnvFiles } from "../config.js";
import { migrate } from "../migrate.js";

loadEnvFiles();

// Migrations want the direct connection; fall back to the only URL there is.
const url = process.env.DATABASE_URL_UNPOOLED ?? process.env.DATABASE_URL;
if (!url) {
  console.error("No database URL. Run `neon deploy` in server/ to pull DATABASE_URL into .env.local.");
  process.exit(1);
}

try {
  const { applied, alreadyApplied } = await migrate(url);
  for (const name of applied) console.log(`applied   ${name}`);
  console.log(
    applied.length === 0
      ? `nothing to apply (${alreadyApplied.length} already in place)`
      : `done: ${applied.length} applied, ${alreadyApplied.length} already in place`,
  );
} catch (error) {
  console.error((error as Error).message);
  process.exit(1);
}
