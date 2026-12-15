# Release 1: a timer you can trust

Items marked **(call)** were chosen by the writer, not stated by the owner.

## Why

Uptime's end goal is a timer you start from the Android home screen, mostly
ignore, and interact with through reminders, using a widget when a reminder was
missed. That needs a timer that works while the app is closed. Today it lives in
the main screen's state (`lib/main.dart`, `_UptimeScreenState`) and its controls
don't reliably affect the reminders.

This is the first of three releases, each with its own design and plan, spread
over the Google Play closed test that started 2026-12-13:

1. **This one:** reliable timer, background cycles, remembered settings.
2. **Better reminders:** per-phase images and wording, buttons that work without
   opening the app, "confirm you switched" as the default with a setting to switch
   automatically, and configurable nudges.
3. **Android widget:** start, see and control the timer from the home screen.

## Problems to fix

From reading the code; reproduce each with a failing test before fixing it.

| Problem | Cause |
|---|---|
| Double reminders | The scheduled "Phase switched" alert fires, then `_handlePhaseCompleteNotifications` shows it again. |
| Added time is lost on returning to the app | `_addTimeToCurrentPhase` lengthens the phase and also moves its start back, so `_syncTimerWithReality` cancels the addition out. |
| Skip leaves old reminders | `_skipCurrentPhase` never cancels or reschedules. |
| Pause doesn't pause | Reminders stay scheduled, and resuming counts the paused time as elapsed. |
| Cycle stops in the background | Only the current phase's reminders are scheduled. |
| Snooze is lost if Android killed the app | The button launches the app, but launch details are never read and there is no session to apply it to. |
| Settings and session forgotten | Only theme and close-to-tray are saved. |

## Goals

- One record of the timer. The countdown and all reminders are derived from it.
- Start, add time, skip, pause, resume and stop each update both, immediately.
- On Android, phases keep switching and reminders keep firing with the app closed
  or killed by the system, after a phone restart, and after an app update.
- Each phase switch alerts once.
- Settings and a running or paused session survive closing the app.
- The first automated timer tests, run in CI.

## Non-goals

- Anything listed under releases 2 and 3. In this release phases still switch by
  themselves, and snooze still opens the app.
- iOS and macOS reminders, which the app doesn't schedule today. The timer itself
  must keep working there.
- Reminders on Windows or Linux after quitting the app. Close-to-tray covers this.
- Surviving Android's "Force stop", which cancels an app's alarms.
- Redesigning the screens.

## Anti-goals

- A permanent notification or foreground service.
- A second copy of the timer rules in Kotlin.
- Reminders buzzing indefinitely after someone forgets to press Stop.

## Constraints

- Tagged releases go straight to Play testers, so nothing is tagged until the
  checks below pass.
- No new runtime dependencies.
- Samsung phones reportedly cap an app at 500 alarms (plugin README).
- The Android build ships arm64 only, which affects the choice of emulator.

## Approaches

| | Approach | Trade-off |
|---|---|---|
| **A (chosen)** | Shared Dart timer, saved to disk, upcoming reminders scheduled in advance | One set of rules on every platform, nothing kept running. Button taps while closed must start Dart first. |
| B | Native Kotlin timer on Android | Fastest taps, but a second timer to keep in step with the Dart one that Windows and Linux need. |
| C | Foreground service keeping the current timer alive | Smallest change, but permanent notification, more battery, still killed on some phones, and needs justifying to Google Play. |

The owner chose A. Duplicate records of one timer caused most of these bugs, and B
would add another.

## Behaviour

**Session.** A session holds its state (running or paused), the phase, when the
phase ends (or, if paused, the time left), the walk-cycle count, and a copy of the
settings it started with. Time left is always calculated from the end time, never
counted down separately. Given a session and the current time, the timer can work
out which phase it should be in, however many phases have passed.

**Controls**

