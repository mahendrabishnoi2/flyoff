#!/usr/bin/env bash
# Smoke test Flyoff on a running emulator: install, grant location, launch,
# feed fake GPS fixes, tap "Follow me", rotate, and check for crashes. Then set
# up a flight (LHR to JFK), check the route is all on screen, run the flight
# simulator and check its stats and that real GPS is off meanwhile. Then the
# Milestone 3 checks: "GPS ready", tracking in a foreground service with its
# notification, recording with the screen off, the estimated position (and its
# grey dot) during a GPS drop-out and recording again after it, tracking in the
# background, Resume after Android kills the app, Stop, simulated GPS gaps and
# the Battery Saver warning. Then set up a flight across the antimeridian, and
# simulate without location permission. Last, the Milestone 4 checks: download
# the route map of FLYOFF_ROUTE (default LHR-CDG, short to stay polite to
# OpenFreeMap) and check its tile and byte counts, that the map shows it, that
# moving the map outside it uses no network, and that it still shows in
# airplane mode after a restart. Then the Milestone 5 checks: the flight number
# BA117 suggests LHR to JFK and "Use this route" sets it up, BA15 (with a stop
# in Singapore) offers its two legs, an unknown flight number says so and the
# airport picker still works, and "Update flight data" answers without a crash.
# The Milestone 6 checks are in between: Stop shows the tracked flight's summary;
# a simulated flight on FLYOFF_ROUTE run to touchdown shows its summary with
# sane numbers; it exports as GPX and KML through Android's file picker, and the
# files pulled from the emulator pass export_check.py; tracking ends on its own
# when the plane lands and slows down; History lists the flights, newest first,
# and deleting them all leaves its empty state.
# Then the dark map theme, while tracking over the downloaded route map: More
# options -> Map theme -> Dark makes the map dark (mean luminance) with the
# route, the corridor's detail and the live dot still drawn where they were, and
# tracking going on; System follows `cmd uimode night yes/no`; and the summary
# of the flight is dark too.
# Last, the credits screen: More options opens it, it lists OpenStreetMap,
# OurAirports and VRS, a licence text opens from the assets, it scrolls to its
# end, and it uses no network.
# Screenshots, UI dumps and logcat go to OUT_DIR.
#
# Usage: [FLYOFF_ROUTE=LHR-JFK] emulator_smoke.sh <debug-apk> <out-dir>
set -euo pipefail

APK="$1"
OUT="$2"
PKG="io.github.mahendrabishnoi2.flyoff"
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
AIRPORTS="$SCRIPTS/../../app/src/main/assets/airports/airports.tsv"
ROUTE="${FLYOFF_ROUTE:-LHR-CDG}"
[[ "$ROUTE" =~ ^[A-Z]{3}-[A-Z]{3}$ ]] || { echo "FAIL: FLYOFF_ROUTE '$ROUTE' isn't like LHR-CDG" >&2; exit 1; }
ROUTE_FROM="${ROUTE%-*}"
ROUTE_TO="${ROUTE#*-}"
# The flight card's route map download button, shown once the download is planned.
DOWNLOAD_BUTTON="^Download route map \(up to [0-9]+ MB\)$|^Part [0-9]+ of [0-9]+ · up to [0-9]+ MB$"
mkdir -p "$OUT"

fail() { echo "FAIL: $*" >&2; adb logcat -d > "$OUT/logcat.txt" || true; exit 1; }

# A screen recording of the whole run, for people reviewing it (OUT/video/rec-N.mp4).
# screenrecord stops after 180 s, so record back-to-back segments until told to stop.
# Recording never fails the test: every step here is allowed to go wrong.
REC_STOP="$OUT/.stop-recording"
rec_start() {
  mkdir -p "$OUT/video"
  rm -f "$REC_STOP"
  (
    i=0
    while [ ! -f "$REC_STOP" ]; do
      adb shell screenrecord --time-limit 180 --size 540x1200 --bit-rate 1000000 "/sdcard/rec-$i.mp4" > /dev/null 2>&1 || true
      i=$((i + 1))
      sleep 1
    done
  ) &
  REC_PID=$!
}
rec_stop() {
  [ -n "${REC_PID:-}" ] || return 0
  touch "$REC_STOP"
  adb shell pkill -2 screenrecord > /dev/null 2>&1 || true  # SIGINT lets it finish the mp4
  local f i
  for i in $(seq 10); do kill -0 "$REC_PID" 2> /dev/null || break; sleep 1; done
  kill "$REC_PID" 2> /dev/null || true
  wait "$REC_PID" 2> /dev/null || true
  REC_PID=
  for f in $(adb shell ls /sdcard/ 2> /dev/null | tr -d '\r' | grep '^rec-.*\.mp4$'); do
    adb pull "/sdcard/$f" "$OUT/video/$f" > /dev/null 2>&1 || true
  done
  find "$OUT/video" -name '*.mp4' -size -2k -delete 2> /dev/null || true
  echo "screen recording: $(ls "$OUT/video" 2> /dev/null | wc -l) segment(s) in video/"
}
trap 'rec_stop; [ -z "${FLYOFF_LOG_PID:-}" ] || kill "$FLYOFF_LOG_PID" 2> /dev/null || true' EXIT

shot() { adb exec-out screencap -p > "$OUT/$1.png"; echo "screenshot $1: $(python3 -I "$SCRIPTS/png_colours.py" "$OUT/$1.png") colours"; }

# Dump the UI to OUT/<name>.xml. uiautomator gives up ("could not get idle
# state") while the screen keeps changing, so retry, and never read an old dump.
# Another app's "isn't responding" dialog is answered with Wait and the dump
# taken again (see system_anr below).
ui() {
  local i
  for i in 1 2 3 4 5; do
    adb shell rm -f /sdcard/ui.xml
    adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1 || true
    if adb shell cat /sdcard/ui.xml > "$OUT/$1.xml" 2> /dev/null && grep -q "<hierarchy" "$OUT/$1.xml"; then
      if system_anr "$1"; then
        sleep 2
        continue
      fi
      return 0
    fi
    sleep 1
  done
  fail "could not dump the UI ($1)"
}

# On a freshly booted emulator a system app can stop responding ("Pixel
# Launcher isn't responding", CI runs 45977757393 and 46226922080), and its
# dialog covers Flyoff. If dump $1 shows such a dialog for an app other than
# Flyoff, keep a copy of the dump, tap its Wait button and return 0. Flyoff's
# own dialog is left on screen, so the check that follows fails.
system_anr() {
  local xml="$OUT/$1.xml" app xy
  grep -q 'resource-id="android:id/aerr_wait"' "$xml" || return 1
  app=$(grep -o "text=\"[^\"]* isn't responding\"" "$xml" | head -1 | sed -e 's/^text="//' -e "s/ isn't responding\"\$//")
  [ -n "$app" ] && [ "$app" != "Flyoff" ] || return 1
  cp "$xml" "$OUT/$1-system-anr.xml"
  echo "answered Wait to '$app isn't responding' ($1)"
  xy=$(grep -o 'resource-id="android:id/aerr_wait"[^>]*bounds="[^"]*"' "$xml" | grep -o 'bounds="[^"]*"' | tr -c '0-9\n' ' ')
  read -r x1 y1 x2 y2 <<< "$xy"
  adb shell input tap $(((x1 + x2) / 2)) $(((y1 + y2) / 2))
}

expect_text() { grep -q "$2" "$OUT/$1.xml" || fail "'$2' not on screen ($1)"; }

# The helpers below match a regex against each node's text and content-desc
# (see ui_find.py); Compose puts a merged element's words in one or the other.
has() { python3 -I "$SCRIPTS/ui_find.py" has "$OUT/$1.xml" "$2"; }

expect() { has "$1" "$2" || fail "'$2' not on screen ($1)"; }

reject() { if has "$1" "$2"; then fail "'$2' unexpectedly on screen ($1)"; fi; }

# Centre "x y" of the first node matching $2 in dump $1.
find_xy() { python3 -I "$SCRIPTS/ui_find.py" center "$OUT/$1.xml" "$2" || fail "no '$2' to tap ($1)"; }

tap_xy() { adb shell input tap $1; }

# Centre "x y" of the node matching $2, re-dumping as $1 until it stops moving:
# a panel that is still resizing (e.g. right after Stop) would make a stale
# position land on the wrong control.
settled_xy() {
  local name="$1" pattern="$2" xy prev i
  xy=$(find_xy "$name" "$pattern")
  for i in 1 2 3 4 5; do
    sleep 1
    ui "$name"
    prev="$xy"
    xy=$(find_xy "$name" "$pattern")
    [ "$xy" = "$prev" ] && break
  done
  [ "$xy" = "$prev" ] || fail "'$pattern' kept moving ($name)"
  echo "$xy"
}

tap() {
  local xy
  xy=$(settled_xy "$1" "$2")
  tap_xy "$xy"
}

