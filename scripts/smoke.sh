#!/bin/bash
# Live smoke suite. Each check switches the real screens for a few seconds,
# prints the evidence it relied on, and leaves the normal layout behind.
#
#   scripts/smoke.sh            checks on the build in build/
#   SMOKE_ONLY="camera keys" scripts/smoke.sh   only the checks named
#                               (on revert stayoff lock stop retry giveup kill9 hang plug
#                               sibling camera prompt hidden keys still nap)
#   scripts/smoke.sh --agent    checks on the installed app and its launchd agent
#
# The first form needs no ScreenSalvage copy to be running. Settings used by
# these runs live in their own store and never touch the real ones.
set -u
cd "$(dirname "$0")/.."

APP="build/ScreenSalvage.app/Contents/MacOS/ScreenSalvage"
INSTALLED="/Applications/ScreenSalvage.app/Contents/MacOS/ScreenSalvage"
LABEL="local.screensalvage.agent"
MARGINS="${SMOKE_MARGINS:-40,0,64,160}"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/screensalvage-smoke.XXXXXX")"
PASS=0
FAIL=0
SKIP=0

say()  { printf '%s\n' "$*"; }
pass() { PASS=$((PASS + 1)); say "PASS  $1"; shift; for line in "$@"; do say "      $line"; done; }
fail() { FAIL=$((FAIL + 1)); say "FAIL  $1"; shift; for line in "$@"; do say "      $line"; done; }
skip() { SKIP=$((SKIP + 1)); say "SKIP  $1"; shift; for line in "$@"; do say "      $line"; done; }

layout()  { "$APP" --probe 2>/dev/null | sed -n 's/^displays: //p'; }
# By process name: launchd starts its copy as "Contents/MacOS/ScreenSalvage",
# so the full path is not in its command line.
running() { pgrep -x ScreenSalvage | tr '\n' ' '; }
evidence() { grep -m1 -E "$2" "$1" | sed -E 's/^\[[0-9:.]+\] //' | cut -c1-150; }

# Waits until a line matching $2 is in file $1, for at most $3 seconds.
await() {
    local tries=$(( $3 * 5 ))
    while [ "$tries" -gt 0 ]; do
        grep -q -E "$2" "$1" 2>/dev/null && return 0
        sleep 0.2
        tries=$((tries - 1))
    done
    return 1
}

# Waits until the display layout equals $1, for at most $2 seconds.
await_layout() {
    local tries=$(( $2 * 2 ))
    while [ "$tries" -gt 0 ]; do
        [ "$(layout)" = "$1" ] && return 0
        sleep 0.5
        tries=$((tries - 1))
    done
    return 1
}

start() { # name, then the app's arguments
    local name="$1"; shift
    # Each check starts from the normal layout, with nothing left of the last.
    [ -z "${START_NOWAIT:-}" ] && [ -n "${BASE:-}" ] && await_layout "$BASE" 10
    "$APP" --test $LOCK_FLAG --margins "$MARGINS" --text-size 2 "$@" 2> "$OUT/$name.log" &
    PID=$!
}

# Waits for the app to end by itself, for at most $1 seconds (60 if not
# given), then ends it, so that a stuck app cannot hold the screens.
finish() {
    local tries=$(( ${1:-60} * 2 ))
    while kill -0 "$PID" 2>/dev/null && [ "$tries" -gt 0 ]; do sleep 0.5; tries=$((tries - 1)); done
    if kill -0 "$PID" 2>/dev/null; then
        kill -9 "$PID"
        fail "the app ended by itself" "pid $PID did not end in time and was killed; the check after this is not to be trusted"
    fi
    wait "$PID" 2>/dev/null
}

# Seconds from one log clock time to a later one, across midnight too.
seconds_between() {
    python3 - "$1" "$2" <<'PY'
import sys, datetime
a, b = (datetime.datetime.strptime(x, "%H:%M:%S.%f") for x in sys.argv[1:3])
gap = (b - a).total_seconds()
print(f"{gap + 86400 if gap < -1 else gap:.2f}")
PY
}

