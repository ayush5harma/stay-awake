# Stay Awake

```text
                   ( ( (
                    ) ) )
                 .--------.
                /          \____
               |  stay      ____)
               |  awake!   |
               |           |
                \         /
                 '-------'
                ===========
           deliberate awake time
```

<p align="center"><img src="docs/images/menu.png" width="600" alt="A clearly labelled sample menu-content preview showing that sleep is disabled and caffeinate is running."></p>

Stay Awake is a small macOS menu-bar app that keeps a Mac awake and unlocked during long-running local work, including with the lid closed. Click the cup to turn it on; click it again to restore normal sleep and lock behaviour. Right-click, Control-click, or Option-click it for a menu with the current state, the last error, and Quit.

It supports macOS 13 and later and has no network access, analytics, or bundled dependencies.

```mermaid
flowchart LR
  Cup[Menu-bar cup] --> App[Stay Awake]
  App --> PMSet[pmset SleepDisabled]
  App --> Caffeinate[caffeinate bound to app PID]
  App --> Activity[IOKit user-activity assertion]
```

## Install

You need the Xcode Command Line Tools (`xcode-select --install`). Then:

```sh
git clone https://github.com/ayush5harma/stay-awake.git
cd stay-awake
bash install.sh
```

The installer builds `/Applications/Stay Awake.app` and loads a per-user LaunchAgent (`com.ayushsharma.stay-awake`) that starts the app at login and restarts it whenever it exits, including after Quit. It does not change power settings.

### Optional: toggle without a password

Changing `pmset` needs root, so by default macOS asks for an administrator password on every click. To skip that, run `sudo visudo -f /etc/sudoers.d/stay-awake` and add this line, with `<username>` replaced by your short username (`id -un`):

```text
<username> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0
```

sudo matches the arguments verbatim, so only those two commands are allowed. The rule applies to your user, not to this app: any process running as you can then disable or re-enable sleep without a password. [`sudoers/stay-awake.example`](sudoers/stay-awake.example) has the same rule with notes. `sudo rm /etc/sudoers.d/stay-awake` removes it.

### Uninstall

```sh
bash install.sh --uninstall
```

This clears `SleepDisabled` if it is set (asking for your password if there is no rule), then removes the LaunchAgent and the app. If another tool manages the LaunchAgent (its plist is a link or read-only), the script says so and changes nothing. Pass the same `APP_DIR` if you set one at install. The sudoers file and `~/Library/Logs/stay-awake.log` stay.

## What turning it on does

1. `pmset -a disablesleep 1` prevents clamshell sleep. It is a system-wide setting that stays after the app stops.
2. `caffeinate -dims -w <app-pid>` prevents idle, display, and disk sleep, and system sleep on AC power, while the app runs.
3. An IOKit user-activity assertion, refreshed every minute, keeps the idle lock from starting (not in **Stay awake + lock**).

The app reads `pmset -g` every 30 seconds, after every click, and on wake, and shows that value. To turn the setting off, click the cup, uninstall, or run `sudo pmset -a disablesleep 0`.

**Quit turns it off too.** Without the sudoers rule it asks for your password first; if you cancel, the app still quits and the setting stays on.

In the plain mode the session stays unlocked. In every mode a closed laptop keeps running, using power and producing heat.

## Stay awake, but locked

Right-click the cup and choose **Stay awake + lock**. The screen locks at once and the Mac keeps running, lid open or closed. After you unlock, closing or opening the lid locks it again, so whoever opens it meets the lock screen. Your choice is remembered: a left click on the cup turns it off, and on again with a lock.

- Terminal sessions, builds and downloads carry on, and SSH still works, so you can use a remote client while the Mac is locked.
- Anything that needs the visible desktop (screen recording, automation that clicks) waits until you unlock.
- With an external display, closing the lid locks once and you unlock with your keyboard, Touch ID or Apple Watch.
- The idle lock follows System Settings in this mode. If yours is set to Never, only the lid and a lost monitor lock the Mac.
- With the lid closed, unplugging or switching off the last monitor locks too, after two seconds.

macOS has no public way to lock the screen, so this uses the private call behind Apple menu > Lock Screen. If the screen does not lock, the menu says so.

## Stay awake, behind a cover

Under a real lock, software that clicks, types, takes screenshots or drives windows stops working. **Stay awake + cover** keeps the session unlocked for it, while a person at the Mac sees a black cover and their keyboard and pointer do nothing.

**It is weaker than the lock mode.** The desktop is unlocked behind the cover. Use **Stay awake + lock** whenever nothing needs the screen.

- The cover goes up when you choose the mode, click the cup on in it, or move the lid.
- With the lid closed, losing the last monitor locks the screen for real, after two seconds.
- Any key or click locks the screen for real; unlock with Touch ID or your password. A bumped keyboard does this too, and software then waits for you.
- It also locks the screen if it cannot be sure it still covers and blocks: the app or its watcher dies or hangs, a display cannot be covered, the input block is lost, an app turns on secure keyboard entry (a focused password field can), the Mac sleeps or wakes, the user is switched, or the mode or the app is turned off from behind the cover.
- It needs Accessibility (System Settings > Privacy & Security). Without it the mode does not start. The build is ad-hoc signed, so expect to grant it again after a rebuild.
- Screenshots and screen sharing see the desktop, not the cover. Agents' virtual displays are not covered.

What it cannot stop, or has not been checked against, is listed in [docs/REFERENCE.md](docs/REFERENCE.md#what-the-cover-does-not-stop). To try it for five seconds, after which it always goes away and never locks, run this from a terminal that has Accessibility:

```sh
scratch=$(mktemp -d)
APP_DIR="$scratch" bash build.sh --force
"$scratch/Stay Awake.app/Contents/MacOS/StayAwake" --cover-demo 5
```

It prints how many hardware events it dropped and which processes' events it let through.

## Build from source

Build into a scratch directory without installing or launching the app:

```sh
scratch=$(mktemp -d)
APP_DIR="$scratch" bash build.sh --force
```

`build.sh` uses `swiftc` directly and ad-hoc signs the result. Only a build into `/Applications` restarts an installed copy. To regenerate the preview image, see [docs/images/README.md](docs/images/README.md).

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) for local checks, scope, and security reporting; the [code of conduct](CODE_OF_CONDUCT.md) applies. [docs/REFERENCE.md](docs/REFERENCE.md) has implementation notes and troubleshooting, and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) the component map.

## Licence

[MIT](LICENSE).