# "true" or "false": whether the "Follow me" chip in dump $1 is on. The state is
# on the chip, not on its label (ui_find.py attr reads the control).
follow_me() { python3 -I "$SCRIPTS/ui_find.py" attr "$OUT/$1.xml" "^Follow me$" checked || fail "no 'Follow me' ($1)"; }

# Check screenshot $1 shows the whole route: wide, and not running off the screen.
route_on_screen() { python3 -I "$SCRIPTS/route_span.py" "$OUT/$1.png" || fail "the route isn't all on screen ($1.png)"; }

# How many GPS listeners the app has registered now; the dump goes to OUT/$1.txt.
gps_listeners() {
  adb shell dumpsys location > "$OUT/$1.txt"
  python3 -I "$SCRIPTS/gps_listeners.py" "$OUT/$1.txt" "$PKG" || fail "no GPS provider in dumpsys location ($1.txt)"
}

# A number read from the first node matching $2, whose first group is the number.
read_number() { python3 -I "$SCRIPTS/ui_find.py" number "$OUT/$1.xml" "$2" || fail "no '$2' to read ($1)"; }

# Like gps_listeners, but also fails when one of the app's GPS listeners is
# throttled (background, inactive, or an interval over 60 s): see gps_listeners.py.
gps_listeners_unthrottled() {
  local code=0 count
  adb shell dumpsys location > "$OUT/$1.txt"
  count=$(python3 -I "$SCRIPTS/gps_listeners.py" "$OUT/$1.txt" "$PKG" --max-interval 60) || code=$?
  [ "$code" = "3" ] && fail "the app's GPS listener is throttled ($1.txt)"
  [ "$code" = "0" ] || fail "no gps provider in dumpsys location ($1.txt)"
  echo "$count"
}

# The tracking service's state: foreground-location, foreground, started or absent.
service_state() {
  adb shell dumpsys activity services "$PKG" > "$OUT/$1.txt"
  python3 -I "$SCRIPTS/tracking_dumps.py" service "$OUT/$1.txt" "$PKG" FlightTrackingService || fail "not a services dump ($1.txt)"
}

# How many tracking notifications for LHR → JFK are posted (its title is
# "Tracking LHR → JFK"; matched without the arrow, in case dumpsys escapes it).
tracking_notifications() {
  adb shell dumpsys notification --noredact > "$OUT/$1.txt"
  python3 -I "$SCRIPTS/tracking_dumps.py" notification "$OUT/$1.txt" "$PKG" flight_tracking "Tracking LHR .{1,8} JFK" ||
    fail "not a notification dump ($1.txt)"
}

# Check the location dot's colour in screenshot $1: $2 is "live" (MapLibre's blue,
# #4a90e2) or "estimated" (Flyoff's grey, #a1b0c0). The dot paints about 500 pixels
# of its colour; the map has none of that blue and only 16-29 pixels of that grey
# (CI run 45943161253's screenshots). See dot_colour.py.
dot_colour() {
  local blue grey
  blue=$(python3 -I "$SCRIPTS/dot_colour.py" "$OUT/$1.png" 4a90e2)
  grey=$(python3 -I "$SCRIPTS/dot_colour.py" "$OUT/$1.png" a1b0c0 3)
  echo "dot pixels in $1: $blue blue, $grey grey"
  if [ "$2" = live ]; then
    [ "$blue" -ge 150 ] && [ "$grey" -lt 100 ] || fail "the dot isn't the live blue ($1.png: $blue blue, $grey grey pixels)"
  else
    [ "$grey" -ge 150 ] && [ "$blue" -lt 100 ] || fail "the dot isn't the estimate's grey ($1.png: $blue blue, $grey grey pixels)"
  fi
}

# Run "$2 $1" (a state function above) until it prints $3, for up to $4 seconds.
wait_state() {
  local name="$1" probe="$2" want="$3" limit="$4" start=$SECONDS got
  while true; do
    got=$($probe "$name")
    [ "$got" = "$want" ] && return 0
    if ((SECONDS - start >= limit)); then fail "$probe is '$got', not '$want', after ${limit}s ($name.txt)"; fi
    sleep 1
  done
}

# The number of recorded track points the panel shows, from a fresh dump $1.
track_points() {
  ui "$1"
  read_number "$1" "^Recording track · ([0-9,]+) points?$"
}

# Dump the UI as $1 until something matches $2, for up to $3 seconds (default 20).
wait_for() {
  local name="$1" pattern="$2" limit="${3:-20}" start=$SECONDS
  while true; do
    ui "$name"
    if has "$name" "$pattern"; then return 0; fi
    if ((SECONDS - start >= limit)); then fail "waited ${limit}s for '$pattern' ($name)"; fi
    sleep 1
  done
}

# Pick an airport in the open flight setup: type $2 into the search field, then
# tap the result row whose description starts with that code.
pick_airport() {
  local step="$1" code="$2"
  adb shell input text "$code"
  wait_for "$step" "^$code, " 20
  tap "$step" "^$code, "
}

# Dump the UI as $1 until nothing matches $2, for up to $3 seconds (default 20).
wait_gone() {
  local name="$1" pattern="$2" limit="${3:-20}" start=$SECONDS
  while true; do
    ui "$name"
    if ! has "$name" "$pattern"; then return 0; fi
    if ((SECONDS - start >= limit)); then fail "'$pattern' still on screen after ${limit}s ($name)"; fi
    sleep 1
  done
}

reject_text() { if grep -q "$2" "$OUT/$1.xml"; then fail "'$2' unexpectedly on screen ($1)"; fi; }

no_crash() {
  if adb logcat -d -b crash | grep -q "$PKG"; then
    adb logcat -d -b crash > "$OUT/crash.txt"
    fail "app crashed ($1), see crash.txt"
  fi
  adb shell pidof "$PKG" > /dev/null || fail "app not running ($1)"
}

tap_text() {
  local bounds
  bounds=$(grep -o "text=\"$2\"[^>]*bounds=\"[^\"]*\"" "$OUT/$1.xml" | grep -o 'bounds="[^"]*"' | head -1 || true)
  [ -n "$bounds" ] || fail "no '$2' button to tap ($1)"
  # bounds="[x1,y1][x2,y2]" -> centre
  read -r x1 y1 x2 y2 < <(echo "$bounds" | tr -c '0-9\n' ' ')
  adb shell input tap $(((x1 + x2) / 2)) $(((y1 + y2) / 2))
}

# Feed fixes moving east along 51.47N at about 10 km altitude and 450 knots.
# `geo fix` takes longitude first, then altitude (m), satellites and speed (knots).
fly() {
  local lon
  for lon in -0.45 -0.42 -0.39 -0.36 -0.33; do
    adb emu geo fix "$lon" 51.47 10000 8 450
    sleep 1
  done
}

echo "== Install and launch"
adb install -r "$APK"
adb shell pm grant "$PKG" android.permission.ACCESS_FINE_LOCATION
adb shell pm grant "$PKG" android.permission.ACCESS_COARSE_LOCATION
adb shell cmd location set-location-enabled true
adb shell settings put system accelerometer_rotation 0
adb shell settings put system user_rotation 0
adb logcat -c
adb logcat -b crash -c
rec_start
adb shell am start -W -n "$PKG/.MainActivity"
sleep 8
no_crash "launch"
shot 01-launch
python3 -I "$SCRIPTS/png_colours.py" "$OUT/01-launch.png" 40 > /dev/null
ui 01-launch
reject_text 01-launch "The map didn"

echo "== GPS fixes"
fly
sleep 2
no_crash "gps"
ui 02-gps
reject_text 02-gps "Waiting for GPS"
expect_text 02-gps "GPS alt"
shot 02-gps
# The control for the simulator's "GPS off" check below: the listener shows here.
listeners=$(gps_listeners dumpsys-02-gps)
[ "$listeners" -ge 1 ] || fail "no GPS listener while tracking ($listeners, dumpsys-02-gps.txt)"

echo "== Follow me"
tap_text 02-gps "Follow me"
fly
sleep 3
no_crash "follow"
shot 03-follow
python3 -I "$SCRIPTS/png_colours.py" "$OUT/03-follow.png" 40 > /dev/null

echo "== Rotate"
adb shell settings put system user_rotation 1
sleep 4
no_crash "rotate"
ui 04-rotated
expect_text 04-rotated "GPS alt"
shot 04-rotated
adb shell settings put system user_rotation 0
# Let the activity finish recreating in portrait before leaving it.
sleep 3

echo "== Background and back"
adb shell input keyevent KEYCODE_HOME
# GPS must stop in the background. A slow emulator can deliver onStop a few
# seconds late, so wait for it rather than reading the first dump.
for i in $(seq 15); do
  sleep 1
  listeners=$(gps_listeners dumpsys-location-background)
  [ "$listeners" = "0" ] && break
done
[ "$listeners" = "0" ] || fail "GPS still on 15 s after going to the background ($listeners listeners, dumpsys-location-background.txt)"
adb shell am start -W -n "$PKG/.MainActivity"
sleep 3
fly
no_crash "resume"
ui 05-resumed
expect_text 05-resumed "GPS alt"
shot 05-resumed

