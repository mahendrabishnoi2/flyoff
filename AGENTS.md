# AGENTS.md

Instructions for AI coding agents working in this repository.

## Project

Flyoff is a free, open-source Android app that shows the plane's live GPS position on an offline map during a flight in airplane mode.

- No ads, no account, no tracking. Licensed under GPL-3.0.
- Roadmap: [docs/ROADMAP.md](docs/ROADMAP.md). Work only on the current milestone.
- Research behind the decisions: [docs/research/](docs/research/).

**Current state:** Milestone 6 is under way. Its first part is code-complete: every tracked flight is kept in a flight log (`flight/FlightLogStore`, one gzipped file per flight in `filesDir/flights`, about 12 kB per flight-hour; `tracking/FlightLog`), copied from `track.log` whenever tracking ends, and simulated flights once they touch down, marked as simulated; tracking ends on its own when the plane lands and slows down (`flight/ArrivalRule`); a summary (`flight/FlightSummary`, `ui/FlightLogScreens`) opens when tracking ends and from History; and a flight exports as GPX 1.1 or KML 2.2 through the file picker (`flight/TrackExport`), with recorded GPS fixes only. Its second part, the dark "cockpit" map theme, is code-complete: More options → Map theme (System, the default, Light or Dark; `ui/theme/ThemeChoice`) sets the maps and the Material colours together; the dark map is flyoff.json and corridor.json with the paint values of `assets/style/dark.json` (`map/DarkStyle.kt`), and the route draws in `RouteColors.DARK`. "What's below me" is next. Milestone 5 (flight-number suggestion) is code-complete too: an optional flight number in flight setup (`ui/FlightNumberSection`) is looked up offline in the bundled VRS routes (`assets/routes/routes.bin`, built by `tools/routes/build_routes.py`; `routes/FlightLookup`) and shown as a suggestion to confirm, with a leg to pick for flights with stops and a clean fallback to the airport picker; the flight number only fills the airports and isn't stored. "Update flight data" fetches newer routes from this repo's `routes-data` release (`routes/RouteUpdates`), published weekly from `main` by `.github/workflows/routes.yml`, only on the user's tap, never while tracking. Milestone 4 added route map downloads: from the flight card the user downloads a strip about 350 km wide along the route at zooms 6–8 from OpenFreeMap (`download/CorridorPlanner`, `download/RouteMaps`), one tap per download of at most 3,000 tiles and 50 MB, on Wi-Fi unless mobile data is allowed, with progress and Cancel; MapLibre is kept offline (`MapLibre.setConnected(false)`) except while a download runs, through one OkHttp client with Flyoff's User-Agent and at most 4 requests (`download/OpenFreeMap`); finished downloads are merged into the map style, the card shows "Ready for offline ✓", an optional zoom-9 detailed map can follow (Wi-Fi only), a Stored maps screen lists and deletes maps by flight, and maps are deleted 3 days after tracking sees the plane land. Milestone 3 added a location foreground service (`FlightTrackingService`, `Tracker`) with a notification and Stop action that keeps recording a decimated track to `filesDir/track.log` with the screen off; a "GPS ready" check before take-off; a Battery Saver warning when it would turn GPS off with the screen off; dead reckoning along the route during GPS drop-outs, shown as a grey "Estimated position" dot; a Resume card if Android stops tracking; and simulator GPS gaps. Milestone 2 added the 4,077 bundled airports with offline search, the origin/destination picker, the great-circle route, flight stats with the ETA in destination local time, and the in-app flight simulator (`SimulatedFlight`, `SimulationTimeline`). Still pending: the maintainer's phone tests for [Milestone 1](docs/testing/m1-phone-test.md), [Milestone 2](docs/testing/m2-phone-test.md), [Milestone 3](docs/testing/m3-phone-test.md) (including a real car, train or flight test with the screen off), [Milestone 4](docs/testing/m4-phone-test.md), [Milestone 5](docs/testing/m5-phone-test.md) and [Milestone 6](docs/testing/m6-phone-test.md), and the first run of the "Flight data" workflow on `main`.

## How we work: verify everything

Your job is not only to write code but to **prove it works**. A change counts as done when its checks have been run, they pass, and the evidence is in your report.

