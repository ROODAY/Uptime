import 'dart:async';

import 'package:flutter/foundation.dart';

import 'alert_schedule.dart';
import 'alert_tap.dart';
import 'timer_session.dart';
import 'timer_store.dart';

abstract class ReminderSink {
  /// Makes [schedule] the alerts to come. Latest call wins. With [clearShown]
  /// false, alerts already on screen stay. [show] is an alert to show at once.
  Future<void> follow(AlertSchedule schedule,
      {bool clearShown = true, Alert? show});
}

enum SessionEvent {
  /// Started, stopped, switched, skipped or given more time: alerts so far no
  /// longer apply.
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
/// catch up. They are then also saved when a phase ends or the app returns, and
/// never confirm switches.
class TimerController extends ChangeNotifier {
  TimerController({
    required TimerStore store,
    required ReminderSink reminders,
    SessionFollower? follower,
    DateTime Function() clock = DateTime.now,
  })  : _store = store,
        _reminders = reminders,
        _follower = follower,
        _clock = clock {
    _settings = _allowed(_settings);
  }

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

  CatchUp get _catchUpRule => _follower?.catchUp ?? CatchUp.everyPhase;

  /// Confirming is always off with a follower.
  TimerSettings _allowed(TimerSettings settings) => _follower == null
      ? settings
      : settings.copyWith(confirmSwitches: false);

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
    _settings = _allowed(settings);
    if (_follower != null) {
      stored = stored?.withSettings(_allowed(stored.settings));
      _session = stored;
      _follower.follow(stored, SessionEvent.changed);
      refresh();
      return;
    }
    // Catching up is not a control, so nothing is saved.
    _session = stored?.at(_clock());
    if (_session == null) {
      // Nothing stored: clear any alerts orphaned by a crash.
      _followAlerts(AlertSchedule.empty, clearShown: false);
    } else {
      rescheduleReminders();
    }
    _syncTicker();
    notifyListeners();
  }

  /// Plans the alerts again without saving or counting as a control. Alerts
  /// already on screen stay.
  void rescheduleReminders() {
    final now = _clock();
    final s = _session?.at(now, catchUp: _catchUpRule);
    if (s == null) return;
    _followAlerts(planAlerts(s, now), clearShown: false, plannedAt: now);
  }

  void updateSettings(TimerSettings settings) {
    var next = _allowed(settings);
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
    _followAlerts(AlertSchedule.empty, after: saved);
    _follower?.follow(null, SessionEvent.changed);
    _syncTicker();
    notifyListeners();
  }

  /// Starts the upcoming phase.
  void switchPhase() => _control((s, now) => s.switchPhase(now));

  /// Passes over the upcoming phase.
  void skipUpcoming() => _control((s, now) => s.skipUpcoming(now));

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

  /// Applies a button tapped on an alert, as of when it was tapped. A stale or
  /// repeated tap changes nothing.
  void tap(AlertTap tap) {
    final current = _session;
    final next = current == null ? null : applyTap(current, tap);
    if (next == null) return;
    _session = next;
    final now = _clock();
    // Skip may leave the phase over and ask for another one: say so at once.
    final asks = tap.action == AlertAction.skip && next.askedPhase != null;
    _controlled(now, SessionEvent.changed,
        show: asks ? askAlert(next, now) : null);
  }

  /// Re-evaluates the session as of now, e.g. on app resume. The alerts need
  /// no update when a phase ends by itself: their schedule goes on for ever.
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

  /// Runs a control on the session as of now. Does nothing without a session.
  void _control(
    TimerSession Function(TimerSession s, DateTime now) change, {
    bool Function(TimerSession s)? when,
    SessionEvent event = SessionEvent.changed,
  }) {
    final now = _clock();
    final current = _catchUp(now);
    if (current == null) return;
    if (when != null && !when(current)) return;
    _session = change(current, now);
    _controlled(now, event);
  }

  /// Moves the session to [now].
  TimerSession? _catchUp(DateTime now) {
    final stored = _session;
    if (stored == null) return null;
    final current = stored.at(now, catchUp: _catchUpRule);
    _session = current;
    if (_follower != null && current.phaseEndsAt != stored.phaseEndsAt) {
      _save('save session', () => _store.saveSession(current));
      _follower.follow(current, SessionEvent.phaseEnded);
    }
    return current;
  }

  void _controlled(DateTime now, SessionEvent event, {Alert? show}) {
    final s = _session!;
    final saved = _save('save session', () => _store.saveSession(s));
    _followAlerts(planAlerts(s, now), show: show, plannedAt: now, after: saved);
    _follower?.follow(s, event);
    _syncTicker();
    notifyListeners();
  }

  /// Runs once [after] (default: every save so far) has finished. The sink
  /// shows nothing due before it gets the schedule, so an alert that has come
  /// due since [plannedAt] (default: now) is passed on as the one to show.
  void _followAlerts(AlertSchedule schedule,
      {bool clearShown = true,
      Alert? show,
      DateTime? plannedAt,
      Future<void>? after}) {
    if (_follower != null) return;
    final handled = plannedAt ?? _clock();
    final call = (after ?? _saveQueue).then((_) => _guard(
        'update reminders',
        () => _reminders.follow(schedule,
            clearShown: clearShown,
            show: schedule.due(_clock(), handled: handled) ?? show)));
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
