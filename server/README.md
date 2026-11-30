# fini server

The API behind optional fini accounts and fini Pro backup and sync. Express
on Node, Postgres on Neon. The app works fully without it.

## Run it

```bash
npm install
neon deploy          # pulls DATABASE_URL and DATABASE_URL_UNPOOLED into .env.local
npm run build
npm run migrate      # applies migrations/ over the direct connection
npm start            # http://localhost:8787
```

`.env.local` also needs `JWT_SECRET` (at least 32 characters) and the sign-in
audiences; see `.env.example`.

| Command | What it does |
|---|---|
| `npm run dev` | The real server, restarting on change |
| `npm run dev:fake` | The real API with a made-up identity provider, for the simulator |
| `npm test` | Token checks, plus the whole flow against the database in `.env.local` |
| `npm run retention` | Runs the retention job once (built); `retention:dev` runs it from source |
| `npm run typecheck` | Type-checks `src/`, `test/` and `dev/` |

## Deploy with PM2

The server runs as one PM2 process, `fini-api`, on port 7080
([ecosystem.config.cjs](ecosystem.config.cjs)). A reverse proxy in front of it
serves `https://finiapi.anoy.cc` and passes requests to `127.0.0.1:7080`.

### First time on the host

Needs Node 22 or newer, git, and PM2 (`npm install -g pm2`).

1. Get the code:

   ```bash
   git clone <repo> fini && cd fini/server
   ```

2. Write `.env.local` in `server/` by hand, the same settings as on the
   development Mac (`.env.example` lists them all):
   - `DATABASE_URL` and `DATABASE_URL_UNPOOLED`
   - `JWT_SECRET`: **the same value as before.** Changing it signs everyone
     out and makes stored Apple tokens unreadable.
   - `APPLE_AUDIENCES`, `GOOGLE_AUDIENCES`
   - `REVENUECAT_SECRET_KEY`, `REVENUECAT_PROJECT_ID`, `REVENUECAT_WEBHOOK_AUTH`
   - `APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY`
   - `TRUST_PROXY`: how many proxies sit in front of the server, so the request
     limiter sees each person's own address. `1` for nginx or a Cloudflare
     Tunnel alone; `2` for Cloudflare's proxy in front of nginx.

   Leave `PORT` and `NODE_ENV` out: PM2 sets them. Leave
   `REVENUECAT_ALLOW_TEST_STORE` out (off). Then `chmod 600 .env.local`.

3. Build, bring the database up to date, and start:

   ```bash
   npm ci
   npm run build
   npm run migrate
   pm2 start ecosystem.config.cjs
   ```

4. Check it:

   ```bash
   pm2 logs fini-api --lines 20
   ```

   ```bash
   curl -s http://127.0.0.1:7080/health
   ```

   The log should say `listening on port 7080 (production)`, `plans are
   verified with RevenueCat`, `RevenueCat webhook: ready` and `Apple sign-in
   revocation: ready`, and a minute later a `retention:` line.

5. Start it again after the host reboots:

   ```bash
   pm2 save
   ```

   ```bash
   pm2 startup
   ```

   `pm2 startup` prints one command (with `sudo`) to run once.

6. Keep the logs from filling the disk:

   ```bash
   pm2 install pm2-logrotate
   ```

### The reverse proxy

With nginx, inside the `server { … }` block for `finiapi.anoy.cc` (with HTTPS
set up, for example by certbot):

```nginx
location / {
    proxy_pass http://127.0.0.1:7080;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    client_max_body_size 1m;
}
```

Port 7080 itself should not be open to the internet; only the proxy talks to
it.

### Each update

```bash
cd fini && git pull && cd server
```

```bash
npm ci && npm run build && npm run migrate && pm2 reload fini-api
```

`npm run migrate` only applies migrations that haven't run, so it is safe
every time. With one process, `pm2 reload` is a short restart: the server
finishes open requests first.

### After the first deploy

- In RevenueCat, register the webhook:
  `https://finiapi.anoy.cc/v1/webhooks/revenuecat`, with the value of
  `REVENUECAT_WEBHOOK_AUTH` as its Authorization header. Its test event should
  get a 200 and show in `pm2 logs`.
- Release builds of the app already point at `https://finiapi.anoy.cc`.

### Never on the server

`npm run dev:fake` (made-up identities) and `npm test` (writes test accounts).
Both use the database in `.env.local`.

## Endpoints

| | |
|---|---|
| `GET /health` | Is the server up and can it reach the database |
| `POST /v1/auth/apple` | `{ identityToken, nonce?, name?, authorizationCode?, device? }` → session |
| `POST /v1/auth/google` | `{ identityToken, nonce?, device? }` → session |
| `POST /v1/auth/refresh` | `{ refreshToken }` → new session (see below) |
| `POST /v1/auth/logout` | `{ refreshToken }` → 204 |
| `GET /v1/me` | The signed-in profile and plan |
| `POST /v1/me/plan/refresh` | Checks the plan with RevenueCat now; returns the profile |
| `DELETE /v1/me` | Deletes the account, every session and the synced copy, and revokes Apple sign-ins |
| `POST /v1/webhooks/revenuecat` | Where RevenueCat reports subscription events |
| `GET /v1/sync/changes?after=&limit=&schema=` | fini Pro: records changed since a cursor → `{ changes, cursor, more, epoch }` |
| `POST /v1/sync/changes` | fini Pro: `{ schema, changes }` → `{ conflicts }`, the server's copy wherever it won |

