import type { Config } from "../config.js";
import type { Queryable } from "../db.js";
import { ApiError } from "../errors.js";
import { hashToken, newRefreshToken } from "./tokens.js";

export interface DeviceInfo {
  name?: string | undefined;
  platform?: string | undefined;
}

export interface IssuedSession {
  sessionId: string;
  userId: string;
  refreshToken: string;
}

function invalidRefresh(): ApiError {
  return ApiError.unauthorized("invalid_refresh_token", "This device is signed out. Sign in again.");
}

/** Starts a session for a device that has just signed in. */
export async function createSession(
  db: Queryable,
  userId: string,
  device: DeviceInfo,
  config: Config,
): Promise<IssuedSession> {
  const refreshToken = newRefreshToken();
  const { rows } = await db.query<{ id: string }>(
    `insert into sessions (user_id, refresh_hash, device_name, platform, expires_at)
     values ($1, $2, $3, $4, now() + make_interval(days => $5))
     returning id`,
    [userId, hashToken(refreshToken), device.name ?? "", device.platform ?? "", config.refreshTokenTtlDays],
  );
  return { sessionId: rows[0]!.id, userId, refreshToken };
}

/**
 * Swaps a refresh token for a new one.
 *
 * The current token works once. The one before it also still works, but
 * only until its replacement is first used: a device whose last swap never
 * got its reply (the app was closed mid-request, the connection dropped)
 * still holds that earlier token, and would otherwise be signed out at its
 * next launch. Once the replacement has been used, the earlier token is
 * simply refused.
 *
 * Accepting the earlier token again makes the unused replacement dead. If
 * that replacement turns up later, two copies of this session are in
 * different hands, so the whole session is ended and the device must sign
 * in again. Local data is untouched either way.
 */
export async function rotateSession(db: Queryable, refreshToken: string, config: Config): Promise<IssuedSession> {
  const presented = hashToken(refreshToken);
  const next = newRefreshToken();

  // The current token: the normal case.
  const current = await db.query<{ id: string; user_id: string }>(
    `update sessions
        set refresh_hash  = $2,
            previous_hash = $1,
            replaced_hash = null,
            last_used_at  = now(),
            expires_at    = now() + make_interval(days => $3)
      where refresh_hash = $1
        and revoked_at is null
        and expires_at > now()
      returning id, user_id`,
    [presented, hashToken(next), config.refreshTokenTtlDays],
  );
  const session = current.rows[0];
  if (session) return { sessionId: session.id, userId: session.user_id, refreshToken: next };

  // The token before it, whose replacement nobody has used yet (using it
  // would have moved previous_hash on).
  const earlier = await db.query<{ id: string; user_id: string }>(
    `update sessions
        set replaced_hash = refresh_hash,
            refresh_hash  = $2,
            last_used_at  = now(),
            expires_at    = now() + make_interval(days => $3)
      where previous_hash = $1
        and revoked_at is null
        and expires_at > now()
      returning id, user_id`,
    [presented, hashToken(next), config.refreshTokenTtlDays],
  );
  const resumed = earlier.rows[0];
  if (resumed) return { sessionId: resumed.id, userId: resumed.user_id, refreshToken: next };

  // A replacement that was set aside: someone else holds a copy.
  await db.query("update sessions set revoked_at = now() where replaced_hash = $1 and revoked_at is null", [presented]);
  throw invalidRefresh();
}

/** Signs a device out. Unknown tokens are ignored: the device is signed out either way. */
export async function revokeSession(db: Queryable, refreshToken: string): Promise<void> {
  const presented = hashToken(refreshToken);
  await db.query(
    "update sessions set revoked_at = now() where (refresh_hash = $1 or previous_hash = $1 or replaced_hash = $1) and revoked_at is null",
    [presented],
  );
}

/** True while the session behind an access token is still good. */
export async function sessionIsActive(db: Queryable, sessionId: string, userId: string): Promise<boolean> {
  const { rowCount } = await db.query(
    "select 1 from sessions where id = $1 and user_id = $2 and revoked_at is null and expires_at > now()",
    [sessionId, userId],
  );
  return rowCount === 1;
}
