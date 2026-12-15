# Reliable Timer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the screen-bound timer with one saved session that drives both the countdown and every reminder, including while the app is closed.

**Architecture:** An immutable `TimerSession` holds the rules as pure functions of (session, now). `planReminders` turns a session into a list of alerts. `TimerController` is the only writer: it applies a control, saves, and hands the list to a per-platform `ReminderSink`. The screen only displays the controller.

**Tech Stack:** Flutter 3.38.6, flutter_local_notifications 19.5.0, shared_preferences, a small Kotlin boot receiver.

**Spec:** `docs/superpowers/specs/2026-12-15-reliable-timer-design.md`

## Global Constraints

- No new runtime dependencies. No foreground service or permanent notification.
- No timer rules in Kotlin.
- Phases switch automatically in this release; snooze still opens the app.
- Sessions expire 8 hours after the last control; opening the app is not a control. Paused sessions never expire.
- At most 400 alarms scheduled at once.
- iOS and macOS: the timer works, reminders stay absent.
- The package is named `Uptime`: tests import `package:Uptime/...`.
- All session times are UTC, truncated to milliseconds.
- During tasks run only the focused tests named. Full suite, emulator and desktop checks happen in Task 7.
- Don't tag a release or merge; both need the owner's OK. If signing fails, follow the owner's CLAUDE.md fallback.

## Review Focus

1. A snooze tap delivered twice, or for a phase that has ended: adds time once, or not at all (Task 3).
2. Several quick taps on Add time: the final schedule matches the final state, with no leftovers from earlier taps (Task 4).
3. Resuming or adding time when the warning moment has already passed: no instant or past-dated warning (Task 2).
4. Corrupt or older saved data: app opens on the setup screen with defaults (Task 3).
5. Start phase Walk saved, then walk turned off: setup screen opens with Sit, no dropdown crash (Tasks 3 and 5).

## Files

| File | Responsibility |
|---|---|
| `lib/timer/timer_settings.dart` | Settings values and JSON |
| `lib/timer/timer_session.dart` | Timer rules |
| `lib/timer/reminder_plan.dart` | Session to list of alerts |
| `lib/timer/timer_store.dart` | Saving and loading |
| `lib/timer/timer_controller.dart` | Applies controls; the only writer |
| `lib/reminders.dart` | Android, desktop and no-op reminder sinks |
| `lib/instance_lock.dart` | Is this the first running copy? |
| `lib/main.dart` | Screens only |
| `android/.../uptime/ReminderBootReceiver.kt` | Restore after restart without a burst |

---

### Task 1: Timer rules

**Files:**
- Create: `lib/timer/timer_settings.dart`, `lib/timer/timer_session.dart`
- Modify: `.github/workflows/ci.yml` (add `- run: flutter test` after the Analyze step)
- Test: `test/timer_session_test.dart`

**Interfaces (produces):**

```dart
enum Phase { sit, stand, walk } // with `String get label` => 'Sit' | 'Stand' | 'Walk'

@immutable
class TimerSettings {
  const TimerSettings({
    this.sitMinutes = 30, this.standMinutes = 30,
    this.walkEnabled = false, this.walkMinutes = 5, this.walkFrequency = 2,
    this.startPhase = Phase.sit,
    this.warningEnabled = true, this.warningTime = 5,
    this.keepScreenOn = false, this.useSeconds = false,
  });
  Duration units(int n);          // n seconds if useSeconds, else n minutes
  Duration lengthOf(Phase phase);
  TimerSettings copyWith({...});  // every field
  Map<String, Object?> toJson();
  factory TimerSettings.fromJson(Map<String, Object?> json);
}

@immutable
class TimerSession {
  static const Duration idleLimit = Duration(hours: 8);
  final TimerSettings settings;
  final Phase phase;
  final int walkCycles;             // completed stands since the last walk
  final DateTime? phaseEndsAt;      // null when paused
  final Duration? pausedRemaining;  // null when running
  final DateTime lastControlAt;

  factory TimerSession.start(TimerSettings settings, DateTime now);
  bool get isPaused;
  DateTime? get expiresAt;          // lastControlAt + idleLimit; null when paused
  Phase get nextPhase;
  Duration remaining(DateTime now); // never negative
  TimerSession? at(DateTime now);   // the session as of now; null once now >= expiresAt
  TimerSession onPhaseEnd();        // the replaceable rule: next phase starts at phaseEndsAt
  TimerSession addTime(Duration by, DateTime now);
  TimerSession skip(DateTime now);
  TimerSession pause(DateTime now);
  TimerSession resume(DateTime now);
  Map<String, Object?> toJson();
  factory TimerSession.fromJson(Map<String, Object?> json);
}
```

