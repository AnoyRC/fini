import { readdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import pg from "pg";
import { strictSsl } from "./db.js";

/** `migrations/` sits beside `src/` and `dist/`, so this works from either. */
const MIGRATIONS_DIR = join(import.meta.dirname, "..", "migrations");

/** An arbitrary fixed number: two migration runs at once wait for each other. */
const LOCK_KEY = 4_117_001;

export interface MigrationResult {
  applied: string[];
  alreadyApplied: string[];
}

/**
 * Applies every `.sql` file in `migrations/` that hasn't run yet, in name
 * order, each in its own transaction.
 *
 * Use a direct connection string (Neon's `DATABASE_URL_UNPOOLED`): the pooled
 * one doesn't keep the session state that a lock and DDL rely on.
 */
export async function migrate(databaseUrl: string): Promise<MigrationResult> {
  const client = new pg.Client({ connectionString: strictSsl(databaseUrl) });
  await client.connect();
  try {
    await client.query("select pg_advisory_lock($1)", [LOCK_KEY]);
    await client.query(`
      create table if not exists schema_migrations (
        name       text primary key,
        applied_at timestamptz not null default now()
      )
    `);
    const done = new Set(
      (await client.query<{ name: string }>("select name from schema_migrations")).rows.map((row) => row.name),
    );
    const files = (await readdir(MIGRATIONS_DIR)).filter((name) => name.endsWith(".sql")).sort();

    const result: MigrationResult = { applied: [], alreadyApplied: [] };
    for (const file of files) {
      if (done.has(file)) {
        result.alreadyApplied.push(file);
        continue;
      }
      const sql = await readFile(join(MIGRATIONS_DIR, file), "utf8");
      await client.query("begin");
      try {
        await client.query(sql);
        await client.query("insert into schema_migrations (name) values ($1)", [file]);
        await client.query("commit");
      } catch (error) {
        await client.query("rollback");
        throw new Error(`migration ${file} failed: ${(error as Error).message}`, { cause: error });
      }
      result.applied.push(file);
    }
    return result;
  } finally {
    await client.query("select pg_advisory_unlock($1)", [LOCK_KEY]).catch(() => undefined);
    await client.end();
  }
}
