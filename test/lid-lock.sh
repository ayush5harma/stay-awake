#!/usr/bin/env bash
# The rules of Sources/LidLock.swift, compiled without the app around them.
# Never locks the screen: only the decision and the mode's text are called.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat >"$work/main.swift" <<'SWIFT'
import Foundation
func makeProcess(_: String, _: [String]) -> Process { fatalError("the test must not lock") }
var failures = 0
func check(_ name: String, _ ok: Bool) {
    print(ok ? "ok    \(name)" : "FAIL  \(name)")
    if !ok { failures += 1 }
}
check("closing locks", lidMovementLocks(from: false, to: true))
check("opening locks", lidMovementLocks(from: true, to: false))
check("a lid that stays closed does not", !lidMovementLocks(from: true, to: true))
check("a lid that stays open does not", !lidMovementLocks(from: false, to: false))
check("a Mac without a lid does not", !lidMovementLocks(from: nil, to: nil))
check("a first reading is not a movement", !lidMovementLocks(from: nil, to: true))
check("a lost reading is not a movement", !lidMovementLocks(from: true, to: nil))
check("an unknown stored mode is refused", StayAwakeMode(rawValue: 7) == nil)
check("the default is the old mode", StayAwakeMode(rawValue: 0) == .awake)
check("lock mode lets the display sleep", !StayAwakeMode.awakeAndLock.caffeinateFlags.contains("d"))
exit(failures == 0 ? 0 : 1)
SWIFT
swiftc -o "$work/lid-lock" "$work/main.swift" Sources/LidLock.swift
"$work/lid-lock"
