# Releasing

Dispatch ships as a zip on its website and updates itself with [Sparkle](https://sparkle-project.org) 2.10.0.

## The moving parts

| Piece | Where |
|---|---|
| Website, downloads, update feed | Spacefast Space `dispatchapp`, id `spc_6f81e0c2ca994ef597cc94eb55f421d5`, in team **Shaun's Team** (`shaun-team`). It's public at https://dispatchapp.space.fast. |
| Site source | `site/`: `index.html`, the interactive demo (`sim.js` and `sim.css`), `appcast.xml`, `_redirects` and `releases/`. |
| Update feed | `https://dispatchapp.space.fast/appcast.xml`, set as `SUFeedURL` in `Info.plist`. It's generated, so don't edit it by hand. |
| Download button | `/download`, a 302 redirect in `site/_redirects` that `release.sh` rewrites for each release. With the download counter on (`COUNTER` in `release.sh`), it goes through the counter, which sends people on to `/get/latest.zip`. See [usage-counts.md](usage-counts.md). |
| Release zip | `site/releases/Dispatch-<version>.zip`, the notarized zip from Buildkite. Gitignored and published with the site. The appcast lists only this one release, with no delta updates. |
| Update signing key | EdDSA private key in the login Keychain, under the account `dispatch`. The public key is `SUPublicEDKey` in `Info.plist`. |
| Sparkle tools | `.build/artifacts/sparkle/Sparkle/bin/` (`generate_keys`, `generate_appcast`, `sign_update`), available after the first build. |
| Signed builds | Buildkite, on [`Automattic/wp-dispatch`](https://github.com/Automattic/wp-dispatch): `.buildkite/pipeline.yml` and the fastlane lanes in `fastlane/Fastfile`. See below. |

## Signed builds on Buildkite

Every Buildkite build of `Automattic/wp-dispatch` stops at an input step, "Build a signed and notarized artifact?". Unblock it and a `mac` agent runs `.buildkite/commands/build-sign-notarize.sh`:

1. fetches Automattic's Developer ID Application certificate with fastlane match (`bundle exec fastlane configure_code_signing`, read-only),
2. builds with `SIGN_IDENTITY="Developer ID Application: Automattic, Inc. (PZYM8XX95Q)" ./build.sh`, so the hardened runtime is on,
3. notarizes and staples the app (`fastlane notarize_app`), checking the signature before and after,
4. uploads `dist/Dispatch.zip` as a build artifact, linked from the build's annotation, and sets the commit's "Build, Sign & Notarize" status.

That's all it does: no version bump, no Sparkle signature, no appcast, no publish. The certificate and the App Store Connect key are CI secrets that Apps Infra (Gio Lodi) looks after; they aren't on anyone's Mac, so a signed build only comes from Buildkite. `release.sh` takes that zip and does the rest.

Buildkite builds the app from the repo, `Info.plist` included, so the version has to be bumped and pushed before the Buildkite run.

## Download counts

`release.sh` has a `COUNTER` setting, empty until Dispatch's own counter (`counter/`) is deployed. Empty, releases work exactly as before. Set to `https://dispatch-counts.space.fast`, each release writes:

- `/download` → the counter's `/download` (a first-time download), which redirects to `/get/latest.zip`,
- `/get/latest.zip` → `releases/Dispatch-<version>.zip`,
- the appcast's enclosure → the counter's `/update/<version>.zip` (an update download), which redirects to the zip.

The zip's EdDSA signature is of its contents, so it still checks after the redirect. Try it with `RELEASE_COUNTER=https://dispatch-counts.space.fast ./release.sh <version> <zip> --dry-run`. How the counter works: [usage-counts.md](usage-counts.md).

## Who can download

Everyone. The download button, `/download`, the zip and `appcast.xml` are all public (Sparkle can't sign in anyway). The app works for any WordPress.com account; the Reader's Automattic tab only shows for accounts that can read Automattic's P2s.

The page's P2 parts are the one thing that isn't for everyone: they show only to visitors who can open `site/a8c/demo-data.json`, which a team-only Spacefast grant on `/a8c/**` keeps to the Space's own team. The P2s, people and posts in it are made up. How it works is in Bond's `areas/felix/dispatch/docs/site-access.md`.

The unsigned builds 0.1.0 to 0.6.0 are gone from the site and aren't supported. Nothing in the release process is there for them.

## Ship an update

1. Commit your change and make sure it runs:
   ```bash
   ./build.sh --install
   ```
2. Set the version (the build number goes up by one), then commit it and push it to [`Automattic/wp-dispatch`](https://github.com/Automattic/wp-dispatch) (the `public` remote):
   ```bash
   ./release.sh --bump 0.7.0
   ```
   ```bash
   git commit -m "Bump to 0.7.0" Info.plist
   ```
3. On Buildkite, build that commit, unblock "Build a signed and notarized artifact?" and download `dist/Dispatch.zip` from the build's annotation. The zip has the version baked in, so it must be the build of the bump commit.
4. Review everything since the last release:
   ```bash
   ./tools/release/changes.sh
   ```
   It lists every commit since the last `Release x.y.z` commit (so don't start other commit messages that way), with its message, and the files touched.
5. Write the release notes in `site/releases/Dispatch-<version>.html`. They're required: `release.sh` stops without them. Sparkle shows them in the update window, and they go on the public release log at https://dispatchapp.space.fast/releases/.
   - Format: `<h2>Dispatch 0.5.0</h2><ul><li><strong>Short headline.</strong> A sentence on what's better for you.</li></ul>`.
   - Lead with what people get, not how it was built. Leave out work that doesn't change the app (website, tooling, docs), and anything internal to Automattic: the notes are public.
   - Patch versions for fixes, minor versions for new features.
6. Try it without publishing, then release:
   ```bash
   ./release.sh 0.7.0 ~/Downloads/Dispatch.zip --dry-run
   ```
   ```bash
   ./release.sh 0.7.0 ~/Downloads/Dispatch.zip
   ```
   The script:
   - checks that `Info.plist` is at that version and the release notes exist (and shows what's changed if they're missing),
   - runs the drift check (`tools/drift/check.sh`),
   - checks the Sparkle key in the Keychain matches `SUPublicEDKey`,
   - checks the app in the zip: `com.automattic.dispatch`, the same version and build as `Info.plist`, the same `SUPublicEDKey`, signed with Automattic's Developer ID with a secure timestamp, a notarization ticket stapled, and accepted by Gatekeeper,
   - copies the zip to `site/releases/` (removing any other zips there) and EdDSA-signs it,
   - writes `appcast.xml` with this one release and its notes, then signs the feed itself,
   - rebuilds the release log, `site/releases/index.html` (`tools/release/log.mjs`), and the demo's version,
   - points `/download` at the zip,
   - publishes `site/` to the Space (not with `--dry-run`).

   The first run on a Mac may show a Keychain prompt for `sign_update`. Click **Always Allow**. To check the appcast by hand: `.build/artifacts/sparkle/Sparkle/bin/sign_update --account dispatch --verify site/appcast.xml`.
7. Check that it's live:
   ```bash
   curl -s https://dispatchapp.space.fast/appcast.xml | grep shortVersionString
   ```
   ```bash
   curl -sI https://dispatchapp.space.fast/download | grep -i location
   ```
8. Commit what the release changed and push:
   ```bash
   git add site/appcast.xml site/_redirects site/index.html site/sim.js site/releases/*.html
   ```
   ```bash
   git commit -m "Release 0.7.0"
   ```
   ```bash
   git push
   ```

A `--dry-run` leaves `site/` alone: it works on a copy in `build/dry-run/site/` (made fresh each time) and prints the command to compare the two. If the release stops on the zip, fix the build (or bump again and rebuild on Buildkite) and run the same command again.

To test the script without a notarized zip, `RELEASE_ALLOW_UNSIGNED=1` turns the signature check into a warning. It only works with `--dry-run`.

Versions use `MAJOR.MINOR.PATCH`. Sparkle decides what's newer by `CFBundleVersion` (the build number), so never lower it or reuse one.

## Releasing from another Mac or a fresh clone

1. **The signing key.** Export it on a Mac that has it, then import it on the new one. The file is a secret, so never commit or share it, and delete it after importing.
   ```bash
   .build/artifacts/sparkle/Sparkle/bin/generate_keys --account dispatch -x dispatch-sparkle.key
   ```
   ```bash
   .build/artifacts/sparkle/Sparkle/bin/generate_keys --account dispatch -f dispatch-sparkle.key
   ```
   If the key is lost for good, current installs can't verify new updates. Everyone would have to download a new build by hand, and that build would need a new key in `SUPublicEDKey`. Keep a backup in a password manager.
2. **Spacefast.** Run `sf login` with an account that's a member of Shaun's Team. `release.sh` always publishes to the Space ID above (`site/.spacefast/space.json` names the same Space, `dispatchapp`), so it can't accidentally create a new Space.
3. **Sparkle's tools.** `release.sh` runs `swift package resolve` if they're missing. No old zips are needed.

## Testing an update

To check that installed copies really update:

1. Install the current release from its zip (keep a copy: `release.sh` replaces it in `site/releases/`):
   ```bash
   ditto -x -k Dispatch-<old>.zip ~/Applications/
   ```
   Then launch it.
2. Release a new version.
3. Make Sparkle check right away and install when the app quits:
   ```bash
   defaults write com.automattic.dispatch SULastCheckTime -date "2020-01-01 00:00:00 +0000"
   ```
   ```bash
   defaults write com.automattic.dispatch SUAutomaticallyUpdate -bool true
   ```
4. Restart the app, wait about 20 seconds, then quit it normally:
   ```bash
   osascript -e 'tell application id "com.automattic.dispatch" to quit'
   ```
5. Check the installed version:
   ```bash
   defaults read ~/Applications/Dispatch.app/Contents/Info.plist CFBundleShortVersionString
   ```
6. Undo the test setting:
   ```bash
   defaults delete com.automattic.dispatch SUAutomaticallyUpdate
   ```

## Website

`site/index.html` is one hand-written page: a download button, then one row per benefit (copy on one side, a live demo on the other, alternating), then the install steps. Lead each row with what it does for people, and the feature second.

**The demo** (`sim.js` and `sim.css`) is a working HTML copy of the panel, filled with made-up content:
- Visitors can click and use `j`, `k`, `←`, `→`, `l`, `s`, `o` and `esc`.
- Every `[data-dispatch-sim]` element is its own stage with its own made-up data. Its value names the tour chapter it plays, for example `data-dispatch-sim="comments"`.
- A stage plays its chapter on a loop with a pretend cursor while it's on screen, and rests when it scrolls away.
- The demo can also pop out into a window (`detach`/`attach`/`closeWindow`), which puts Dispatch in the desk's Dock, and show a ⌘-Tab switcher (`switcher`), for the Window row.
- The gear's Settings… (or ⌘,) and Send Feedback… open their own windows on the desk (`settings`, `feedback`), copied from `Settings.swift` and `Feedback.swift`. The feedback form sends nothing.
- Browse is the app's magazine: Editor's picks, Recommended for you and By topic, each a lead story with a big image and rows with thumbnails (`site/img/stories/`), Follow on hover. A story opens in the reader.
- Use motion only where it shows something a still can't. A stage with `data-sim-still="<scene>"` skips the tour and shows one scene (see `SCENES` in `sim.js`) that visitors can click around in. Notifications and P2s are stills.
- Copy the app exactly: sizes, weights and colors from the SwiftUI views, and reader pages built the way `Store.buildPage` and `ReaderStore.page` build them. The drift check (below) holds the layout to that.
- The made-up people, sites, posts and notifications live in `site/demo-data.json`. The app's demo mode reads the same file.
- Hovering a made-up person or site opens a hovercard, as in the app.
- The page's columns frame the whole screen: a close-up on the menu bar and list, and when the reader opens the camera pulls back to show the full panel, menu bar and Dock. Phone-width stages are too narrow for that wide shot, so their camera follows the list or the reader instead.
- A real click or key hands that stage to the visitor until they press its play button.
- It can be driven from code through `window.DispatchSims` (one per stage; `window.DispatchSim` is the first): `play()`, `pause()`, `chapter(name)`, and `do.*` for individual actions. See the header comment in `sim.js`.

When the app gains or changes a visible feature, update the demo data, its actions and the tour, and give it a row if it's worth one.

### The drift check

`./tools/drift/check.sh` checks that the demo still matches the app, and `release.sh` runs it first and won't ship if it fails:

1. It renders the real app's views from `site/demo-data.json` in demo mode, offscreen (see `Demo.swift`). No network, no menu bar item, no window on screen, and nothing touches the installed app or its data.
2. It renders the same scenes of the website demo in headless Chromium (`tools/drift/measure.mjs`, using `tools/drift/stage.html`).
3. It compares where every tagged part landed (`tools/drift/compare.mjs`): within 1.5pt for layout, with a little more slack for text widths. The report, with both renders side by side and the differences outlined, is `build/drift/report.html`.

Parts are tagged with `.driftTag("name")` in the SwiftUI views and `data-drift="name"` in `sim.js`, using the same names. Rows are scoped by position (`row.0.title`). The scenes are `Demo.scenes` in `Demo.swift` and `SCENES` in `sim.js`; keep the two lists in step. When you add a visible part to the app, tag it on both sides.

It measures positions and sizes, not colors or the reader's article text, so still look at the report's renders. It needs Playwright: it uses `~/.cache/pr-screenshots` if that has it, or run `npm install` and `npx playwright install chromium-headless-shell` in `tools/drift` once.

**Cache busting:** `index.html` loads `sim.css?v=…` and `sim.js?v=…`, where the value is the file's content hash. After editing either file, run `./bust-site.sh`. `release.sh` runs it too, after setting `VERSION` in `sim.js` (shown in the demo's ⋯ menu) to the release. To update the site without a release:

```bash
cd site && sf publish --space spc_6f81e0c2ca994ef597cc94eb55f421d5 --yes --wait
```

To preview it locally, run any static server on `site/`, for example `python3 -m http.server -d site`. The `_redirects` file only works on Spacefast.

Never put real notifications, P2 content or anything internal to Automattic on the site. The demo's people and blogs are made up.

## Not done yet

- **Automattic-owned OAuth client.** The app signs in with Shaun's WordPress.com app, 151672. See [auth.md](auth.md).
