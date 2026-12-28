#!/usr/bin/env bash
# The rules of Sources/Cover.swift and its watcher, compiled without the app
# around them. Never covers, taps or locks: the watcher's lock is replaced by
# writing a file, and no window is put on screen.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat >"$work/main.swift" <<'SWIFT'
import AppKit
func makeProcess(_: String, _: [String]) -> Process { fatalError("the test must not lock") }
@discardableResult
func repeatingTimer(every _: TimeInterval, _: @escaping () -> Void) -> Timer { fatalError("no guard in the test") }

// Two roles for the shell below: the watcher, and an app that starts one.
let args = CommandLine.arguments
if args.count > 2, args[1] == "watch" {
    runCoverWatch(patience: 1) { FileManager.default.createFile(atPath: args[2], contents: nil) }
    exit(0)
}
if args.count > 3, args[1] == "app" {
    let watch = CoverWatch(executable: args[0], arguments: ["watch", args[3]])!
    switch args[2] {
    case "dies": usleep(300_000)
    case "releases": usleep(300_000); watch.release()
    case "hangs": sleep(30)
    case "beats": for _ in 1...6 { watch.beat(); usleep(400_000) }; watch.release()
    case "leaves a child":   // a child that outlives it must not hold the pipe
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["6"]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try! child.run()
        usleep(300_000)
    default: exit(2)
    }
    exit(0)
}

var failures = 0
func check(_ name: String, _ ok: Bool) {
    print(ok ? "ok    \(name)" : "FAIL  \(name)")
    if !ok { failures += 1 }
}
func input(_ type: CGEventType, _ pid: Int64) -> CoverInput { coverInput(type: type.rawValue, sourcePID: pid) }

check("a hardware key asks to get in", input(.keyDown, 0) == .unlock)
check("a hardware click asks to get in", input(.leftMouseDown, 0) == .unlock && input(.rightMouseDown, 0) == .unlock)
check("a hardware move is dropped", input(.mouseMoved, 0) == .drop)
check("a hardware modifier or release is dropped", input(.flagsChanged, 0) == .drop && input(.keyUp, 0) == .drop)
check("media keys and gestures are dropped", coverInput(type: 14, sourcePID: 0) == .drop && coverInput(type: 29, sourcePID: 0) == .drop)
check("software's keys and clicks pass", input(.keyDown, 500) == .pass && input(.leftMouseDown, 500) == .pass)

// The tap's own handler on real events. Nothing is posted.
let cover = Cover()
var asked = 0
cover.onPerson = { asked += 1 }
let key = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 0, keyDown: true)!
check("a process's event carries its pid", key.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()))
check("and passes", cover.filter(.keyDown, key) != nil)
key.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
cover.armedAt = Date()
check("the same event from pid 0 is dropped", cover.filter(.keyDown, key) == nil)
cover.armedAt = .distantFuture
check("also before the cover is armed", cover.filter(.keyDown, key) == nil)
RunLoop.main.run(until: Date().addingTimeInterval(0.2))
check("but only an armed cover asks to get in", asked == 1)
check("counted", cover.dropped == 2 && cover.passed == [Int64(getpid()): 1])

func display(_ id: CGDirectDisplayID, _ vendor: UInt32, mirrors: CGDirectDisplayID = 0) -> CoverDisplay {
    CoverDisplay(id: id, vendor: vendor, mirrors: mirrors)
}
check("a real display is covered", displaysToCover([display(1, 0x4c2d)]) == [1])
check("an agent's virtual display is not", displaysToCover([display(1, 0x4c2d), display(2, 0x4153)]) == [1])
check("an unknown vendor is covered", displaysToCover([display(3, 0)]) == [3])
check("a mirror set has one window", displaysToCover([display(1, 0x610), display(2, 0x4c2d, mirrors: 1)]) == [1])
check("a real display mirroring a virtual one is covered", displaysToCover([display(1, 0x4153), display(2, 0x4c2d, mirrors: 1)]) == [1])