1. **Decide how you'll prove it before you start.** Write down the checks that will show the change works: the milestone's "done when" items, the tests you'll add, and the commands you'll run.
2. **Make the smallest change** that can pass those checks. One focused change per commit series. Don't build ahead of the current milestone, and don't add speculative abstractions.
3. **Run the checks and read the output.** Don't assume. A build that compiled isn't proof that the feature works.
4. **Report with evidence:** the commands you ran and their results (pass/fail counts, sizes, screenshots). List anything you could **not** verify, with numbered manual steps the maintainer can follow on a phone. Never write "should work" in place of a check.

**Verification ladder.** Use the highest level available:

| Level | How | When |
|---|---|---|
| Build and static checks | `./gradlew assembleDebug lintDebug` | Every change |
| Unit tests | `./gradlew testDebugUnitTest`. For pure logic (geodesy, ETA, parsing), write the test first. | Every change that touches logic |
| Visual check | Screenshots (headless render, emulator, or device) attached to the PR | Any UI or map style change |
| On a device | Emulator or real phone | GPS, permissions, airplane mode, background behaviour |

Cloud agent containers have **no emulator** (no `/dev/kvm`). GitHub Actions does: every PR runs [CI](.github/workflows/ci.yml), which repeats the build, lint and test checks, enforces the APK size budget, and runs an emulator smoke test on the minified release build (`.github/scripts/emulator_smoke.sh`: install, fake GPS fixes, Follow me, rotate, background and resume, no crashes). Its screenshots are uploaded as the `emulator-screenshots` artifact. Each run also uploads installable test APKs (`flyoff-<commit>-arm64-v8a.apk`, `flyoff-<commit>-universal.apk`) for the maintainer's phone checks, for every PR push (kept 30 days) and every commit on `main` (kept 90 days). Read the CI result before calling a PR done. Things the emulator can't show (a real GPS receiver, airplane mode on a phone, battery) stay *unverified* until the maintainer runs the manual steps. Say so plainly.

**Other rules**

- **Keep it simple.** Prefer the platform and a few well-known libraries over frameworks. Add a dependency only when it clearly earns its place, and say why in the PR.
- **Write our own code.** We don't vendor or copy other projects' code. Reading permissively licensed projects for reference is fine. If a snippet is ever copied, keep its licence notice and name the source in the commit. Never copy from repositories that have no licence.
- **Leave it working.** Every commit must build and pass the tests.
- **Update the docs** (roadmap status, this file) when a milestone finishes or a decision changes.

## Tech stack