echo "== Flight setup: LHR to JFK"
ui 06-before-setup
# Step 03 turned "Follow me" on (and it survived rotation and the background);
# turn it off so the camera shows the whole route.
[ "$(follow_me 06-before-setup)" = "true" ] || fail "'Follow me' should still be on (06-before-setup)"
tap 06-before-setup "^Follow me$"
sleep 1
ui 06-follow-off
[ "$(follow_me 06-follow-off)" = "false" ] || fail "'Follow me' didn't turn off (06-follow-off)"
tap 06-follow-off "^Set up flight$"
wait_for 06-setup "^From: Choose an airport$"
pick_airport 06-pick-origin LHR
wait_for 06-origin-picked "^From: LHR " 10
pick_airport 06-pick-destination JFK
wait_for 06-picked "^To: JFK " 10
tap 06-picked "^Done$"
wait_for 06-route "^Simulate flight$" 10
# The header reads "LHR → JFK"; screen readers get the airport names.
expect 06-route "LHR → JFK|^Flight from London Heathrow"
expect 06-route "^[0-9,]+ km route$"
no_crash "flight setup"
# The route map's size and button make the panel taller once worked out (a few
# seconds on a long route), and the camera fits the route again.
wait_for 06-route-plan "$DOWNLOAD_BUTTON" 60
sleep 3 # the camera's fit animation
shot 06-route
python3 -I "$SCRIPTS/png_colours.py" "$OUT/06-route.png" 40 > /dev/null
route_on_screen 06-route

echo "== Flight simulator"
tap 06-route "^Simulate flight$"
wait_for 07-sim-ready "^Simulated position" 10
expect 07-sim-ready "^Start$"
expect 07-sim-ready "^Remaining: "
tap 07-sim-ready "^300 times real time$"
ui 07-sim-300
expect 07-sim-300 "^Start$"
# Start, Pause and Resume are one button that keeps its place. While the replay
# runs the screen changes every second and uiautomator can't dump it, so the
# button is tapped where it was, and the UI is only read while paused.
play=$(settled_xy 07-sim-300 "^Start$")
tap_xy "$play"
sleep 3
no_crash "simulator start"
shot 07-sim-start
tap_xy "$play"
wait_for 07-sim-paused "^Resume$" 10
expect 07-sim-paused "^Time left: "
expect 07-sim-paused "^ETA: [0-9]{2}:[0-9]{2} "
expect 07-sim-paused "^Speed: [0-9,]+ km/h$"
before=$(read_number 07-sim-paused "^Remaining: ([0-9.,]+) km$")
# Real GPS is off while simulating: no listener, and a real fix (at JFK, which
# would make Remaining about 0) doesn't reach the stats.
listeners=$(gps_listeners dumpsys-07-sim)
[ "$listeners" = "0" ] || fail "GPS still on while simulating ($listeners listeners, dumpsys-07-sim.txt)"
adb emu geo fix -73.78 40.64 10 8 0
sleep 2
ui 07-sim-geo-fix
expect 07-sim-geo-fix "^Resume$"
still=$(read_number 07-sim-geo-fix "^Remaining: ([0-9.,]+) km$")
[ "$still" = "$before" ] || fail "a real GPS fix changed the simulated stats ($before km, then $still km)"
tap 07-sim-paused "^Resume$"
sleep 6
no_crash "simulator running"
shot 08-sim-later
tap_xy "$play"
wait_for 08-sim-paused "^Resume$" 10
after=$(read_number 08-sim-paused "^Remaining: ([0-9.,]+) km$")
# GPS gaps are off: the simulated fix is always current, never an estimate.
reject 08-sim-paused "^Estimated position"
echo "distance remaining: $before km, then $after km"
python3 -I -c "import sys; sys.exit(0 if 0 < float(sys.argv[2]) < float(sys.argv[1]) else 1)" "$before" "$after" ||
  fail "distance remaining didn't go down while simulating ($before km, then $after km)"

echo "== Simulator survives rotation"
adb shell settings put system user_rotation 1
sleep 4
no_crash "simulator rotate"
wait_for 09-sim-rotated "^Resume$" 10
expect 09-sim-rotated "^Simulated position"
shot 09-sim-rotated
# The panel is taller than the landscape screen; only its cards may scroll out of
# view, not the "Follow me" chip above them (CI run 45927068621 clipped it to 24 of 53 px).
tall=$(python3 -I "$SCRIPTS/ui_find.py" height "$OUT/08-sim-paused.xml" "^Follow me$") || fail "no 'Follow me' in 08-sim-paused"
wide=$(python3 -I "$SCRIPTS/ui_find.py" height "$OUT/09-sim-rotated.xml" "^Follow me$") || fail "no 'Follow me' in landscape (09-sim-rotated)"
[ "$wide" -ge $((tall - 2)) ] || fail "'Follow me' is cut off in landscape ($wide of $tall px, 09-sim-rotated)"
adb shell settings put system user_rotation 0
sleep 4
wait_for 09-sim-back "^Resume$" 10
again=$(read_number 09-sim-back "^Remaining: ([0-9.,]+) km$")
[ "$again" = "$after" ] || fail "paused replay moved across rotation ($after km, then $again km)"
tap 09-sim-back "^Stop$"
wait_for 10-sim-stopped "^Simulate flight$" 10
reject 10-sim-stopped "^Simulated position"
no_crash "simulator stop"
# Real GPS is back. Feed it fixes now: a fix arriving later would grow the panel
# under the next tap (CI run 45924020380 tapped beside "Change").
fly
wait_for 10-gps-back "^Remaining: " 15
listeners=$(gps_listeners dumpsys-10-gps-back)
[ "$listeners" -ge 1 ] || fail "GPS didn't come back after Stop ($listeners, dumpsys-10-gps-back.txt)"
shot 10-sim-stopped

echo "== GPS ready check"
fly
wait_for 13-gps-ready "^GPS ready" 15
expect 13-gps-ready "^Start tracking$"
shot 13-gps-ready

echo "== Start tracking"
# The emulator is API 35: grant notifications so no dialog comes up.
adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS
# Fresh fixes, so the panel doesn't switch to an estimate under the tap.
fly
tap 13-gps-ready "^Start tracking$"
wait_for 14-tracking "^Recording track · " 15
expect 14-tracking "^Stop tracking$"
reject 14-tracking "^Simulate flight$"
no_crash "start tracking"
wait_state dumpsys-14-services service_state foreground-location 10
wait_state dumpsys-14-notification tracking_notifications 1 10
shot 14-tracking
dot_colour 14-tracking live

echo "== Screen off while tracking"
before=$(track_points 15-before-sleep)
adb shell input keyevent KEYCODE_SLEEP
sleep 2
adb shell dumpsys power > "$OUT/dumpsys-15-power.txt"
if grep -q "mWakefulness=Awake" "$OUT/dumpsys-15-power.txt"; then fail "the screen didn't turn off (dumpsys-15-power.txt)"; fi
# 35 fixes along 51.47N, one a second: about 7 reach the app at its 5 s interval.
i=0
for lon in $(LC_ALL=C seq -0.30 0.02 0.38); do
  adb emu geo fix "$lon" 51.47 10000 8 450
  i=$((i + 1))
  if [ "$i" = 20 ]; then
    listeners=$(gps_listeners_unthrottled dumpsys-15-screen-off)
    [ "$listeners" -ge 1 ] || fail "no GPS listener with the screen off ($listeners, dumpsys-15-screen-off.txt)"
    wait_state dumpsys-15-services-screen-off service_state foreground-location 1
  fi
  sleep 1
done
adb shell input keyevent KEYCODE_WAKEUP
adb shell wm dismiss-keyguard
wait_for 15-woken "^Recording track · " 20
no_crash "screen off"
after=$(track_points 15-woken)
echo "track points: $before before the screen went off, $after after"
[ "$after" -ge $((before + 4)) ] || fail "fixes sent with the screen off weren't recorded ($before points, then $after)"
shot 15-after-screen-off

echo "== GPS drop-out while tracking"
fly
# The emulator's GNSS re-sends its last `geo fix` every second with a fresh time
# (CI run 45943161253), so pausing `geo fix` is no drop-out. Instead a test
# provider that never reports stands in for gps. The app's registration carries
# over: registrations live in LocationProviderManager, and setMockProvider() ->
# MockableLocationProvider.setProviderLocked() stops the real provider and hands
# the current request to the new one (AOSP android15-release). The shell's
# `cmd location` calls are checked as com.android.shell (AppOpsManager.resolvePackageName
# maps the shell uid to it), so that package needs the mock-location app-op.
adb shell appops set com.android.shell android:mock_location allow
adb shell cmd location providers add-test-provider gps --supportsAltitude --supportsSpeed --supportsBearing
adb shell cmd location providers set-test-provider-enabled gps true
listeners=$(gps_listeners_unthrottled dumpsys-16-mocked)
grep -q "^ *gps provider \[mock\]:" "$OUT/dumpsys-16-mocked.txt" || fail "gps isn't a test provider (dumpsys-16-mocked.txt)"
[ "$listeners" -ge 1 ] || fail "the app's GPS listener didn't survive the test provider ($listeners, dumpsys-16-mocked.txt)"
# No fixes from here on: after 10 s the dot becomes an estimate and keeps moving.
wait_for 16-estimate "^Estimated position · last GPS fix" 25
first=$(read_number 16-estimate "^Remaining: ([0-9.,]+) km$")
shot 16-estimate
dot_colour 16-estimate estimated
sleep 10
wait_for 16-estimate-later "^Estimated position · last GPS fix" 10
later=$(read_number 16-estimate-later "^Remaining: ([0-9.,]+) km$")
echo "estimated distance remaining: $first km, then $later km"
python3 -I -c "import sys; sys.exit(0 if float(sys.argv[2]) < float(sys.argv[1]) else 1)" "$first" "$later" ||
  fail "the estimate didn't move on without fixes ($first km, then $later km)"
