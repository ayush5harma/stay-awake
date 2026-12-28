// "Stay awake + cover": the session stays unlocked, so software that clicks,
// types and takes screenshots keeps working, while a person at the Mac sees an
// opaque cover and their keyboard and pointer do nothing.
//
// It is weaker than the lock: the desktop is live behind a window. So there is
// no way out of the cover of its own. A key, a click or any doubt that it still
// covers and blocks goes to the real lock screen, and only a confirmed lock
// takes the cover down. That was chosen (2026-12-28) over a Touch ID panel on
// the cover, whose system dialog would have to show above the cover and take
// typing through the tap.

import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Rules (test/cover.sh)

enum CoverInput { case pass, drop, unlock }

// Hardware events carry source pid 0 (measured 2026-12-28 on macOS 27.4, mouse
// move, button and drag); an event made by a process carries its pid, also
// with the HID system state as its source. Everything from hardware is
// dropped; a key or a button going down is also a person asking to get in.
func coverInput(type: UInt32, sourcePID: Int64) -> CoverInput {
    if sourcePID != 0 { return .pass }
    let down: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
    return down.contains { $0.rawValue == type } ? .unlock : .drop
}

// AgenticScreens' vendor id: the displays agents drive Safari on, which nobody
// looks at (measured 2026-12-28: 0x4153, a real Samsung 0x4c2d). CoreDisplay's
// "virtual" flag is not used: it is private, and a display streamed to a person
// may carry it too. Any display not on this list is covered.
let agentDisplayVendors: Set<UInt32> = [0x4153]

struct CoverDisplay {
    let id: CGDirectDisplayID
    let vendor: UInt32
    let mirrors: CGDirectDisplayID   // 0 when it mirrors nothing
}

// The displays a window is needed on. A mirror set has one window, on the
// display the others mirror, needed if any of the set is one a person sees.
func displaysToCover(_ displays: [CoverDisplay]) -> Set<CGDirectDisplayID> {
    Set(displays.filter { !agentDisplayVendors.contains($0.vendor) }.map { $0.mirrors == 0 ? $0.id : $0.mirrors })
}

func isUncovered(displays: [CGRect], covers: [CGRect]) -> Bool {
    displays.contains { display in !covers.contains { $0.contains(display) } }
}

// Why the cover must not go up. Secure keyboard entry (a password field, or
// Terminal's menu option) hides the keyboard from every event tap, so typing
// would reach the app behind the cover.
func coverRefusal(trusted: Bool, secureInput: Bool) -> String? {
    if !trusted { return "the cover needs Accessibility (System Settings, Privacy & Security)" }
    if secureInput { return "an app has secure keyboard entry on, which the cover cannot block" }
    return nil
}

// Why a cover that is up must give way to the lock screen. Three ticks, so a
// display that is being reconfigured has time to get its window.
func reasonToLock(tapOn: Bool, trusted: Bool, secureInput: Bool, uncoveredTicks: Int, watchRunning: Bool) -> String? {
    if !tapOn { return "the cover stopped blocking input" }
    if let refusal = coverRefusal(trusted: trusted, secureInput: secureInput) { return refusal }
    if uncoveredTicks >= 3 { return "a display could not be covered" }
    if !watchRunning { return "the cover's watcher stopped" }
    return nil
}

// MARK: - The watcher

// A second process of this binary (--cover-watch), so that the app dying, or
// hanging, does not leave an open desktop. Its stdin is a pipe from the app: a
// byte a second while the cover is up, "r" once the cover is down on purpose.
// A closed pipe or `patience` seconds of silence locks the screen. A silent app
// is then killed: its window would still be over the desktop after the unlock,
// and only its death takes that and its tap away.
//
// launchd kills a job's process group when the job ends, which is when this is
// needed: Foundation's Process already gives a child a group of its own
// (measured 2026-12-28 with `launchctl submit`; test/cover.sh checks it).
func runCoverWatch(patience: Int32 = 5, lock: () -> Void) {
    // `pkill StayAwake` must not take both.
    for ignored in [SIGTERM, SIGINT, SIGHUP] { signal(ignored, SIG_IGN) }
    var input = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
    var byte: UInt8 = 0
    var ready: Int32 = 0
    while true {
        ready = poll(&input, 1, patience * 1000)
        if ready < 0 && errno == EINTR { continue }
        guard ready > 0, read(0, &byte, 1) == 1 else { break }
        if byte == UInt8(ascii: "r") { return }
    }
    lock()
    // 1 is launchd: the app has already gone.
    if ready == 0 && getppid() > 1 { kill(getppid(), SIGKILL) }
}

// Returns only once the screen is seen to be locked: nothing else is left to
// protect the desktop. A session that has lost the console needs its password
// to come back, so there is nothing to lock there.
func lockForGood() {
    var tries = 0
    while isOnConsole() && !isScreenLocked() {
        lockScreen()
        sleep(1)
        tries += 1
        if tries == 3 { sleepDisplaysNow() }   // once: again and again would keep the owner out
    }
}

func isOnConsole() -> Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return session?["kCGSSessionOnConsoleKey"] as? Bool ?? true
}