Controls assume the caller has already applied `at(now)`, and all set `lastControlAt = now`. `fromJson` throws `FormatException` on missing or mistyped session fields; `TimerSettings.fromJson` uses the default for a missing field and turns a Walk start phase into Sit when walk is off.

- [ ] **Step 1: Write the failing tests.** Use `final t0 = DateTime.utc(2026, 1, 1, 9);` and `DateTime m(int n) => t0.add(Duration(minutes: n));`. One test per row, sit 30 / stand 30 unless stated:

| Test | Assertion |
|---|---|
| start | phase sit, `remaining(t0)` 30 min, `remaining(m(10))` 20 min |
| start on walk | start phase walk, walk on: phase walk, 5 min, then sit |
| added time survives a resync | `start.addTime(10 min, m(5)).at(m(6))!.remaining(m(6))` == 34 min |
| skip | at m(10): stand, `phaseEndsAt == m(40)` |
| pause holds time | pause at m(10), `at(m(100))!.remaining(m(100))` == 20 min |
| resume | resume at m(100): `phaseEndsAt == m(120)` |
| add while paused | pause at m(10), add 5: paused, 25 min left |
| skip while paused | paused, phase stand, 30 min left |
| catches up over many phases | `at(m(95))`: stand, `phaseEndsAt == m(120)` |
| exact boundary | `at(m(30))`: stand, 30 min left |
| walk every 2 cycles | phases from repeated `onPhaseEnd()`: sit, stand, sit, stand, walk, sit |
| expiry | `at(m(479))` not null, `at(m(480))` null |
| control extends expiry | skip at m(60): `at(m(500))` not null, `at(m(540))` null |
| paused never expires | paused, `at(t0 + 30 days)` not null |
| useSeconds | sit 30 in seconds mode lasts 30 s |
| JSON round trip | running and paused sessions behave identically after `fromJson(jsonDecode(jsonEncode(toJson())))`, including useSeconds |
| bad JSON | `TimerSession.fromJson({})` throws `FormatException`; `TimerSettings.fromJson({})` gives defaults |
| walk start without walk | settings JSON with walk start and walk off loads as sit |

- [ ] **Step 2:** Run `flutter test test/timer_session_test.dart`. Expected: fails to compile, types missing.
- [ ] **Step 3:** Implement both files. `at` repeats `onPhaseEnd()` while `phaseEndsAt <= now`, so later phases start from the previous end and never drift.
- [ ] **Step 4:** Run the same command. Expected: all pass.
- [ ] **Step 5:** Add the CI line and commit: `Add timer session rules with tests`.

---

### Task 2: Reminder plan

**Files:**
- Create: `lib/timer/reminder_plan.dart`
- Test: `test/reminder_plan_test.dart`

**Interfaces:**
- Consumes: `TimerSession`, `Phase`.
- Produces:

```dart
enum ReminderKind { warning, phaseSwitch, stopped }

class Reminder {
  final int id;               // 1, 2, 3... in time order
  final ReminderKind kind;
  final DateTime at;
  final Phase phase;          // warning: the ending phase; phaseSwitch: the new one
  final Duration? clearAfter; // null for stopped
  final int? phaseEndMs;      // warnings only: phase end, epoch ms; identifies a snooze
  String get title;
  String get body;
}

List<Reminder> planReminders(TimerSession session, DateTime now, {int limit = 400});
```

Copy: warning `Phase ending soon` / `Current phase (Sit) will end soon. Delay?`; switch `Phase switched` / `It's time to Stand!`; stopped `Uptime has stopped` / `No activity for 8 hours. Open the app to start again.`

- [ ] **Step 1: Write the failing tests** (defaults, start at t0):

| Test | Assertion |
|---|---|
| first reminders | warning at m(25), phase sit, clears after 5 min, `phaseEndMs == m(30)`; switch at m(30), phase stand, clears after 30 min |
| ends with stopped | last is `stopped` at m(480), nothing at or after it, and no warning for a phase that ends at or after m(480) |
| last switch clears at expiry | switch at m(450) clears after 30 min |
| one switch per boundary | switch times are unique and equal m(30), m(60) ... m(450) |
| paused | empty list |
| warnings off | no warnings |
| phase not longer than warning | sit 5, warning 5: no sit warnings |
| warning moment already passed | pause at m(27), resume at m(40): no warning for that phase, switch at m(43) |
| added time brings a warning | sit 5, warning 5, add 10 at m(1): warning at m(10) |
| densest normal case | sit 5, stand 5, walk 2 every cycle, warning 1: length <= 400 and not truncated |
| seconds mode is capped | sit/stand 5 in seconds mode: exactly 400, last is `stopped` at m(480) |