# True when this check was asked for: all of them unless SMOKE_ONLY names some.
want() { [ -z "${SMOKE_ONLY:-}" ] && return 0; case " $SMOKE_ONLY " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

# Sets KEY to the tool that presses the stop shortcut, or to nothing.
build_key() {
    KEY=".build/press-shortcut"
    if [ ! -x "$KEY" ] || [ scripts/tools/press-shortcut.swift -nt "$KEY" ]; then
        swiftc -O scripts/tools/press-shortcut.swift -o "$KEY" 2> "$OUT/key-build.log" || KEY=""
    fi
}

displays_in() { echo "$1" | tr '|' '\n' | grep -c .; }

restored() { # name
    if await_layout "$BASE" 8; then return 0; fi
    fail "$1: layout restored" "expected: $BASE" "found:    $(layout)"
    return 1
}

if [ "${1:-}" = "--agent" ]; then
    APP="$INSTALLED"
    [ -x "$APP" ] || { say "No installed app at $INSTALLED"; exit 2; }
    say "Agent checks on the installed app"
    target="gui/$(id -u)/$LABEL"
    LOG="$HOME/Library/Logs/ScreenSalvage.log"

    state="$(launchctl print "$target" 2>/dev/null | sed -n 's/^[[:space:]]*state = //p' | head -1)"
    pid="$(launchctl print "$target" 2>/dev/null | sed -n 's/^[[:space:]]*pid = //p' | head -1)"
    if [ "$state" = "running" ] && [ -n "$pid" ]; then
        pass "launchd runs the agent" "launchctl print $target: state = running, pid = $pid" \
             "program: $(launchctl print "$target" | sed -n 's/^[[:space:]]*program identifier = //p' | head -1) of $(launchctl print "$target" | sed -n 's/^[[:space:]]*parent bundle identifier = //p' | head -1)"
    else
        fail "launchd runs the agent" "state = ${state:-not loaded}. Switch on Start at Login from the menu bar icon first, or run: $INSTALLED --login on"
        say; say "passed $PASS, failed $FAIL"; exit 1
    fi

    # Sets back=on when a new picture is logged, back=waiting when the app
    # says it is holding off (a locked screen, sleeping displays).
    came_back() {
        if [ "$(grep -c "first frame on screen" "$LOG")" -gt "$count_before" ]; then back=on; return 0; fi
        if [ "$(grep -c "waiting to switch on" "$LOG")" -gt "$waits_before" ]; then
            # Waiting is right only while the screen is locked or asleep.
            if "$INSTALLED" --probe | grep -q -e "screen locked: true" -e "displays asleep: true"; then back=waiting; else back=stuck; fi
            return 0
        fi
        return 1
    }
    count_before="$(grep -c "first frame on screen" "$LOG")"
    waits_before="$(grep -c "waiting to switch on" "$LOG")"
    kill -9 "$pid"
    killed_at="$(date +%H:%M:%S)"
    newpid=""
    for _ in $(seq 1 60); do
        sleep 0.5
        newpid="$(launchctl print "$target" 2>/dev/null | sed -n 's/^[[:space:]]*pid = //p' | head -1)"
        [ -n "$newpid" ] && [ "$newpid" != "$pid" ] && break
        newpid=""
    done
    if [ -n "$newpid" ]; then
        back=""
        for _ in $(seq 1 40); do
            came_back && break
            sleep 0.5
        done
        if [ "$back" = "on" ]; then
            pass "killed with -9, started again and switched back on" \
                 "killed pid $pid at $killed_at, launchd started pid $newpid" \
                 "log: $(tail -40 "$LOG" | grep "started (by launchd" | tail -1)" \
                 "log: $(tail -40 "$LOG" | grep "first frame on screen" | tail -1)"
        elif [ "$back" = "waiting" ]; then
            pass "killed with -9, started again; waiting for the unlock to switch back on" \
                 "killed pid $pid at $killed_at, launchd started pid $newpid" \
                 "log: $(tail -40 "$LOG" | grep "started (by launchd" | tail -1)" \
                 "log: $(tail -40 "$LOG" | grep "waiting to switch on" | tail -1)" \
                 "the screen is locked, so switching back on could not be seen in this run"
        else
            fail "killed with -9, started again and switched back on" "pid $newpid started but no picture; see $LOG"
        fi
    else
        fail "killed with -9, started again" "no new pid within 30 s"
    fi

    pid="$(launchctl print "$target" 2>/dev/null | sed -n 's/^[[:space:]]*pid = //p' | head -1)"
    # -n starts a second process. Without it macOS only tells the running copy.
    open -n -a /Applications/ScreenSalvage.app
    sleep 5
    copies="$(running)"
    if [ "$(echo "$copies" | wc -w | tr -d ' ')" = "1" ] && [ "$(echo "$copies" | tr -d ' ')" = "$pid" ]; then
        pass "opened by hand while running: still one copy" "pids running: $copies(the launchd copy, pid $pid)"
    else
        fail "opened by hand while running: still one copy" "pids running: $copies, launchd pid: $pid"
    fi

    kill -TERM "$pid"
    sleep 14
    after="$(launchctl print "$target" 2>/dev/null | sed -n 's/^[[:space:]]*pid = //p' | head -1)"
    if [ -z "$after" ] && [ -z "$(running)" ]; then
        pass "a clean quit stays quit" "14 s after quitting: no pid, last exit code = $(launchctl print "$target" | sed -n 's/^[[:space:]]*last exit code = //p' | head -1)"
    else
        fail "a clean quit stays quit" "pid ${after:-none} is running again"
    fi

    count_before="$(grep -c "first frame on screen" "$LOG")"
    waits_before="$(grep -c "waiting to switch on" "$LOG")"
    open -a /Applications/ScreenSalvage.app
    back=""
    for _ in $(seq 1 50); do
        came_back && break
        sleep 0.5
    done
    pid="$(launchctl print "$target" 2>/dev/null | sed -n 's/^[[:space:]]*pid = //p' | head -1)"
    copies="$(running)"
    if { [ "$back" = "on" ] || [ "$back" = "waiting" ]; } && [ -n "$pid" ] && [ "$(echo "$copies" | tr -d ' ')" = "$pid" ]; then
        pass "opened by hand after a quit: launchd runs it" "pids running: $copies= launchd pid $pid" \
             "log: $(tail -40 "$LOG" | grep "started (" | tail -1)" \
             "working area: $([ "$back" = "on" ] && echo "switched on" || echo "waiting (screen locked or asleep)")"
    else
        fail "opened by hand after a quit: launchd runs it" "picture: ${back:-no}, launchd pid: ${pid:-none}, running: $copies"
    fi

    say; say "passed $PASS, failed $FAIL"
    [ "$FAIL" -eq 0 ]; exit
fi

[ -x "$APP" ] || { say "Build first: scripts/build-app.sh"; exit 2; }
if [ -n "$(running)" ]; then
    say "A ScreenSalvage copy is running (pid $(running)). Quit it first: these checks need the normal layout."
    exit 2
fi
probe="$("$APP" --probe 2>/dev/null)"
echo "$probe" | grep -q "screen recording allowed: true" || { say "This terminal needs the Screen Recording permission."; exit 2; }
# SMOKE_IGNORE_LOCK=1 runs the checks behind a locked screen (nobody there to
# unlock). The stop shortcut cannot be pressed then, so that check is skipped.
LOCK_FLAG=""
if [ "${SMOKE_IGNORE_LOCK:-}" = "1" ]; then
    LOCK_FLAG="--ignore-lock"
    # At the lock screen the displays sleep within a minute, and macOS keeps
    # a closed working desktop online until they wake. So hold them awake.
    caffeinate -d -u -t 900 &
    AWAKE=$!
    trap 'kill "$AWAKE" 2>/dev/null' EXIT
    say "Running behind the lock screen (SMOKE_IGNORE_LOCK=1)"
    sleep 2
fi
BASE="$(layout)"
say "Normal layout: $BASE"
say "Logs: $OUT"
say

# 1. On, picture, off.
if want on; then
start on --on --no-confirm --auto-quit 6
finish
if grep -q "first frame on screen" "$OUT/on.log" && grep -q "report: state=on" "$OUT/on.log"; then
    restored "on and off" && pass "switches on, shows a picture, restores the layout" \
        "$(evidence "$OUT/on.log" '^.*layout: ')" "$(evidence "$OUT/on.log" 'report: ')" "$(evidence "$OUT/on.log" 'restored: ')"
else
    fail "switches on and shows a picture" "$(tail -3 "$OUT/on.log")"
fi
fi # on

# 2. Nobody confirms: back to the full screen.
if want revert; then
# Any area other than the one being tried.
CONFIRMED="60,0,64,200"; [ "$MARGINS" = "$CONFIRMED" ] && CONFIRMED="80,0,64,200"
start revert --on --confirmed "2880x1864|$CONFIRMED|1333" --confirm-seconds 3 --auto-quit 10
finish
if grep -q "layout not confirmed; going back to the full screen" "$OUT/revert.log" && grep -q "report: state=off" "$OUT/revert.log" \
    && grep -q "back to the last confirmed area: left ${CONFIRMED%%,*} right 0 top 64 bottom 200" "$OUT/revert.log"; then
    restored "auto-revert" && pass "goes back by itself when nobody confirms, and keeps the area confirmed before" \
        "$(evidence "$OUT/revert.log" 'last confirmed area')" \
        "$(evidence "$OUT/revert.log" 'not confirmed')" "$(evidence "$OUT/revert.log" 'report: ')"
else
    fail "goes back by itself when nobody confirms" "$(tail -3 "$OUT/revert.log")"
fi
fi # revert

# 2b. The copy that takes over when start at login is unticked stays off if
# the working area was off.
if want stayoff; then
start stayoff --stay-off --auto-quit 3
finish
if grep -q "report: state=off" "$OUT/stayoff.log" && ! grep -q "turning on" "$OUT/stayoff.log"; then
    pass "started to stay off: does not switch on" "$(evidence "$OUT/stayoff.log" 'report: ')"
else
    fail "started to stay off: does not switch on" "$(tail -3 "$OUT/stayoff.log")"
fi
fi # stayoff

# 3. Lock and unlock (stand-in signals).
if want lock; then
start lock --on --no-confirm --auto-quit 16
if await "$OUT/lock.log" "first frame on screen" 8; then
    kill -USR1 "$PID"; await "$OUT/lock.log" "turning off \(screen locked\)" 4; locked=$?
    sleep 2
    kill -USR2 "$PID"; sleep 5
    finish
    frames="$(grep -c "first frame on screen" "$OUT/lock.log")"
    if [ "$locked" -eq 0 ] && [ "$frames" -ge 2 ] && grep -q "report: state=on" "$OUT/lock.log"; then
        restored "lock" && pass "off when the screen locks, on again after unlock" \
            "$(evidence "$OUT/lock.log" 'turning off \(screen locked\)')" "pictures started: $frames times" "$(evidence "$OUT/lock.log" 'report: ')"
    else
        fail "off when the screen locks, on again after unlock" "locked seen: $locked, pictures started: $frames" "$(tail -2 "$OUT/lock.log")"
    fi
else
    kill "$PID" 2>/dev/null; finish; fail "lock: never switched on" "$(tail -3 "$OUT/lock.log")"
fi
fi # lock

# 3b. Stopped from the macOS screen sharing menu (a stand-in signal): comes back
# once by itself after 10 s, and stays off when it is stopped again.
if want stop; then
start stop --on --no-confirm --auto-quit 38
if await "$OUT/stop.log" "first frame on screen" 8; then
    kill -INFO "$PID"
    await "$OUT/stop.log" "coming back on after the stop" 14; back=$?
    for _ in $(seq 1 40); do [ "$(grep -c "first frame on screen" "$OUT/stop.log")" -ge 2 ] && break; sleep 0.2; done
    frames="$(grep -c "first frame on screen" "$OUT/stop.log")"
    kill -INFO "$PID"
    await "$OUT/stop.log" "sharing menu; staying off" 4; stayed=$?
    finish
    if [ "$back" -eq 0 ] && [ "$frames" -eq 2 ] && [ "$stayed" -eq 0 ] && [ "$(grep -c "first frame on screen" "$OUT/stop.log")" -eq 2 ] && grep -q "report: state=off" "$OUT/stop.log"; then
        restored "stop" && pass "stopped from the sharing menu: comes back once, a second stop holds" \
            "$(evidence "$OUT/stop.log" 'back on in')" "$(evidence "$OUT/stop.log" 'staying off')" "$(evidence "$OUT/stop.log" 'report: ')"
    else
        fail "stopped from the sharing menu: comes back once, a second stop holds" "came back: $back, pictures: $frames, second stop held: $stayed" "$(tail -3 "$OUT/stop.log")"
    fi
else
    kill "$PID" 2>/dev/null; finish; fail "stop: never switched on" "$(tail -3 "$OUT/stop.log")"
fi
# "Off" pressed while the stop is still restoring the screens: it stays off.
# A press that lands a moment later meets the countdown, and must end that.
build_key
if [ -n "$LOCK_FLAG" ] || [ -z "$KEY" ] || ! echo "$probe" | grep -q "accessibility allowed: true"; then
    skip "off pressed during a stop" "needs an unlocked screen and the Accessibility permission"
else
    start stopoff --on --no-confirm --auto-quit 20
    if await "$OUT/stopoff.log" "first frame on screen" 8; then
        sleep 1
        kill -INFO "$PID"; "$KEY"
        finish
        if grep -q "staying off: " "$OUT/stopoff.log" && [ "$(grep -c "first frame on screen" "$OUT/stopoff.log")" -eq 1 ] && grep -q "report: state=off" "$OUT/stopoff.log"; then
            restored "stopoff" && pass "off pressed during a stop from the sharing menu: stays off" "$(evidence "$OUT/stopoff.log" 'staying off: ')" "$(evidence "$OUT/stopoff.log" 'report: ')"
        else
            fail "off pressed during a stop from the sharing menu: stays off" "$(tail -4 "$OUT/stopoff.log")"
        fi
    else
        kill "$PID" 2>/dev/null; finish; fail "stopoff: never switched on" "$(tail -3 "$OUT/stopoff.log")"
    fi
fi
fi # stop

# 4. A switch-on that fails twice is tried again.
if want retry; then
start retry --on --no-confirm --fail-first 2 --auto-quit 24
finish
tries="$(grep -c "trying again in" "$OUT/retry.log")"
# The waits must really be kept: about 4 s, then about 12 s.
gaps="$(python3 - "$OUT/retry.log" <<'PY'
import sys, re, datetime
lines = [l for l in open(sys.argv[1]) if l.startswith("[")]
def at(line): return datetime.datetime.strptime(line[1:13], "%H:%M:%S.%f")
out = []
for i, line in enumerate(lines[:-1]):
    m = re.search(r"trying again in (\d+) s", line)
    if m:
        gap = (at(lines[i + 1]) - at(line)).total_seconds()
        if gap < -1: gap += 86400
        out.append(f"{m.group(1)}:{gap:.1f}")
print(" ".join(out))
PY
)"
kept=yes
for pair in $gaps; do
    python3 -c "import sys; want, got = map(float, '$pair'.split(':')); sys.exit(0 if want - 0.5 <= got <= want + 4 else 1)" || kept=no
done
if [ "$tries" -eq 2 ] && [ "$(echo $gaps | wc -w | tr -d ' ')" -eq 2 ] && [ "$kept" = "yes" ] && grep -q "first frame on screen" "$OUT/retry.log" && grep -q "report: state=on" "$OUT/retry.log"; then
    restored "retry" && pass "two failed starts, then on at the third try" \
        "waits asked for and kept (asked:measured seconds): $gaps" "$(evidence "$OUT/retry.log" 'report: ')"
else
    fail "two failed starts, then on at the third try" "retries: $tries, waits (asked:measured): $gaps" "$(tail -3 "$OUT/retry.log")"
fi
fi # retry

# 5. Three failures: gives up and says so.
if want giveup; then
start giveup --on --no-confirm --fail-first 3 --auto-quit 22
finish
failures="$(grep -c "failed: " "$OUT/giveup.log")"
if [ "$failures" -eq 3 ] && grep "report: state=off" "$OUT/giveup.log" | grep -q "error=" && ! grep "report: state=off" "$OUT/giveup.log" | grep -q "error=none" && ! grep -q "first frame" "$OUT/giveup.log"; then
    restored "give up" && pass "three failed starts: stops trying and reports" "failures logged: $failures" "$(evidence "$OUT/giveup.log" 'report: ')"
else
    fail "three failed starts: stops trying and reports" "failures: $failures" "$(tail -3 "$OUT/giveup.log")"
fi
fi # giveup

# 6. Killed outright: macOS puts the layout back.
if want kill9; then
start kill9 --on --no-confirm --auto-quit 30
if await "$OUT/kill9.log" "first frame on screen" 8; then
    during="$(layout)"
    kill -9 "$PID"; finish
    started=$(date +%s)
    if [ "$during" != "$BASE" ] && await_layout "$BASE" 8; then
        pass "killed with -9: macOS restores the layout by itself" "while on: $during" "after kill -9 (within $(( $(date +%s) - started + 1 )) s): $(layout)"
    else
        fail "killed with -9: macOS restores the layout by itself" "found: $(layout)"
    fi
else
    kill "$PID" 2>/dev/null; finish; fail "kill -9: never switched on" "$(tail -3 "$OUT/kill9.log")"
fi
fi # kill9

# 7. Main thread hangs: the app ends itself.
if want hang; then
start hang --on --no-confirm --auto-quit 60
if await "$OUT/hang.log" "first frame on screen" 8; then
    sleep 2
    kill -HUP "$PID"
    began=$(date +%s)
    finish; code=$?
    took=$(( $(date +%s) - began ))
    if [ "$code" -eq 70 ] && grep -q "stopped responding" "$OUT/hang.log" && [ "$took" -le 25 ]; then
        restored "hang" && pass "a hung app ends itself and the layout comes back" \
            "exit code $code after $took s" "$(evidence "$OUT/hang.log" 'stopped responding')"
    else
        fail "a hung app ends itself" "exit code $code after $took s" "$(tail -2 "$OUT/hang.log")"
    fi
else
    kill "$PID" 2>/dev/null; finish; fail "hang: never switched on" "$(tail -3 "$OUT/hang.log")"
fi
fi # hang

# 8. A monitor appears and disappears while on.
if want plug; then
start plug --on --no-confirm --auto-quit 40
if await "$OUT/plug.log" "first frame on screen" 8; then
    sleep 2
    "$APP" --probe-spare 16 > "$OUT/spare.log" 2>&1 &
    SPARE=$!
    # With the extra monitor present the app must come back on around it.
    await "$OUT/plug.log" "a display was added or removed; starting again" 8; noticed=$?
    with_spare=""
    for _ in $(seq 1 24); do
        sleep 0.5
        if [ "$(grep -c "first frame on screen" "$OUT/plug.log")" -ge 2 ]; then
            with_spare="$(grep ' layout: ' "$OUT/plug.log" | tail -1 | sed -E 's/^\[[0-9:.]+\] //')"
            break
        fi
    done
    wait "$SPARE"
    # Pulled out again: the app must notice that too and come back on.
    without_spare=""
    for _ in $(seq 1 40); do
        sleep 0.5
        if [ "$(grep -c "first frame on screen" "$OUT/plug.log")" -ge 3 ]; then
            without_spare="$(grep ' layout: ' "$OUT/plug.log" | tail -1 | sed -E 's/^\[[0-9:.]+\] //')"
            break
        fi
    done
    finish
    usual="$(displays_in "$BASE")"
    desktop="$(sed -n 's/.*turning on: .* desktop \([0-9x]*\)pt.*/\1/p' "$OUT/plug.log" | head -1)"
    # The menu bar belongs on the working desktop, unless an external monitor
    # had it before: then that monitor keeps it.
    if echo "$BASE" | tr '|' '\n' | grep -q "builtin main"; then
        main_mark="other main at (0,0) ${desktop}pt"
    else
        main_mark="$(echo "$BASE" | tr '|' '\n' | grep " main at " | sed -E 's/^ *(#[0-9]+ other main at \(0,0\) [0-9x]+pt).*/\1/')"
    fi
    main_right=no
    echo "$with_spare" | grep -q -F "$main_mark" && echo "$without_spare" | grep -q -F "$main_mark" && main_right=yes
    if [ "$noticed" -eq 0 ] && [ "$(displays_in "$with_spare")" -eq $((usual + 2)) ] && [ "$(displays_in "$without_spare")" -eq $((usual + 1)) ] \
        && [ "$main_right" = "yes" ] && grep -q "report: state=on" "$OUT/plug.log"; then
        restored "monitor" && pass "a monitor plugged in and pulled out: re-plans each time and stays on" \
            "with the extra monitor: $(echo "$with_spare" | cut -c1-200)" \
            "after it left: $(echo "$without_spare" | cut -c1-200)" \
            "re-planned $(grep -c "starting again" "$OUT/plug.log") times, retried $(grep -c "trying again" "$OUT/plug.log") times" "$(evidence "$OUT/plug.log" 'report: ')"
    else
        fail "a monitor plugged in and pulled out: re-plans each time and stays on" \
            "noticed: $noticed, displays with the monitor: $(displays_in "$with_spare") (want $((usual + 2))), after it left: $(displays_in "$without_spare") (want $((usual + 1))), main display right both times: $main_right" \
            "with the extra monitor: $(echo "$with_spare" | cut -c1-260)" "after it left: $(echo "$without_spare" | cut -c1-260)"
    fi
else
    kill "$PID" 2>/dev/null; finish; fail "monitor: never switched on" "$(tail -3 "$OUT/plug.log")"
fi
fi # plug

# 9. The sibling app's desktop is on: refuse.
if want sibling; then
await_layout "$BASE" 10
"$APP" --probe-spare 9 --sibling > "$OUT/sibling-display.log" 2>&1 &
SPARE=$!
sleep 2.5
START_NOWAIT=1 start sibling --on --no-confirm --auto-quit 4
finish; wait "$SPARE"
if grep -q "failed: ScreenSalvage CX is switched on" "$OUT/sibling.log" && grep -q "report: state=off" "$OUT/sibling.log" && ! grep -q "turning on" "$OUT/sibling.log"; then
    restored "sibling" && pass "refuses to switch on while ScreenSalvage CX has its desktop on" "$(evidence "$OUT/sibling.log" 'failed: ')"
else
    fail "refuses to switch on while ScreenSalvage CX has its desktop on" "$(tail -3 "$OUT/sibling.log")"
fi
fi # sibling

# 9b. The working area reaches up beside the camera: icons keep clear of it.
if want camera; then
NOTCH="$("$APP" --probe | sed -n 's/.*notch strip \([0-9]*\)px.*/\1/p')"
if [ -n "$LOCK_FLAG" ]; then
    skip "camera gap" "the menu bar is not laid out behind the lock screen"
elif [ "${NOTCH:-0}" -gt 0 ]; then
    SAVED_MARGINS="$MARGINS"; MARGINS="40,0,0,160"
    ICONS=".build/menu-bar-icons"
    if [ ! -x "$ICONS" ] || [ scripts/tools/menu-bar-icons.swift -nt "$ICONS" ]; then
        swiftc -O scripts/tools/menu-bar-icons.swift -o "$ICONS" 2> "$OUT/icons-build.log" || ICONS=""
    fi
    real_place="$(defaults read local.screensalvage.app cameraSpacerPosition 2>/dev/null) $(defaults read local.screensalvage.app cameraSpacerSpare 2>/dev/null)"
    start camera --on --no-confirm --auto-quit 60
    await "$OUT/camera.log" "camera spacer in place" 30
    sleep 2
    covers="$(sed -n 's/.*camera covers \([0-9]*\) to \([0-9]*\) pt.*/\1 \2/p' "$OUT/camera.log" | tail -1)"
    place="$(sed -n 's/.*icons end at \(-*[0-9]*\) pt and start again at \([0-9]*\) pt.*/\1 \2/p' "$OUT/camera.log" | tail -1)"
    if [ -n "$covers" ] && [ -n "$place" ] && python3 -c "
import sys
c = [int(x) for x in '$covers'.split()]; p = [int(x) for x in '$place'.split()]
sys.exit(0 if p[0] <= c[0] + 4 and p[1] >= c[1] - 4 else 1)"; then
        pass "menu bar icons keep clear of the camera (the app's own reading)" \
            "the camera covers $covers pt of the menu bar with 4 pt to spare on each side; icons end and start again at $place pt"
    else
        fail "menu bar icons keep clear of the camera (the app's own reading)" "$(grep -i camera "$OUT/camera.log" | tail -3)"
    fi
    # The same from outside: where Accessibility says every icon is.
    if [ -z "$ICONS" ] || [ -z "$covers" ] || ! echo "$probe" | grep -q "accessibility allowed: true"; then
        skip "icons measured from outside" "needs the Accessibility permission and a camera span"
    else
        read -r cam_low cam_high <<< "$covers"
        cam_low=$((cam_low + 4)); cam_high=$((cam_high - 4))
        wide="$(sed -n 's/.*turning on: .* desktop \([0-9]*\)x.*/\1/p' "$OUT/camera.log" | head -1)"
        if "$ICONS" --desktop "$wide" "$cam_low" "$cam_high" > "$OUT/icons.log"; then
            pass "no icon behind the camera, measured from outside" "camera housing $cam_low to $cam_high pt; $(grep "^icons:" "$OUT/icons.log")"
        else
            fail "no icon behind the camera, measured from outside" "$(grep -e "behind the camera" -e "did not answer" -e incomplete "$OUT/icons.log")"
        fi
        # An icon at the far right grows wide enough to push others under the camera.
        "$ICONS" --desktop "$wide" --watch 18 "$cam_low" "$cam_high" > "$OUT/grow.log" &
        WATCH=$!
        await "$OUT/grow.log" "^watching" 15
        "$ICONS" --grow 120 20 &
        GROW=$!
        wait "$WATCH"; clear=$?
        kill -0 "$GROW" 2>/dev/null || { clear=2; echo "the growing icon was gone too early" >> "$OUT/grow.log"; }
        # The app hears of the push at once and needs about 0.2 s for a move.
        behind_for="$(sed -n 's/.*longest stretch \([0-9.]*\) s.*/\1/p' "$OUT/grow.log")"
        if [ "$clear" -eq 0 ] && ! python3 -c "import sys; sys.exit(0 if float('${behind_for:-99}') <= 1.0 else 1)"; then
            fail "an icon grows by 120 pt: the others are moved clear within 1 s" "$(cat "$OUT/grow.log")" "$(grep -i camera "$OUT/camera.log" | tail -3)"
        elif [ "$clear" -eq 0 ] && ! grep -q "behind the camera in 0 of them" "$OUT/grow.log"; then
            pass "an icon grows by 120 pt: the others are moved clear again" "$(cat "$OUT/grow.log")"
        elif [ "$clear" -eq 0 ]; then
            pass "an icon grows by 120 pt: nothing was seen behind the camera" "$(cat "$OUT/grow.log")"
        else
            fail "an icon grows by 120 pt: the others are moved clear again" "$(cat "$OUT/grow.log")" "$(grep -i camera "$OUT/camera.log" | tail -3)"
        fi
        wait "$GROW" 2>/dev/null
    fi
    kill -TERM "$PID" 2>/dev/null; finish 15
    MARGINS="$SAVED_MARGINS"
    restored "camera"
    now_place="$(defaults read local.screensalvage.app cameraSpacerPosition 2>/dev/null) $(defaults read local.screensalvage.app cameraSpacerSpare 2>/dev/null)"
    if [ "$now_place" = "$real_place" ]; then
        pass "a check run leaves the real place of the empty item alone" "position and spare room are still $real_place"
    else
        fail "a check run leaves the real place of the empty item alone" "was $real_place, is $now_place"
    fi
else
    skip "camera gap" "this panel has no camera notch"
fi
fi # camera

# 9c. A box in which macOS asks for something opens on the panel: it is moved
# to where the pointer can reach it.
if want prompt; then
BOX=".build/prompt-box"
if [ ! -x "$BOX" ] || [ scripts/tools/prompt-box.swift -nt "$BOX" ]; then
    rm -f "$BOX"
    swiftc -O scripts/tools/prompt-box.swift -o "$BOX" 2> "$OUT/box-build.log" || BOX=""
fi
if [ -z "$BOX" ]; then
    fail "password boxes: the helper did not build" "$(tail -3 "$OUT/box-build.log")"
elif [ -n "$LOCK_FLAG" ] || ! echo "$probe" | grep -q "accessibility allowed: true"; then
    skip "password boxes" "needs an unlocked screen and the Accessibility permission"
else
    start prompt --on --no-confirm --auto-quit 55
    if await "$OUT/prompt.log" "first frame on screen" 8; then
        sleep 1
        for kind in keychain touchid alert; do
            said="$("$BOX" "$kind" 2>&1)"; code=$?
            case "$code" in
                0) pass "macOS box within reach of the pointer: $kind" "$said" ;;
                3) skip "macOS box: $kind" "$said" ;;
                *) fail "macOS box within reach of the pointer: $kind" "$said" "$(tail -2 "$OUT/prompt.log")" ;;
            esac
        done
        kill -TERM "$PID" 2>/dev/null; finish 15
        restored "password boxes"
    else
        kill "$PID" 2>/dev/null; finish; fail "password boxes: never switched on" "$(tail -3 "$OUT/prompt.log")"
    fi