no_crash "drop-out"

echo "== GPS back after the drop-out"
points=$(read_number 16-estimate-later "^Recording track · ([0-9,]+) points?$")
adb shell cmd location providers remove-test-provider gps
adb shell appops set com.android.shell android:mock_location default
fly
wait_gone 16-gps-back "^Estimated position" 20
listeners=$(gps_listeners_unthrottled dumpsys-16-gps-back)
grep -q "^ *gps provider:" "$OUT/dumpsys-16-gps-back.txt" || fail "gps is still a test provider (dumpsys-16-gps-back.txt)"
[ "$listeners" -ge 1 ] || fail "the app's GPS listener is gone after the drop-out ($listeners, dumpsys-16-gps-back.txt)"
fly
after=$(track_points 16-gps-back-points)
echo "track points: $points during the drop-out, $after after GPS came back"
[ "$after" -gt "$points" ] || fail "fixes after the drop-out weren't recorded ($points points, then $after)"
shot 16-gps-back
dot_colour 16-gps-back live
no_crash "GPS back"

echo "== Background while tracking"
adb shell input keyevent KEYCODE_HOME
sleep 3
listeners=$(gps_listeners_unthrottled dumpsys-17-background)
[ "$listeners" -ge 1 ] || fail "tracking lost its GPS listener in the background ($listeners, dumpsys-17-background.txt)"
wait_state dumpsys-17-services service_state foreground-location 1
adb shell am start -W -n "$PKG/.MainActivity"
fly
wait_for 17-back "^Recording track · " 15
no_crash "background while tracking"

echo "== Tracking after Android kills the app"
before=$(read_number 17-back "^Recording track · ([0-9,]+) points?$")
# force-stop kills the process without the service's onDestroy, as when Android
# ends the app for memory: the "tracking wanted" mark stays behind.
adb shell am force-stop "$PKG"
wait_state dumpsys-17-killed-services service_state absent 10
adb shell am start -W -n "$PKG/.MainActivity"
wait_for 17-interrupted "^Android closed Flyoff while it was recording" 30
reject 17-interrupted "^Recording track"
tap 17-interrupted "^Resume$"
wait_for 17-resumed "^Recording track · " 15
reject 17-resumed "^Android closed Flyoff"
wait_state dumpsys-17-resumed-services service_state foreground-location 10
resumed=$(read_number 17-resumed "^Recording track · ([0-9,]+) points?$")
echo "track points: $before before the kill, $resumed after Resume"
# At most the point being written when the process died may be lost.
[ "$resumed" -ge $((before - 1)) ] || fail "Resume didn't continue the track ($before points, then $resumed)"
no_crash "resume after kill"

echo "== Stop tracking, and the flight's summary"
fly
ui 18-before-stop
tap 18-before-stop "^Stop tracking$"
# Stop keeps the flight in the log and opens its summary over the map.
wait_for 18-summary "^Flight summary$" 15
expect 18-summary "LHR → JFK|^Flight from London Heathrow"
expect 18-summary "^Distance flown: [0-9.,]+ km$"
expect 18-summary "^Great-circle distance: 5,5[0-9]{2} km$"
reject 18-summary "^Simulated flight$"
shot 18-summary
wait_state dumpsys-18-services service_state absent 10
wait_state dumpsys-18-notification tracking_notifications 0 10
adb shell input keyevent KEYCODE_BACK
wait_for 18-stopped "^Start tracking$" 15
no_crash "stop tracking"
shot 18-stopped

echo "== Simulator with GPS gaps"
tap 18-stopped "^Simulate flight$"
wait_for 19-sim-ready "^Start$" 10
reject 19-sim-ready "^Start tracking$"
tap 19-sim-ready "^300 times real time$"
ui 19-sim-300
[ "$(python3 -I "$SCRIPTS/ui_find.py" attr "$OUT/19-sim-300.xml" "^GPS gaps$" checked)" = "false" ] || fail "'GPS gaps' should start off (19-sim-300)"
tap 19-sim-300 "^GPS gaps$"
ui 19-gaps-on
[ "$(python3 -I "$SCRIPTS/ui_find.py" attr "$OUT/19-gaps-on.xml" "^GPS gaps$" checked)" = "true" ] || fail "'GPS gaps' didn't turn on (19-gaps-on)"
# LHR to JFK lasts about 77 s at 300x; the first gap is from 30 % to 40 % of it,
# about 23.0 s to 30.7 s after Start. Pause in its middle (26.9 s; the taps take a
# few tenths of a second), then look: the estimate stays on screen while paused.
play=$(settled_xy 19-gaps-on "^Start$")
tap_xy "$play"
sleep 26.5
tap_xy "$play"
wait_for 19-sim-gap-paused "^Resume$" 10
expect 19-sim-gap-paused "^Estimated position · last GPS fix"
expect 19-sim-gap-paused "^Simulated position"
shot 19-sim-gap
dot_colour 19-sim-gap estimated
tap 19-sim-gap-paused "^Stop$"
wait_for 19-sim-stopped "^Simulate flight$" 10
no_crash "simulator gaps"

echo "== Battery Saver warning"
fly
ui 20-before-saver
reject 20-before-saver "^Battery Saver is on$|^Battery Saver may turn GPS off"
# Battery Saver can't be on while charging, so unplug the emulator's battery,
# and use the location mode that turns GPS off with the screen off.
adb shell dumpsys battery unplug
adb shell settings put global battery_saver_constants "location_mode=1"
adb shell cmd power set-mode 1
sleep 2
adb shell dumpsys power > "$OUT/dumpsys-20-power.txt"
wait_for 20-battery-saver "^Battery Saver is on$|^Battery Saver may turn GPS off" 20
shot 20-battery-saver
adb shell cmd power set-mode 0
adb shell settings delete global battery_saver_constants
adb shell dumpsys battery reset
wait_gone 20-saver-off "^Battery Saver is on$|^Battery Saver may turn GPS off" 20
no_crash "battery saver"

echo "== Flight across the antimeridian: SYD to LAX"
tap 20-saver-off "^Change$"
wait_for 11-change "^From: LHR " 10
tap 11-change "^From: "
sleep 1
pick_airport 11-pick-origin SYD
wait_for 11-origin-picked "^From: SYD " 10
tap 11-origin-picked "^To: "
sleep 1
pick_airport 11-pick-destination LAX
wait_for 11-picked "^To: LAX " 10
tap 11-picked "^Done$"
wait_for 11-antimeridian "SYD → LAX|^Flight from Sydney" 10
no_crash "antimeridian"
wait_for 11-antimeridian-plan "$DOWNLOAD_BUTTON" 60
sleep 3
shot 11-antimeridian
python3 -I "$SCRIPTS/png_colours.py" "$OUT/11-antimeridian.png" 40 > /dev/null
route_on_screen 11-antimeridian

echo "== Simulator without location permission (and the flight kept across a restart)"
# Revoking a permission kills the app, so this also restarts it.
adb shell pm revoke "$PKG" android.permission.ACCESS_FINE_LOCATION
adb shell pm revoke "$PKG" android.permission.ACCESS_COARSE_LOCATION
adb shell am start -W -n "$PKG/.MainActivity"
wait_for 12-restarted "^Simulate flight$" 30
expect 12-restarted "SYD → LAX|^Flight from Sydney"
expect 12-restarted "^Allow location$"
tap 12-restarted "^Simulate flight$"
wait_for 12-sim-ready "^Start$" 10
play=$(settled_xy 12-sim-ready "^Start$")
tap_xy "$play"
sleep 3
shot 12-sim-no-permission
tap_xy "$play"
wait_for 12-sim-paused "^Resume$" 10
expect 12-sim-paused "^Remaining: [0-9.,]+ km$"
expect 12-sim-paused "^Simulated position"
tap 12-sim-paused "^Stop$"
wait_for 12-sim-stopped "^Simulate flight$" 10
no_crash "simulator without permission"