- [ ] **Step 2:** Run `flutter test test/reminder_plan_test.dart`. Expected: fails to compile.
- [ ] **Step 3:** Implement by walking `onPhaseEnd()` from the session. A warning is included only if its time is after both `now` and the start of its phase. When over the limit, keep the earliest `limit - 1` plus `stopped`.
- [ ] **Step 4:** Run again. Expected: all pass.
- [ ] **Step 5:** Commit: `Plan all reminders from the timer session`.

---

### Task 3: Controller and storage

**Files:**
- Create: `lib/timer/timer_store.dart`, `lib/timer/timer_controller.dart`, `lib/instance_lock.dart`
- Modify: `lib/desktop_tray.dart` (`setCloseToTray` skips saving when not the first copy)
- Test: `test/timer_controller_test.dart`

**Interfaces:**
- Consumes: Tasks 1 and 2.
- Produces:

```dart
abstract class TimerStore {
  Future<TimerSettings> loadSettings();
  Future<TimerSession?> loadSession();
  Future<void> saveSettings(TimerSettings settings);
  Future<void> saveSession(TimerSession? session); // null clears
}
class PrefsTimerStore implements TimerStore {}  // JSON strings: 'timer_settings', 'timer_session'
class MemoryTimerStore implements TimerStore {} // second desktop copy, and tests

abstract class ReminderSink {
  /// Makes [reminders] the complete set of pending alerts. Latest call wins.
  Future<void> replaceAll(List<Reminder> reminders, {bool clearShown = true});
}

class TimerController extends ChangeNotifier {
  TimerController({required TimerStore store, required ReminderSink reminders,
      DateTime Function() clock = DateTime.now});
  Future<void> load();
  TimerSettings get settings;
  TimerSession? get session;   // as of now
  Duration get remaining;      // zero without a session
  void updateSettings(TimerSettings settings);
  void start(); void stop(); void skip(); void pause(); void resume();
  void addTime(Duration by);
  void snooze({required int phaseEndMs, required Duration by});
  void refresh();              // re-evaluate now, e.g. on app resume
  Future<void> get idle;       // pending saves and reminder updates finished
}

class InstanceLock { static bool isPrimary = true; static void acquire(); }
```

- [ ] **Step 1: Write the failing tests** with a settable clock, `MemoryTimerStore`, and a fake sink that records calls:

| Test | Assertion |
|---|---|
| every control updates both | after each of start, addTime, skip, pause, resume, stop: saved session equals `session`, and the last sink call equals `planReminders(session, now)` (empty for pause and stop) |
| natural switch doesn't reschedule | clock passes m(30), `refresh()`: phase stand, no new sink call |
| reopen | a new controller on the same store at m(45) loads stand, 15 min left, and calls `replaceAll` once with `clearShown: false` |
| opening isn't a control | after that load, expiry is still m(480) |
| reopen after expiry | at m(500): no session, stored session cleared |
| expires while open | clock reaches m(480), `refresh()`: session null, store cleared, no sink call, so the final alert survives |
| snooze once | `snooze` twice with the same `phaseEndMs`: 5 min added once |
| stale snooze | `phaseEndMs` of an earlier phase, while paused, or with no session: no change |
| control after a missed boundary | at m(35), `addTime(5 min)` applies to stand: ends m(65) |
| settings persist | walk on and sit 45 reload; `useSeconds` reloads as false |
| settings edits leave a running session alone | `updateSettings` mid-session doesn't change `remaining` |
| walk turned off | start phase walk, then walk off: start phase becomes sit |
| corrupt prefs | `PrefsTimerStore` with `'not json'` in both keys: defaults and null, no throw |

- [ ] **Step 2:** Run `flutter test test/timer_controller_test.dart`. Expected: fails to compile.
- [ ] **Step 3:** Implement the store and controller. State changes are synchronous; saves are queued in order. While a session is running, a 1-second periodic timer calls `refresh()`; cancel it when paused, stopped or disposed.
- [ ] **Step 4:** Implement `InstanceLock.acquire()`: on Windows and Linux only, open `uptime.lock` (in `LOCALAPPDATA` on Windows, `XDG_RUNTIME_DIR` on Linux, else the system temp directory) and take an exclusive non-blocking lock held for the process's life. Failing to lock means `isPrimary = false`; failing to open the file leaves it `true`. In a second copy nothing is saved, theme and tray settings included, so it can't overwrite the first copy's data.
- [ ] **Step 5:** Run again. Expected: all pass.
- [ ] **Step 6:** Commit: `Add timer controller with saved sessions`.

