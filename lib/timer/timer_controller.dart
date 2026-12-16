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

enum SessionEvent {
  /// Started, stopped, skipped or given more time: alerts so far no longer
  /// apply.
  changed,
  paused,
  resumed,

  /// One or more phases ended by themselves.
  phaseEnded,

  /// Nothing but the time has changed.
  tick,

  /// The app came back to the front with a running session.
  returned,
}

/// Told about the session as it changes, for platforms whose alerts follow it
/// (macOS and iOS). Calls are synchronous and in order.
abstract class SessionFollower {
  /// How its sessions move on when a phase end is noticed late.
  CatchUp get catchUp;

  /// [session] is null once stopped.
  void follow(TimerSession? session, SessionEvent event);
}

/// The only writer of the session. State changes are synchronous. Saves run
/// in order on their own queue. Each reminder update starts once its own save
/// has finished, without waiting for earlier updates, so a slow or stuck sink
/// call never holds up later saves and the latest call wins.
///
/// A follower takes the place of the reminder sink and chooses how sessions
/// catch up. They are then also saved when a phase ends or the app returns.
class TimerController extends ChangeNotifier {
  TimerController({
    required TimerStore store,
    required ReminderSink reminders,
    SessionFollower? follower,
    DateTime Function() clock = DateTime.now,
  })  : _store = store,
        _reminders = reminders,
        _follower = follower,
        _clock = clock;

  final TimerStore _store;
  final ReminderSink _reminders;
  final SessionFollower? _follower;
  final DateTime Function() _clock;

  TimerSettings _settings = const TimerSettings();
  TimerSession? _session;
  Timer? _ticker;
  Future<void> _saveQueue = Future.value();
  final Set<Future<void>> _sinkCalls = {};
  bool _disposed = false;

  TimerSettings get settings => _settings;

  /// As of now.
  TimerSession? get session => _session?.at(_clock(), catchUp: _catchUpRule);

  CatchUp get _catchUpRule => _follower?.catchUp ?? CatchUp.untilExpiry;

  Duration get remaining => session?.remaining(_clock()) ?? Duration.zero;

  /// Completes when pending saves and reminder updates have finished.
  Future<void> get idle async {
    await _saveQueue;
    await Future.wait(_sinkCalls.toList());
  }

  Future<void> load() async {
    TimerSettings settings;
    try {
      settings = await _store.loadSettings();
    } catch (e) {
      _logError('load settings', e);
      settings = const TimerSettings();
    }
    TimerSession? stored;
    try {
      stored = await _store.loadSession();
    } catch (e) {
      _logError('load session', e);
    }
    if (_disposed) return;
    _settings = settings;
    if (_follower != null) {
      _session = stored;
      _follower.follow(stored, SessionEvent.changed);
      refresh();
      return;
    }
    final now = _clock();
    final current = stored?.at(now);
    // Catching up is not a control: lastControlAt, and so expiry, is kept.
    _session = current;
    if (stored != null && current == null) {
      // Expired: no sink call, so a late final alert survives.
      _save('clear expired session', () => _store.saveSession(null));
    } else if (current == null) {
      // Nothing stored: clear any alarms orphaned by a crash.
      _replaceReminders(const [], clearShown: false);
    } else {
      rescheduleReminders();
    }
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
    _save('save settings', () => _store.saveSettings(next));
    notifyListeners();
  }

  void start() {
    final now = _clock();
    _session = TimerSession.start(_settings, now);
    _controlled(now, SessionEvent.changed);
  }

  void stop() {
    _session = null;
    final saved = _save('save session', () => _store.saveSession(null));
    _replaceReminders(const [], after: saved);
    _follower?.follow(null, SessionEvent.changed);
    _syncTicker();
    notifyListeners();
  }

  void skip() => _control((s, now) => s.skip(now));

  void pause() => _control((s, now) => s.pause(now),
      when: (s) => !s.isPaused, event: SessionEvent.paused);

  void resume() => _control((s, now) => s.resume(now),
      when: (s) => s.isPaused, event: SessionEvent.resumed);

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
    final end = _session?.phaseEndsAt;
    final s = _catchUp(_clock());
    if (s != null && s.phaseEndsAt == end) {
      _follower?.follow(s, SessionEvent.tick);
    }
    _syncTicker();
    notifyListeners();
  }

  /// [refresh] for when the app comes back to the front.
  void appReturned() {
    refresh();
    final s = _session;
    if (_follower == null || s == null || s.isPaused) return;
    _save('save session', () => _store.saveSession(s));
    _follower.follow(s, SessionEvent.returned);
  }

  /// Runs a control on the session as of now. Does nothing without a session;
  /// an expired one just ends, as in [refresh].
  void _control(
    TimerSession Function(TimerSession s, DateTime now) change, {
    bool Function(TimerSession s)? when,
    SessionEvent event = SessionEvent.changed,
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
    _controlled(now, event);
  }

  /// Moves the stored session to [now]. An expired session is cleared and
  /// saved as such.
  TimerSession? _catchUp(DateTime now) {
    final stored = _session;
    if (stored == null) return null;
    final current = stored.at(now, catchUp: _catchUpRule);
    _session = current;
    if (current == null) {
      _save('save session', () => _store.saveSession(null));
    } else if (_follower != null && current.phaseEndsAt != stored.phaseEndsAt) {
      _save('save session', () => _store.saveSession(current));
      _follower.follow(current, SessionEvent.phaseEnded);
    }
    return current;
  }

  void _controlled(DateTime now, SessionEvent event) {
    final s = _session!;
    final saved = _save('save session', () => _store.saveSession(s));
    _replaceReminders(planReminders(s, now), after: saved);
    _follower?.follow(s, event);
    _syncTicker();
    notifyListeners();
  }

  /// Runs once [after] (default: every save so far) has finished.
  void _replaceReminders(List<Reminder> plan,
      {bool clearShown = true, Future<void>? after}) {
    if (_follower != null) return;
    final call = (after ?? _saveQueue).then((_) => _guard(
        'update reminders',
        () => _reminders.replaceAll(plan, clearShown: clearShown)));
    _sinkCalls.add(call);
    call.whenComplete(() => _sinkCalls.remove(call));
  }

  Future<void> _save(String what, Future<void> Function() job) {
    final saved = _saveQueue.then((_) => _guard(what, job));
    _saveQueue = saved;
    return saved;
  }

  Future<void> _guard(String what, Future<void> Function() job) async {
    try {
      await job();
    } catch (e) {
      _logError(what, e);
    }
  }

  void _logError(String what, Object e) {
    // ignore: avoid_print
    print('[ERROR] Failed to $what: $e');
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
