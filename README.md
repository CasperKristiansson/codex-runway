# Codex Runway

A native macOS menu-bar app for tracking Codex account rate-limit windows.

## What it does

- Discovers the currently signed-in Codex account and keeps each identity in its own row.
- Shows usage, reset time, available reset credits, and saved refresh time.
- Refreshes the signed-in account on launch, every 15 minutes while running (even with the menu closed), and after wake. Other enabled accounts with saved logins refresh sequentially through isolated sessions when their quota reading is at least 15 minutes old; disabled accounts are not polled.
- Shows enabled accounts together; accounts without a usable saved login retain their last saved status and update time. Once a known reset time passes, the card and combined balance assume a full refill, mark it as "Reset assumed", and show the next reset as unknown until a successful refresh. No account switching is required to apply this assumption.
- Shows a compact combined balance graph spanning 2 past days and at least 2 upcoming days, expanding through each account’s next reset, while retaining one year (365 days) of history.
- Switches between the graph and an interval table in a shared seven-row-height display area, so changing ranges or views does not move the open panel. The selected range controls adaptive table intervals from 10 minutes through one day, capped at seven history rows and aligned to clean clock boundaries; each row keeps consumption visible across resets and marks resets separately. Overview scrolls within the same area to show its upcoming account resets, with a slim indigo position indicator.
- The graph range menu offers Overview, 1h, 6h, 1d, 3d and 7d, and remembers the selection. Forecast status, pace and averaging context remain visible in every range, while Overview alone includes prediction and future resets on the full capacity scale. The other ranges end at now, show historical resets, and zoom their balance scale to visible values. Saved points remain connected across refresh gaps. Hovering near a reset identifies its account and whether it is confirmed or assumed. A persistent switch changes graph labels between internal units and percentages, normalized so Pro 20× is 100% and Pro 5× is 25%; combined capacity can therefore exceed 100%.
- Weights Pro Max 50× (backend `promax`) as 10 capacity units, Pro 20× as 4 and Pro 5× as 1. Pro Max is 250% on the existing graph scale, where Pro 20× is 100%. Saved 25× and `ChatGPT promax` labels migrate to 50× on launch, preserving historical snapshot weights. Refresh an account to establish its new allowance for forecasts. Other plans need a supported plan label before pooling.
- Forecasts weighted allowance consumption across enabled accounts. Each account needs two hours of usable history within the last 30 days. The calendar baseline sums usage once across accounts and divides by shared elapsed time, including idle hours. Reset jumps and plan changes are excluded. Boundary intervals are prorated.
- With at least three days of history, the forecast favors recent use. Each rolling 24-hour block has half the weight of the block two days newer. The estimate blends back toward the calendar baseline as recent coverage falls from 75% to 25% of the last 72 hours. Coverage counts overlapping observations only once and excludes intervals longer than two hours. Sparse or stale readings can still hide usage.
- The hourly pattern is learned from short intervals across retained history, with sparse clock hours pulled toward the pooled rate. It needs 24 observed hours spanning at least 48 hours. If at least 80% of the past two hours were observed and recent weighting is active, the difference between observed and expected demand adjusts the next three hours only. Half that difference in relative terms is applied, capped between half and double the expected demand. The nearest-resetting account is spent first.
- When that pace would exhaust the combined balance, the warning shows how early it happens and the projected deficit at the next reset in the selected units or percentage scale.
- Marks observed, assumed and scheduled resets and keeps known upcoming reset dates in view. A horizontal guide shows the estimated balance before the next reset; hover shows the value, date and time at that point. Older saved balances can support an estimate when enough usage history exists. Passed resets are derived from saved readings, never written as real usage snapshots or included in the consumption average. Their next reset dates remain unknown: the forecast schedules only known future resets, or shows a two-day burn estimate without refills if all dates are unknown. Forecasts still pause for missing balances, incompatible windows, and exhausted reported secondary limits. This estimates the tracked allowance, not guaranteed access through every service limit.
- Keeps one year of quota snapshots and profile daily activity locally; previously discarded history cannot be restored. Daily pace uses up to 30 days of observations. The time-of-day pattern can use all retained quota history. Forecast demand is applied at local-hour boundaries, including daylight-saving transitions; the hourly pattern preserves an ordinary day’s base total before the temporary session adjustment. A 23/25-hour transition day follows its actual clock hours. History connects saved readings by interpolation, and inactive balances remain last-known readings.
- Adds manual saved logins in Settings. Each account is signed into normally once; Save retains the current login. Switch restores the selected session and opens Codex only after verifying its identity. Codex desktop and CLI clients must be closed; Runway rechecks immediately before replacing credentials and blocks its own refreshes throughout. Sessions are stored in this Mac’s non-synchronizing Keychain, never in preferences, usage archives or backups. The latest outgoing and refreshed incoming tokens are preserved. Failed verification restores the previous login unless a client reopened or credentials changed externally, in which case Runway stops and reports that manual recovery is needed. File-based Codex credential storage is required; keyring, auto, ephemeral, API-key and mismatched managed-workspace configurations are refused without changing settings. Expired or revoked sessions are rejected before Codex closes. Choose Reconnect on the affected row. Forget removes a saved Keychain login and keeps the current authentication and account history.
- Shows account details in Settings, with an Overview toggle and reordering in the row menu. Inactive accounts retain their saved history and order but are excluded from the dashboard and combined capacity graph. Their saved profiles and Analytics remain included in All accounts and in its coverage counts, even after Forget removes their saved login. Refresh does not reactivate them. Accounts are discovered automatically when refreshed.
- Starts as a background-only menu-bar app without opening Settings. A transient launch refresh failure retries once after 10 seconds and does not replace already-saved account status with an error.
- Shows combined History for all accounts, including inactive accounts and accounts without saved logins. It includes lifetime tokens, peak daily tokens, longest-running turn (labelled Longest chat), streaks, and a year heatmap with Daily, Weekly and Cumulative modes.
- On every 15-minute refresh, launch and wake, checks whether the current account's last successful profile fetch is at least six hours old (or missing). Only then calls `account/usage/read`; manual Refresh active profiles bypasses the six-hour check. Failed requests preserve saved data and remain eligible for the next check. Other accounts show cached profiles; refreshing never switches authentication.
- Profile activity can lag by roughly six hours independently of fetch time. Revised day totals replace earlier totals for that date; older omitted days remain saved for one year. Combined lifetime tokens are summed without plan weighting, longest chat is the maximum, and peak/streaks are calculated from merged daily activity within the available year. The combined header reports how many profiles are available; missing statistics are not presented as zero. The heatmap has no explanatory footer: hovering a cell highlights it and shows its date and exact token count (weekly/cumulative totals in those modes). Refresh errors appear in a warning icon beside Refresh. It does not fetch display names, usernames or avatars.
- Adds an Analytics tab with usage history, top chats, plan-limit periods, plugin and skill activity, and messages by model or surface. Choose one saved account or combine all saved accounts, including inactive accounts, and switch charts between 7 days, 30 days, and one year. The combined usage percentage is weighted by each account's plan capacity; message and tool counts are summed. Missing accounts are identified instead of being treated as zero usage.
- Collects the signed-in account's Analytics alongside the 15-minute dashboard refresh. A first sync and weekly backfill request one year in bounded date windows; intervening syncs re-read 30 days so revised daily values replace prior rows. Top chats are checked at most every six hours using local task metadata. Per-account Analytics is kept for one year in `~/Library/Application Support/Codex Runway/Analytics`; the archive is written atomically and contains no access token. Other accounts keep their last saved Analytics until a manual sync or until signed in again.
- In Settings, choose a backup folder to start automatic daily ZIP snapshots. Runway checks on launch, every 30 minutes while running, and after wake; it creates at most one scheduled backup per local calendar day. "Back Up Now" can create another copy at any time. Daily copies older than the selected retention period (30 days by default) are removed after a successful backup. The first backup of each month is also saved as a permanent monthly copy; Runway never deletes monthly copies. The chosen folder contains a `Codex Runway Backups` subfolder.