fi
fi # prompt

# 9d. A window that hides from screen capture is missing from the picture: the
# real one is shown on the panel, and can be used there.
if want hidden; then
HIDDEN=".build/hidden-window"
if [ ! -x "$HIDDEN" ] || [ scripts/tools/hidden-window.swift -nt "$HIDDEN" ]; then
    rm -f "$HIDDEN"
    swiftc -O scripts/tools/hidden-window.swift -o "$HIDDEN" 2> "$OUT/hidden-build.log" || HIDDEN=""
fi
if [ -z "$HIDDEN" ]; then
    fail "window hidden from capture: the helper did not build" "$(tail -3 "$OUT/hidden-build.log")"
elif [ -n "$LOCK_FLAG" ] || ! echo "$probe" | grep -q "accessibility allowed: true"; then
    skip "window hidden from capture" "needs an unlocked screen and the Accessibility permission"
else
    start hidden --on --no-confirm --auto-quit 45
    if await "$OUT/hidden.log" "first frame on screen" 8; then
        sleep 1
        said="$("$HIDDEN" "$MARGINS" 2>&1)"; code=$?
        case "$code" in
            0) pass "a window hidden from capture can be seen and used" "$said" ;;
            3) skip "window hidden from capture" "$said" ;;
            *) fail "a window hidden from capture can be seen and used" "$said" "$(tail -3 "$OUT/hidden.log")" ;;
        esac
        kill -TERM "$PID" 2>/dev/null; finish 15
        restored "window hidden from capture"
    else
        kill "$PID" 2>/dev/null; finish; fail "window hidden from capture: never switched on" "$(tail -3 "$OUT/hidden.log")"
    fi
