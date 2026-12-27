#!/usr/bin/env bash
# install.sh --uninstall against a throwaway HOME, with pmset, launchctl and
# the privileged command replaced by stubs on PATH, so nothing on the Mac that
# runs this changes. Usage: bash test/uninstall.sh
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LABEL="com.ayushsharma.stay-awake"
WORK="$(mktemp -d)"
trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf 'ok    %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

mkdir -p "$WORK/bin"
for tool in launchctl sudo; do
  printf '#!/bin/sh\necho "%s $*" >>"$CALLS"\n' "$tool" >"$WORK/bin/$tool"
done
printf '#!/bin/sh\necho " SleepDisabled\t\t0"\n' >"$WORK/bin/pmset"
chmod +x "$WORK/bin/"*

# run_uninstall <case>: a fresh HOME and app folder per case. Prints nothing;
# leaves $HOME_DIR, $PLIST, $APP, $CALLS, $OUT and $STATUS for the checks.
setup() {
  HOME_DIR="$WORK/$1/home"
  APP="$WORK/$1/apps/Stay Awake.app"
  PLIST="$HOME_DIR/Library/LaunchAgents/$LABEL.plist"
  CALLS="$WORK/$1/calls"
  OUT="$WORK/$1/out"
  mkdir -p "$HOME_DIR/Library/LaunchAgents" "$APP/Contents"
  : >"$CALLS"
}
run_uninstall() {
  HOME="$HOME_DIR" APP_DIR="$(dirname "$APP")" CALLS="$CALLS" PATH="$WORK/bin:$PATH" \
    bash "$DIR/install.sh" --uninstall >"$OUT" 2>&1
  # shellcheck disable=SC2034  # read by the checks, through eval
  STATUS=$?
}

setup own
echo own >"$PLIST"
chmod 644 "$PLIST"
run_uninstall
check "own agent: exits 0" '[ "$STATUS" -eq 0 ]'
check "own agent: the plist is removed" '[ ! -e "$PLIST" ]'
check "own agent: the app is removed" '[ ! -e "$APP" ]'
check "own agent: the agent is booted out" 'grep -q "^launchctl bootout" "$CALLS"'

setup linked
echo managed >"$WORK/linked/store.plist"
ln -s "$WORK/linked/store.plist" "$PLIST"
run_uninstall
check "linked agent: exits non-zero" '[ "$STATUS" -ne 0 ]'
check "linked agent: says another tool manages it" 'grep -q "another tool manages" "$OUT"'
check "linked agent: the link stays" '[ -L "$PLIST" ]'
check "linked agent: the app stays" '[ -d "$APP" ]'
check "linked agent: nothing is booted out" '! grep -q "^launchctl" "$CALLS"'

setup readonly
echo managed >"$PLIST"
chmod 444 "$PLIST"
run_uninstall
check "read-only agent: exits non-zero" '[ "$STATUS" -ne 0 ]'
check "read-only agent: the plist stays" '[ -f "$PLIST" ]'
check "read-only agent: the app stays" '[ -d "$APP" ]'
check "read-only agent: nothing is booted out" '! grep -q "^launchctl" "$CALLS"'

setup none
run_uninstall
check "no agent: exits 0" '[ "$STATUS" -eq 0 ]'
check "no agent: the app is removed" '[ ! -e "$APP" ]'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
