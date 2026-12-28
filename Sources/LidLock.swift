// The modes, and the lid: what "Stay awake + lock" and "+ cover" act on, when
// the lid moves or the last monitor goes while it is closed.
//
// `disablesleep` keeps the Mac running with the lid shut, and so also removes
// the lock that came with going to sleep: whoever opens the lid gets the
// desktop. This puts the lock back without the sleep.

import AppKit
import IOKit

enum StayAwakeMode: Int, CaseIterable {
    case awake = 0
    case awakeAndLock = 1
    case awakeAndCover = 2   // Cover.swift

    private static let defaultsKey = "mode"

    // An unset or unknown value is 0, the mode this app always had.
    static var saved: StayAwakeMode {
        StayAwakeMode(rawValue: UserDefaults.standard.integer(forKey: defaultsKey)) ?? .awake
    }

    func save() { UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey) }

    var title: String {
        switch self {
        case .awake: return "Stay awake"
        case .awakeAndLock: return "Stay awake + lock"
        case .awakeAndCover: return "Stay awake + cover"
        }
    }

    var explanation: String {
        switch self {
        case .awake: return "The screen stays unlocked, also when the lid is closed and opened again."
        case .awakeAndLock:
            return "Locks the screen now, whenever the lid closes or opens, and when the last monitor goes "
                + "while the lid is closed. Work keeps running."
        case .awakeAndCover:
            return "Covers the screens and blocks your keyboard and pointer, now and whenever the lid moves, and "
                + "locks for real when the last monitor goes while the lid is closed. "
                + "Weaker than lock: the session stays unlocked, so software can still use it."
        }
    }

    var lockText: String {
        switch self {
        case .awake: return "lock held off"
        case .awakeAndLock: return "lid locks the screen"
        case .awakeAndCover: return "lid covers, no lock"
        }
    }

    // Without -d in lock mode: a display held on would show the lock screen
    // for hours. The cover needs the display, or screenshots go black.
    var caffeinateFlags: String { self == .awakeAndLock ? "-ims" : "-dims" }
}

// Act on both movements. Closing covers walking away. Opening covers the lid
// closed at a desk and unlocked again there from an external keyboard, where
// the laptop would otherwise open onto a live desktop. An unknown reading
// (nil: a Mac with no lid) is never a movement.
func lidMovementLocks(from previous: Bool?, to current: Bool?) -> Bool {
    guard let previous, let current else { return false }
    return previous != current
}

// With the lid already closed nothing moves when the monitor is unplugged or
// switched off, and whoever connects a screen next would get the desktop. An
// unknown past counts as "had one": the app may have been restarted meanwhile.
// Only the loss locks, not the lack, so an owner who unlocks over Screen
// Sharing with no monitor attached is not locked out again.
func monitorLossLocks(hadMonitor: Bool?, hasMonitor: Bool, lidClosed: Bool?) -> Bool {
    lidClosed == true && !hasMonitor && hadMonitor != false
}

// A screen a person can look at, other than the laptop's own. macOS puts up a
// stand-in when the last one goes ("unkn"), and Agentic Screens ("AS") makes
// displays that nobody sees.
func isMonitor(vendor: UInt32, builtIn: Bool) -> Bool {
    !builtIn && ![0, 0x756E_6B6E, 0x4153].contains(vendor)
}

final class LidLock {
    // What the mode does on a movement; nil while off or in the plain mode.
    var onMove: (() -> Void)?
    private var lastClosed = readLidClosed()
    private var hadMonitor: Bool?
    private var pendingLoss = false
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private let report: (String?) -> Void

    init(report: @escaping (String?) -> Void) { self.report = report }

    // IOPMrootDomain announces every lid movement. The message number is not
    // looked at: the state is read again on each message, which costs one
    // registry lookup and cannot disagree with the 30 s backstop in poll().
    func start() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.check() }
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
        if moved { onMove?() }
        checkMonitor()
    }

    // A monitor drops off for a moment when it wakes or a KVM switches, so a
    // loss counts only if it is still true two seconds later. It locks for
    // real in the cover mode too: there is no screen left to cover, and the
    // next one connected would show the desktop before its window was up.
    private func checkMonitor() {
        guard !pendingLoss else { return }
        let has = hasMonitor()
        guard monitorLossLocks(hadMonitor: hadMonitor, hasMonitor: has, lidClosed: readLidClosed()) else {
            hadMonitor = has
            return
        }
        pendingLoss = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            pendingLoss = false
            let has = hasMonitor()
            let lost = monitorLossLocks(hadMonitor: hadMonitor, hasMonitor: has, lidClosed: readLidClosed())
            hadMonitor = has
            if lost && onMove != nil { lock() }
        }
    }

    func lock() {
        guard !isScreenLocked() else { return }
        lockScreen()
        // Checked by effect: neither way of locking reports a refusal.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [report] in
            report(isScreenLocked() ? nil : "The screen did not lock")
        }
    }
}

func hasMonitor() -> Bool {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    CGGetOnlineDisplayList(32, &ids, &count)
    return ids.prefix(Int(count)).contains {
        isMonitor(vendor: CGDisplayVendorNumber($0), builtIn: CGDisplayIsBuiltin($0) != 0)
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