echo "== Route map: $ROUTE_FROM to $ROUTE_TO"
adb shell pm grant "$PKG" android.permission.ACCESS_FINE_LOCATION
adb shell pm grant "$PKG" android.permission.ACCESS_COARSE_LOCATION
# Keep the location dot off the origin airport, where the zoom taps go.
adb emu geo fix 10.0 45.0 10000 8 450
# Flyoff's own log lines, for the whole download (logcat's ring buffer may not keep them).
adb logcat -v threadtime -s Flyoff:I > "$OUT/flyoff-log.txt" 2> /dev/null &
FLYOFF_LOG_PID=$!
# Back to the foreground with location allowed.
adb shell input keyevent KEYCODE_HOME
sleep 2
adb shell am start -W -n "$PKG/.MainActivity"
wait_for 21-restarted "^Change$" 20
tap 21-restarted "^Change$"
wait_for 21-change "^From: " 10
tap 21-change "^From: "
sleep 1
pick_airport 21-pick-origin "$ROUTE_FROM"
wait_for 21-origin-picked "^From: $ROUTE_FROM " 10
tap 21-origin-picked "^To: "
sleep 1
pick_airport 21-pick-destination "$ROUTE_TO"
wait_for 21-picked "^To: $ROUTE_TO " 10
tap 21-picked "^Done$"
wait_for 21-route "$DOWNLOAD_BUTTON" 60
reject 21-route "^Ready for offline"
expect 21-route "Wi-Fi"
no_crash "route map planned"

# The y of the panel's top: corridor pixels are counted above it, on the map.
panel_top() { python3 -I "$SCRIPTS/ui_find.py" top "$OUT/$1.xml" "$ROUTE_FROM → $ROUTE_TO|^Flight from" || fail "no flight header ($1)"; }

# Double-tap the origin end of the fitted route until MapLibre stops at the
# highest zoom (8), with the origin airport staying under the finger. Screenshot $1.
zoom_to_origin() {
  local name="$1" xy i
  sleep 3 # the camera's fit animation
  ui "$name-fit"
  shot "$name-fit"
  xy=$(python3 -I "$SCRIPTS/route_end.py" "$OUT/$name-fit.png" "$ROUTE_FROM" "$ROUTE_TO" "$AIRPORTS" "$(panel_top "$name-fit")") ||
    fail "no route to zoom into ($name-fit.png)"
  echo "origin end of the route at $xy"
  for i in 1 2 3 4 5 6 7 8 9; do
    # Both taps in one shell, 40 to 300 ms apart for Android's double tap: `input`
    # goes through `cmd input` and can take less than 40 ms (CI run 45989915871).
    adb shell "input tap $xy; sleep 0.12; input tap $xy"
    sleep 1.5
  done
  sleep 4 # tiles and labels
  shot "$name"
}

# Pixels in the corridor style's own colours in screenshot $1, above y $2.
corridor_pixels() { python3 -I "$SCRIPTS/corridor_pixels.py" "$OUT/$1.png" "$2"; }

zoom_to_origin 21-before-z8
ui 21-before-z8
top=$(panel_top 21-before-z8)
before_px=$(corridor_pixels 21-before-z8 "$top")
echo "corridor pixels near $ROUTE_FROM at zoom 8 before the download: $before_px (above y $top)"

# A dump that may fail while the progress bar moves; the caller tries again.
try_ui() {
  adb shell rm -f /sdcard/ui.xml
  adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1 || true
  adb shell cat /sdcard/ui.xml > "$OUT/$1.xml" 2> /dev/null && grep -q "<hierarchy" "$OUT/$1.xml"
}

echo "== Download the route map"
mobile_allowed=false
taps=0
dl_start=$SECONDS
while true; do
  if ((SECONDS - dl_start >= 900)); then fail "the route map wasn't ready after 900 s ($taps download taps, 22-download.xml)"; fi
  if ! try_ui 22-download; then sleep 2; continue; fi
  if has 22-download "^Ready for offline"; then break; fi
  if has 22-download "^Not on Wi-Fi"; then
    # The emulator's network may be mobile data: allow it for route maps once.
    [ "$mobile_allowed" = false ] || fail "still 'Not on Wi-Fi' with mobile data allowed (22-download)"
    mobile_allowed=true
    echo "no Wi-Fi: allowing mobile data for route maps in Stored maps"
    tap 22-download "^Stored maps$"
    wait_for 22-stored-settings "^Use mobile data for route maps$" 10
    tap 22-stored-settings "^Use mobile data for route maps$"
    sleep 1
    shot 22-mobile-data
    adb shell input keyevent KEYCODE_BACK
    sleep 2
    continue
  fi
  if has 22-download "^Couldn.t reach OpenFreeMap|more than OpenFreeMap allows|no longer serves|couldn.t be stored|planned by another version"; then
    shot 22-download-problem
    fail "the download stopped with a problem (22-download.xml, 22-download-problem.png)"
  fi
  if has 22-download "$DOWNLOAD_BUTTON" && ! has 22-download "^Cancel$"; then
    taps=$((taps + 1))
    [ "$taps" -le 20 ] || fail "more than 20 download taps"
    echo "tap $taps: $(python3 -I "$SCRIPTS/ui_find.py" number "$OUT/22-download.xml" "^Part ([0-9]+) of" 2> /dev/null || echo 1)"
    [ "$taps" = 1 ] && shot 22-before-tap
    tap_xy "$(find_xy 22-download "$DOWNLOAD_BUTTON")"
    sleep 3
    [ "$taps" = 1 ] && shot 22-downloading
    continue
  fi
  sleep 3
done
echo "route map ready after $((SECONDS - dl_start)) s and $taps download tap(s)"
no_crash "route map download"
shot 22-ready
sleep 2
kill "$FLYOFF_LOG_PID" 2> /dev/null || true
wait "$FLYOFF_LOG_PID" 2> /dev/null || true
python3 -I "$SCRIPTS/download_log.py" "$OUT/flyoff-log.txt" || fail "the download log shows a problem (flyoff-log.txt)"
done_lines=$(grep -c " download-done " "$OUT/flyoff-log.txt" || true)
[ "$done_lines" = "$taps" ] || fail "$taps download taps but $done_lines finished downloads (flyoff-log.txt)"

zoom_to_origin 22-ready-z8
ui 22-ready-z8
expect 22-ready-z8 "^Ready for offline"
top=$(panel_top 22-ready-z8)
ready_px=$(corridor_pixels 22-ready-z8 "$top")
echo "corridor pixels near $ROUTE_FROM at zoom 8 with the route map: $ready_px (before: $before_px)"
[ "$ready_px" -ge $((before_px + 1000)) ] || fail "the map doesn't show the downloaded corridor ($before_px pixels before, $ready_px after; 22-ready-z8.png)"

echo "== No network outside the downloaded map"
uid=$(adb shell cmd package list packages -U "$PKG" | tr -d '\r' | sed -n 's/^package:'"$PKG"' uid:\([0-9]*\).*/\1/p' | head -1)
[ -n "$uid" ] || fail "no uid for $PKG"
netstats() {
  adb shell dumpsys netstats --poll > /dev/null
  adb shell dumpsys netstats --uid > "$OUT/$1.txt"
  python3 -I "$SCRIPTS/netstats_uid.py" "$OUT/$1.txt" "$uid"
}
net_before=$(netstats dumpsys-23-netstats-before)
echo "app uid $uid: $net_before bytes so far (the download)"
# Inside a downloaded zoom-6 square, outside the zoom-8 strip, where MapLibre
# must draw the zoom-7 tiles: north of LHR. Follow me keeps zoom 8 and moves there.
if [ "$ROUTE_FROM" = LHR ]; then
  adb emu geo fix -1.0 54.2 10000 8 450
  sleep 2
  wait_for 23-edge-follow "^Follow me$" 15
  [ "$(follow_me 23-edge-follow)" = "true" ] || tap 23-edge-follow "^Follow me$"
  sleep 5
  ui 23-edge-z8
  top=$(panel_top 23-edge-z8)
  shot 23-edge-z8
  edge_px=$(corridor_pixels 23-edge-z8 "$top")
  echo "corridor pixels at the strip's edge (54.2, -1.0) at zoom 8: $edge_px"
  [ "$edge_px" -ge 500 ] || echo "WARNING: MapLibre may not draw the zoom-7 tiles past the zoom-8 strip ($edge_px pixels, 23-edge-z8.png)"
fi
# Pan about outside the downloaded map, slowly (no fling), with the network on.
y=$(( $(panel_top 22-ready-z8) / 2 ))
for dx in 700 700 -700 -700 -700; do
  adb shell input swipe $((540 - dx / 2)) "$y" $((540 + dx / 2)) "$y" 1500
  sleep 2
done
adb shell input swipe 540 "$y" 540 $((y + 250)) 1000
sleep 6
shot 23-panned
net_after=$(netstats dumpsys-23-netstats-after)
echo "app uid $uid: $net_before bytes before panning, $net_after after ($((net_after - net_before)) bytes while panning)"
if [ "$net_before" = 0 ]; then
  echo "WARNING: netstats shows no bytes for uid $uid even after the download; the netstats check proves nothing"