fi
fi # hidden

# 10. The stop shortcut, and a double press.
if want keys; then
build_key
if [ -n "$LOCK_FLAG" ]; then
    skip "stop shortcut" "the screen is locked, so key presses go to the lock screen"
elif [ -z "$KEY" ] || ! echo "$probe" | grep -q "accessibility allowed: true"; then
    skip "stop shortcut" "this terminal cannot post key presses (Accessibility permission)"
else
    start keys --on --no-confirm --auto-quit 22
    if await "$OUT/keys.log" "first frame on screen" 8; then
        sleep 2
        pressed="$(python3 -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M:%S.%f")[:-3])')"
        "$KEY"; await "$OUT/keys.log" "restored: " 4; off=$?
        began="$(grep -m1 "turning off" "$OUT/keys.log" | sed -E 's/^\[([0-9:.]+)\].*/\1/')"
        ended="$(grep -m1 "restored: " "$OUT/keys.log" | sed -E 's/^\[([0-9:.]+)\].*/\1/')"
        timing="$(seconds_between "$pressed" "$began") $(seconds_between "$pressed" "$ended")"
        quick="$(python3 -c "import sys; a, b = map(float, '$timing'.split()); sys.exit(0 if 0 <= a < 0.5 and a <= b < 2.5 else 1)" && echo yes)"
        sleep 2.5
        "$KEY"; sleep 4            # on again
        ons_before="$(grep -c "turning on" "$OUT/keys.log")"
        "$KEY"; sleep 0.25; "$KEY"  # double press: must end up off
        sleep 5
        ons_after="$(grep -c "turning on" "$OUT/keys.log")"
        finish
        if [ "$off" -eq 0 ] && [ "$quick" = "yes" ] && [ "$ons_before" -eq 2 ] && [ "$ons_after" -eq 2 ] && grep -q "report: state=off" "$OUT/keys.log"; then
            restored "shortcut" && pass "stop shortcut switches off, on, and a double press stays off" \
                "switching off began ${timing% *} s after the press, the full screen was back after ${timing#* } s" "switched on $ons_after times in all (start, second press); the double press left it off" "$(evidence "$OUT/keys.log" 'report: ')"
        else
            fail "stop shortcut" "off seen: $off, timing (began, back): $timing, switch-ons before double press: $ons_before, after: $ons_after" "$(tail -2 "$OUT/keys.log")"
        fi
    else
        kill "$PID" 2>/dev/null; finish; fail "shortcut: never switched on" "$(tail -3 "$OUT/keys.log")"
    fi