- Saves immutable local forecast comparisons at most once per three-hour UTC bucket after successful quota refreshes. Records retain the starting observations, model version, time zone, 3/6/12/24/48-hour demand, projected exhaustion, and pre/post-reset balances. The displayed model is `adaptive-v1`. The journal keeps the original `clock-v1`, constant-rate baseline and 72-hour blend for comparison. Measured allowance use already reflects changes in model, speed and workload. There is no fixed token conversion.
- When matching saved Analytics data is available, `model-mix-v1` runs only for comparison. It estimates each model’s historical plan draw per turn with 20 pooled prior turns, then compares the latest two reported calendar days with a 14-day reference. It ignores the two most recent dates relative to each feed’s fetch, requires five days of usable data and a latest date within five days, excludes ambiguous plan weights, and caps the adjustment at ±25%. Turn counts do not distinguish speed, so usage is pooled across speeds for each model. It makes no new network requests. Only numerical predictions and settings are journaled for this candidate. Records expire after one year and live in `~/Library/Application Support/Codex Runway/Forecasts`. Recording failures leave quota refreshes and displayed forecasts intact and are logged locally.

## Forecast evaluation

Reusable analysis tools are in `research/forecast/`. Private usage exports, generated results, and personal reports belong in the Git-ignored `research/forecast/local/` directory; the analysis tool writes there by default. After the app has collected forecast records and subsequent quota readings, compare prospective errors with:

```zsh
python3 research/forecast/score_journal.py
```

For a retrospective replay of the Swift estimator using the account roster and hourly pattern saved at each origin, run from the project root.

```bash
mkdir -p -m 700 research/forecast/local
research/forecast/replay.sh > research/forecast/local/rows.json
python3 research/forecast/summarize_replay.py research/forecast/local/rows.json
```

Replay rows contain private timestamps and consumption values. Keep them local. The replay compares the original clock forecast, the 72-hour blend, recent pacing alone and the full adaptive forecast. It requires the retained readings from each original account. The prospective journal scorer pairs model-mix results with adaptive results on identical origins and horizons.

The scorer reports MAE, RMSE, bias, and disjoint-target results. It requires at least 80% observation coverage from intervals at most two hours long. These are **observed-consumption** scores, not proof of full account coverage or calibrated exhaustion probabilities; missing accounts, pending targets, long gaps and resets are never scored as zero demand.

## Privacy

Saved data stays local unless you choose a folder synced by another service. Backups are ordinary, unencrypted ZIP files containing Runway account settings and saved usage history; they do not include Codex authentication files or access tokens. If you select OneDrive, its client controls whether and when the backup reaches the cloud. Codex Runway uses the local Codex App Server's read-only account, rate-limit and profile-usage methods, which fetch data from OpenAI. For Analytics, it reads the current Codex access token from `~/.codex/auth.json` at sync time and calls the same first-party Analytics routes as the installed Codex app. Analytics does not store the token, read browser cookies, switch accounts, or send data to a separate service. Explicit Save and Switch actions keep reusable sessions in device-local macOS Keychain and update only the active Codex authentication cache; they never manipulate browser sessions. Saved credentials are excluded from Runway ZIP backups. It checks the token's account ID against the App Server account before saving data. Analytics routes are internal app endpoints and may change. Profile usage uses the experimental API capability and requires a Codex version that supports `account/usage/read`.

## Restoring a backup

Each ZIP can be opened in Finder. It contains `preferences.plist`, `Analytics/`, `Forecasts/`, and `manifest.json`. The app verifies the files and their SHA-256 hashes when it creates the ZIP. To restore a chosen snapshot:

1. Quit Codex Runway, including its login LaunchAgent if installed, and extract the ZIP.
2. Save a copy of the current `~/Library/Application Support/Codex Runway` folder. Replace its `Analytics` and `Forecasts` folders with the extracted folders.
3. Import the extracted preferences with `defaults import com.casperkristiansson.codex-runway /path/to/extracted/preferences.plist`.
4. Start Codex Runway and choose the backup folder again in Settings. The backup location and schedule are intentionally not part of the restored preferences.

## Build

Requires macOS and Swift.

