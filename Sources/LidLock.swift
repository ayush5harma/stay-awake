// The lock half of "Stay awake + lock": lock the screen when the lid moves.
//
// `disablesleep` keeps the Mac running with the lid shut, and so also removes
// the lock that came with going to sleep: whoever opens the lid gets the
// desktop. This puts the lock back without the sleep.

import AppKit
import IOKit

enum StayAwakeMode: Int, CaseIterable {
    case awake = 0
    case awakeAndLock = 1

    private static let defaultsKey = "mode"

    // An unset or unknown value is 0, the mode this app always had.
    static var saved: StayAwakeMode {
        StayAwakeMode(rawValue: UserDefaults.standard.integer(forKey: defaultsKey)) ?? .awake
    }

    func save() { UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey) }

    var title: String { self == .awake ? "Stay awake" : "Stay awake + lock" }

    var explanation: String {
        self == .awake
            ? "The screen stays unlocked, also when the lid is closed and opened again."
            : "Work keeps running, and closing or opening the lid locks the screen."
    }

    var lockText: String { self == .awake ? "lock held off" : "lid locks the screen" }

    // Without -d in lock mode: a display held on would show the lock screen
    // for hours.
    var caffeinateFlags: String { self == .awake ? "-dims" : "-ims" }
}

// Lock on both movements. Closing covers walking away. Opening covers the lid
// closed at a desk and unlocked again there from an external keyboard, where
// the laptop would otherwise open onto a live desktop. An unknown reading
// (nil: a Mac with no lid) is never a movement.
func lidMovementLocks(from previous: Bool?, to current: Bool?) -> Bool {
    guard let previous, let current else { return false }
    return previous != current
}

final class LidLock {
    var isArmed = false
    private var lastClosed = readLidClosed()
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private let report: (String?) -> Void

    init(report: @escaping (String?) -> Void) { self.report = report }

    // IOPMrootDomain announces every lid movement. The message number is not
    // looked at: the state is read again on each message, which costs one
    // registry lookup and cannot disagree with the 30 s backstop in poll().
    func start() {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        defer { IOObjectRelease(root) }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, _, _ in
            guard let context else { return }
            Unmanaged<LidLock>.fromOpaque(context).takeUnretainedValue().check()
        }, Unmanaged.passUnretained(self).toOpaque(), &notifier)
    }

    // Follows the lid while disarmed too, so arming never acts on an old
    // movement.
    func check() {
        let closed = readLidClosed()
        let moved = lidMovementLocks(from: lastClosed, to: closed)
        lastClosed = closed
        if moved && isArmed { lock() }
    }

    private func lock() {
        guard !isScreenLocked() else { return }
        lockScreen()
        // Checked by effect: neither way of locking reports a refusal.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [report] in
            report(isScreenLocked() ? nil : "The lid moved but the screen did not lock")
        }
    }
}

// nil on a Mac without a lid.
func readLidClosed() -> Bool? {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else { return nil }
    defer { IOObjectRelease(root) }
    return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
        .takeRetainedValue() as? Bool
}

func isScreenLocked() -> Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
}

// macOS has no public call that locks the screen. This is the one behind the
// Apple menu's Lock Screen; it is private, so a macOS that drops it falls back
// to putting the display to sleep, which locks when System Settings asks for
// the password immediately.
func lockScreen() {
    let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
    if let framework = dlopen(path, RTLD_LAZY), let symbol = dlsym(framework, "SACLockScreenImmediate") {
        typealias LockScreen = @convention(c) () -> Int32
        _ = unsafeBitCast(symbol, to: LockScreen.self)()
    } else {
        try? makeProcess("/usr/bin/pmset", ["displaysleepnow"]).run()
    }
}