fi
fi # keys

# 11. A still screen is not mistaken for a dead stream.
if want still; then
if [ -n "$LOCK_FLAG" ]; then
    skip "still screen" "the lock screen covers the desktop, so the sign of life cannot be drawn"
else
    # The check needs the screen to hold still for 5 s. Somebody moving the
    # pointer keeps it busy, so a busy run is tried again and never judged.
    verdict=""
    for attempt in 1 2 3; do
        "$APP" --probe-stream > "$OUT/still.log" 2>&1
        quiet="$(grep '^t=20s' "$OUT/still.log")"
        poke="$(grep '^poke after' "$OUT/still.log")"
        gained="$(echo "$poke" | sed -n 's/.*pictures +\([0-9]*\),.*/\1/p')"
        after="$(echo "$poke" | sed -n 's/.*silent for=\([0-9.]*\)s.*/\1/p')"
        hush="$(echo "$poke" | sed -n 's/^poke after \([0-9.]*\)s of quiet.*/\1/p')"
        if [ -z "$hush" ] || [ -z "$after" ] || [ -z "$gained" ]; then verdict=broken; break; fi
        if python3 -c "import sys; sys.exit(0 if float('$hush') > 5 else 1)"; then
            if [ "$gained" -gt 0 ] && python3 -c "import sys; sys.exit(0 if float('$after') < 1.0 else 1)"; then verdict=pass; else verdict=fail; fi
            break
        fi
        verdict=busy
    done
    case "$verdict" in
        pass) pass "a still screen goes quiet, and a sign-of-life request brings a picture" "$quiet" "$poke" ;;
        busy) skip "still screen" "the screen never held still for 5 s in 3 runs (somebody is using the Mac)" "$poke" ;;
        *)    fail "a still screen answers a sign-of-life request" "$(tail -3 "$OUT/still.log")" ;;
    esac
