<p align="center">
  <img src="assets/logo.png" width="128" alt="Uptime logo" />
</p>

<h1 align="center">Uptime</h1>

<p align="center">
  <b>A simple, no-nonsense sit/stand timer for your standing desk.</b><br/>
  Free, open source, no account, no ads, no tracking.
</p>

<p align="center">
  <a href="https://github.com/ROODAY/Uptime/releases/latest"><img src="https://img.shields.io/github/v/release/ROODAY/Uptime?include_prereleases&label=release" alt="Latest release" /></a>
  <a href="https://github.com/ROODAY/Uptime/releases"><img src="https://img.shields.io/github/downloads/ROODAY/Uptime/total" alt="Downloads" /></a>
  <a href="https://github.com/ROODAY/Uptime/actions/workflows/ci.yml"><img src="https://github.com/ROODAY/Uptime/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <img src="https://img.shields.io/badge/platforms-Android%20%7C%20Windows%20%7C%20Linux-blue" alt="Platforms" />
  <img src="https://img.shields.io/badge/built%20with-Flutter-02569B?logo=flutter" alt="Built with Flutter" />
  <a href="LICENSE"><img src="https://img.shields.io/github/license/ROODAY/Uptime" alt="MIT License" /></a>
</p>

<p align="center">
  <a href="https://rooday.com/Uptime">Website</a> ·
  <a href="#download">Download</a> ·
  <a href="#features">Features</a> ·
  <a href="#what-works-where">What works where</a> ·
  <a href="#building-from-source">Build</a> ·
  <a href="#contributing">Contributing</a> ·
  <a href="https://github.com/ROODAY/Uptime/issues">Report a bug</a>
</p>

---

> [!WARNING]
> Uptime is in **alpha**. Expect rough edges.
> Bug reports and feedback are very welcome.

## About

You bought a standing desk. You then sat at it for six months straight.

Uptime fixes that. Set how long you want to sit and stand (and, if you like, take a walk), press **Start**, and Uptime reminds you when it's time to switch, even when the app is in the background or your screen is off.

## Features

- ⏱️ **Sit / Stand cycles.** Set your own durations for each phase.
- 🚶 **Optional walk phase.** Add a walk break every *N* cycles.
- 🔔 **Reliable reminders.** Notifications when a phase is about to end and when it's over. On Android they are scheduled with exact alarms so they fire on time.
- ✋ **Confirm and nudges.** By default the timer waits in the phase, counting over, until you say you've switched, and reminds you every few minutes (5 by default) until you do. Turn off *Confirm each switch* in the setup screen to switch automatically instead. Not on macOS or iOS, which always switch automatically.
- 😴 **Answer from the notification.** Switch, Skip or Pause when a phase is over, or Delay the phase by 5 or 10 minutes from the warning. On Android this works without opening the app.
- 🏠 **Home screen widget (Android).** See the time left and Start, Switch, Skip, Pause or Resume from the home screen, without opening the app.
- 📥 **System tray (Windows, Linux).** Turn on *Close to system tray* in Settings and Uptime keeps running, and reminding you, after you close the window.
- ⏭️ **Full control mid-session.** Add time, switch now, pause, or stop at any point.
- 💡 **Keep screen on.** Optional, for a desk-side timer display.
- 🌗 **Light, dark, or system theme.**
- 🔒 **Private by design.** No accounts, no analytics, no network access. Everything stays on your device.

## What works where

| | Android | Windows | Linux | macOS | iOS |
| --- | --- | --- | --- | --- | --- |
| Sit / stand / walk timer | Yes | Yes | Yes | Yes | Yes |
| Warning and switch reminders | Yes | Yes | Yes | Yes | Yes |
| Confirm each switch | Yes | Yes | Yes | No | No |
| Nudges until you answer | Yes | Yes | Yes | No | No |
| Switch / Skip / Pause buttons on the alert | Yes | Yes | Yes | No | No |
| Delay 5 / Delay 10 buttons on the warning | Yes | Yes | Yes | Yes | Yes, opens the app |
| Reminders with the app closed | Yes | No | No | No | Limited |
| Timer resumes after closing the app | Yes | Yes | Yes | No | Limited |
| Restored after a restart | Yes | Reopen the app | Reopen the app | No | Untested |
| System tray | n/a | Yes | Yes | No | n/a |
| Home screen widget | Yes | n/a | n/a | n/a | No |

- **Windows and Linux** deliver reminders from the running app. Closing the window quits it, unless *Close to system tray* is on (it is off by default). Closed, nothing arrives, but reopening shows the timer at the right point.
- **Android** answers the alert's buttons in the background, without opening the app.
- **iOS** hands the system about 16 phases of reminders ahead of time and tops them up when the app is open. If they have all passed by the time you open the app, the timer is dropped. The Delay buttons open the app.
- **macOS** reminders come from the running app. It doesn't resume after quitting, and after sleep it moves on only one phase.
- **Untested** means it may work, but hasn't been tried on a device yet.
- **Buttons in the app:** Switch now, Pause, Add time and Stop work on every platform. Skip, and Switch as an answer to a finished phase, only appear when confirming is on, so not on macOS or iOS.

## Screenshots

<p align="center">
  <img src="store/play/screenshots/1-setup.png" width="200" alt="Setting sit and stand durations, and how to be reminded" />
  <img src="store/play/screenshots/2-walk-phase.png" width="200" alt="Optional walk phase" />
  <img src="store/play/screenshots/3-running.png" width="200" alt="Timer running" />
  <img src="store/play/screenshots/4-dark-mode.png" width="200" alt="Dark mode" />
</p>

## Download

