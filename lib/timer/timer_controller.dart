import 'dart:async';

import 'package:flutter/foundation.dart';

import 'reminder_plan.dart';
import 'timer_session.dart';
import 'timer_store.dart';

abstract class ReminderSink {
  /// Makes [reminders] the complete set of pending alerts. Latest call wins.
  /// With [clearShown] false, alerts already on screen stay.
  Future<void> replaceAll(List<Reminder> reminders, {bool clearShown = true});
}

/// The only writer of the session. State changes are synchronous; saves and
/// reminder updates are queued in order and see the state as it was when the
/// change was made.
class TimerController extends ChangeNotifier {
  TimerController({
    required TimerStore store,
    required ReminderSink reminders,
    DateTime Function() clock = DateTime.now,
  })  : _store = store,
        _reminders = reminders,
        _clock = clock;

  final TimerStore _store;
  final ReminderSink _reminders;
  final DateTime Function() _clock;

  TimerSettings _settings = const TimerSettings();
  TimerSession? _session;
  Timer? _ticker;
  Future<void> _queue = Future.value();
  bool _disposed = false;

  TimerSettings get settings => _settings;

  /// As of now.
  TimerSession? get session => _session?.at(_clock());

  Duration get remaining => session?.remaining(_clock()) ?? Duration.zero;

  /// Completes when pending saves and reminder updates have finished.
  Future<void> get idle => _queue;

  Future<void> load() async {
    _settings = await _store.loadSettings();
    final stored = await _store.loadSession();
    final now = _clock();
    final current = stored?.at(now);
    if (stored != null && current == null) {
      _enqueue('clear expired session', () => _store.saveSession(null));
    }
    // Catching up is not a control: lastControlAt, and so expiry, is kept.
    _session = current;
    rescheduleReminders();
    _syncTicker();
    notifyListeners();
  }

  /// Plans the alerts again without saving or counting as a control. Alerts
  /// already on screen stay.
  void rescheduleReminders() {
    final s = session;
    if (s == null) return;
    _replaceReminders(planReminders(s, _clock()), clearShown: false);
  }

  void updateSettings(TimerSettings settings) {
    var next = settings;
    if (next.startPhase == Phase.walk && !next.walkEnabled) {
      next = next.copyWith(startPhase: Phase.sit);
    }
    _settings = next;
    _enqueue('save settings', () => _store.saveSettings(next));
    notifyListeners();
  }

  void start() {
    final now = _clock();
    _session = TimerSession.start(_settings, now);
    _controlled(now);
  }

  void stop() {
    _session = null;
    _enqueue('save session', () => _store.saveSession(null));
    _replaceReminders(const []);
    _syncTicker();
    notifyListeners();
  }

  void skip() => _control((s, now) => s.skip(now));

  void pause() => _control((s, now) => s.pause(now), when: (s) => !s.isPaused);

  void resume() =>
      _control((s, now) => s.resume(now), when: (s) => s.isPaused);

  void addTime(Duration by) => _control((s, now) => s.addTime(by, now));

  /// Adds [by] to the phase ending at [phaseEndMs], once: afterwards the end
  /// has moved, so a repeated delivery no longer matches.
  void snooze({required int phaseEndMs, required Duration by}) {
    _control(
      (s, now) => s.addTime(by, now),
      when: (s) => s.phaseEndsAt?.millisecondsSinceEpoch == phaseEndMs,
    );
  }

  /// Re-evaluates the session as of now, e.g. on app resume. Ends it, with no
  /// reminder update, once it has expired: the final alert must survive.
  void refresh() {
    _catchUp(_clock());
    _syncTicker();
    notifyListeners();
  }

  /// Runs a control on the session as of now. Does nothing without a session;
  /// an expired one just ends, as in [refresh].
  void _control(
    TimerSession Function(TimerSession s, DateTime now) change, {
    bool Function(TimerSession s)? when,
  }) {
    final now = _clock();
    final current = _catchUp(now);
    if (current == null) {
      _syncTicker();
      notifyListeners();
      return;
    }
    if (when != null && !when(current)) return;
    _session = change(current, now);
    _controlled(now);
  }

  /// Moves the stored session to [now]. An expired session is cleared and
  /// saved as such.
  TimerSession? _catchUp(DateTime now) {
    final stored = _session;
    if (stored == null) return null;
    final current = stored.at(now);
    _session = current;
    if (current == null) {
      _enqueue('save session', () => _store.saveSession(null));
    }
    return current;
  }

  void _controlled(DateTime now) {
    final s = _session!;
    _enqueue('save session', () => _store.saveSession(s));
    _replaceReminders(planReminders(s, now));
    _syncTicker();
    notifyListeners();
  }

  void _replaceReminders(List<Reminder> plan, {bool clearShown = true}) {
    _enqueue('update reminders',
        () => _reminders.replaceAll(plan, clearShown: clearShown));
  }

  void _enqueue(String what, Future<void> Function() job) {
    _queue = _queue.then((_) async {
      try {
        await job();
      } catch (e) {
        // ignore: avoid_print
        print('[ERROR] Failed to $what: $e');
      }
    });
  }

  void _syncTicker() {
    final s = _session;
    final running = !_disposed && s != null && !s.isPaused;
    if (!running) {
      _ticker?.cancel();
      _ticker = null;
    } else {
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) => refresh());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _ticker = null;
    super.dispose();
  }
}
