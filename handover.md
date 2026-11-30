# fini handover: backup and sync

Written 2026-11-29 for whoever picks this project up next (a person or another
model). It covers where the project stands and a plan for the one large piece
still missing: **fini Pro's backup and sync**. No code was changed while
writing it.

How to read the labels:

- **[code]** checked against the code on 2026-11-29, before the second session. Paths hold; line numbers in `FiniStore.swift`, `Models.swift`, `app.ts`, `users/routes.ts` and `dev/server.ts` have since moved.
- **[rec]** a recommendation in this document. The owner has not confirmed it.
- **[open]** the owner's decision. Section 8 lists them with a suggested default.
- **[check]** believed true but not tested. Test it before building on it.

---

## 0d. Progress, sixth session (2026-11-29): the owner's decisions, and the code still owed

Sync was committed as `94f6412` and pushed to `main`. This session's work is
**not committed**.

**The owner's answers to section 8:**

| # | Answer |
|---|---|
| 1 | Sign in with Apple on the Mac (not account linking) |
| 5 | One month |
| 6 | A privacy page and a terms page, in the landing page's design, at `/privacy` and `/terms` |

**Built:**

| Piece | Where | What it does |
|---|---|---|
| Apple token revocation | `server/src/auth/apple.ts`, `users/routes.ts`, the app's `AccountViews.swift` | The app sends Apple's `authorizationCode` with the sign-in. With an Apple key set, the server swaps it for Apple's refresh token and stores it encrypted (AES-256-GCM, key derived from `JWT_SECRET`). `DELETE /v1/me` moves the token to `apple_revocations` in the same transaction as the delete, then revokes it. If Apple is down, the account is deleted anyway and the retention job retries. Without the key, nothing changes |
| Gentler refresh tokens | `server/src/auth/sessions.ts`, `AccountModel.swift`, `SessionStore.swift` | Access tokens last an hour (was 15 min). The app keeps the access token in the Keychain, so a relaunch inside the hour doesn't swap. The token before the current one keeps working until its replacement is first used, so a lost swap reply no longer signs the device out. A set-aside replacement that turns up later ends the session (two holders) |
| Fewer RevenueCat calls | `server/src/users/current.ts` | Automatic re-checks of a lapsed plan are claimed in `users.plan_rechecked_at`, at most one per five minutes per account, failures included. The app's own `POST /plan/refresh` is never held back |
| Faster pickup after subscribing again | `SyncEngine.appBecameActive`, `AccountModel.refreshWhileLapsed` | On a device that was syncing and is now free, coming forward asks `GET /v1/me` at most every 15 minutes. That route calls nothing outside the server |
| One month of keeping (decision 5) | `server/src/retention.ts`, `migrations/004_retention.sql` | See below |
| Apple sign-in on the Mac (decision 1) | `project.yml`, `Config/Fini.entitlements` (renamed from `Fini-iOS.entitlements`; the rename is staged in git), `AccountModel.canSignInWithApple`, `AccountViews.swift`, `Account/AppleSignInRequest.swift` | With the owner's go-ahead, this Mac was registered in the developer account, and Mac builds are now team-signed ("Mac Team Provisioning Profile: app.fini.Fini") and carry the entitlement. On the Mac, Apple's SwiftUI button keeps a fixed 375×30 size whatever frame it gets, so the Mac shows fini's own button (same style as Google's) that runs the same request through `AppleSignInRequest`. iOS keeps Apple's button. The app still hides the button on a build without the entitlement. Checked by launching the Mac app: the button shows, and Apple's sheet opens |
| Privacy policy and terms (decision 6): **drafts for the owner to review** | `web/src/app/privacy`, `web/src/app/terms`, `components/LegalPage.tsx`, `Footer.tsx`, `Contact.tsx` | Same bar, type and footer as the home page. Footer links on every page. The text follows the code (30 days, server-readable data, the services involved). One line holds only once the Apple key is set: "asks Apple to end fini's access" on account deletion. No legal entity, jurisdiction or contact address is invented; the contact line comes from `site.contactEmail`. Neither page has had a lawyer's eye |
| Privacy and terms links in the app | `ProSettingsRows`, new build setting `FINI_WEBSITE_URL` | Shown beside fini Pro once the setting has the site's address. Empty for now, so they are hidden |

**Retention, in detail** (`npm run retention` runs it once; the server runs it a minute after start and every six hours, from `src/index.ts` only, so tests and `dev:fake` never do):

- **Pro ended a month ago:** the account's `sync_records` are deleted. `users.plan_ended_at` is set by `refreshPlan` to the end of the last paid period, and cleared when Pro returns. Before deleting, RevenueCat is asked again, and an account it can't confirm is skipped. With no billing configured, an account recorded as Pro is never deleted. The account's `seq` carries on and `sync_accounts.epoch` goes up. The pull reply now carries `epoch`; a device whose binding has a different epoch marks everything unsent, reads from 0 and sends it all again. A binding saved before epochs existed takes the server's without re-sending.
- **Entries deleted a month ago:** `data` becomes `{}`, and the stamps and `seq` stay. Only entries, because nothing points at an entry; deleted cards, people, trips, rules and categories stay whole (migration 003 explains why). The app decodes such a record as `SyncDocument.cleared`: a copy on the device is deleted to match, and with no copy it is skipped. A live copy pushed later loses to the delete and gets the cleared copy back.
- **Apple revocations** still queued are retried.
- **Sessions** that ended a month ago are deleted.

Migration `004_retention.sql` only adds; it is **applied to production**.

**Tests:** app 109 on iOS and on the Mac (100 + 9), FiniCore 81, server 99 (81 + 18). A Release Mac build signs and builds. The server's new tests use stand-ins for Apple and RevenueCat, and touch only their own accounts.

**Checked in a browser:** `/privacy`, `/terms` and the home page's footer, on desktop and phone sizes, with no console errors; `npm run build` prerenders both pages.

**Still owed by the owner:**

- **Any other Mac** that builds fini must be registered in the developer account too (Xcode's Signing & Capabilities offers "Register Device"; `xcodebuild -allowProvisioningDeviceRegistration` does the same), or team signing fails with "Device … isn't registered". Building from the command line needs `-allowProvisioningUpdates`.
- ~~An Apple key for revocation~~ **Done 2026-11-29:** a Sign in with Apple key (configured for `app.fini.Fini`) is in `server/.env.local` as `APPLE_TEAM_ID`, `APPLE_KEY_ID` and `APPLE_PRIVATE_KEY`. The same three must be set on the host when the server is deployed. The owner keeps the `.p8` file; Apple lets it be downloaded only once. Its contents passed through a chat session, which the owner accepted.
- **The website's address** in `FINI_WEBSITE_URL` (`project.yml`), so the app links the policy and terms, and **a contact address** in `web/src/lib/site.ts`. The RevenueCat paywall should link the same two pages.
- The earlier items in section 10 (RevenueCat keys, hosting, webhook, paywall, `appl_` key).

**Run for real afterwards (same day):**

- **Apple sign-in on the Mac, against `npm run dev` (real Apple token check).** The owner finished Apple's sheet by hand (it belongs to macOS and may ask for Touch ID). The server verified Apple's identity token and made the account; the app showed it "via Apple", free plan. No Apple refresh token was kept, as expected without the Apple key. Then **Delete account** in the app removed it: no Apple identities and no queued revocations were left. The owner's Apple ID still lists fini, since nothing could be revoked without the key. To drive the Mac app's sidebar in the background, select the `AXRow`, not the cell.
- **Cleared entries and the wipe, end to end on two simulators against `dev:fake`.** iPhone 17 (with `-finiDemo`) and iPad Pro 11 (M5) (blank), signed in as the dev person, both got the same 9 entries. With the iPad closed, Lunch was deleted on the iPhone. The server's own `stripDeletedEntries` was then run for that account with the clock 31 days ahead, which cleared Lunch's data. The reopened iPad deleted its live copy of Lunch to match, with nothing left unsent, and the server kept the cleared copy. Next the plan was set to free and `wipeLapsedAccounts` was run 31 days ahead (with a stand-in RevenueCat reporting no subscription). It deleted all 24 records and moved the epoch from 1 to 2. With Pro back and both apps relaunched (`-finiCheckPlan YES`), both devices re-sent everything within about a minute. The server again held the same 24 records, both stores matched entry for entry, and nothing was doubled or unsent. As designed, the deleted Lunch came back with its data, because devices re-send their full copies; the next retention run clears it again. The scripts were throwaway; the dev account was deleted, fini was uninstalled from both simulators, and they were shut down.

- **Apple token exchange and revocation, for real (after the key went in).** A made-up code sent to Apple's token endpoint came back `invalid_grant`, so Apple accepts the key's client secret. Then, against the real server (`tsx src/index.ts`, which logged "Apple sign-in revocation: ready"), the owner finished Apple's sheet on the Mac. The server swapped the code with Apple and stored the refresh token encrypted. **Delete account** in the app removed the account and its identity, left nothing in `apple_revocations` and logged no failure. The owner then saw fini gone from their Apple ID's Sign in with Apple list, so Apple acted on the revocation. No real Apple identities are left in the database.

**Still not tested for real:** nothing on the Apple side. The retention job's retry of a revocation that failed has only been tested with a stand-in for Apple.

## 0e. RevenueCat and the App Store, set up and proven (2026-11-30)

**Set up by the owner, with guidance:**

- `REVENUECAT_SECRET_KEY` (v2, Customer information read) and `REVENUECAT_PROJECT_ID` (`proj8830f3a2`) are in `server/.env.local`. The server logs "plans are verified with RevenueCat". The key cannot read project configuration, which the server doesn't need.
- App Store Connect: app record for `app.fini.Fini` (iOS and macOS, SKU `fini`, name "fini - free budget manager"). Subscription group "fini Pro" (display name "fini Pro", custom app name "fini") with `app.fini.pro.monthly` (₹99 base, India) and `app.fini.pro.yearly` (₹799). Each has a duration, prices, localization and a **stand-in review screenshot** (`app-store/review-2034x1398.png`, the welcome screen). Replace it with a screenshot of the real paywall before submitting. The Paid Apps agreement is active.
- RevenueCat: an App Store app for `app.fini.Fini`, using the team's existing In-App Purchase key and App Store Connect API key (from the owner's earlier app). Both App Store products are attached to the `fini_pro` entitlement and to the `$rc_monthly` and `$rc_annual` packages of the `default` offering, next to the Test Store ones. The App Store public key is `appl_SSTwsxFzyYoqNLToPtNvpDRmQeZ` (public, safe to keep here). **It is not in `project.yml` yet:** Release builds point at `finiapi.anoy.cc`, so it goes in once the server is deployed.
- A sandbox tester, "fini Tester", country United States. The Mac had an older sandbox account (from the earlier app, Indian store) signed in under App Store > Settings > Sandbox Account; the owner signed it out.
- Apple's server notifications URL from RevenueCat into App Store Connect: asked for, not confirmed.