elif [ $((net_after - net_before)) -gt 10000 ]; then
  fail "the app used $((net_after - net_before)) bytes of network while the map moved outside the download"
fi
ui 23-panned
[ "$(follow_me 23-panned)" = "false" ] || tap 23-panned "^Follow me$"
no_crash "panning"

echo "== Route map in airplane mode after a restart"
adb shell cmd connectivity airplane-mode enable
sleep 3
[ "$(adb shell settings get global airplane_mode_on | tr -d '\r')" = 1 ] || fail "airplane mode didn't turn on"
adb shell am force-stop "$PKG"
adb shell am start -W -n "$PKG/.MainActivity"
wait_for 24-offline "^Ready for offline" 30
no_crash "airplane mode restart"
zoom_to_origin 24-offline-z8
ui 24-offline-z8
top=$(panel_top 24-offline-z8)
offline_px=$(corridor_pixels 24-offline-z8 "$top")
echo "corridor pixels near $ROUTE_FROM at zoom 8 in airplane mode: $offline_px (online: $ready_px, before the download: $before_px)"
[ "$offline_px" -ge $((before_px + 1000)) ] || fail "the downloaded corridor doesn't show in airplane mode ($offline_px pixels; 24-offline-z8.png)"

echo "== Stored maps"
tap 24-offline-z8 "^Stored maps$"
wait_for 25-stored "^Total: " 10
expect 25-stored "$ROUTE_FROM → $ROUTE_TO"
expect 25-stored "^Delete$"
shot 25-stored-maps
adb shell input keyevent KEYCODE_BACK
wait_for 25-back "^Ready for offline" 10
adb shell cmd connectivity airplane-mode disable
no_crash "stored maps"

echo "== Flight log: simulated $ROUTE_FROM to $ROUTE_TO, to touchdown"
# Flyoff's log lines for the flight log checks (flight-saved, tracking-arrived, flight-deleted).
adb logcat -v threadtime -s Flyoff:I > "$OUT/flight-log.txt" 2> /dev/null &
FLYOFF_LOG_PID=$!
# "lon lat" of an airport in the bundled list, for `geo fix`.
airport_lon_lat() {
  python3 -I -c 'import sys
for line in open(sys.argv[1], encoding="utf-8"):
    f = line.rstrip("\n").split("\t")
    if f[0] == sys.argv[2]:
        print(f[6], f[5])
        break
else:
    sys.exit("no airport " + sys.argv[2])' "$AIRPORTS" "$1" || fail "no $1 in airports.tsv"
}
# The route headings ("LHR → CDG") on the History screen dump $1, top to bottom.
history_routes() {
  python3 -I -c 'import re, sys, xml.etree.ElementTree as ET
for n in ET.parse(sys.argv[1]).iter("node"):
    if re.fullmatch("[A-Z]{3} → [A-Z]{3}", n.get("text", "")):
        print(n.get("text"))' "$OUT/$1.xml"
}
# Dump the UI as $1 until $2 is on screen, scrolling the page up (from below the
# summary's map) between tries: uiautomator leaves out what is scrolled out of view.
scroll_to() {
  local i
  for i in 1 2 3 4; do
    ui "$1"
    if has "$1" "$2"; then return 0; fi
    adb shell input swipe 540 1900 540 1100 600
    sleep 1
  done
  fail "'$2' not on screen after scrolling ($1)"
}
wait_for 30-main "^Simulate flight$" 10
tap 30-main "^Simulate flight$"
wait_for 30-sim-ready "^Start$" 10
tap 30-sim-ready "^300 times real time$"
ui 30-sim-300
play=$(settled_xy 30-sim-300 "^Start$")
tap_xy "$play"
# The replay runs (LHR-CDG takes about 8 s at 300x, LHR-JFK 77 s) and the screen
# changes every second, so poll with try_ui, which may fail, until the summary is up.
sim_start=$SECONDS
until try_ui 30-summary && has 30-summary "^Flight summary$"; do
  ((SECONDS - sim_start < 240)) || fail "no summary 240 s after the simulated flight started (30-summary.xml)"
  sleep 3
done
echo "summary up $((SECONDS - sim_start)) s after Start"
sleep 3 # the map's fit animation
ui 30-summary
no_crash "simulated touchdown"
expect 30-summary "$ROUTE_FROM → $ROUTE_TO|^Flight from"
expect 30-summary "^Simulated flight$"
expect 30-summary "^Duration: ([0-9]+ h )?[0-9]+ min$"
expect 30-summary "^Estimated position: 0 min$"
flown=$(read_number 30-summary "^Distance flown: ([0-9.,]+) km$")
direct=$(read_number 30-summary "^Great-circle distance: ([0-9.,]+) km$")
max_alt=$(read_number 30-summary "^Max altitude: ([0-9,]+) m$")
max_speed=$(read_number 30-summary "^Max ground speed: ([0-9,]+) km/h$")
avg_speed=$(read_number 30-summary "^Average speed: ([0-9,]+) km/h$")
echo "summary: flown $flown km, great circle $direct km, max altitude $max_alt m, max speed $max_speed km/h, average $avg_speed km/h"
# The simulator flies the great circle, climbing to at most 11,000 m and 900 km/h
# (less on a short hop); the average includes the climb and descent.
python3 -I -c 'import sys
flown, direct, alt, top, avg = map(float, sys.argv[1:])
ok = direct > 50 and abs(flown - direct) <= max(1, 0.01 * direct) and 1000 <= alt <= 11000 and 250 <= top <= 950 and 100 < avg < top
sys.exit(0 if ok else 1)' "$flown" "$direct" "$max_alt" "$max_speed" "$avg_speed" ||
  fail "the simulated flight's summary numbers aren't sane (30-summary.xml)"
shot 30-summary
sleep 1
saved=$(grep "flight-saved id=[0-9]*-$ROUTE_FROM-$ROUTE_TO simulated=true" "$OUT/flight-log.txt" | tail -1 || true)
[ -n "$saved" ] || fail "no flight-saved log line for the simulated flight (flight-log.txt)"
python3 -I -c 'import re, sys
m = re.search(r"points=(\d+) bytes=(\d+) hours=([0-9.]+)", sys.argv[1])
points, size, hours = int(m[1]), int(m[2]), float(m[3])
print(f"stored: {size} bytes for {points} points over {hours:.2f} h = {size / hours:.0f} bytes per flight-hour")' "$saved"

echo "== Export GPX and KML through the file picker"
# Tap $2 on the summary, save under the file picker's suggested name, then pull the
# file and check it with export_check.py. $1 names the step.
export_file() {
  local step="$1" button="$2" path file
  adb shell 'find /sdcard/ -name "flyoff-*" -type f -delete' || true
  scroll_to "$step" "^$button$"
  tap "$step" "^$button$"
  wait_for "$step-picker" "^(SAVE|Save)$" 30
  shot "$step-picker"
  tap "$step-picker" "^(SAVE|Save)$"
  wait_for "$step-saved" "^Saved flyoff-" 30
  shot "$step-saved"
  path=$(adb shell 'find /sdcard/ -name "flyoff-*" -type f' | tr -d '\r' | head -1)
  [ -n "$path" ] || fail "no flyoff-* file on the shared storage after $button"
  file="${path##*/}"
  expect "$step-saved" "^Saved $file$"
  adb pull "$path" "$OUT/$file" > /dev/null
  echo "$path: $(wc -c < "$OUT/$file") bytes, $(python3 -I "$SCRIPTS/export_check.py" "$OUT/$file" || fail "$file isn't a valid export")"
}
export_file 31-gpx "Export GPX"
export_file 32-kml "Export KML"
no_crash "export"

echo "== Tracking ends on its own at arrival: $ROUTE_FROM to $ROUTE_TO"
adb shell input keyevent KEYCODE_BACK
wait_for 33-sim-done "^Replay$" 10
tap 33-sim-done "^Stop$"
wait_for 33-sim-stopped "^Simulate flight$" 10
read -r from_lon from_lat < <(airport_lon_lat "$ROUTE_FROM")
read -r to_lon to_lat < <(airport_lon_lat "$ROUTE_TO")
# Over the origin at flying speed (300 knots), then stopped at the destination:
# the recorded points (one per 5 s) show the plane was airborne and has landed,
# so tracking ends by itself and the summary opens.
for i in 1 2 3; do adb emu geo fix "$from_lon" "$from_lat" 100 8 300; sleep 1; done
wait_for 33-ready "^GPS ready" 15
adb emu geo fix "$from_lon" "$from_lat" 100 8 300
tap 33-ready "^Start tracking$"
for i in 1 2 3 4 5 6 7; do adb emu geo fix "$from_lon" "$from_lat" 100 8 300; sleep 1; done
for i in 1 2 3 4 5 6 7 8; do adb emu geo fix "$to_lon" "$to_lat" 10 8 0; sleep 1; done
wait_for 33-arrived "^Flight summary$" 30
sleep 3 # the map's fit animation
ui 33-arrived
no_crash "arrival"
expect 33-arrived "$ROUTE_FROM → $ROUTE_TO|^Flight from"
reject 33-arrived "^Simulated flight$"
wait_state dumpsys-33-services service_state absent 10
grep "tracking-arrived route=$ROUTE_FROM-$ROUTE_TO " "$OUT/flight-log.txt" || fail "no tracking-arrived log line (flight-log.txt)"
arrived=$(read_number 33-arrived "^Distance flown: ([0-9.,]+) km$")
echo "tracked to arrival: flown $arrived km, great circle $direct km"
python3 -I -c 'import sys; f, d = map(float, sys.argv[1:]); sys.exit(0 if 0.95 * d <= f <= 1.05 * d else 1)' "$arrived" "$direct" ||
  fail "the arrived flight's distance flown isn't the origin-to-destination leg ($arrived km, not about $direct km)"