private func sleepDisplaysNow() {
    try? makeProcess("/usr/bin/pmset", ["displaysleepnow"]).run()
}

final class CoverWatch {
    private let process = Process()
    private let pipe = Pipe()
    var isRunning: Bool { process.isRunning }

    init?(executable: String, arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = pipe
        // A write to a watcher that has died must fail, not kill the app.
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard (try? process.run()) != nil else { return nil }
        try? pipe.fileHandleForReading.close()
    }

    func beat() { try? pipe.fileHandleForWriting.write(contentsOf: Data(".".utf8)) }

    func release() {
        try? pipe.fileHandleForWriting.write(contentsOf: Data("r".utf8))
        try? pipe.fileHandleForWriting.close()
    }
}

// MARK: - The windows and the tap

func makeCoverWindow(on screen: NSScreen) -> NSPanel {
    // A non-activating panel that ignores the mouse: it never takes focus, and
    // software's clicks fall through to the window below.
    let window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
    window.level = NSWindow.Level(Int(CGShieldingWindowLevel()))
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    window.ignoresMouseEvents = true
    window.hidesOnDeactivate = false
    window.isReleasedWhenClosed = false
    window.animationBehavior = .none
    window.backgroundColor = .black
    // Both measured 2026-12-28 on macOS 27.4. Fully opaque, the windows below
    // count as occluded and a Safari page stops (0 frames and 4 of 80 timer
    // ticks in 8 s); a hair under 1 it runs as if uncovered. .none keeps the
    // cover out of screencapture and ScreenCaptureKit, so software still sees
    // the desktop; with an opaque cover ScreenCaptureKit returned black.
    window.alphaValue = 0.9999
    window.sharingType = .none

    let text = NSTextField(wrappingLabelWithString:
        "This Mac is being used by software.\nPress any key or click to lock it, then unlock with Touch ID or your password.")
    text.font = .systemFont(ofSize: 17)
    text.textColor = .secondaryLabelColor
    text.alignment = .center
    text.frame = NSRect(x: screen.frame.width / 2 - 320, y: screen.frame.height / 2 - 30, width: 640, height: 60)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView?.addSubview(text)
    return window
}

final class Cover {
    var onPerson: () -> Void = {}
    var onTapLost: () -> Void = {}
    // Downs before this are dropped without asking to get in: the click that
    // turned the cover on can have a second one behind it.
    var armedAt = Date.distantFuture
    private(set) var dropped = 0
    private(set) var passed: [Int64: Int] = [:]   // source pid: events
    private var windows: [NSWindow] = []
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var isTapOn: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    // False, with nothing shown, when the tap cannot be had: a cover that does
    // not block is worse than none.
    func raise() -> Bool {
        let callback: CGEventTapCallBack = { _, type, event, context in
            let cover = Unmanaged<Cover>.fromOpaque(context!).takeUnretainedValue()
            return cover.filter(type, event).map { Unmanaged.passUnretained($0) }
        }
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: ~0, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard isTapOn else { lower(); return false }
        armedAt = Date().addingTimeInterval(1)
        layOut()
        return true
    }

    // nil drops the event. The tap runs on the main thread, so a stalled app
    // gets "disabled by timeout", and what was typed meanwhile went through.
    func filter(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                if type == .tapDisabledByTimeout || !isTapOn { DispatchQueue.main.async { self.onTapLost() } }
            }
            return event
        }
        let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
        switch coverInput(type: type.rawValue, sourcePID: pid) {
        case .pass:
            passed[pid, default: 0] += 1
            return event
        case .drop:
            dropped += 1
        case .unlock:
            dropped += 1
            if Date() >= armedAt { DispatchQueue.main.async { self.onPerson() } }
        }
        return nil
    }

    // The new windows go up before the old ones go, so a change of displays
    // never shows the desktop on one that was already covered.
    func layOut() {
        let needed = neededDisplays()
        let old = windows
        windows = NSScreen.screens.filter { needed.contains(displayID($0)) }.map(makeCoverWindow)
        windows.forEach { $0.orderFrontRegardless() }
        old.forEach { $0.close() }
    }

    // By the window server's account, not this app's: every lit display that
    // needs a window has one of ours over it.
    var isCovering: Bool {
        let lit = neededDisplays().filter { CGDisplayIsActive($0) != 0 }
        let onScreen = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let covers = onScreen.filter {
            $0[kCGWindowOwnerPID as String] as? pid_t == getpid()
                && $0[kCGWindowLayer as String] as? Int == Int(CGShieldingWindowLevel())
        }.compactMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
        return !isUncovered(displays: lit.map(CGDisplayBounds), covers: covers)
    }

    func lower() {
        // Forgotten first, so the tap's own "disabled" message cannot revive it.
        let old = tap
        tap = nil
        if let old { CGEvent.tapEnable(tap: old, enable: false); CFMachPortInvalidate(old) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        windows.forEach { $0.close() }
        windows = []
    }

    // From every online display, so that a mirror set is judged whole.
    private func neededDisplays() -> Set<CGDirectDisplayID> {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(32, &ids, &count)
        return displaysToCover(ids.prefix(Int(count)).map {
            CoverDisplay(id: $0, vendor: CGDisplayVendorNumber($0), mirrors: CGDisplayMirrorsDisplay($0))
        })
    }

    private func displayID(_ screen: NSScreen) -> CGDirectDisplayID {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
    }
}