fi
fi # still

# 12. The displays fall asleep by themselves and wake again. Only behind the
# lock screen: there they sleep within a minute, and nothing here may put them
# to sleep while somebody is using the Mac.
if want nap; then
if [ -n "$LOCK_FLAG" ]; then
    start nap --on --no-confirm --auto-quit 260
    if await "$OUT/nap.log" "first frame on screen" 15; then
        kill "$AWAKE" 2>/dev/null
        slept=""
        for _ in $(seq 1 75); do
            "$APP" --probe 2>/dev/null | grep -q "displays asleep: true" && { slept=yes; break; }
            sleep 2
        done
        if [ -n "$slept" ]; then
            await "$OUT/nap.log" "turning off \(sleeping\)" 12
            sleep 15
            caffeinate -d -u -t 300 &
            AWAKE=$!
            back=""
            for _ in $(seq 1 60); do
                [ "$(grep -c "first frame on screen" "$OUT/nap.log")" -ge 2 ] && { back=yes; break; }
                sleep 0.5
            done
            sleep 3
            alive=no; kill -0 "$PID" 2>/dev/null && alive=yes
            kill -TERM "$PID" 2>/dev/null; finish 10
            # On again after the sleep, with no failure counted and nothing after the last picture but the quit.
            last="$(grep -E "first frame on screen|turning off|failed:" "$OUT/nap.log" | grep -v "turning off (quit)" | tail -1)"
            if [ -n "$back" ] && [ "$alive" = "yes" ] && grep -q "turning off (sleeping)" "$OUT/nap.log" && ! grep -q -E "trying again|failed:" "$OUT/nap.log" && echo "$last" | grep -q "first frame on screen"; then
                restored "nap" && pass "displays fall asleep and wake: off without a failure, on again" \
                    "$(evidence "$OUT/nap.log" 'turning off \(sleeping\)')" \
                    "pictures started: $(grep -c "first frame on screen" "$OUT/nap.log") times, failures counted: $(grep -c "failed:" "$OUT/nap.log")" \
                    "$(grep "turning on" "$OUT/nap.log" | tail -1 | sed -E 's/^\[([0-9:.]+)\].*/switched on again at \1/')"
            else
                fail "displays fall asleep and wake" "$(tail -6 "$OUT/nap.log" | cut -c1-160)"
            fi
        else
            caffeinate -d -u -t 300 &
            AWAKE=$!
            kill -TERM "$PID" 2>/dev/null; finish
            skip "display sleep" "the displays did not fall asleep within 150 s"
        fi
    else
        kill "$PID" 2>/dev/null; finish; fail "nap: never switched on" "$(tail -3 "$OUT/nap.log")"
    fi
fi
fi # nap

restored "end of run" >/dev/null
say
say "passed $PASS, failed $FAIL, skipped $SKIP"
say "Final layout: $(layout)"
[ "$FAIL" -eq 0 ]