```zsh
./scripts/test.sh
./scripts/build-app.sh
open "dist/Codex Runway.app"
```

The build script creates an ad-hoc-signed local app bundle in `dist/`.

## Manual usage refresh

The menu keeps the refresh arrow available after a failed check and shows the reason beside it. The timestamp still refers to the last successful reading. For **Keychain access needed**, refresh the row manually and review the macOS prompt. For **Reconnect in Settings**, open Settings → Accounts and choose Reconnect for that saved login. Runway logs failure categories without account identifiers or server messages. If a background quota check finds no active account during a desktop sign-in, it waits ten seconds and checks once more before reporting the missing account.

If Codex workspace routing discovery fails or times out during a quota or History read, Runway starts a fresh local App Server after 2 seconds and again after 6 more seconds if needed. This works for the signed-in account and isolated saved accounts. A persistent failure leaves the last successful reading in place. The normal 15-minute polling schedule continues.

Routine quota and History reads let Codex renew the login when needed. If a saved account gets a generic HTTP 401 on a usage request, Runway asks Codex to refresh once, checks that the account still matches, and retries once. A repeated 401 leaves the previous reading in place. Explicit revocation or refresh-token failure codes trigger “Sign-in required” and pause automatic polling for that login until a successful manual check, a new sign-in, or a Runway restart.

Inactive account cards show a small Refresh control beside the email, replacing the Saved label. Save that account’s login in Settings first; hover over a disabled control for instructions. A click fetches its allowance and reset times through an isolated App Server session, adds a snapshot to that account’s existing history, and retains refreshed credentials in Keychain. Codex stays open on its current account, and that account’s active marker and history are preserved. Requests are serialized with login changes and other Runway refreshes. Errors appear in the control’s tooltip; previously saved statistics remain available. Accounts disabled in Settings are never polled automatically, and this card action does not fetch profile insights or Analytics.

Native History always combines all saved profiles. **Refresh active profiles** updates the accounts enabled in Overview, one at a time. Analytics and sidebar History retain their account pickers. There, an individual selection refreshes only that account, including an inactive one. The signed-in account uses its current session. Other accounts require a saved login and use an isolated session without switching or closing Codex. Refreshed tokens are retained in Keychain, and temporary files are removed after each request. Missing or revoked logins and failed requests are reported by account; remaining accounts continue and previously saved data is preserved. Manual refresh bypasses profile freshness checks. Automatic profile and Analytics collection remains limited to the signed-in account; quota, credit and banked-reset readings also refresh enabled saved accounts.

## Manual login switching

1. Open Runway Settings and choose Save Login on the current account, or use the top menu → Save Current Login. This takes a stable, read-only snapshot and does not require quitting.
2. Select Add Account… for each additional account and complete normal browser sign-in. Each login uses a private temporary `CODEX_HOME`; Runway saves the verified credentials in this Mac’s Keychain and removes the temporary folder on success, failure or cancellation. Adding the currently selected identity is refused to avoid replacing its token chain; use Save Current Login instead.
3. Select Switch in Settings. Runway checks the saved session, requests a normal quit, waits up to 30 seconds, preserves the outgoing credentials, and verifies the selected login. It then shows the selected account’s latest usage and reopens Codex.
4. Choose Reconnect on an expired login or in the account’s … menu. Sign in with the same email and workspace. Runway keeps the existing login until the replacement matches, then refreshes the linked account without switching Codex. For the current account, Runway verifies and saves the live Codex session. If that session has expired, sign in again in Codex first. History, order and Overview visibility are preserved.

CLI/IDE clients sharing the credential location must be closed separately. Runway inspects only this user’s processes, exempts CLI clients positively identified with another `CODEX_HOME`, and conservatively blocks unknown locations. The separate ChatGPT app is not a blocker. Progress appears in both Settings and the dashboard; cancellation is available during browser sign-in and the quit wait. After credential replacement begins, verification or rollback finishes before another operation can start.