// MARK: - The guard

// Puts the cover up with its watcher, and takes it down only onto the lock screen.
final class CoverGuard {
    private let cover = Cover()
    private var watch: CoverWatch?
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var lockingTicks: Int?   // counting while a lock has been asked for
    private var uncoveredTicks = 0
    private let report: (String?) -> Void
    var isUp: Bool { timer != nil }

    init(report: @escaping (String?) -> Void) {
        self.report = report
        cover.onPerson = { [weak self] in self?.lockOut(nil) }
        cover.onTapLost = { [weak self] in self?.lockOut("the cover stopped blocking input for a moment") }
        let workspace = NSWorkspace.shared.notificationCenter
        // The lock screen is up, however it got there: the tap must not hold
        // the pointer there.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in if isScreenLocked() { self?.takeDown() } }   // any process can post it
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in if self?.isUp == true { self?.cover.layOut() } }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.lockOut(nil) }
        }
        // Fast user switching. Coming back asks for the password, and the tap
        // must not stay on for whoever has the screen now.
        workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) {
            [weak self] _ in
            self?.lockOut(nil)
            self?.takeDown()
        }
    }

    func raise() {
        // Not from behind another user's screen: the lid moves for them too.
        guard !isUp, isOnConsole(), !isScreenLocked() else { return }
        if let why = coverRefusal(trusted: AXIsProcessTrusted(), secureInput: IsSecureEventInputEnabled()) {
            return lockInstead(why)
        }
        guard let executable = Bundle.main.executablePath,
              let watch = CoverWatch(executable: executable, arguments: ["--cover-watch"]) else {
            return lockInstead("the cover's watcher did not start")
        }
        guard cover.raise() else {
            watch.release()
            return lockInstead("the event tap could not be made")
        }
        self.watch = watch
        // With the lid shut and no display nothing is visible, and App Nap
        // would slow the heartbeat until the watcher gave up.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "screen cover")
        lockingTicks = nil
        uncoveredTicks = 0
        timer = repeatingTimer(every: 1) { [weak self] in self?.tick() }
        report(nil)
    }

    // The one way out. The cover stays until the lock is seen.
    func lockOut(_ why: String?) {
        guard isUp, lockingTicks == nil else { return }
        if let why { report("Locked: \(why)") }
        lockingTicks = 0
        lockScreen()
    }

    private func lockInstead(_ why: String) {
        report("Locked instead of covering: \(why)")
        DispatchQueue.global().async(execute: lockForGood)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [report] in
            if !isScreenLocked() { report("Not covered (\(why)) and the screen did not lock") }
        }
    }

    private func tick() {
        if isScreenLocked() || !isOnConsole() { return takeDown() }
        watch?.beat()
        if let ticks = lockingTicks {
            lockingTicks = ticks + 1
            lockScreen()
            if ticks == 3 {
                sleepDisplaysNow()
                report("The screen did not lock; the cover stays up")
            }
            return
        }
        uncoveredTicks = cover.isCovering ? 0 : uncoveredTicks + 1
        if let why = reasonToLock(tapOn: cover.isTapOn, trusted: AXIsProcessTrusted(),
                                  secureInput: IsSecureEventInputEnabled(),
                                  uncoveredTicks: uncoveredTicks, watchRunning: watch?.isRunning == true) {
            lockOut(why)
        }
    }

    private func takeDown() {
        guard isUp else { return }
        timer?.invalidate()
        timer = nil
        cover.lower()
        watch?.release()
        watch = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}

// MARK: - Demo

// --cover-demo <seconds>: the cover and the tap for a moment, for a person to
// try them. It never locks and always exits, and says what the tap saw.
func runCoverDemo(seconds: Double) -> Never {
    let seconds = min(max(seconds, 1), 30)
    // Off the main thread, so a stuck demo cannot keep the input. Counted from
    // before the cover is up: with one second to spare a slow first launch ended
    // here instead of below (2026-12-28).
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds + 4) { exit(1) }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let cover = Cover()
    func finish(_ how: String) -> Never {
        let software = cover.passed.sorted { $0.key < $1.key }.map { "pid \($0.key): \($0.value)" }
        print("\(how); hardware events dropped: \(cover.dropped); software events passed: \(software.joined(separator: ", "))")
        cover.lower()
        exit(0)
    }
    cover.onPerson = { finish("ended by a key or click") }
    cover.onTapLost = { finish("the tap was disabled") }
    if let why = coverRefusal(trusted: AXIsProcessTrusted(), secureInput: IsSecureEventInputEnabled()) {
        print("not covering: \(why)")
        exit(1)
    }
    guard cover.raise() else {
        print("not covering: the event tap could not be made")
        exit(1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { finish("time up") }
    app.run()
    exit(0)
}
