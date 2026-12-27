#!/bin/bash
# Exercise the real runner with a disposable app. Never switch the displays.
set -eu
cd "$(dirname "$0")/.."
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
app="$root/build/ScreenSalvage.app/Contents/MacOS/ScreenSalvage"
mkdir -p "$root/scripts" "$root/bin" "$(dirname "$app")"
cp scripts/smoke.sh "$root/scripts/"
printf '%s\n' '#!/bin/bash' 'exit 1' > "$root/bin/pgrep"
cat > "$app" <<'APP'
#!/bin/bash
case "$1" in
    --probe)
        echo "screen recording allowed: true"
        echo "displays: normal"
        ;;
    --test)
        echo "$*" >> calls
        echo "first frame on screen" >&2
        echo "report: state=${STATE:-on}" >&2
        ;;
    *) exit 2 ;;
esac
APP
chmod +x "$app" "$root/bin/pgrep"
cd "$root"
export PATH="$root/bin:$PATH" TMPDIR="$root" SMOKE_IGNORE_LOCK=0
./scripts/smoke.sh --quick > result
grep -q 'passed 1, failed 0, skipped 0' result
grep -q 'Final layout: normal' result
[ "$(wc -l < calls)" -eq 1 ]
grep -q -- '--on --no-confirm --auto-quit 6$' calls
if STATE=off ./scripts/smoke.sh --quick > result; then exit 1; fi
grep -q 'passed 0, failed 1' result
status=0
./scripts/smoke.sh --quick --agent 2>/dev/null || status=$?
[ "$status" -eq 2 ]
[ "$(wc -l < calls)" -eq 2 ]