Before replacing credentials, Runway writes a recovery record to a separate device-local Keychain item. An interrupted switch pauses Runway refreshes and further login changes. Recover Switch gracefully closes Codex and resolves the record, preserving rotated credentials; an unrelated replacement is verified and retained rather than overwritten. Runway never closes Codex automatically at startup. Recovery secrets are excluded from preferences, exports and backups. A successful switch whose app launch fails stays selected and reports that Codex must be opened manually.

Runway keeps one session active. Enabled saved accounts can refresh usage through isolated sessions; this never changes the active login. macOS may ask for Keychain access. The credential file must be a private regular file owned by you; Runway creates replacements with permissions `0600` and refuses symbolic or hard links. The selected account is verified through Codex's managed authentication flow, which can refresh its tokens. Switching restores credentials without calling logout. A credential cache is not a permanent login: revocation, expiry, MFA or service changes may require signing in again. This does not switch browser ChatGPT accounts or promise to isolate local Codex chats, files or workspace data between accounts.

The feature uses the documented Codex authentication cache, not the internal external-token injection interface. OpenAI's native desktop multi-account switching is currently undocumented/unsupported; live acceptance must be checked on the installed desktop version. Public terms allow multiple accounts and prohibit circumventing limits, but do not explicitly resolve one person's use of several paid subscriptions. Manual switching does not change or reset any account's allowance.

`scripts/test.sh` includes synthetic login checks with a memory vault and temporary credential files. They cover managed restart and cancellation, independent client scopes, isolated sign-in cleanup, token rotation, rollback, interrupted-switch recovery, concurrent replacement, safe file handling, managed restrictions, and refresh exclusion without accessing real credentials or Keychain sessions.

## Sidebar hub

Overview account cards show each account’s saved credit balance, banked-reset count and earliest expiry. Settings includes individual reset statuses, grant/expiry dates and separate balance/reset refresh times, plus a per-account refresh action. Missing details are unavailable, not zero; failed reads retain the last saved values and their timestamps. Known expired resets are excluded from the available count. These details refresh with usage through read-only first-party endpoints for the selected session (including isolated saved-account refreshes), and never enter the capacity forecast. Banked-reset expiry is separate from the scheduled allowance refill. The menu-bar popup shows rounded credits alongside the banked-reset count beneath the remaining allowance; hover for the precise saved balance and refresh age.

Runway now has **Overview · Settings · History · Analytics** in the native window and a responsive MCP Apps hub. Overview is the default. The popup remains the compact quick view. Both native Overview surfaces reuse the same graph and account cards; display preferences are shared with the embedded hub. History and Analytics start at All active accounts on every tab entry.

The plugin lives in [`hub/`](hub/README.md). It works with ordinary Codex launches: no shared-runtime launcher, Thread Desk adapter, or live chat execution transport is involved. The retained Thread Desk project is untouched.

Build the web bundle and native app:

```zsh
(cd hub && npm ci --ignore-scripts && npm run build)
./scripts/test.sh
./scripts/test-hub.sh
./scripts/build-app.sh
```

On this host, the macOS 27 SDK's SwiftUI macro plugin is unavailable. The verified build uses the installed 26.5 SDK:

```zsh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
  ./scripts/build-app.sh --disable-sandbox -debug-info-format none
```

Install the built `dist/Codex Runway.app` over `/Applications/Codex Runway.app` after quitting **Runway only**, with no account operation in progress. Keep Codex open. Relaunch Runway using its existing login LaunchAgent or the installed app. Do not run the older app and the new bundle together; an older pre-hub app does not hold the new bridge lease. The new version refuses a second native bridge owner. Preferences, archives, Keychain sessions and existing automatic schedules are retained.

Register the independent plugin:

```zsh
codex plugin marketplace add /Users/casperkristiansson/programming/codex-runway/hub
codex plugin add codex-runway@codex-runway-local
```

Open **Codex Runway** from the Codex sidebar/plugin app entry, or use `codex://plugins/codex-runway@codex-runway-local/app/open_codex_runway`. Reload its surface if it was already open. If the host requires a later app relaunch to discover new entries, do that at your convenience; no Codex restart is necessary for Runway's bridge. The plugin configuration points at this checkout's adapter, so keep this checkout available. Details, contract limits and validation evidence are in [`hub/README.md`](hub/README.md).
