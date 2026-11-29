import pg from "pg";

export type Db = pg.Pool;
export type Queryable = pg.Pool | pg.PoolClient;

/**
 * Neon's URLs say `sslmode=require`. node-postgres already treats that as full
 * certificate verification, but warns that a future version will weaken it.
 * Asking for `verify-full` by name keeps today's behaviour for good.
 */
export function strictSsl(databaseUrl: string): string {
  const url = new URL(databaseUrl);
  const mode = url.searchParams.get("sslmode");
  if (mode === "require" || mode === "prefer" || mode === "verify-ca") {
    url.searchParams.set("sslmode", "verify-full");
  }
  return url.toString();
}

/**
 * A pool of connections for the long-running server. Point it at Neon's
 * pooled URL (`DATABASE_URL`); migrations use the direct one instead.
 */
export function createPool(databaseUrl: string): Db {
  const pool = new pg.Pool({
    connectionString: strictSsl(databaseUrl),
    max: 10,
    idleTimeoutMillis: 30_000,
    connectionTimeoutMillis: 15_000,
  });
  // Neon closes idle connections when the database scales to zero. Without a
  // listener, that surfaces as an unhandled error and takes the process down.
  pool.on("error", (error) => {
    console.error("an idle database connection was dropped:", error.message);
  });
  return pool;
}

export async function withTransaction<T>(pool: Db, work: (client: pg.PoolClient) => Promise<T>): Promise<T> {
  const client = await pool.connect();
  try {
    await client.query("begin");
    const result = await work(client);
    await client.query("commit");
    return result;
  } catch (error) {
    await client.query("rollback").catch(() => undefined);
    throw error;
  } finally {
    client.release();
  }
}

/** Postgres' code for breaking a unique constraint. */
export function isUniqueViolation(error: unknown): boolean {
  return typeof error === "object" && error !== null && (error as { code?: string }).code === "23505";
}