shot 33-arrived

echo "== History"
adb shell input keyevent KEYCODE_BACK
wait_for 34-main "^History$" 10
tap 34-main "^History$"
wait_for 34-history "^Flight history$" 10
expect 34-history "^Simulated flight$"
expect 34-history " · ([0-9]+ h )?[0-9]+ min · [0-9.,]+ km$"
routes=$(history_routes 34-history | tr '\n' '|')
echo "history, newest first: $routes"
# The arrival just now, the simulated flight before it, and LHR to JFK (Stop, above).
[ "$routes" = "$ROUTE_FROM → $ROUTE_TO|$ROUTE_FROM → $ROUTE_TO|LHR → JFK|" ] ||
  fail "History doesn't list the three flights newest first ($routes; 34-history.xml)"
shot 34-history
for n in 3 2 1; do
  ui "35-history-$n"
  [ "$(history_routes "35-history-$n" | wc -l)" = "$n" ] || fail "History doesn't have $n flights (35-history-$n.xml)"
  tap "35-history-$n" "^[A-Z]{3} → [A-Z]{3}$"
  wait_for "35-summary-$n" "^Flight summary$" 15
  scroll_to "35-summary-$n" "^Delete$"
  tap "35-summary-$n" "^Delete$"
  wait_for "35-confirm-$n" "^Delete flight$" 10
  [ "$n" = 3 ] && shot 35-delete-confirm
  tap "35-confirm-$n" "^Delete flight$"
  wait_for "35-deleted-$n" "^Flight history$" 10
done
wait_for 36-history-empty "^No flights yet$" 10
[ "$(history_routes 36-history-empty | wc -l)" = 0 ] || fail "History isn't empty (36-history-empty.xml)"
shot 36-history-empty
sleep 1
deleted=$(grep -c "flight-deleted id=" "$OUT/flight-log.txt" || true)
[ "$deleted" = 3 ] || fail "$deleted flight-deleted log lines, not 3 (flight-log.txt)"
kill "$FLYOFF_LOG_PID" 2> /dev/null || true
wait "$FLYOFF_LOG_PID" 2> /dev/null || true
FLYOFF_LOG_PID=
adb shell input keyevent KEYCODE_BACK
wait_for 25-back "^Change$" 10
no_crash "flight log"

echo "== Dark map theme, while tracking $ROUTE_FROM to $ROUTE_TO"
# "luminance route left right" of screenshot $1 above y $2 (map_stats.py): how
# light the map is, and the route's pixels and leftmost and rightmost x.
map_stats() { python3 -I "$SCRIPTS/map_stats.py" "$OUT/$1.png" "$2" | sed -E 's/[a-z]+=//g'; }
# Exit 0 when "$1 $2 $3" holds for two numbers, with $2 "<" or ">".
holds() { python3 -I -c 'import sys; a, op, b = float(sys.argv[1]), sys.argv[2], float(sys.argv[3]); sys.exit(0 if (a < b if op == "<" else a > b) else 1)' "$1" "$2" "$3"; }
# How many tracking notifications for this flight are posted.
flight_notifications() {
  adb shell dumpsys notification --noredact > "$OUT/$1.txt"
  python3 -I "$SCRIPTS/tracking_dumps.py" notification "$OUT/$1.txt" "$PKG" flight_tracking "Tracking $ROUTE_FROM .{1,8} $ROUTE_TO" ||
    fail "not a notification dump ($1.txt)"
}
# Pick $2 ("^System", "^Light" or "^Dark") in More options -> Map theme; $1 names the step.
pick_theme() {
  ui "$1-main"
  tap "$1-main" "^More options$"
  wait_for "$1-menu" "^Map theme$" 10
  tap "$1-menu" "^Map theme$"
  wait_for "$1-dialog" "$2" 10
  expect "$1-dialog" "^System"
  expect "$1-dialog" "^Light"
  expect "$1-dialog" "^Dark"
  tap "$1-dialog" "$2"
  wait_gone "$1-picked" "^Map theme$" 10
  sleep 5 # the style loads again, with its tiles and labels
}
# Check screenshot $1 (map above y $2): dark ($3 = dark) or light, with the route
# where it was in the light screenshot (the camera stayed), the downloaded
# corridor's detail in that theme's colours, and the live dot.
check_theme() {
  local name="$1" top="$2" theme="$3" lum route left right px
  read -r lum route left right <<< "$(map_stats "$name" "$top")"
  if [ "$theme" = dark ]; then
    px=$(python3 -I "$SCRIPTS/corridor_pixels.py" --dark "$OUT/$name.png" "$top")
  else
    px=$(corridor_pixels "$name" "$top")
  fi
  echo "$name: $theme, mean luminance $lum, route $route pixels from x $left to $right, $px corridor pixels"
  if [ "$theme" = dark ]; then
    holds "$lum" "<" 0.08 || fail "the map isn't dark (mean luminance $lum; $name.png)"
  else
    holds "$lum" ">" 0.4 || fail "the map isn't light (mean luminance $lum; $name.png)"
  fi
  [ "$route" -ge 200 ] || fail "the route isn't drawn ($route pixels; $name.png)"
  [ $(( left > light_left ? left - light_left : light_left - left )) -le 12 ] && [ $(( right > light_right ? right - light_right : light_right - right )) -le 12 ] ||
    fail "the route moved: x $light_left-$light_right before, $left-$right now, so the camera didn't stay ($name.png)"
  [ "$px" -ge 1000 ] || fail "the downloaded corridor isn't drawn in the $theme theme ($px pixels; $name.png)"
  dot_colour "$name" live
}
# The flight's route map is downloaded. Fresh fixes about 17 km south of the origin,
# and tracking on. Zooming in at the origin leaves it near the top left corner with
# the route to CDG running down to the right, so the dot is on screen, clear of the
# route and of the airport where the zoom taps go (north-east of the origin it was
# off the top of the screen: CI run 46222581387).
read -r dot_lon dot_lat < <(python3 -I -c 'import sys; print(float(sys.argv[1]) + 0.02, float(sys.argv[2]) - 0.15)' "$from_lon" "$from_lat")
for i in 1 2 3; do adb emu geo fix "$dot_lon" "$dot_lat" 10000 8 450; sleep 1; done
wait_for 37-ready "^GPS ready" 15
adb emu geo fix "$dot_lon" "$dot_lat" 10000 8 450
tap 37-ready "^Start tracking$"
wait_for 37-tracking "^Recording track · " 15
wait_state dumpsys-37-services service_state foreground-location 10
zoom_to_origin 37-light-z8
ui 37-light-z8
top=$(panel_top 37-light-z8)
read -r light_lum light_route light_left light_right <<< "$(map_stats 37-light-z8 "$top")"
check_theme 37-light-z8 "$top" light
points=$(read_number 37-light-z8 "^Recording track · ([0-9,]+) points?$")

pick_theme 37-to-dark "^Dark"
ui 37-dark-z8
shot 37-dark-z8
no_crash "dark theme"
expect 37-dark-z8 "^Recording track · "
expect 37-dark-z8 "^Ready for offline"
expect 37-dark-z8 "$ROUTE_FROM → $ROUTE_TO|^Flight from"
check_theme 37-dark-z8 "$(panel_top 37-dark-z8)" dark
# Tracking went on: the same service and notification, and the track kept its points.
wait_state dumpsys-37-dark-services service_state foreground-location 1
wait_state dumpsys-37-dark-notification flight_notifications 1 5
now=$(read_number 37-dark-z8 "^Recording track · ([0-9,]+) points?$")
echo "track points: $points before the switch, $now after"
[ "${now//,/}" -ge "${points//,/}" ] || fail "the track lost points when the theme changed ($points, then $now)"
ui 37-dark-menu-check
tap 37-dark-menu-check "^More options$"
wait_for 37-dark-menu "^Map theme$" 10
shot 37-dark-menu
adb shell input keyevent KEYCODE_BACK
sleep 1