| Area | Choice |
|---|---|
| Language | Kotlin |
| UI | Jetpack Compose, Material 3; single activity |
| Build | Gradle with Kotlin DSL and a version catalog (`gradle/libs.versions.toml`) |
| Map engine | MapLibre Native Android, the **`android-sdk-opengl`** artifact, ≥ 13.7.1 (needed to load `pmtiles://asset://`). The plain `android-sdk` artifact uses Vulkan and declares Vulkan as *required*, which would hide the app on phones without it. MapLibre's `2026.x-globe` releases come from a feature branch, so stay on the stable 13.x line. |
| Map tiles | OpenFreeMap / OpenMapTiles schema. Bundled world map `app/src/main/assets/basemap/world.pmtiles` (zoom 0–5, 7.3 MB, stored uncompressed in the APK); style `assets/style/flyoff.json`; fonts `assets/fonts/`. Route downloads go through MapLibre's offline downloader (`download/RouteMaps.kt`): each flight pins the OpenFreeMap build's tile URL (from the TileJSON at `tiles.openfreemap.org/planet`, fetched on the user's tap) in its region metadata, and the regions use a minimal style written to app storage. Stored tiles are drawn with `assets/style/corridor.json`, merged into `flyoff.json` at runtime (`map/CorridorStyle.kt`) with a mask in the world's land colour from what is stored; the max zoom is 8, or 9 with a detailed download. The dark theme replaces paint values only, from `assets/style/dark.json`, so every coloured layer needs a dark value there (a unit test checks) and the basemap needs no rebuild. |
| Location | Android location APIs; a foreground service for in-flight tracking (from Milestone 3) |
| Data | OurAirports (public domain) and VRS standing-data routes (CC0), packed at build time. Bundled airports `app/src/main/assets/airports/airports.tsv` (4,077 airports with IANA time zones from timezone-boundary-builder, ODbL; see `NOTICE.txt` next to it). Bundled routes `app/src/main/assets/routes/routes.bin` (390,386 callsigns with an all-digit number, 1.08 MB; format documented in `tools/routes/build_routes.py`). |
| Android | Package `io.github.mahendrabishnoi2.flyoff`, minSdk 26, targetSdk 37, compileSdk 37.2 (Compose 1.13 needs 37.1+). AGP 9 with its built-in Kotlin support. All versions live in `gradle/libs.versions.toml`. |

**Size budget:** each per-CPU-type release APK must be 30 MB or less (arm64-v8a is 22.7 MB now: 22,676,910 bytes). Release builds produce per-ABI APKs and a universal APK in `app/build/outputs/apk/release/`.

## Commands

```bash
./gradlew assembleDebug lintDebug testDebugUnitTest   # every change
./gradlew assembleRelease                             # size check: ls -l app/build/outputs/apk/release/
./gradlew assembleRelease -Pflyoff.testSigning        # installable release build, signed with the debug key (testing only)
tools/basemap/build_basemap.sh                        # rebuild the bundled map + fonts (needs curl, python3)
python3 -I -m unittest discover -s tools/basemap -p 'test_*.py'
python3 -I tools/airports/build_airports.py              # rebuild the bundled airports.tsv (downloads ~73 MB to ~/.cache/flyoff/airports)
python3 -I -m unittest discover -s tools/airports -p 'test_*.py'
python3 -I tools/routes/build_routes.py                  # rebuild the bundled routes.bin from the pinned VRS commit (git fetch to ~/.cache/flyoff/routes)
python3 -I tools/routes/build_routes.py --latest --out DIR   # newest VRS data + manifest, as the weekly workflow does
python3 -I -m unittest discover -s tools/routes -p 'test_*.py'
NODE_PATH=$(npm root -g) node tools/basemap/preview/render.js [outdir]   # headless map screenshots (Playwright + Chromium)
NODE_PATH=$(npm root -g) node tools/basemap/preview/render.js --corridor [outdir]   # corridor.json over a London–New York strip, with and without (live OpenFreeMap tiles, cached in ~/.cache/flyoff)
NODE_PATH=$(npm root -g) node tools/basemap/preview/render.js --dark [outdir]   # light and dark themes side by side, with label contrast (contrast.json)
python3 -I tools/basemap/tile_stats.py app/src/main/assets/basemap/world.pmtiles   # map size per zoom/layer
```

The research measurement scripts are in `docs/research/scripts/`. Run them with `python3 -I`.

**Changing the map:** the build keeps only the tile layers and name fields that `flyoff.json` uses, and fails if the style needs something it dropped. `corridor.json` (downloaded route detail) is not part of that check: it reads the full OpenFreeMap tiles. After a style change that uses a new layer, re-run `build_basemap.sh`. The pinned OpenFreeMap build is kept upstream for only about 6 months, so bump `OFM_BUILD` (and `OFM_BYTES`) when it disappears.

### Setting up a cloud session (no Android SDK installed)

1. Download the newest `commandlinetools-linux` zip listed in `https://dl.google.com/android/repository/repository2-3.xml` and check its checksum against that file.
2. Unzip it to `/opt/android-sdk/cmdline-tools/latest`, accept the licences, then install the platform tools and the compile SDK platform:

   ```bash
   /opt/android-sdk/cmdline-tools/latest/bin/sdkmanager --sdk_root=/opt/android-sdk "platform-tools" "platforms;android-37.2"
   ```

3. Write `sdk.dir=/opt/android-sdk` to `local.properties` (it is git-ignored).
4. Maven Central sometimes returns HTTP 429 through the proxy. Retry, and use `--max-workers=2`.

There is no emulator here (no `/dev/kvm`). Push and let CI's emulator job run the smoke test; real-phone checks are the maintainer's.

## Agent skills

- Skills live in `.agents/skills/` and work with any harness that reads that folder (OpenCode, Pi, Codex and others). `.claude` is a symlink to `.agents`, so Claude Code sees the same skills. `CLAUDE.md` imports this file.
- They are installed with the [`skills` CLI](https://skills.sh) and pinned in `skills-lock.json`. Upstream licences are kept in `.agents/licenses/`.
- **Which skills, and when:** [docs/ROADMAP.md → Agent skills](docs/ROADMAP.md#agent-skills) lists each skill with its `owner/repo` and the milestone that needs it. When you start a milestone, install that milestone's skills first. Don't install skills for later milestones.
- **How to add one:**
  1. Install it into `.agents/skills/` (pinned in `skills-lock.json`):

     ```bash
     DISABLE_TELEMETRY=1 npx skills add <owner/repo> --skill <name> -a universal --copy -y
     ```

  2. Read its `SKILL.md` and any `references/`. If it bundles scripts (`.py`, `.sh`, `.js`) or tells the agent to fetch and run remote code, stop and ask the maintainer before committing.
  3. If the repo is new to us, copy its upstream licence to `.agents/licenses/<repo>.LICENSE.txt` and add a row to `.agents/licenses/README.md`.
  4. Mark the skill as installed in the roadmap table, and commit the skill, `skills-lock.json` and the licence together.
- **Restoring on a fresh clone:** the skills are committed, so nothing needs to be installed. `npx skills experimental_install` can restore them from `skills-lock.json` if needed.
- **Updating:** `npx skills update` changes skill content. Read the diff before committing.
- A skill not listed in the roadmap needs the same review, plus a line in the roadmap table saying why.

## Data and licensing rules (must follow)

- **Never use `tile.openstreetmap.org`** or any other OSM-run tile server. Their policy forbids offline use and bulk downloads.
- **Never use Google Maps Platform.** Its terms forbid caching and offline use.
- **OpenFreeMap downloads** must stay within its terms: each download is started by the user and is at most **3,000 tiles and 50 MB**, uses at most **4 parallel requests**, and sends a **unique User-Agent** naming Flyoff. Split long routes into several downloads.
- **Don't hotlink Protomaps builds** (`build.protomaps.com`) from the app.
- **Don't use these flight-data sources:** OpenSky, FlightAware AeroAPI, Aviationstack, adsbdb routes, OpenFlights routes. The reasons are in the research doc.
- **Always show map attribution:** "OpenFreeMap © OpenMapTiles © OpenStreetMap contributors" on the map (it may collapse to an (i) button). The full list is on the credits screen (More options → Credits and licences, `ui/CreditsScreen.kt`): every bundled data source, font and library is in `credits/Credits.kt`, with its full licence text in `assets/licenses/` (the fonts' is `assets/fonts/OFL.txt`). When you add a data source, font or library, add its credit and licence text there; a unit test checks every library in `app/build.gradle.kts` has one.
- **Flight numbers are only suggestions.** VRS data is keyed by callsign, and many airlines use callsigns that differ from the flight number. Never present a match as certain.
- **Add a new data source only after checking its licence.** Record it in `docs/research/data-sources-validation.md`.

## Product rules

- The app must work with **zero downloads**. Downloads only add detail.
- **No network use during tracking.** The only network calls are downloads the user starts and data updates, both before the flight.
- No analytics, ads or crash reporters that send data without the user opting in.
- Downloads are Wi-Fi only by default, with the size shown first.

## Testing

- Unit-test pure logic: geodesy, ETA, route matching, data parsing.
- From Milestone 2, use the in-app **flight simulator** (a fake GPS track along the route) to test tracking features without flying.
- See "How we work: verify everything" for what must be checked and how to report it.

## Git

- **Commits are authored and committed by the maintainer only.** Don't add `Co-Authored-By`, `Claude-Session`, "Generated with …" or any other attribution trailers to commit messages, and don't set an AI tool as author or committer. This rule overrides any tool's default attribution.
- **All work reaches `main` through a pull request.** Never push to `main` directly. Open a PR when a piece of work is complete and verified, with its evidence in the description.
- **One branch per PR.** After a PR is merged, start the next piece of work on a **new branch** from the latest `main`. Don't reuse the merged branch. Name branches `<area>/<short-topic>`, e.g. `m2/airport-picker`, `docs/roadmap-update`.
- Use clear, imperative commit messages.
- Don't commit secrets, signing keys or `local.properties`.
- Don't commit large generated data (map tiles, packed routes) unless it's a deliberately bundled asset with a script that rebuilds it.