let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
let second = CGRect(x: 2560, y: 0, width: 1920, height: 1080)
check("a window over each display covers", !isUncovered(displays: [screen, second], covers: [second, screen]))
check("a new display without one does not", isUncovered(displays: [screen, second], covers: [screen]))
check("a window too small does not", isUncovered(displays: [screen], covers: [second]))
check("no display needs no window", !isUncovered(displays: [], covers: []))

check("no Accessibility, no cover", coverRefusal(trusted: false, secureInput: false) != nil)
check("secure keyboard entry, no cover", coverRefusal(trusted: true, secureInput: true) != nil)
check("otherwise it goes up", coverRefusal(trusted: true, secureInput: false) == nil)
func reason(tap: Bool = true, trusted: Bool = true, secure: Bool = false, uncovered: Int = 0, watch: Bool = true) -> String? {
    reasonToLock(tapOn: tap, trusted: trusted, secureInput: secure, uncoveredTicks: uncovered, watchRunning: watch)
}
check("a sound cover stays", reason() == nil && reason(uncovered: 2) == nil)
check("a lost tap locks", reason(tap: false) != nil)
check("a withdrawn grant locks", reason(trusted: false) != nil)
check("secure keyboard entry locks", reason(secure: true) != nil)
check("a display left uncovered locks", reason(uncovered: 3) != nil)
check("a lost watcher locks", reason(watch: false) != nil)

if let real = NSScreen.screens.first {
    let window = makeCoverWindow(on: real)   // never ordered front
    check("software's clicks fall through the window", window.ignoresMouseEvents)
    check("left out of screen captures", window.sharingType == .none)
    check("a hair under opaque", window.alphaValue < 1 && window.alphaValue > 0.999)
    check("at the shielding level, on every Space", window.level.rawValue == Int(CGShieldingWindowLevel())
          && window.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
}

check("the cover keeps the display on", StayAwakeMode.awakeAndCover.caffeinateFlags.contains("d"))
check("its mode is stored as 2", StayAwakeMode(rawValue: 2) == .awakeAndCover)
check("says it locks when the last monitor goes", StayAwakeMode.awakeAndCover.explanation.contains("last monitor"))
check("and says it is weaker than lock", StayAwakeMode.awakeAndCover.explanation.contains("Weaker than lock"))
exit(failures == 0 ? 0 : 1)
SWIFT
swiftc -o "$work/cover" "$work/main.swift" Sources/Cover.swift Sources/LidLock.swift
"$work/cover"

# The watcher, across real processes and pipes.
fail=0
watched() {   # watched <name> <what the app does> <locks|stays> <seconds to wait>
  local marker="$work/marker-$2" got=stays
  "$work/cover" app "$2" "$marker" >/dev/null 2>&1 &
  local app=$!
  disown "$app"   # or bash reports the kills below
  sleep "$4"
  [ -e "$marker" ] && got=locks
  if [ "$2" = hangs ]; then
    if kill -0 "$app" 2>/dev/null; then echo "FAIL  and the hung app is killed"; fail=1; else echo "ok    and the hung app is killed"; fi
  fi
  kill -9 "$app" 2>/dev/null || true
  if [ "$got" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi
}
watched "the app dying locks" "dies" locks 2
watched "a released watcher does not" "releases" stays 2
watched "a beating app does not, past the patience" "beats" stays 4
watched "a hung app locks" "hangs" locks 4
watched "a child that outlives the app does not hold the watcher off" "leaves a child" locks 3

"$work/cover" app beats "$work/marker-killed" &
app=$!
disown "$app"
sleep 0.3
watcher="$(pgrep -P "$app" -f "marker-killed")"
kill -TERM "$watcher"
sleep 0.3
if kill -0 "$watcher" 2>/dev/null; then echo "ok    the watcher ignores SIGTERM"; else echo "FAIL  the watcher ignores SIGTERM"; fail=1; fi
if [ "$(ps -o pgid= -p "$watcher" | tr -d ' ')" = "$watcher" ]; then
  echo "ok    the watcher has a process group of its own"
else
  echo "FAIL  the watcher has a process group of its own"; fail=1
fi
kill -9 "$app"
sleep 0.5
if [ -e "$work/marker-killed" ]; then echo "ok    a killed app locks at once"; else echo "FAIL  a killed app locks at once"; fail=1; fi
exit "$fail"
