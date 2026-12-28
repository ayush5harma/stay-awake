# Architecture

Stay Awake is an AppKit menu-bar app with one authoritative state: the
system's `pmset SleepDisabled` value. Its menu state follows that value instead
of an in-memory toggle, so a restart or terminal change is reflected on the
next poll.

```mermaid
flowchart LR
  Menu[Status-bar cup and menu] --> Delegate[AppDelegate]
  Delegate <--> PMSet[pmset SleepDisabled]
  Delegate --> Caf[caffeinate -dims -w app PID]
  Delegate --> IOKit[User activity assertion every minute]
  Install[install.sh] --> Agent[Per-user LaunchAgent]
  Agent --> Delegate
```

## Power and authorization boundaries

`pmset -a disablesleep` is a persistent system-wide setting and requires
administrator authorization. The app first tries the optional narrowly scoped
sudo rule, then uses the standard macOS administrator dialog. The rule allows
only the on and off `pmset` invocations documented in `sudoers/`.

`caffeinate` is tied to the app process, so it exits with that process. The
IOKit assertion keeps idle locking from occurring while the app is deliberately
on; in **Stay awake + lock** it is not used, and the lid locks the screen through
the private `SACLockScreenImmediate` call. A menu quit turns sleep back on only when the sudo rule allows it, because
it never shows the administrator dialog. A KeepAlive relaunch preserves the
system setting and reattaches the process-bound mechanisms.

**Stay awake + cover** keeps the session unlocked and puts a window and an
event tap (Accessibility) in front of the person. It fails closed: a second
process of the binary locks the screen if the app dies or hangs, and the cover
comes down only onto a confirmed lock. It is not a security boundary against
software, which keeps full use of the session.

## File map

| Path | Responsibility |
| --- | --- |
| `Sources/main.swift` | status item, menu, power state, and safe preview fixture |
| `Sources/LidLock.swift` | the three modes, locking the screen, and acting when the lid moves |
| `Sources/Cover.swift` | the cover, its input block, its watcher and the demo |
| `Sources/icon.swift` | generated app icon artwork |
| `build.sh` | direct Swift build and ad-hoc signing |
| `install.sh` | app installation and per-user LaunchAgent lifecycle |
| `launchd/` | LaunchAgent template |
| `sudoers/` | optional two-command authorization rule |

The preview fixture exits before `NSApplication` starts and does not read or
change power settings. Operational detail remains in [REFERENCE.md](REFERENCE.md).