---

### Task 4: Reminder sinks

**Files:**
- Create: `lib/reminders.dart`
- Test: `test/reminders_test.dart`

**Interfaces:**
- Consumes: `Reminder`, `ReminderSink`.
- Produces:

```dart
/// Action ids look like 'delay5:1767258000000'. Null for anything else.
({int amount, int phaseEndMs})? parseSnooze(String? actionId);
String snoozeActionId(int amount, int phaseEndMs);

class Reminders implements ReminderSink {
  Future<void> init({required void Function(int amount, int phaseEndMs) onSnooze,
      required void Function() onOpen});
  bool useSeconds = false; // button labels only
  bool get isReady;
  Future<bool> showTest();
}

/// Runs jobs one at a time and drops queued ones superseded by a newer call.
class LatestOnly { Future<void> run(Future<void> Function(bool Function() isCurrent) job); }
```

- [ ] **Step 1: Write the failing tests:** `parseSnooze(snoozeActionId(5, 123))` gives `(5, 123)`; `parseSnooze` gives null for null, `''`, `'delay5'`, `'delay5:x'` and `'other:1'`; `LatestOnly`, given three quick calls, never overlaps jobs, finishes with the third, and the first sees `isCurrent()` become false.
- [ ] **Step 2:** Run `flutter test test/reminders_test.dart`. Expected: fails to compile.
- [ ] **Step 3:** Implement, moving the platform setup and notification details out of `lib/main.dart`:
  - **Android:** through `LatestOnly`, call `cancelAll()` (or `cancelAllPendingNotifications()` when `clearShown` is false), then `zonedSchedule` each reminder in time order, stopping if no longer current. Use `tz.TZDateTime.from(at, tz.UTC)`, `timeoutAfter: clearAfter`, and the existing channels, icon and vibration patterns. `stopped` uses `phase_switch`. Pick exact or inexact by the exact-alarm permission as today. Schedule nothing without notification permission. Warnings keep two snooze buttons with `showsUserInterface: true`. Never `show()` a phase alert.
  - **Windows and Linux:** one Dart `Timer` per reminder, calling `show` with id 0 for warnings and 1 for the rest. Cancel id 0 when a switch or `stopped` is shown. Cancel all pending timers on each `replaceAll`.
  - **Others:** do nothing, and skip plugin initialization.
  - **Responses:** parse `actionId ?? payload`; a match calls `onSnooze`, anything else `onOpen`. On Android, after `initialize`, read `getNotificationAppLaunchDetails()` and, if a notification launched the app, pass its response through the same path.
- [ ] **Step 4:** Run again. Expected: all pass.
- [ ] **Step 5:** Commit: `Schedule every upcoming reminder from one list`.

---

### Task 5: Connect the screen

**Files:**
- Modify: `lib/main.dart`, `pubspec.yaml` and `pubspec.lock` (remove `flutter_timezone`, unused once scheduling is in UTC)
- Test: `test/uptime_screen_test.dart`

**Interfaces:**
- Consumes: `TimerController`, `Reminders`, `InstanceLock`.
- Produces: `UptimeScreen({required TimerController controller, required Reminders reminders, required ThemeMode themeMode, required ValueChanged<ThemeMode> onThemeModeChanged})`

- [ ] **Step 1: Write the failing widget tests** using a controller with a fake clock, memory store and fake sink:
  - Tap Start (scroll to it first): `Current Phase: Sit` and `30:00` are shown.
  - Tap `Add 5 min`: `35:00`. Tap `Skip Phase`: `Current Phase: Stand`, `30:00`. Tap Pause, advance the clock 10 minutes: still `30:00`, button reads Resume. Tap Stop: Start is shown.
  - Store holding a running session: the screen opens on it.
  - Saved settings with walk off and start phase Walk: setup screen builds without an exception and shows Sit.
- [ ] **Step 2:** Run `flutter test test/uptime_screen_test.dart`. Expected: fails to compile.
- [ ] **Step 3:** Implement:
  - `main()`: acquire the lock before `DesktopTray.init()`, choose `PrefsTimerStore` or `MemoryTimerStore`, then `await controller.load()` before `runApp`. Call `reminders.init` after load so a launch snooze finds its session. A failure in `init` must not stop the app opening.
  - Delete the old timer fields, scheduling methods and desktop timers. Widgets read `controller.settings` and `controller.session` through a `ListenableBuilder`, and write through the controller. Layout and wording don't change.
  - Keep the permission dialogs. After permission is granted with a session running, reminders must be rescheduled: call `controller.load()` again.
  - Call `controller.refresh()` on app resume. Keep the screen awake exactly when a session is running, not paused, and `keepScreenOn` is set.
  - Skip saving the theme when not the first copy. Remove `notificationTapBackground`; no background actions exist in this release.