**Proven on the Mac (Debug build with the `appl_` key passed on the xcodebuild command line, `-finiInMemory`, against the real server on localhost):**

- The first real **Google sign-in on the Mac** worked.
- The paywall (RevenueCat's placeholder, no paywall designed) listed both App Store products with Apple's prices.
- A sandbox purchase of Monthly went through. RevenueCat recorded an active App Store sandbox subscription for the fini account ID.
- The server's own `refreshPlan`, run for that account with the real RevenueCat key, returned Pro (`app_store`) and stored it. `plan_product` holds RevenueCat's internal product ID (`prod…`), not the store's product ID; nothing reads it for anything else.

Things that went wrong on the way, each the dashboard's setup and now fixed: offering packages with no App Store products (RevenueCat SDK error 23, "no App Store products registered"); products in Missing Metadata (Apple returns nothing); App Store products not attached to `fini_pro` (purchase recorded, no entitlement).

**Sign in with Apple on the Mac failing with `AKAuthenticationError -7071` (found and cleared the same day).** Not a fini bug. The system log (`/usr/bin/log show --predicate 'process == "akd"'`; plain `log` is a zsh builtin) showed a sign-in session opened at 21:58 that `akd`, macOS's sign-in service, never closed: the app had been quit while Apple's sheet was up. After that, every request was refused at "Requesting clearance to authorize" with -7071, which means a sign-in is already in progress. The owner ran `killall akd AKAuthorizationRemoteViewService` (the agent's shell sandbox can't signal system processes); that reset the session, and the next attempt opened Apple's sheet and signed in. The test account was then removed with **Delete account** in the app, and Apple's revocation went through. **When testing, never quit fini while Apple's sheet is open.** If -7071 comes back, run that command, or log out and in. Launching the app's binary directly (not with `open`) also fails; use `open -n --stdout … --stderr …` to keep its log.

**Cleanup:** both accounts made while testing (the Google one with the sandbox purchase, and an Apple one from the evening before) were deleted with the server's own `deleteUser`; the Apple one's token was revoked with Apple (1 revoked, 0 failed). No real identities and no queued revocations are left. The sandbox customer stays in RevenueCat, which is harmless.

**Not tested:** the app noticing the purchase and showing Pro by itself (the relaunch lost the in-memory session before it could); the webhook (needs the deployed server); a purchase on iPhone.

**Safety of the retention job on this Mac:** `npm run dev` runs `src/index.ts`, so its timer runs against the production database. With no RevenueCat key (as in `.env.local` today) it deletes no synced copies at all. It still clears month-old deleted entries and month-old sessions, which is what the hosted server will do anyway.

## 0c. Progress, fifth session (2026-11-29): Milestone 5, the proof

**All five checks of Milestone 5 pass.** Backup and sync is built end to end
and proven on two simulators against `npm run dev:fake`. Nothing is
committed. The test counts are unchanged: app 100, FiniCore 81, server 81.

**Setup.** iPhone 17 and iPad Pro 11 (M5), iOS 26.2, neither with fini installed beforehand. The iPhone had `-finiDemo YES`; both had `-finiDevSignIn YES -finiToday 2026-12-05`. A script compared the two stores' live entries (ID, amount, day, title, occurrence key, estimate flag), doubled occurrences, and unsent rows, straight from each simulator's SQLite file.

| # | Check | Result |
|---|---|---|
| 1 | The blank iPad signs in and shows the iPhone's data | It left setup by itself and showed the same figures: ₹35,751 left, ₹46,300 in the bank, the card at ₹8,000, ₹500 owed, and the split lunch. Both stores had the same 9 entries |
| 2 | An entry on one device appears on the other | A ₹300 expense added on the iPhone was in the iPad's store **41 s** later, with no action on the iPad |
| 3 | Server down, edits on both, server back | With the server stopped, the iPhone added ₹200 and the iPad added ₹750 (a Goa split three ways). Each showed 1 unsent row. Once the server was back, both reached the same 12 entries in **101 s** with no action: each sends at its next minute tick and receives at the one after. Both showed ₹35,334.33 left, ₹45,050 in the bank and ₹1,333.33 owed |
| 4 | Relaunch both with a later date | Relaunched together with `-finiToday 2027-01-10`. Each posted January's Salary, Netflix and Rent by itself before syncing. Afterwards each device and the server held every occurrence **once**, and the server's record count rose by exactly 3 |
| 5 | Switch back to free | After `POST /dev/plan … free`, the iPhone's Sync now got `pro_required`, re-checked the plan, and showed Free and "Sync: Part of fini Pro". The iPad followed at its next tick. Both kept the same 15 entries, and the server's count stayed at 38 |

**Found and fixed during the run:**

- **Restarting `dev:fake` used to switch pretend people to free.** Its stand-in kept the Pro list only in memory. After the restart for check 3, the apps' next plan check (they re-check whenever RevenueCat on the device disagrees with the server) recorded the account as free, which silently paused sync. `dev/server.ts` now reloads the list at startup from the plans recorded for `dev-` people. This was verified by restarting it again: the plan stayed Pro. The README was updated, and the Milestone 5 step about re-sending `/dev/plan` after a restart no longer applies.

**Seen, not changed (it predates sync):**

- Splitting ₹200 three ways shows ₹66.67 shares, and the headline then reads ₹35,334.33. This comes from the split maths, not from sync, and both devices agreed to the paisa.

**Cleanup:** the dev account was deleted, so no dev accounts or sync rows are left. fini was uninstalled from both test simulators, which were then shut down.

**What remains before sync can ship** (none of it is Milestone work; see sections 8 and 10):

- **Decision 1:** the Mac can't reach an account made with Sign in with Apple.
- **Decision 5:** how long the server keeps data.
- **Decision 6:** the privacy policy wording about server-readable data.
- **Refresh-token swaps:** sync renews the session more often (0a).
- **RevenueCat:** `requirePro` re-asks it on every request once a plan has lapsed (section 10).
- **Not tested here:**
  - real RevenueCat keys
  - a real Apple or Google sign-in
  - a hosted server
  - resuming after subscribing again: after a purchase the app calls `verifyPlan`, but a plan switched back to Pro on the server only reaches the app at its daily check, or at launch with `-finiCheckPlan YES`

## 0b. Progress, fourth session (2026-11-29): Milestone 4

**The sync screens are done and were checked on iPhone, iPad and Mac.**
Nothing is committed. The app has 100 tests (3 new); FiniCore and the server
still have 81 each. Milestone 5 (the full proof on two simulators) is what
remains of the plan. Much of it was done along the way (see 0a and below).

**Decision 3 used its suggested default.**

- **Erase all data while this device syncs** (signed in, Pro, and bound to the account): `SyncEngine.eraseEverywhere` → `FiniStore.eraseThroughSync`. Every entry, rule, card, person and trip is soft-deleted, the profile is reset to a fresh setup (touched, not deleted), categories stay, and the changes are sent. Every device goes back to setup.
- **Signed in and Pro, but not yet bound:** erase clears this device only. The message says the account's data will then come in.
- **Otherwise:** the old device-only erase.
- The confirmation text differs for each case (`SettingsView.eraseMessage`).

**What was built:**

- `Features/Account/SyncViews.swift`:
  - `SyncSettingsRow` sits in the account block, under the signed-in row. Its status reads:
    - "Up to date. Synced N ago", which updates live
    - "Syncing…"
    - "Couldn't reach fini's server. It will try again."
    - "Part of fini Pro" / "Sync is part of fini Pro"
    - "Update fini on this device to keep syncing"
    - "Sync ran into a problem…"
    - "Off on this device until you choose what to keep", with a Choose button
  - The row also has Sync now, with a spinner while a round runs.
  - `SyncChoiceSheet` covers three cases, with different wording: both have data; the data belongs to another account; and that account is empty, where the button reads "Replace and start empty".
- **The choice sheet opens by itself.** It opens once, as `AppSheet.syncChoice` from `RootView`, when the status becomes `needsChoice` and nothing else is showing. "Not now" or swiping it away sets `choiceDismissed`; Settings' Choose reopens it, and a new question resets it.
- New engine pieces: `boundUserID`, `erasesEverywhere`, `choiceDismissed`, `dismissChoice()`, `eraseEverywhere(today:)`, and `Choice.otherAccount(accountHasData:)`.
- **Wording:**
  - The text that promised sync in the future tense now uses the present: the sign-in sheet, setup's account and Pro steps, and the "Pro on its way" alert. The alert, shown only in builds with no store, now says Pro "isn't available in this version of fini yet".
  - The note under the account block and the delete-account dialog now say what happens to the server's copy when this device syncs.
- **Bug fixed (it predates sync):** on iPad, the "Erase all data" dialog never appeared. It was attached to the whole scrolling page, which iPad shows as a popover with nothing to point at. It is now attached to the button.

**Checked by hand against `dev:fake`:**

- **iPhone:**
  - A free account shows "Part of fini Pro".
  - After the account became Pro: "Up to date. Synced 16 sec ago", and the syncing footnote.
  - The erase dialog shows the "every other device" text.
  - Erasing sent the iPhone back to setup, and the iPad followed within the minute.
- **iPad:**
  - It still held a link to the deleted test account, so signing in opened the choice sheet by itself ("This device's data belongs to another account").
  - "Not now" left "Off on this device…" with Choose.
  - Choose then "Replace this device's data" showed the iPhone's data, and the iPad sent nothing of its own.
  - The fixed erase dialog appears.
- **Mac (in-memory store and session):**
  - Signing in during setup took the account and left setup.
  - The Settings row lays out correctly, and Sync now shows "Syncing…".

**Cleanup:** the dev account was deleted, so no dev accounts or sync rows are left. fini was uninstalled from the iPad simulator (it wasn't installed before). The iPhone simulator's store was put back from a copy taken just before the erase, with its sync link removed. It still holds a session for the deleted account, so fini will say it was signed out next launch.

**Still open:**

- Decision 1: the Mac can't reach an account made with Sign in with Apple, yet the Pro wording promises iPhone, iPad and Mac.
- The extra refresh-token swaps (0a).
- Milestone 5's remaining checks: stop the server and edit on both devices; relaunch both with a later `-finiToday` and see each recurring item posted once; switch the account back to free and see sync pause with nothing lost.

## 0a. Progress, third session (2026-11-29): Milestone 3

**The engine is done and works between two simulators.** Nothing is committed.
Milestone 4 (the screens) is next. The app now has 97 tests (19 new in
`FiniTests/SyncEngineTests.swift`); FiniCore and the server still have 81 each.
Both platforms build.

**What was built:**

- `Fini/Sync/SyncEngine.swift`: `@MainActor @Observable`. It has `status` (`off`, `idle`, `syncing`, `unreachable`, `proRequired`, `upgradeRequired`, `failed`, `needsChoice(.accountHasData | .otherAccount)`), `lastSyncedAt`, `syncNow()` and `replaceThisDevice()`. It also takes the app's lifecycle calls: `appBecameActive`, `appWentToBackground`, `localSaveHappened`, `accountChanged`, `accountDeleted` and `storeErased`.
- `Fini/Sync/SyncServer.swift`: the `SyncServer` protocol, and `HTTPSyncServer`, which gets its token through `AccountModel.authorizedClient()`. That is the one renewal path. A 401 on a sync request goes back through `AccountModel.requestFailed`.
- `Fini/Sync/SyncBinding.swift`: the bound account, the cursor and `lastSyncedAt`, kept in `UserDefaults` (in memory for tests and `-finiInMemory`).
- `FiniStore` now has a save hook. `onLocalSave` fires only when a save changed something, and not inside `silencingLocalSaves`. The engine wraps all of its own work in that, the poster run included, so a round can't start another round.
- New store methods: `hasUserData`, `markAllUnsent`, `prepareToKeepThisDevice(over:)`, `removeUserDataForReplace`, `keepFurthestPostedThrough`.
- Wiring:
  - `FiniApp` creates the engine. It never runs rounds by itself under tests, and it stays off on a temporary store.
  - `RootView` calls `appBecameActive` at launch and when the app comes forward, `appWentToBackground` when it goes back, and `accountChanged` whenever `account.user` changes.
  - Settings' erase calls `storeErased()`, and delete-account calls `accountDeleted()`.

**When rounds run:**

- When the app comes forward, then every 60 s while it is open.
- 3 s after the last local save.
- When the account or plan changes.
- After a `400`, `413`, an unreadable reply or another server error, automatic rounds wait 15 minutes. A manual `syncNow()` doesn't wait.
- `pro_required` asks `AccountModel` to check the plan once, and pauses until the account changes. A `429` counts as offline.

**Rules the engine keeps (each has a test that fails if it's broken):**

- **Conflicts before marking sent.** The server's winning copies are applied first, by the merge rule, and only the rest are marked sent. Otherwise a tie at stamp 0 with different data would be skipped as an echo, and the two devices would differ for good. The test is `aTieAtStampZero…`, and it failed when the order was swapped.
- **Bound before the first send.** If the first send fails, the next round is a normal one, not a question. The test is `aFailedFirstSend…`, and it failed when the binding moved after the send.
- **Decided after the last await.** The user ID is re-checked after every await. Signing out mid-round applies nothing.
- **No automatic rounds while a choice waits,** so the whole account isn't pulled from 0 every minute.
- **Duplicates while paging.** A record seen twice while paging keeps only its latest copy.

**Decision 2 used its suggested default.**

- Both the device and the account have data → `needsChoice(.accountHasData)`, and nothing is sent or applied.
- `replaceThisDevice()` pulls first. Then, with no await in between, it calls `onWillReplace` (RootView closes sheets and goes Home), hard-deletes this device's own data, and applies the account's.
- There is no "Not now" method. The status simply stays `needsChoice` until the person acts or the account changes; Milestone 4 decides how that looks.

**Tried on two simulators (iPhone 17 Pro and iPad Pro 11, iOS 26.2) against `npm run dev:fake`:**

1. The iPhone, with its existing data, signed in with the dev Google button. It was made Pro with `POST /dev/plan` and relaunched with `-finiCheckPlan YES`. It sent 25 records by itself, so the Swift JSON passes the server's checks.
2. The blank iPad signed in from setup with the same button. It left setup by itself and showed the iPhone's ₹127,498.
3. A ₹500 expense added on the iPad reached the server within seconds. It appeared on the iPhone, untouched, within the minute (₹126,998).

Then the `dev-tester` account was deleted, which removed its sync rows; no dev accounts or sync rows are left. Both simulators still hold a session for that deleted account, so the app will say it was signed out at its next launch.

**Not yet tested:** a conflict between two devices over HTTP (it is covered only by the in-memory server), the Mac app, Replace done through the UI, and Milestone 5's checks 3 to 5.

**For Milestone 4 and the owner:**

- **Erase all data while signed in and Pro currently brings the data back.** Erase clears the binding, the store is then blank, and the next round takes the account's. That is a "device only" erase. Decision 3's default, "erase everywhere", is still to build.
- **Replace into an empty account.** In the `.otherAccount` case, "Replace" against an account with no data leaves the device empty. Word the choice sheet with care (decision 2).
- **More token swaps.** The access token lives only in memory and expires after 15 minutes. While the app is open, a sync round renews it roughly every 15 minutes, and the first round after each cold launch renews it too. Each renewal swaps the refresh token, where before the app swapped about once a day. A reply lost mid-swap signs the device out, so that is now likelier. Possible fixes: keep the access token in the Keychain, or let the server accept the previous refresh token for a short grace window.
- **Wording for the Settings row:** "up to date" plus `lastSyncedAt`, "syncing", "couldn't reach the server", "sync is part of fini Pro", "update fini to keep syncing", and "sync waits for your choice".

## 0. Progress, second session (2026-11-29)

**Milestones 0, 1 and 2 are done.** Nothing is committed. Milestone 3 (the
engine) is next. Decision 2 is needed for its "ask" rows. Sections 1 to 9
below are the original plan, with notes added where this session settled
something.

| Suite | Before | Now |
|---|---|---|
| App (`FiniTests`, Mac) | 61 | 78: 2 SwiftData probes, 15 sync store tests |
| FiniCore | 74 | 81: merge cases, stamps, derived IDs |
| Server | 44 | 81: 37 in `test/sync.test.ts` |

Both platforms build.

**Decision 7 (Neon branch):** the owner chose **production**. `003_sync.sql`
has been applied to the `production` branch. The sync tests run there and
remove what they create.

**What was built:**

- **Server.**
  - `migrations/003_sync.sql`.
  - `src/sync/merge.ts`: the rule, the clock clamp, and copy comparison.
  - `src/sync/repo.ts`: pull, and push under the account row lock.
  - `src/sync/routes.ts`: zod checks, limits, `requirePro`, a 1 MB reader mounted ahead of the 16 kB one, and a per-account rate limit.
  - `src/users/current.ts`: the one plan check, used by `GET /v1/me` and `requirePro`.
  - `createApp` takes `syncRequestsPerMinute` (default 120) and `syncRecordLimit` (default 100,000).
  - Error codes:
    - `403 pro_required`
    - `403 record_limit`
    - `409 upgrade_required`
    - `400 bad_request`: the whole batch is refused
    - `413`: the body is over 1 MB
- **Dev server.**
  - With no RevenueCat key, a stand-in answers from memory.
  - `POST /dev/plan {"provider","person","plan":"pro"|"free"}` switches a pretend person who has signed in once. It then calls the real `refreshPlan`.
  - Restarting the server forgets the list.
  - Smoke-tested by hand: free gets `pro_required`, the switch works, and the throwaway account was deleted.
- **App.**
  - FiniCore `Sync.swift`: `SyncStamp` (milliseconds, and `next` only moves forward), `SyncMerge`, and `DerivedID` (UUID v5).
  - `isSynced: Bool = false` on all 8 models.
  - `touch` and `softDelete` move stamps forward and mark the row unsent.
  - Model initialisers cut stamps to whole milliseconds.
  - Derived ID and stamp 0 for the profile, seeded categories and posted entries.
  - `adoptDerivedIDsIfNeverSynced()` runs at launch (`FiniApp`).
  - `Fini/Sync/SyncDocuments.swift`: `SyncChange`, one doc per collection, and the JSON.
  - `Fini/Data/FiniStore+Sync.swift`: `unsentChanges`, `allChanges`, `markSynced`, and `applySynced`, which applies in place, in collection order, skips echoes, replaces shares, and keeps the larger `postedThroughDayKey`.
  - Debug launch argument `-finiCheckPlan YES`: calls `verifyPlan()` at launch.

**[check] items, now tested:**

- **Inserting a duplicate unique `id` replaces the row.** One row remains, holding the second insert's values (`SwiftDataProbeTests`). So apply must always look the row up first, and it does.
- **Changing `id` in place is safe.** Entries and rules still point at the row after a save and a reload in a fresh container. So 6.4's first option was built; the translation fallback is not needed.
- **Today's store opens with `isSynced` added.** A store saved by the app before this session (iOS simulator, 7 entries) opened under the new build. Every row read `isSynced = 0`. The profile and categories took the derived IDs, matching the vectors, and the entry→category links were unchanged. The simulator's fini store has been migrated this way; a copy of the old store is in this session's scratchpad only.
- **The write audit (Milestone 2) is done.** Every model write in `Features/`, `Services/` and `App/` goes through a `FiniStore` method. The only exception is the poster's `postedThroughDayKey`, which is deliberate and now documented on `FiniStore`.

**Choices made while building, for the next person to know:**

- **"Never synced" is read from the store:** no row has `isSynced == true` (`FiniStore.hasEverSynced`). There is no binding yet, so there is no flag in `UserDefaults`. "Delete account marks every row unsent" makes this false again, which is harmless: adopting derived IDs does nothing to rows that already have them.
- **`applySynced` takes every record it is given,** except echoes: a record identical to an already-synced row is skipped. Deciding whether to take a record when the local row has an unsent change is the engine's job (Milestone 3). Use `SyncMerge.deviceWins` with the local row's stamps as the device and the record's as the server.
- **Server copies are compared by deep-equal on `data`,** so key order doesn't matter. When the server wins, nothing is written and no number is taken. Sending a batch twice therefore takes no new numbers.
- **A tie on `createdAt` can list in either order.** Rows made in the same millisecond tie once `createdAt` is cut to milliseconds; the poster makes several at once. Two devices may then list tied rows in a different order. The money is the same. Added to section 9.

**For Milestone 3:**

- The engine needs a way to get an access token from `AccountModel`; `validAccessToken()` is still private.
- The first-sync table, the binding and cursor, and the save hook are all still to build.
- The in-memory stand-in server for engine tests can reuse `SyncMerge`. Test the "pointer cannot be resolved" log path as well.

---

## 1. The short version

fini is a local-first budget planner for iPhone, iPad and Mac. Everything a
person enters lives in a SwiftData store on the device. Accounts (Apple and
Google sign-in) and a paid plan, fini Pro (RevenueCat), are built and optional.

**Pro currently unlocks nothing.** The server stores who you are and whether
you are Pro. It stores none of your entries, cards, trips or rules. The app's
own banner says so: "Pro will back up your data and keep it in step across
your iPhone, iPad and Mac" ([ProViews.swift:224](main-app/Fini/Features/Pro/ProViews.swift:224)).
Building that is the job.

The plan in one paragraph **[rec]**: the server gets one table of records per
account and two endpoints, "send my changes" and "give me changes since X".
Each record is a whole row (an entry, a card, a rule) as JSON, keyed by the
UUID the app already gives it. When two devices change the same row, the later
change wins, and a delete always wins. The app marks rows it has changed, sends
them when it can, and applies what comes back in place. Only accounts the
server itself has confirmed as Pro may use the endpoints.

Six milestones are in section 7. Milestones 0 to 2 can go ahead on the
suggested defaults. The one thing to ask the owner first is whether to make a
Neon branch for development (decision 7 in section 8). *Answered: stay on production; see section 0.*

---

## 2. Ground rules

These come from the owner and from things that went wrong earlier.

- **Do not commit or push unless asked.** The owner makes the commits. Sync is committed (`94f6412`, on `main`); the sixth session's work is uncommitted in the tree (section 0d). Never `git clean`, `git checkout .` or `git stash` it away.
- **Do not install on the owner's phone unless asked.** Each request covers one install.
- **No secrets in chat, in this file, or in command output.** Never print `server/.env.local`. To see what is set, list the names only. Keys that the owner still owes go into that file by the owner's hand.
- **The owner's email address is private.** It is not the site's contact address and is never sent to an outside service.
- **Stores already exist on the owner's phone.** A new stored property on a model must be optional or have a default written on its declaration, or that store will not open ([Models.swift:11](main-app/Fini/Data/Models.swift:11)).
- **`FiniStore` is the only thing that writes to the database** ([FiniStore.swift:37](main-app/Fini/Data/FiniStore.swift:37)). Keep it that way; sync depends on it.
- **The only Neon branch is `production`,** and the server tests write to it (section 4).
- **Code comments are plain language.** Say what the code does and why, in short sentences. Match the files around you.
- **Product decisions already made are not reopened** unless the owner raises them (section 3.4).

---

## 3. The project as it stands

### 3.1 Layout [code]

```
fini/
├── handover.md            this file
├── fini-showcase.mp4      30 s product video (committed)
├── .claude/launch.json    preview config "fini-web" for the website
├── main-app/              the Xcode app
│   ├── project.yml        XcodeGen spec, the source of truth for Fini.xcodeproj
│   ├── Config/            Info-Debug.plist, Info-Release.plist, Fini-iOS.entitlements
│   ├── Fini/
│   │   ├── App/           FiniApp, RootView, AppModel, Today
│   │   ├── Data/          Models, FiniStore, Persistence, DemoData
│   │   ├── Services/      RecurringPoster, NotificationScheduler
│   │   ├── Account/       AccountAPI, AccountModel, SessionStore, GoogleSignIn
│   │   ├── Pro/           ProModel, RevenueCatClient
│   │   ├── DesignSystem/  Theme and shared components
│   │   └── Features/      Home, AddEntry, Onboarding, Recurring, Cards, People,
│   │                      Trips, Breakdown, Confirm, Hub, Account, Pro
│   ├── FiniTests/         61 tests (Swift Testing)
│   └── Packages/FiniCore/ pure Swift money maths, 74 tests
├── server/                Express API (TypeScript), 44 tests, see server/README.md
└── web/                   landing page (Next.js), see web/README.md
```

Git state: `main` is at `94f6412 Add accounts, fini Pro, and backup and sync across devices`, pushed to origin. The sixth session's changes (section 0d) are uncommitted. The tree above predates sync; `main-app/Fini/Sync/` and the sync tests are in it too.

### 3.2 What works [code]

| Area | State |
|---|---|
| The app, local only | Complete: onboarding, Home, add and edit entries, recurring rules that post by themselves, credit cards, people and splits, trips, forex per trip, estimates to confirm, breakdown, settings, notifications |
| Accounts | Apple and Google sign-in, both optional. Guests use the app free. The app keeps working offline after sign-in. Sign out and delete account work |
| Server | `GET /health`, `POST /v1/auth/apple\|google\|refresh\|logout`, `GET /v1/me`, `POST /v1/me/plan/refresh`, `DELETE /v1/me`, `POST /v1/webhooks/revenuecat` |
| fini Pro | Paywall, restore, Customer Center on iPhone and iPad, purchases filed under the fini account. The server decides the plan by reading RevenueCat itself |
| Website | One page, builds and lints clean |

### 3.3 What is not proven, and what is not built

Not proven:

- **The server has never read a real RevenueCat project.** `REVENUECAT_SECRET_KEY` and `REVENUECAT_PROJECT_ID` in `server/.env.local` are empty **[code]**. Tests use a stand-in.
- **No real account can be Pro on any server today.** With those two settings empty the server has no billing. *Since the second session the dev server answers with a stand-in instead and `POST /dev/plan` makes a pretend person Pro (section 0).*
- Nobody has completed a real Apple or Google sign-in. Google's page accepted the client ID; that is as far as it went.
- The Pro screens were only tried on the iPhone simulator.
- Nothing is deployed. The API's address will be `https://finiapi.anoy.cc`.

Not built:

- **Backup and sync** (this document).
- Telling Apple when an account that used Sign in with Apple is deleted (token revocation). The App Store asks for this.
- A privacy policy page.

### 3.4 Product decisions already made

Confirmed by the owner. Do not reopen them.

- Home's headline is "Left this month".
- One home currency, chosen at setup.
- Trips have members and an optional budget.
- Minimum OS: iOS, iPadOS and macOS 26.
- A salary paid in another currency is an income that "changes each time": it posts as an estimate and the owner types the rupees that landed.
- Forex is a balance on a trip, kept apart from the headline. **Rates are never fetched.** The app stores the two amounts the person types.
- Sign-in is optional and skippable; so is the step that offers Pro.

Defaults chosen during the build and never confirmed (all in the code):

- Pro needs an account; a guest signs in before the paywall.
- Apple and Google sign-ins are separate accounts. Nothing merges by email.
- A plan is honoured for 3 days past its recorded end.
- Refresh tokens work once; the app renews its session at most once a day.
- Sign in with Apple is on iPhone and iPad only; the Mac build is ad-hoc signed.

---

## 4. Running things

These commands were used in earlier sessions on this machine (Xcode 27.2,
XcodeGen 2.44.1, Node 24). The build-folder paths are examples.

### App (run from `main-app/`)

```bash
xcodegen generate
```

Needed after changing `project.yml`. Source folders are synced, so adding a
Swift file needs no regenerate.

```bash
swift test --package-path Packages/FiniCore
```

```bash
xcodebuild -project Fini.xcodeproj -scheme Fini -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.2' -derivedDataPath build/dd build
```

```bash
xcodebuild -project Fini.xcodeproj -scheme Fini -destination 'platform=macOS' -derivedDataPath /tmp/fini-dd-mac -allowProvisioningUpdates test
```

**The Mac test run hangs if its build folder is inside `~/Documents`,** where
this repo lives ("The test runner hung before establishing connection"). Point
`-derivedDataPath` at any folder outside `~/Documents`. iOS Simulator builds
are not affected.

Build both platforms at every step. An iOS-only API breaks the Mac build
without any warning on the iOS side.

Debug launch arguments [code] ([Persistence.swift:38](main-app/Fini/Data/Persistence.swift:38)):

| Argument | Effect |
|---|---|
| `-finiToday 2026-12-05` | Pins "today". This is how date-driven behaviour is tested |
| `-finiReset YES` | Wipes the store at launch |
| `-finiDemo YES` | Fills an empty store with sample data |
| `-finiInMemory YES` | Keeps data in memory only (tests always do) |
| `-finiDevSignIn YES` | Sign-in buttons use made-up identities from the dev server |
| `-finiAPI http://localhost:8787` | Points the app at another server for this run |
| `-finiCheckPlan YES` | Asks the server for the plan at launch (picks up `POST /dev/plan`) |

### Server (run from `server/`)

```bash
npm run build
```

```bash
npm test
```

```bash
npm run dev:fake
```

`dev:fake` is the real API with a made-up identity provider, on
`127.0.0.1:8787`. With `-finiDevSignIn YES` the app signs in as the pretend
person `tester`, so **two simulators that sign in with the same button are the
same account** ([dev/server.ts:36](server/dev/server.ts:36)). The Apple button
and the Google button give two different accounts, as they do for real. That
is the two-device test bed for sync.

- Debug builds of the app point at `http://localhost:8787`; Release at `https://finiapi.anoy.cc` ([project.yml](main-app/project.yml)).
- `npm test` and `dev:fake` write to the Neon `production` branch. Tests remove what they create; `dev:fake` accounts (subjects starting `dev-`) are left behind and should be removed after use.
- Migrations live in `server/migrations/` and run with `npm run migrate` (built) or `npm run migrate:dev`, over `DATABASE_URL_UNPOOLED`.

### Quirks of this Mac

- `~/.npm` has root-owned folders and `~/.cache` is root-owned, so `npm`, `npx` and `neon` fail with `EACCES`. Check with `ls -ld ~/.cache`. If it is still owned by root, export `npm_config_cache` and `XDG_CACHE_HOME` to folders you own in every shell that runs those tools. The real fix needs the owner's password and is theirs to run.
- The Neon CLI cannot open its browser sign-in from a shell without a terminal. Run `neon login` in the background and give the owner the address it prints.
- `server/.claude/skills/` holds the `neon` and `neon-postgres` skills for database work.

---

## 5. How data is stored today

Everything in this section is **[code]**. Sync is built on these facts.

**Eight models** in [Models.swift](main-app/Fini/Data/Models.swift): `Profile`,
`SpendCategory`, `Persona`, `CreditCard`, `Trip`, `RecurringRule`,
`LedgerEntry`, `SplitShare`. Each has `id: UUID` (unique), `createdAt`,
`updatedAt` and `deletedAt`, and conforms to `SyncedModel` (line 15).

**Nothing is hard-deleted in normal use.** A delete sets `deletedAt`
(`FiniStore.softDelete`, line 65). Every screen reads through a `live`
predicate. The one exception is "Erase all data" (`eraseEverything`, line 520).

**Every write goes through `FiniStore`** and stamps `updatedAt` (`touch`, line
61). One write is known to skip it: `RecurringPoster` sets
`rule.postedThroughDayKey` without calling `touch`
([RecurringPoster.swift:26](main-app/Fini/Services/RecurringPoster.swift:26)).
For sync that turns out to be right (trap 4 in section 6.8). **[check]** A
quick search found no others, but it only looked for assignments through a
handful of variable names (`entry.`, `rule.`, `card.` and so on). It would
miss a differently named variable or a change to a list such as
`trip.members`. Milestone 2 includes a proper audit. *Done in the second session: no other writes (section 0).*

**Relationships are object references, not IDs.** An entry points at its
category, card, trip, payer, counterparty and rule. A trip holds its members.
An entry owns its split shares. Rules point at a category and a card.

**Deleted rows are still referenced.** Deleting a card or a person leaves
their entries pointing at the deleted row, and the maths relies on that: an
expense whose `card` is set counts against the card, and one whose `card` is
nil counts against the bank (`FiniStore.apply`, line 214).

**Money is whole minor units** (`Int`), days are `yyyymmdd` integers, enums
are raw strings. No floating point.

**Recurring items post by themselves.** `RecurringPoster.run` runs at launch
and whenever the app comes forward. Each posted entry carries
`occurrenceKey = "<rule UUID>|<dayKey>"` (`BudgetEngine.occurrenceKey`,
[BudgetEngine.swift:197](main-app/Packages/FiniCore/Sources/FiniCore/BudgetEngine.swift:197)).
An occurrence whose key already exists on any row, deleted or not, is never
posted again. A rule whose amount varies posts an estimate; `FiniStore.confirm`
(line 465) later replaces it with the real figure.

**Each device makes its own starting rows.** `ensureProfile` (line 116)
creates the profile with a random UUID, stamped now. `seedCategoriesIfNeeded`
(line 155) creates 15 categories with random UUIDs. There is no screen for
adding or editing categories, so every install has exactly those 15.

**Lists are ordered by `createdAt`** (Home, cards, people, rules). `updatedAt`
is read by nothing except one test. *Sync now reads it as the record's stamp.*

**Device-only preferences** (appearance, reminder switches and time) are in
`AppStorage`, outside the store.

**The number that must stay right** is `FiniStore.budgetSummary(today:)` (line
508): Left this month = bank balance − owed on cards + net owed by people +
income still expected this cycle − bills still to come this cycle.

---

## 6. The sync design

Everything here is **[rec]** unless marked otherwise.

### 6.1 The acceptance test for all of it

> Two stores that have synced through the server give the same
> `budgetSummary(today:)`, the same balance for every person, and the same
> status for every card.

Every milestone from 2 onward is tested against that. A sync that moves rows
but leaves two devices showing different money has failed.

### 6.2 What is synced

Seven collections. Each record is one row as JSON.

| Collection | Model | Fields beyond the common ones |
|---|---|---|
| `profile` | `Profile` | displayName, currencyCode, openingBalanceMinor, openingDayKey, cycleStartDay, onboardingDone |
| `category` | `SpendCategory` | name, symbol, colorHex, kind, sortOrder, isArchived |
| `persona` | `Persona` | name, emoji, colorHex, isArchived |
| `card` | `CreditCard` | name, last4, limitMinor, billingDay, dueDay, openingOwedMinor, openingStatementMinor, openingDayKey, colorHex, isArchived |
| `trip` | `Trip` | name, emoji, startDayKey, endDayKey, budgetMinor, currencyCode, **memberIds** |
| `rule` | `RecurringRule` | title, kind, amountMinor, frequency, interval, startDayKey, endDayKey, **categoryId**, **cardId**, isPaused, postedThroughDayKey, isVariable |
| `entry` | `LedgerEntry` | kind, amountMinor, dayKey, title, note, **categoryId**, **cardId**, **tripId**, **paidById**, **counterpartyId**, direction, **ruleId**, occurrenceKey, foreignAmountMinor, foreignCurrencyCode, isEstimate, fromForex, forexBookMinor, **shares** |

- Common to every record: `id`, `createdAt`, `updatedAt`, `deletedAt`. On the wire, `id`, `updatedAt` and `deletedAt` sit beside the record's `data` (see `Change` in 6.6), because the server needs them. `createdAt` goes inside `data` with the other fields.
- Relationships travel as UUIDs (the bold fields) and are turned back into object references on arrival.
- **Split shares are not a collection.** They ride inside their entry as `shares: [{ personaId, amountMinor, sortOrder }]`, with `personaId` null for the user's own share. The store already marks the entry changed whenever its shares change (`updateEntry`, `confirm`). `SplitShare` rows get the `isSynced` property of 6.7 like every model, but nothing reads it and they are never sent on their own.
- **Trip members** are a list of IDs on the trip.
- Not synced: `AppStorage` preferences, and anything about the session or the plan.

On the wire: field names in camelCase like the existing API, UUIDs in lower
case, and **every timestamp a whole number of milliseconds since 1970**. No
date strings, so Swift, TypeScript and Postgres always agree on whether two
stamps are equal. Convert with `(timeIntervalSince1970 * 1000).rounded()`.
Swift prints UUIDs in upper case and Postgres in lower; compare them as UUIDs,
never as strings.

### 6.3 The merge rule

One rule, used on the server and in the app. It compares the server's copy of
a record with a device's copy.

| # | Server's copy | Device's copy | Winner |
|---|---|---|---|
| 1 | none | any | device |
| 2 | deleted | any | server |
| 3 | live | deleted | device |
| 4 | live, stamp S | live, stamp D, D > S | device |
| 5 | live, stamp S | live, stamp D, D ≤ S | server |

In words: **a delete always wins and is final; otherwise the later `updatedAt`
wins; a tie goes to the server.** The app has no "undelete", so a final delete
loses nothing.

- **On the server,** for each change a device sends: device wins → store it; server wins → send the server's copy back so the device can take it.
- **On a device,** for each record that arrives: no local row → create it. Local row with nothing unsent → take the arriving copy. Local row with an unsent change → run the table; if the server wins, take its copy and drop the local change, otherwise keep the local row and send it next.

Write the cases once, as a JSON file, and run the same file from both test
suites. Suggested home: a test resource in FiniCore
(`Packages/FiniCore/Tests/FiniCoreTests/Fixtures/sync-merge-cases.json`,
declared in `Package.swift`), read by the server's test through a relative
path.

**`touch` must only ever move forward.** Today it sets `updatedAt = .now`.
Change it to `max(now, old + 1 ms)`. Otherwise this happens: a device pulls a
record stamped 12:05 by a phone whose clock runs fast, the person edits it at
12:03 by this device's clock, and the edit is thrown away as "older".

**The server limits how far ahead a stamp can be:** it stores
`min(updatedAt, its own clock + 5 minutes)`, so a device with a wrong clock
cannot win every merge for a year.

### 6.4 IDs that every device works out the same way

Three kinds of row are created by the app itself on each device. If each
device gave them random IDs, sync would double them. They get **derived IDs**:
UUID version 5 (SHA-1, RFC 9562) over a fixed namespace and a name.

Namespace: `6f1a2c5e-3b7d-4e89-9a41-f1e1c0de0001`

| Row | Name hashed | Example result |
|---|---|---|
| The profile | `profile` | `ec4a7274-f757-5da2-87e8-02b3dc714651` |
| A default category | `category:<kind>:<name>`, e.g. `category:expense:Food` | `27455807-aad2-5902-b2f6-5ab54a34c36d` |
| | `category:income:Salary` | `4ec2b5ca-c2d9-5077-a95f-566e36131c95` |
| An entry posted by a rule | `occurrence:<occurrenceKey>`, the key exactly as stored (upper-case rule UUID, `\|`, day), e.g. `occurrence:3F2504E0-4F89-11D3-9A0C-0305E82C3301\|20261201` | `e8d92141-7c6b-55f2-b84a-92f1a728e650` |

The examples were computed with Python's `uuid.uuid5` and are the test
vectors. Swift has no built-in version 5; write it with CryptoKit's
`Insecure.SHA1` and put it in FiniCore with those vectors as tests.

Rows that already exist with random IDs:

- **The profile and the default categories** on an existing install: change their `id` to the derived one, once, at launch, and only while the store has never synced. No version with sync has shipped, so every existing store qualifies. This relies on changing `id` in place being safe (*tested: it is; section 0*). If it is not, leave the rows alone and translate in the sync code instead: the profile always travels under the derived ID, and a category whose kind and name match a default travels under that default's derived ID. The translation has to cover references as well: `categoryId` on entries and rules goes out as the derived ID, and is matched back to the local row on the way in.
- **Entries a rule posted before this change** keep their random IDs. That is safe: rule IDs are random per device, so two devices cannot hold the same occurrence key until they have synced, and after that the poster's own check stops a second copy.

### 6.5 Rows the app made by itself rank lowest

The profile from `ensureProfile`, the seeded categories, and every entry
`RecurringPoster` creates get **`updatedAt` = 0** (1 Jan 1970). `createdAt`
stays the real time, because lists sort by it. The first time a person edits
the row, `touch` gives it a real stamp.

Why: these rows are made without anyone deciding anything, often on a device
that is behind. With a normal stamp:

- a fresh install's empty profile would be the newest and would overwrite the real one;
- a device that was offline would post a salary occurrence again, later than the copy the person had already confirmed on another device, and the confirmed amount would be lost.

With stamp 0, anything a person did beats them, and two devices posting the
same occurrence produce the same record.

### 6.6 Server

One migration, `server/migrations/003_sync.sql`:

```sql
-- One counter per account. Every stored change takes the next number, which
-- is what "changes since X" is ordered by.
create table sync_accounts (
  user_id uuid primary key references users (id) on delete cascade,
  seq     bigint  not null default 0,
  schema  integer not null default 1
);

create table sync_records (
  user_id    uuid   not null references users (id) on delete cascade,
  collection text   not null check (collection in
               ('profile', 'category', 'persona', 'card', 'trip', 'rule', 'entry')),
  id         uuid   not null,
  seq        bigint not null,
  updated_at bigint not null,   -- the device's stamp, ms since 1970
  deleted_at bigint,
  data       jsonb  not null,
  primary key (user_id, collection, id)
);

create unique index sync_records_feed_idx on sync_records (user_id, seq);
```

Why JSON and not a table per model: the server never does sums on this data.
It stores and returns it. A new optional field in the app then needs no server
change, which matches the app's own rule for new properties.

Deleting an account removes its records through the foreign keys. Nothing else
is needed for `DELETE /v1/me`.

Two endpoints, both for signed-in Pro accounts only:

```
GET  /v1/sync/changes?after=<seq>&limit=<n>&schema=1
  200 { "changes": [Change], "cursor": <seq>, "more": <bool> }

POST /v1/sync/changes
  body { "schema": 1, "changes": [Change] }
  200 { "conflicts": [Change] }

Change = { "collection", "id", "updatedAt", "deletedAt", "data" }
```

- **GET** returns each record whose latest number is above `after`, in order, deleted ones included. `cursor` is the last number returned, or `after` when nothing came back. A record shows up once, in its latest form. A device also receives what it sent itself; taking a copy identical to its own changes nothing.
- **POST** runs the merge rule on each change. Whatever is not in `conflicts` is stored. `conflicts` holds the server's copy wherever the server won, left out when the two copies are identical.

Things to get right:

1. **Take the numbers under a lock on the account's row.** In one transaction: lock the `sync_accounts` row (`select … for update`, creating it first if missing), read the current copies of the incoming IDs, decide each, write the winners with `seq` counting up from the stored value, save the new value, commit. A plain Postgres sequence is not safe here: two requests can commit out of order, and a device that has already read number 6 would never see number 5.
2. **Mount the routes ahead of the general body reader.** `app.ts` reads JSON bodies up to 16 kB ([app.ts:46](server/src/app.ts:46)); a batch of changes is larger. Do what the webhook does at [app.ts:40](server/src/app.ts:40): its own reader, about 1 MB, mounted first.
3. **Reuse the plan check.** `GET /v1/me` already re-asks RevenueCat when a paid period has run out, and `findUser` applies the 3-day grace ([users/routes.ts:24](server/src/users/routes.ts:24), [users/repo.ts](server/src/users/repo.ts)). Move that into one function used by both `/v1/me` and a `requirePro` step. Do not write a second version. Not Pro → `403` with code `pro_required`.
4. **Limits.** At most 500 changes a request; `data` an object of at most 16 kB; `collection` from the list; `id` a UUID; stamps whole numbers ≥ 0. A request that breaks a rule is refused whole with `400`. Cap records per account (suggest 100,000) and rate-limit per account the way the plan check is ([users/routes.ts:44](server/src/users/routes.ts:44)).
5. **Version guard.** If a request's `schema` is lower than the account's, answer `409 upgrade_required`; if higher, raise the account's. An old app that does not know a newer field would otherwise save a record back without it. The app shows "Update fini on this device to keep syncing". This is cheap now and painful to add later.
6. Validate with `zod` and report errors as `{ error: { code, message } }`, like the routes that exist.

### 6.7 App

Suggested pieces:

| Piece | Where | What it does |
|---|---|---|
| Stamps, the merge rule, derived IDs | `Packages/FiniCore/Sources/FiniCore/` | Pure and quick to test |
| Documents | `Fini/Sync/` | One `Codable` struct per collection; model → document and document → model |
| Store additions | `Fini/Data/` (an extension of `FiniStore`) | Fetch unsent rows, apply an arriving record in place, mark rows sent |
| API | `Fini/Sync/` | The two calls |
| Binding | `Fini/Sync/` | Which account this store belongs to, and the cursor. `UserDefaults`, with an in-memory version for tests, like `SessionStore` |
| Engine | `Fini/Sync/` | `@MainActor @Observable`: state, last synced time, `syncNow()` |

**Knowing what to send.** Add one stored property to every model and to
`SyncedModel`: `var isSynced: Bool = false`. `touch` and `softDelete` set it
to false; the engine sets it to true. False is deliberately the "needs
sending" value, so rows that existed before the property did are sent whatever
value the migration gives them (*tested: they open as false*). After a send, mark a row sent only
if its stamp is still the one that was sent; the person may have edited it
while the request was in the air.

**Tokens.** Every call must get its access token from `AccountModel`.
`validAccessToken()` is private today
([AccountModel.swift:288](main-app/Fini/Account/AccountModel.swift:288)); add a
method on `AccountModel` that sync can call. Do not refresh the session
anywhere else: refresh tokens work once, and a second path would reuse one and
the server would sign the device out.

**One round:**

1. Download every page since the cursor into memory. Apply nothing yet.
2. Apply all of it in one go, with no `await` in the middle, in this order: profile, categories, people, cards, trips, rules, entries. Anything a record points at is then already there. A pointer that still cannot be resolved becomes nil and is logged; it should not happen.
3. Save, then store the new cursor. If the app dies before the save, nothing was applied and the round repeats.
4. Run `RecurringPoster`, then refresh notifications (`NotificationScheduler.shared.refresh`).
5. Send unsent rows in batches. Apply any `conflicts` by the merge rule.

Because step 2 has no `await`, the poster (also on the main actor) cannot run
while rules have arrived and their entries have not.

**Applying a record:**

- **Always in place.** Find the row by `id` and change its fields. Never delete a row and insert a replacement: views hold live model objects (`OnboardingView(profile:)`, the entry editor), and SwiftData crashes when a view touches a destroyed one. Never insert without looking first, either; inserting a second row with the same unique `id` overwrites the first (*tested*).
- **Deleted records become deleted rows, in every collection.** A new device must hold the deleted card that old entries point at, or those entries read as paid from the bank and its balance differs from the other device's. For the same reason the server keeps a deleted record's `data` in full, and v1 never purges.
- Do not call `touch`. Copy `updatedAt` from the record and set `isSynced = true`.
- Shares: do what `FiniStore.apply` does (line 247). Soft-delete the entry's current share rows and insert the record's.
- `postedThroughDayKey`: keep the larger of the local and arriving values, whoever won the rest of the record.

**The first sync on a device** cannot be left to timestamps. "Has data" means,
for the device and for the account alike: any entry, rule, card, person or
trip (deleted ones count), or a profile with `onboardingDone` true.

| This device | The account | What happens |
|---|---|---|
| Has no data | anything | **Take the account's.** Apply everything that arrived, skipping the merge rule. Then send whatever the account lacks |
| Has data | has no data | **Keep the device's.** Its rows win outright. Where the account already holds a row the device also has (only the profile and default categories can), give the device's copy a stamp just past the account's, so it wins on the server too. Mark every row unsent and send everything. This is the usual path: someone used fini as a guest, then bought Pro |
| Has data | has data | **Ask [open].** Suggested for v1: "Replace what's on this device with your fini account" or "Not now", which leaves sync off on this device |
| Has data that was synced with a different account | anything | **Ask**, the same two choices. Never send one account's data to another |

- The second row must not use the merge rule for rows both sides hold. Someone may have signed in on a second, empty device and picked a currency before giving up on setup. That device's profile is then stamped later than the real one, and by the merge rule it would win and wipe the real setup.
- The first row is what makes "sign in on a new iPad and your data appears" work. The profile arrives with `onboardingDone` true and `RootView` leaves onboarding by itself ([RootView.swift:24](main-app/Fini/App/RootView.swift:24)).
- "Replace" clears the navigation and sheets first, as the erase in Settings does ([HubView.swift:303](main-app/Fini/Features/Hub/HubView.swift:303)), hard-deletes this device's entries, rules, trips, cards and people, keeps the profile and category rows, then takes the account's.
- Signing out stops syncing and keeps the data and the binding. Deleting the account clears the binding and marks every row unsent. `eraseEverything` and `-finiReset` clear the binding and the cursor.

**When a round runs:** when sync turns on; when the app comes forward
(`RootView.dayTick`); a few seconds after the last local save (give
`FiniStore.save()` a hook, and keep the engine's own saves from firing it);
about once a minute while the app is open; and from a "Sync now" row in
Settings. No push notifications and no background refresh in v1. Never under
tests (`LaunchOptions.isRunningTests`), the same way RevenueCat is skipped.

**When sync is on:** signed in, and `account.user?.plan == .pro`. That is the
server's own verdict, not RevenueCat's on the device (`ProModel.isConfirmedByServer`).
A `403 pro_required` pauses the engine and asks `AccountModel` to check the
plan once. Being offline is never an error the person has to act on.

**On screen:** a row in the account block of Settings
([AccountViews.swift](main-app/Fini/Features/Account/AccountViews.swift))
saying one of: up to date and when, syncing, couldn't reach the server (will
retry), sync is part of fini Pro, update fini to keep syncing. Plus the choice
sheet for the "ask" rows above, and new wording for the Pro banner.

### 6.8 Traps, each found in this code

| # | Trap | Consequence if missed | Covered by |
|---|---|---|---|
| 1 | Deleted cards and people are still referenced by entries | Balances differ between devices | Deleted records become rows everywhere (6.7) |
| 2 | A stale device posts an occurrence again, after it was confirmed or deleted elsewhere | A confirmed salary reverts to a guess, or a deleted item returns | Derived IDs, stamp 0, deletes are final (6.3 to 6.5) |
| 3 | A fresh install's profile is stamped newer than the real one | Opening balance and setup wiped on every device | Stamp 0 and the first-sync table |
| 4 | The poster's `postedThroughDayKey` write, if it marked the rule changed | Daily bookkeeping on a stale device overwrites a real edit to the rule | It must stay a write that neither stamps nor marks; merge the field by taking the larger |
| 5 | `touch` uses the wall clock | An edit made after a pull is dropped as older | `touch` only moves forward; push returns conflicts |
| 6 | A global sequence for the change feed | A device skips a change forever | Per-account counter under a row lock |
| 7 | The 16 kB body limit | Every real batch is refused | Own reader, mounted first |
| 8 | A second token refresh path | The server signs the device out | Go through `AccountModel` |
| 9 | Delete-and-reinsert when applying | Crash in a view holding the old object | Apply in place |
| 10 | Each device seeds its own categories | 30 categories after the first sync | Derived IDs |
| 11 | "Erase all data" hard-deletes | The device silently disagrees with the server | Clear the binding; see decision 3 |
| 12 | A sync round under unit tests | Tests hit the network | Skip when `isRunningTests` |

---

## 7. Milestones

Each one ends with: both platforms build, all existing tests still pass (61
app, 74 FiniCore, 44 server at the start; 78, 81 and 81 after Milestone 2), and the new tests listed here pass.

### Milestone 0: ground work (done)

Nothing here changes what the app does for someone using it.

1. **A Neon branch for development and tests.** Sync tests write far more than the account tests do. This changes the owner's Neon project, so ask first. Until there is one, keep sync tests to accounts whose subjects start `test-` and remove them afterwards.
2. **A way to be Pro in development.** Two parts:
   - *Server.* In `server/dev/server.ts`, when there is no RevenueCat key, pass `createApp` a stand-in `billing` whose reader answers from memory, plus a dev-only route that switches a pretend person between free and pro and then calls the real `refreshPlan`. The plan must still be written only by `refreshPlan` ([plan.ts](server/src/billing/plan.ts)). Nothing in `dev/` may be imported from `src/`. `server/test/billing.test.ts` shows how to stand in for RevenueCat in tests.
   - *App.* The app will not notice the switch by itself. `AccountModel.refresh()` asks the server at most once a day, and `verifyPlan()` only runs when RevenueCat on the device disagrees with the saved plan, which it won't here. Add a Debug-only launch argument that calls `verifyPlan()` at launch, beside the others in `LaunchOptions`. Without it the only way is to sign out and in again, since the sign-in reply carries the plan.
   - While testing this way the Pro banner still offers the plans, because RevenueCat on the device knows nothing about the stand-in. Sync follows the server's verdict, so that is expected.
3. **Three throwaway tests on SwiftData**, on an in-memory container and, for the third, a store file copied from a Debug run of the app as it is today:
   - inserting a model whose unique `id` already exists overwrites the existing row;
   - an existing row's `id` can be changed in place, and its relationships survive a save and a reload;
   - a store saved by today's app opens after `var isSynced: Bool = false` is added, and its rows read as false.

   Write down what happened. The second result decides between the two options in 6.4.

### Milestone 1: server (done)

Migration `003_sync.sql`, the two routes, the Pro gate, the limits, the
version guard.

Tests:

- The shared merge cases, each one over HTTP.
- Two pushes at once to one account, repeated: the numbers come out with no gaps and no repeats, and a reader paging through never misses a record.
- A free account gets `403 pro_required`. An account inside its 3-day grace gets through.
- Account A cannot read or write account B's records.
- Deleting an account leaves no rows in `sync_records` or `sync_accounts`.
- A 300 kB batch is accepted; one over the limit is refused; a malformed change refuses the whole batch and stores nothing.
- A lower `schema` gets `409`.
- Sending the same batch twice changes nothing the second time and returns no conflicts.

### Milestone 2: app, no network yet (done)

FiniCore: stamps, the merge rule, derived IDs. Models: `isSynced`. Store:
`touch` only moves forward and marks the row unsent; stamp 0 and derived IDs
for the profile, the seeded categories and posted entries; the one-time change
of ID for existing profiles and categories (or the fallback); documents; apply
in place.

First, an audit: read every file under `Fini/Features/`, `Fini/Services/` and
`Fini/App/` for changes to a model that do not go through a `FiniStore`
method (section 5 explains why the earlier search is not enough). Each one
found either moves into the store or is written down as deliberate, like the
poster's. The tests below cannot catch a direct write from a view.

Tests:

- The derived-ID vectors from 6.4, and the shared merge cases.
- After every writing method on `FiniStore`, the rows it changed are unsent. Editing a row raises its stamp, including a row that started at stamp 0.
- `RecurringPoster` on two separate stores holding the same rule gives entries with identical IDs and stamp 0, and does not mark the rule unsent.
- **Round trip:** fill store A (the walkthrough in `StoreTests.swift` is a good source), turn every row into a document, apply the documents to an empty store B, and compare `budgetSummary`, each person's balance and each card's status. They must be equal. Then delete a card and a person in A, carry the changes over, and compare again.
- Applying the same documents twice changes nothing.

### Milestone 3: the engine

The API calls through `AccountModel`, the binding, the round, the first-sync
table, when rounds run.

Tests, with two in-memory stores and an in-memory stand-in for the server that
uses the same merge rule:

- The acceptance test of 6.1 after each of these: A edits and B edits different rows; both edit the same row; A deletes what B edited; both post the same occurrence; A confirms an estimate that B then posts again; B goes offline for a while, edits, and comes back.
- First sync, every row of the table. Above all: a blank device that syncs first must not damage a real profile that arrives second.
- A failed send leaves rows unsent, and the next round sends them once.
- A row edited while its send is in the air stays unsent.
- No two live entries ever share an `occurrenceKey` after a round.
- `403 pro_required` pauses the engine; being offline does not.

### Milestone 4: screens

The Settings row, the choice sheet, the banner wording, what "Erase all data"
does (decision 3), and the wording on sign-out and delete-account about what
stays on the device. Check on iPhone, iPad and Mac.

### Milestone 5: proof on two simulators (done, see 0c)

Run `npm run dev:fake`. Launch the iPhone and the iPad simulator with
`-finiDevSignIn YES -finiToday <a fixed day>`, the iPhone also with
`-finiDemo YES`. Then, in this order:

- Sign in on the iPhone with one of the two buttons, so the account exists.
- Make that pretend person Pro with the dev route from Milestone 0. The dev server keeps that in memory: **after restarting it (check 3), POST `/dev/plan` again**, or the app's next plan check (it re-checks whenever RevenueCat on the device disagrees with the server) records the person as free.
- Relaunch the iPhone with the plan-check argument from Milestone 0, so it learns it is Pro.
- Sign in on the iPad with the same button. Its sign-in reply already says Pro.

Check:

1. The iPad leaves onboarding by itself and shows the iPhone's headline, in-bank figure and balances.
2. An entry added on one appears on the other within about a minute, or straight away after "Sync now".
3. Stop the server, edit on both, start it again: both end up the same.
4. Relaunch both with a later `-finiToday`: each recurring item is posted once, not twice.
5. Switch the person back to free: sync pauses, nothing is lost on either device.

Then remove the `dev-` accounts from the database.

---

## 8. Decisions for the owner

| # | Decision | Suggested default | Needed by |
|---|---|---|---|
| 1 | **The Mac cannot reach an account made with Apple.** Sign in with Apple is iPhone and iPad only, and an Apple sign-in and a Google sign-in are two accounts | Add "link another sign-in", or sign the Mac build properly so it can carry Sign in with Apple | **Decided 2026-11-29: Sign in with Apple on the Mac.** Built; Mac builds are team-signed (section 0d) |
| 2 | A device with its own data signs in to an account that also has data | Two choices: replace this device's data, or not now. No merging of two ledgers in v1: fini cannot tell that both recorded the same lunch, so a merge would count it twice | Milestone 3 |
| 3 | What "Erase all data" does once sync is on | Signed in and syncing: erase everywhere, by deleting every entry, rule, card, person and trip through sync and resetting the profile (the profile itself is never deleted, since a delete is final). Signed out: this device only | Milestone 4 |
| 4 | Pro runs out | Sync pauses in both directions. Data stays on each device and on the server. Subscribing again resumes | Milestone 1 |
| 5 | How long the server keeps data after Pro ends, and deleted records | Until the account is deleted | **Decided 2026-11-29: one month.** Built as `retention.ts` (section 0d) |
| 6 | Money data on the server is readable by whoever runs the server (protected in transit and at rest, not end-to-end encrypted) | Accept for v1 and say so in the privacy policy | **Decided 2026-11-29:** privacy and terms pages at `/privacy` and `/terms`, which say so |
| 7 | A Neon branch for development and tests | Yes | **Decided 2026-11-29: no, use production.** `003_sync.sql` is applied there |

---

## 9. Known and accepted

Rare cases this plan does not handle. Do not design for them without a reason.

- A device that was offline posts occurrences for a period when the rule was paused on another device. They sync as ordinary entries; the person deletes them.
- Two devices that have each fallen behind post the same occurrence from different versions of a rule. They tie at stamp 0 and the first one to reach the server stays.
- An edit made offline to something another device deleted is lost. The delete wins.
- Two devices each correct the bank balance while offline. Both corrections arrive and the balance is off by one of them.
- A trip is deleted on one device while another, offline, buys forex for it. The store's guard against deleting a trip that holds forex only sees local data.
- Applying a first sync of several thousand rows runs on the main thread and may pause the app for a moment.
- Rows created in the same millisecond (the poster posting several at once) tie on `createdAt`, so two devices may list them in a different order.
- Other devices notice a change within about a minute of coming forward, not at once.
- Someone holding a copy of the refresh token before a device's current one can use it once, while the device hasn't yet used its current one. When the device next swaps, the session ends for both. This is the price of not signing out a device whose swap reply was lost.

---

## 10. Still owed, and not part of this work

By the owner:

- ~~RevenueCat's v2 secret key and project ID~~ Done 2026-11-30 (0e). The same two must be set on the host when deploying.
- Registering the webhook in RevenueCat once the server is hosted: `https://finiapi.anoy.cc/v1/webhooks/revenuecat`, with the value of `REVENUECAT_WEBHOOK_AUTH` as its Authorization header.
- A paywall designed for the `default` offering in RevenueCat. The app shows RevenueCat's placeholder until then.
- The App Store (`appl_`) RevenueCat key exists (0e) but is not in Release builds yet. Put it in `project.yml` for Release once the server is deployed. The Debug key is a Test Store key and the SDK crashes a Release build given one.
- The website's address, a contact address and the App Store link, in `web/src/lib/site.ts`.
- Deploying the server. The steps are in `server/README.md`, "Deploy with PM2": one PM2 process `fini-api` on port 7080 (`server/ecosystem.config.cjs`) behind a reverse proxy for `finiapi.anoy.cc`. The config was tried on this Mac with a throwaway PM2: production mode, `/health` answered, and a reload shut down cleanly. The website has the same setup: `fini-web` on `127.0.0.1:7081` (`web/ecosystem.config.cjs`, steps in `web/README.md`); `NEXT_PUBLIC_SITE_URL` goes in `web/.env.production.local` before building. Tried the same way: `/`, `/privacy` and `/terms` answered 200, before and after a reload.
- The `chown` fix for this Mac's caches (section 4).
- Whether Sign in with Apple stays switched on for the owner's developer team (`project.yml` has the entitlement line and says how to remove it).

Before launch, about sync:

- ~~`requirePro` re-asks RevenueCat on every sync request~~ Done in the sixth session (0d).

Code, separate from sync:

- ~~Apple token revocation when an account is deleted.~~ Built (0d); needs the owner's Apple key.
- ~~A privacy policy page on the website.~~ Built, with terms (0d).
- Account linking is not needed: decision 1 went the other way.
- For the Mac App Store, the Mac build will need the App Sandbox with outgoing network access. Turning the sandbox on moves the Mac's store into the app's container, so a Mac that already holds data would start empty. Plan a move of the store file before doing it.
