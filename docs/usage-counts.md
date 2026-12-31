# Download counts and anonymous usage counts

Dispatch counts two things on its own small service, the counter (`counter/`), so the numbers don't depend on Spacefast's analytics or GitHub:

1. **Downloads**, as two numbers that never mix: **first-time downloads** (someone clicks Download on the website) and **update downloads** (an installed copy fetching a new version through Sparkle).
2. **Anonymous usage counts** from the app: which parts get used, and which versions are out there.

The public description is the Privacy section of the website (`site/index.html`, `#privacy`). Keep it true when anything here changes.

## The counter

A Spacefast Space, `dispatch-counts`, running the Workers in `counter/functions/` on the Space's own database. Not deployed until the steps under "Turning it on" are done.

| Path | Who | What |
|---|---|---|
| `GET /download` | Public | Counts a first-time download, then 302 to the website's `/get/latest.zip` |
| `GET /update/<version>.zip` | Public | Counts an update download, then 302 to `releases/Dispatch-<version>.zip` on the website |
| `POST /api/events` | Public | A batch of usage counts from the app |
| `GET /api/prune` | Public, called daily by the Space's cron | Deletes install rows older than 90 days |
| `/` and `GET /api/counts` | The Space's team (and a read-only machine token for `/api/counts`) | The live counts page and its numbers |

### Downloads

- **First-time:** the website's `/download` redirects to the counter (`release.sh` writes that into `site/_redirects` once `COUNTER` is set). The counter adds one to `(day, first, newest version)` and sends the person to the website's `/get/latest.zip`, which `release.sh` points at the current zip. The newest version comes from the website's `appcast.xml`, read at most every 5 minutes; the redirect never depends on it.
- **Updates:** the appcast's enclosure URL is the counter's `/update/<version>.zip`. Sparkle downloads through it; the counter adds one to `(day, update, version, from-version)` and redirects to the zip. Sparkle's user agent is `Dispatch/<version> Sparkle/<version>`, which gives the from-version. A request that isn't from Sparkle counts as `update-other`.
- **0.7.0 and older:** their feed URL (`SUFeedURL`) is fixed, but the feed's content isn't. Once a release is made with `COUNTER` set, the appcast they read names the counter's update URL, so they're counted as updates from 0.7.0 without any change to them.
- Crawlers, link previews and command-line tools count as `bot`. `HEAD` requests aren't counted. If counting fails the redirect still happens.
- Stored per row: the day, the kind, the version and the from-version. No IP address, user agent or referrer.

### Usage counts

- `Sources/DispatchApp/Telemetry.swift`. Each event is a name and at most one label from the fixed list in `counter/events.json` (the app's `Telemetry.Event` and the counter's `functions/_events.js` must match it; tests in both check).
- Counts are added up in memory and go in one batch about a minute after launch, every 10 minutes when there's something to send, and at quit. A failed send is dropped. `app_active` is counted once a day while the app runs.
- A batch: `{ install, app, os, events: [{ name, label, n }] }`. `install` is a SHA-256 of a random ID kept in UserDefaults (`usageInstallID`); the counter hashes it again with `INSTALL_SALT` before storing it. A finished sign-out drops what's waiting and sends only `signed_out` under the old ID (turning sharing off still cancels it); an expired sign-in drops everything. Either way the next batch gets a new ID, and an action that was waiting on WordPress.com when it happened (a like, a comment) isn't counted under the new one.
- Sent only when Info.plist names the counter (`DispatchUsageCountsURL`, an https URL). It doesn't yet: until the counter is deployed and the `dispatch-counts` name is ours, batches are dropped without a sound. A test fails if Info.plist names it early.
- Off in demo mode, in any staged run (a `DISPATCH_*` variable) and under XCTest. `DISPATCH_USAGE_DEBUG=1` prints each batch to stderr instead of sending it; it never turns counting on where it's off.
- `app_active` is counted once a day per install (the day is kept in UserDefaults, so a relaunch doesn't count it again).
- Settings → General → Share anonymous usage counts (`shareUsageCounts`, on by default). Off: nothing more is sent, not even that it was turned off.
- Left out on purpose: search terms, sites, posts, people, notification contents, and errors.

### What's stored

| Table (`wp_dc_…`) | A row | Kept |
|---|---|---|
| `downloads` | day, kind (`first`, `update`, `update-other`, `bot`), version, from-version, count | For good |
| `events` | day, event, label, app version, count | For good. No install ID, no macOS version |
| `installs` | day, double-hashed install ID, app version, macOS major, events that day | 90 days |
| `budget` | day, new install IDs that day | 90 days |

Every count is one atomic upsert; a batch's writes go in one `env.DB.batch()`. Limits: 50 entries and 2,000 counts a batch, 500 per entry, 8 KB a body, 5,000 events per install a day, 20,000 new install IDs a day. The caps are checked just before the writes, so batches racing each other can go over by a batch each, and racing first batches of one install can each add to the new-install budget. `installs` rows are deleted once they're more than 90 days old (kept 90 full days after their day). Spacefast backs up the database (daily or hourly by plan) and keeps backups 7 days, or 30 on Pro, which is why the Privacy section says deleted rows leave backups within 30 days. `COUNTS_OFF=1` on the Space stops all writing; downloads still redirect.

## Working on it

```bash
node --test 'counter/test/*.test.mjs'      # the counter, on SQLite
swift test --filter TelemetryTests          # the app side
node counter/dev/server.mjs --sample        # the counter and its page on this Mac, with made-up numbers
```

`counter/tools/counts.sh` prints the live numbers (needs the read-only token in `~/.config/dispatch-counts/token`). `counter/tools/smoke.sh <url>` checks a deployed counter end to end.

## Turning it on

Each step needs Shaun's OK.

1. A heads-up on the Privacy Policy P2.
2. Deploy: publish `counter/` to a throwaway Space and run `counter/tools/smoke.sh <url> --writes` against it (real MySQL), then create `dispatch-counts` in the same team as the website, set `INSTALL_SALT` as a secret, publish, check `sf crons list` shows `/api/prune`, add public grants on `/download`, `/update/**`, `/api/events` and `/api/prune`, revoke any Open share link the first publish made, make the read-only machine token for `/api/counts`, and run `smoke.sh` again without `--writes`. Check the team's plan for its backup retention: the Privacy section promises 30 days at most.
3. Set `COUNTER` in `release.sh`. For the release that's already out, write its two `site/_redirects` lines by hand (`/download` to the counter, `/get/latest.zip` to the zip) and publish the site: first-time downloads count from then. Update downloads start with the next release's appcast.
4. Ship the app side in the next release, with a line in its notes: add `DispatchUsageCountsURL` (`https://dispatch-counts.space.fast/api/events`) to `Info.plist`, and remove the check in `TelemetryTests.testNoEndpointUntilInfoPlistNamesIt` that it isn't there.