- [ ] **Step 4:** Run the test, then `flutter analyze --no-fatal-infos`. Expected: pass, and no errors or warnings.
- [ ] **Step 5:** Commit: `Drive the timer screen from the saved session`.

---

### Task 6: Restore after restart and update

**Files:**
- Create: `android/app/src/main/kotlin/com/rooday/uptime/ReminderBootReceiver.kt`
- Modify: `android/app/src/main/AndroidManifest.xml`

Verified on an emulator in Task 7, since it depends on the plugin's storage and real alarms.

- [ ] **Step 1:** Implement `ReminderBootReceiver : BroadcastReceiver`. The plugin keeps pending alerts as a JSON array in the preferences file `scheduled_notifications`, key `scheduled_notifications`, with fields `scheduledDateTime` (local date-time), `timeZoneName` and `channelId`. Remove entries whose time has passed, except the most recent one with `channelId == "phase_switch"`, and save with `commit()`. Then call `ScheduledNotificationBootReceiver().onReceive(context, intent)`. If the JSON can't be read, clear it and log: opening the app reschedules everything. Comment that this relies on plugin internals, checked against 19.5.0.
- [ ] **Step 2:** Register it, `android:exported="false"`, for `BOOT_COMPLETED`, `MY_PACKAGE_REPLACED`, `android.intent.action.QUICKBOOT_POWERON` and `com.htc.intent.action.QUICKBOOT_POWERON`. Don't register the plugin's own boot receiver.
- [ ] **Step 3:** In `pubspec.yaml` change `flutter_local_notifications` from `^19.5.0` to `19.5.0`, with a comment pointing to the receiver.
- [ ] **Step 4:** Run `flutter build apk --debug --target-platform android-arm64`. Expected: succeeds.
- [ ] **Step 5:** Commit: `Restore reminders after a restart or update`.

---

### Task 7: Full verification, lag check, docs

**Files:**
- Modify: `README.md`; the spec (lag result)

- [ ] **Step 1:** Run `flutter test` and `flutter analyze --no-fatal-infos`. Expected: all pass, no errors or warnings.
- [ ] **Step 2: Android.** Start an emulator (both installed images are x86_64 and the app ships arm64 only; if the APK won't install or run, add `x86_64` to `abiFilters` locally and don't commit it). In debug developer mode use seconds for short phases; count alarms with `adb shell dumpsys alarm` and alerts with `adb shell dumpsys notification`. Check and record each:
  - add time, skip, pause, resume and stop each move or clear the pending alarms;
  - each switch alerts once, with the app open and in the background;
  - after `adb shell am kill com.rooday.uptime` from the background, phases keep alerting and reopening shows the right phase and time;
  - snooze from a warning with the app killed opens it and adds the time once, and reopening from recents doesn't add it again;
  - `adb reboot` long enough to miss several alerts: at most one alert for the missed time, later ones on time;
  - `adb install -r` mid-session: reminders continue;
  - exact alarms denied: reminders still arrive;
  - a release build with minification restores after a reboot too.
- [ ] **Step 3: Scheduling cost.** With sit 5, stand 5, walk 2 every cycle, warning 1 (about 240 alarms), time one Add time from tap to last alarm and watch for UI stutter. If it takes over 1 second or visibly stutters, stop and report the numbers to the owner before choosing a fix.
- [ ] **Step 4: Lag check.** In an uncommitted throwaway change, give a warning button `showsUserInterface: false` and a background handler that logs the time. With the app killed, tap it five times (killing between taps) in a release build and compare the tap's and handler's logcat times. Record the median and worst in the spec under "Lag check", noting emulator or phone. Discard the change.
- [ ] **Step 5: Desktop.** Windows: start, add time, skip, pause and resume, each with reminders on time; a snooze button adds time once; quit and reopen resumes; a second copy doesn't show or disturb the first's session. Linux: builds (WSL or CI).
- [ ] **Step 6:** README: tick "Remember timer settings between launches", "Resume a running timer after the app is closed" and "Restore reminders after a device restart"; update "Project structure" for `lib/timer/`, `lib/reminders.dart` and `test/`.
- [ ] **Step 7:** Commit: `Document the reliable timer and record checks`. Report results, including anything not checked.