| Platform | Status | Get it |
| --- | --- | --- |
| **Android** | ✅ Alpha | [APK from GitHub Releases](https://github.com/ROODAY/Uptime/releases/latest) · Google Play (coming soon) |
| **Windows** | ✅ Alpha | [Portable ZIP from GitHub Releases](https://github.com/ROODAY/Uptime/releases/latest) |
| **iOS** | 🚧 In progress | n/a |
| **macOS** | 🚧 In progress | n/a |
| **Linux** | ✅ Alpha | [x64 tarball from GitHub Releases](https://github.com/ROODAY/Uptime/releases/latest) |

**Android:** download `uptime-<version>.apk` and open it to install. You may need to allow installs from your browser or file manager. The APK is built for 64-bit ARM devices (nearly every phone from the last several years).

**Windows:** download `uptime-windows-<version>.zip`, extract it anywhere, and run `uptime.exe`. No installer needed. Windows SmartScreen may warn about an unrecognized app; choose **More info → Run anyway**.

**Linux:** download `uptime-linux-x64-<version>.tar.gz`, extract it into a folder (`mkdir uptime && tar -xzf uptime-linux-x64-*.tar.gz -C uptime`), and run `./uptime`. Needs GTK 3, `libayatana-appindicator3` (for the tray icon), and a desktop with a notification service (GNOME, KDE, and most others). On stock GNOME the tray icon needs the [AppIndicator extension](https://extensions.gnome.org/extension/615/appindicator-support/). Built on Ubuntu 22.04, so it needs glibc 2.35 or newer.

### Permissions (Android)

| Permission | Why |
| --- | --- |
| Notifications | To tell you when to switch phases. |
| Alarms & reminders (exact alarms) | So reminders fire on time instead of being batched by the system. Uptime explains this once and doesn't ask again. Without it the timer still works, but reminders may be late. Settings shows whether it is on. |
| Run at startup | To set reminders again after the phone restarts. |
| Vibrate | Vibration on reminders. |

Uptime does not request internet access.

## Building from source

Uptime is a single [Flutter](https://flutter.dev) app.

**Prerequisites**
- Flutter SDK (Dart `^3.7.2`)
- For Android: Android SDK + JDK 17
- For Windows: Visual Studio with the "Desktop development with C++" workload
- For Linux: `clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libstdc++-12-dev libayatana-appindicator3-dev` (Debian/Ubuntu package names)

```sh
git clone https://github.com/ROODAY/Uptime.git
cd Uptime
flutter pub get

# Run on a connected device / desktop
flutter run                 # pick a device
flutter run -d windows      # Windows desktop
flutter run -d linux        # Linux desktop

# Release builds
flutter build apk --release --target-platform android-arm64
flutter build windows --release
flutter build linux --release
```

Release builds for Android are signed using `android/key.properties`, which is not committed. Without it, use `flutter run` or a debug build. Debug builds are a separate app, "Uptime Debug", so they install beside the real one.

Releases are built and published by GitHub Actions when a version tag is pushed. For versioning, releases, Windows code signing, and troubleshooting, see **[docs/BUILDING.md](docs/BUILDING.md)**.

## Project structure

```
lib/main.dart           # App startup and screens
lib/timer/              # Timer rules, saved settings and session, alert planning
lib/reminders.dart      # Delivers reminders on Windows and Linux
lib/android_timer.dart  # Android saved timer, alert buttons and background start
lib/exact_alarm.dart    # Android's exact alarm permission: explained once, then in Settings
lib/home_widget.dart    # Adding the Android home screen widget from Settings
lib/guide.dart          # First-launch guide and the help screen
lib/rating.dart         # Rating on Google Play, only in the Play build
android/.../kotlin/     # Android alarms, alerts and widget (follow the saved plans, no timer rules)
lib/apple_*.dart        # Connects the timer to macOS and iOS reminders
lib/macos_*.dart lib/ios_*.dart  # macOS and iOS reminders and saved timer
lib/instance_lock.dart  # Lets only the first desktop copy save
test/                   # Timer, reminder and screen tests
assets/                 # Logo and splash artwork
android/ windows/ ...   # Platform runners
build_and_release.*     # Manual fallback: build APK + Windows ZIP locally
docs/                   # Developer documentation
store/play/             # Google Play listing: text, graphics and screenshots
.github/workflows/      # CI and release automation
```

## Contributing

Contributions are welcome, whether a bug report, a feature idea, or a pull request.

1. **Found a bug or have an idea?** [Open an issue](https://github.com/ROODAY/Uptime/issues). Include your platform, OS version, and app version (Settings or the release you installed).
2. **Want to send a fix?** Fork the repo, create a branch, and open a pull request against `main`. Keep PRs focused on one change, and run `flutter analyze` before submitting.
3. **Bigger changes** (new platforms, new features): open an issue first so we can agree on the approach.

## Roadmap

- [x] Android
- [x] Windows
- [x] Linux
- [x] Dark mode
- [ ] Google Play release
- [x] Remember timer settings between launches
- [x] Resume a running timer after the app is closed (see [what works where](#what-works-where))
- [x] Restore reminders after a device restart
- [x] Confirm each switch, with nudges (Android, Windows, Linux)
- [ ] iOS and macOS, including confirming and nudges
- [x] Automated builds via GitHub Actions

## Privacy

Uptime collects no data. No accounts, analytics, ads, or tracking, and everything stays on your device. See the [privacy policy](PRIVACY.md).

## License

Uptime is released under the [MIT License](LICENSE).

The phase icons in Android alerts are Google's [Material icons](https://github.com/google/material-design-icons), used under the Apache License 2.0. See [third_party/material-design-icons/LICENSE](third_party/material-design-icons/LICENSE).