echo "== Map theme: System follows the phone's dark mode"
pick_theme 38-to-system "^System"
ui 38-system-day
shot 38-system-day
check_theme 38-system-day "$(panel_top 38-system-day)" light
adb shell cmd uimode night yes
sleep 3
wait_for 38-system-night "^Recording track · " 20
sleep 5 # the activity is recreated: the style loads, with its tiles and labels
ui 38-system-night
shot 38-system-night
no_crash "system dark mode"
check_theme 38-system-night "$(panel_top 38-system-night)" dark
wait_state dumpsys-38-services service_state foreground-location 1
wait_state dumpsys-38-notification flight_notifications 1 5
now=$(read_number 38-system-night "^Recording track · ([0-9,]+) points?$")
[ "${now//,/}" -ge "${points//,/}" ] || fail "the track lost points when the phone went dark ($points, then $now)"

echo "== The flight's summary in the dark"
tap 38-system-night "^Stop tracking$"
wait_for 39-summary-dark "^Flight summary$" 15
sleep 3 # the map's fit animation
shot 39-summary-dark
read -r lum route left right <<< "$(map_stats 39-summary-dark 100000)"
echo "summary in the dark: mean luminance $lum, route $route pixels, $(python3 -I "$SCRIPTS/dot_colour.py" "$OUT/39-summary-dark.png" 5aa0f0 12) track pixels"
holds "$lum" "<" 0.08 || fail "the summary isn't dark (mean luminance $lum; 39-summary-dark.png)"
[ "$route" -ge 50 ] || fail "the summary map has no route ($route pixels; 39-summary-dark.png)"
adb shell input keyevent KEYCODE_BACK
wait_for 39-main-dark "^Start tracking$" 15
adb shell cmd uimode night no
sleep 3
wait_for 39-main-day "^Start tracking$" 20
sleep 4
shot 39-main-day
read -r lum route left right <<< "$(map_stats 39-main-day "$(panel_top 39-main-day)")"
echo "back to the phone's light mode: mean luminance $lum"
holds "$lum" ">" 0.4 || fail "the map didn't follow the phone back to light (mean luminance $lum; 39-main-day.png)"
no_crash "dark theme"
ui 25-back

echo "== Flight number: BA117"
FLIGHT_FIELD="^Flight number \(optional\)$|^Such as BA117$"
tap 25-back "^Change$"
wait_for 26-setup "$FLIGHT_FIELD" 10
expect 26-setup "^Update flight data$"
expect 26-setup "^Flight routes from "
tap 26-setup "$FLIGHT_FIELD"
sleep 1
adb shell input text BA117
wait_for 26-ba117 "^Use this route$" 15
expect 26-ba117 "^Suggested route$"
expect 26-ba117 "^BA117 usually flies$"
expect 26-ba117 "^LHR → JFK$|^London Heathrow Airport to John F"
expect 26-ba117 "^British Airways · BAW117$"
expect 26-ba117 "crowd-sourced and may be wrong"
shot 26-ba117-suggestion
tap 26-ba117 "^Use this route$"
wait_for 26-used "^Filled in from BA117" 10
expect 26-used "^From: LHR "
expect 26-used "^To: JFK "
reject 26-used "^Use this route$"
shot 26-ba117-used
tap 26-used "^Done$"
wait_for 26-card "LHR → JFK|^Flight from London Heathrow" 10
expect 26-card "^Simulate flight$"
no_crash "flight number BA117"
shot 26-ba117-card

echo "== Flight number with a stop: BA15"
tap 26-card "^Change$"
wait_for 27-setup "$FLIGHT_FIELD" 10
tap 27-setup "$FLIGHT_FIELD"
sleep 1
adb shell input text BA15
wait_for 27-ba15 "^BA15 usually flies LHR → SIN → SYD" 15
expect 27-ba15 "^LHR → SIN$|^Use the leg from London Heathrow Airport to Singapore"
expect 27-ba15 "^SIN → SYD$|^Use the leg from Singapore"
reject 27-ba15 "^Use this route$"
shot 27-ba15-legs
tap 27-ba15 "^SIN → SYD$|^Use the leg from Singapore"
wait_for 27-leg "^To: SYD " 10
expect 27-leg "^From: SIN "
expect 27-leg "^Filled in from BA15"
shot 27-ba15-leg
no_crash "flight number BA15"

echo "== Unknown flight number: ZZ9999, then the airport picker"
tap 27-leg "^Clear flight number$"
wait_gone 28-cleared "^Filled in from BA15" 10
tap 28-cleared "$FLIGHT_FIELD"
sleep 1
adb shell input text ZZ9999
wait_for 28-unknown "^No route found for ZZ9999\. Pick the airports below\.$" 10
reject 28-unknown "^Suggested route$"
expect 28-unknown "^From: SIN "
shot 28-unknown
tap 28-unknown "^To: "
sleep 1
pick_airport 28-pick-destination CDG
wait_for 28-picked "^To: CDG " 10
expect 28-picked "^From: SIN "
expect 28-picked "^No route found for ZZ9999"
shot 28-unknown-picked
tap 28-picked "^Done$"
wait_for 28-card "SIN → CDG|^Flight from Singapore" 10
no_crash "unknown flight number"
shot 28-unknown-card

echo "== Update flight data"
# The routes-data release may not be published yet: then the check reports
# that it couldn't reach it. Once it is, a newer file downloads and is used.
tap 28-card "^Change$"
wait_for 29-setup "^Update flight data$" 10
tap 29-setup "^Update flight data$"
UPDATE_ANSWER="^Couldn.t reach Flyoff.s flight data|^Not on Wi-Fi\. Connect to Wi-Fi, or allow mobile data|^Flight routes are up to date|^Newer flight routes from "
wait_for 29-update "$UPDATE_ANSWER" 60
shot 29-update
if has 29-update "^Newer flight routes from "; then
  tap 29-update "^Download$"
  wait_for 29-updated "^Flight routes updated to |^The download didn.t pass its checks|^Couldn.t reach Flyoff.s flight data" 120
  shot 29-updated
  expect 29-updated "^Flight routes updated to "
fi
echo "flight data update: $(python3 -I -c 'import re,sys,xml.etree.ElementTree as E; print(next(n.get("text") for n in E.parse(sys.argv[1]).iter("node") if re.search(sys.argv[2], n.get("text",""))))' "$OUT/29-update.xml" "$UPDATE_ANSWER")"
adb logcat -d -s Flyoff:I | grep "routes-update" > "$OUT/routes-update-log.txt" || true
cat "$OUT/routes-update-log.txt"
adb shell input keyevent KEYCODE_BACK
wait_for 29-back "^Change$" 10
no_crash "update flight data"

echo "== Credits and licences"
net_before=$(netstats dumpsys-30-netstats-before)
tap 29-back "^More options$"
wait_for 30-menu "^Credits and licences$" 10
shot 30-menu
tap 30-menu "^Credits and licences$"
wait_for 30-credits "^Flyoff is built on free data" 10
expect 30-credits "github\.com/mahendrabishnoi2/flyoff"
shot 30-credits-top
# OpenStreetMap's licence text, read from the APK's assets.
ODBL_BUTTON="^Read the ODbL 1\.0 licence of OpenStreetMap$"
if ! has 30-credits "$ODBL_BUTTON"; then
  adb shell input swipe 540 1500 540 1000 800
  sleep 1
  ui 30-credits
fi
tap 30-credits "$ODBL_BUTTON"
wait_for 30-odbl "ODC Open Database License" 10
expect 30-odbl "^ODbL 1\.0 · OpenStreetMap$"
shot 30-licence-odbl
adb shell input keyevent KEYCODE_BACK
wait_for 30-credits-back "^Credits and licences$" 10
# Scroll to the end, noting the credits that must be listed on the way.
seen=""
for dump in 30-credits 30-credits-back; do
  for want in OpenStreetMap OurAirports VRS; do
    if has "$dump" "$want"; then seen="$seen $want"; fi
  done
done
for i in $(seq 1 30); do
  adb shell input swipe 540 1900 540 900 600
  sleep 1
  ui "30-scroll-$i"
  for want in OpenStreetMap OurAirports VRS; do
    if has "30-scroll-$i" "$want"; then seen="$seen $want"; fi
  done
  if has "30-scroll-$i" "^Thank you to everyone"; then break; fi
  [ "$i" -lt 30 ] || fail "the credits list didn't reach its end after 30 swipes (30-scroll-30)"
done
for want in OpenStreetMap OurAirports VRS; do
  case " $seen " in *" $want "*) ;; *) fail "'$want' isn't on the credits screen (30-credits*, 30-scroll-*)" ;; esac
done
expect "30-scroll-$i" "Timber"
shot 30-credits-bottom
echo "credits screen: scrolled to its end in $i swipe(s), saw$seen"
adb shell input keyevent KEYCODE_BACK
wait_for 30-back "^Change$" 10
net_after=$(netstats dumpsys-30-netstats-after)
echo "app uid $uid: $((net_after - net_before)) bytes while the credits screen was open"
if [ "$net_before" != 0 ] && [ $((net_after - net_before)) -gt 10000 ]; then
  fail "the app used $((net_after - net_before)) bytes of network on the credits screen"
fi
no_crash "credits"

adb logcat -d > "$OUT/logcat.txt"
echo "PASS: all smoke checks"