A session is `{ accessToken, accessTokenExpiresIn, refreshToken, user }`.
Errors are `{ error: { code, message } }`.

## How sign-in works

The app gets an identity token from Apple or Google and posts it here. The
server checks the signature against the provider's published keys, the issuer,
the audience (`APPLE_AUDIENCES`, `GOOGLE_AUDIENCES`), the expiry and the nonce,
then issues its own tokens. A provider with no audience configured is off.

- Accounts are matched on provider and the provider's ID for the person, never
  on email. Apple and Google sign-ins are separate accounts for now.
- Only hashes of refresh tokens are stored. The current refresh token works
  once. The one before it also works until its replacement is first used, so
  a device whose swap reply was lost isn't signed out. If a replacement that
  was set aside that way turns up later, two copies are in different hands
  and the session ends.
- Access tokens last an hour. Every request still checks that the session is
  open, so signing out or deleting the account takes effect at once.
- With an Apple key set (`APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY`;
  see `.env.example`), an Apple sign-in's `authorizationCode` is swapped for
  Apple's refresh token, which is stored encrypted under a key derived from
  `JWT_SECRET`. Deleting the account hands it back to Apple to revoke, as the
  App Store requires. If Apple can't be reached the account is still deleted,
  and the retention job retries. Without the key, codes are ignored.
- `plan` is set by the server only. No endpoint lets a client change it.

## fini Pro

Purchases are made in the app through RevenueCat, under the fini account ID.
The server never takes the app's word for a plan:

- A plan is written in exactly one place (`refreshPlan` in
  `src/billing/plan.ts`), and only after the server has itself read the
  account's subscriptions from RevenueCat's REST API v2.
- `POST /v1/me/plan/refresh` does that for the signed-in account. The request
  body is ignored.
- The webhook only prompts a re-read for the accounts an event names. Nothing
  in an event's body is believed, so a forged event can do no more than that.
  Events are de-duplicated by ID, and a failed re-read answers 503 so
  RevenueCat sends the event again.
- If RevenueCat can't be read, nothing changes: an outage neither removes a
  plan nor grants one.
- When a paid period has ended, `GET /v1/me` and the sync routes ask
  RevenueCat again before answering, at most once every five minutes per
  account (`users.plan_rechecked_at`), so a lapsed plan doesn't mean a call to
  RevenueCat on every sync request. A plan is honoured for three days past its
  recorded end, to cover a renewal the server hasn't heard about yet.

## How long things are kept

`src/retention.ts`, run by the server a minute after it starts and then every
six hours, and by `npm run retention`:

- A month after an account stops being Pro (`users.plan_ended_at`), its synced
  copy is deleted. RevenueCat is asked again first, and an account that can't
  be confirmed is left for the next run. The account's counter carries on and
  its `epoch` goes up; a device that synced under the old epoch sends
  everything it has again.
- A month after an entry is deleted, its `data` is replaced with `{}`. Its ID
  and stamps stay, so devices still learn it is gone. Other deleted records
  are kept whole, because live entries may point at them.
- Queued Apple revocations are retried.
- Sessions that ended a month ago are deleted.

To switch it on, set in `.env.local` (see `.env.example`):

| Setting | Where it comes from |
|---|---|
| `REVENUECAT_SECRET_KEY` | RevenueCat > Project settings > API keys: a **v2 secret** key that can read customer information |
| `REVENUECAT_PROJECT_ID` | RevenueCat > Project settings (looks like `proj1ab2c3d4`) |
| `REVENUECAT_WEBHOOK_AUTH` | Any long random value. Enter the same value as the webhook's Authorization header in RevenueCat > Integrations > Webhooks, with the URL `https://<server>/v1/webhooks/revenuecat` |

Purchases from RevenueCat's Test Store cost nothing to make, so the server
ignores them unless `REVENUECAT_ALLOW_TEST_STORE=true`. `npm run dev:fake`
turns that on for local testing; never set it on a server real users reach.
Sandbox purchases from the real App Store do count by default, because Apple
reviews apps, and TestFlight testers buy, in the sandbox.

## Testing in the simulator

`npm run dev:fake` serves the same API but trusts a throwaway key and adds
`POST /dev/identity-token`, so the app can sign in without real accounts.
Without a RevenueCat key it also answers plan checks with a stand-in, and
`POST /dev/plan { provider, person, plan }` makes a pretend person (who has
signed in once) Pro or free. A restart keeps whoever is recorded as Pro.
Launch the app with `-finiDevSignIn YES`. Accounts it makes have subjects
starting `dev-`. It is not part of the build, refuses to run with
`NODE_ENV=production`, and listens on this machine only.