| Action | Effect |
|---|---|
| Add time | Moves the phase end later. |
| Skip | Starts the next phase now, at full length. |
| Pause | Keeps the time left and cancels all reminders. |
| Resume | Sets a new end time from the time left and reschedules. |
| Stop | Clears the session and cancels all reminders. |

- Add time while paused increases the time left; skip while paused moves to the
  next phase and stays paused. **(call)**
- Phase order and walk frequency stay as they are today.

**Reminders**

- Android: warnings and switches for upcoming phases are scheduled in advance.
  Android's scheduled alert is the only one; the app never posts its own copy.
- Windows and Linux: the running app still shows them from in-process timers.
- A phase that is no longer than the warning time gets no warning. Today it warns
  the moment the phase starts. **(call)**
- A warning disappears by itself once its phase has ended, and a switch alert once
  the next one is due, so missed alerts don't pile up. **(call)**
- Snoozing from a warning applies exactly once, including when the tap launches
  the app. If that phase has already ended, the tap just opens the app. **(call)**
- If exact alarms aren't allowed, reminders are still scheduled and may be late.
- If notifications aren't allowed, the timer runs without them, as today.

**Forgotten timers.** A session runs for up to 8 hours after the last control was
used, then stops with one final "Uptime has stopped" notification. Opening the app
doesn't count as using a control. This also bounds how many reminders are
scheduled: about 240 alarms in the densest normal case (sit 5, stand 5, walk 2
every cycle, 1 minute warning). Enforce a limit safely under 500 regardless, since
the debug-only "Use Seconds" option would go far beyond it. **(call)**

A paused session doesn't expire. It has no reminders to silence, so it waits,
however long, until it is resumed or stopped. The 8 hours restart on resume.
**(call)**

**Phone restart and app update.** Remaining reminders are restored. The plugin's
own boot receiver (`ScheduledNotificationBootReceiver`, not currently registered)
re-registers past-due reminders too, and Android fires those immediately. Time
missed while the phone was off must produce at most one alert, not a burst.
Paused sessions stay paused.

**Opening the app.** It shows the saved session at the correct point, or the setup
screen if there is none or it has expired. On Windows and Linux, reopening after
quitting does the same, without alerts for phases missed while closed. **(call)**

**Two copies on Windows or Linux.** Nothing stops a second copy being opened today.
Only the first copy may restore, save or change the saved session. A second copy
works as an independent timer that isn't saved. Making the app single-instance is
out of scope. **(call)**

**Saved settings.** Sit, stand and walk lengths, walk on/off and frequency, start
phase, warning on/off and time, and keep-screen-on. Developer options aren't saved.
**(call)** If walk is off, a saved start phase of Walk falls back to Sit, because
the dropdown doesn't offer Walk then. Unreadable saved data is treated as absent.

## Room for later releases

- "What happens when a phase ends" is one replaceable rule. Release 2 adds staying
  in the phase and counting over until the user confirms. Don't build it now.
- The timer must be usable without any screen, so a reminder button or widget can
  drive it, with one place that writes the session. Release 2 will also change it
  from a background isolate, so keep storage replaceable. Safe writes across
  isolates are release 2's job, not this one's.

**Lag check.** Using a throwaway build, measure the time from tapping a reminder
button with the app killed to Dart handling it. Record the result for release 2.
If it is noticeable, release 2 will have Dart store each button's outcome in advance
so a small native receiver can show it at once, with Dart catching up. Either way,
the tap time is what counts, not when Dart finishes starting.

## Done when

- Timer rules are covered by tests using a controllable clock: every problem above,
  several phases passing while closed, walk cycles, expiry, and save/restore.
- CI runs `flutter test` alongside the existing analyze and build steps.
- Checked on an Android emulator or phone: each control moves the reminders; cycles
  continue after the app is killed; restart and app update restore without a burst;
  each switch alerts once.
- Windows is checked for start, add time, skip, pause and reminders. Linux builds.
- README's roadmap and project structure are updated.

## Left to the builder

File layout, class names, storage format, reminder ids, and how the restart burst is
prevented.
