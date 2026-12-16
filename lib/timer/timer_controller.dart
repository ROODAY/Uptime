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

/// What a control leads to: the next session (null once stopped) and an alert
/// to show at once. Null if it does nothing to the given session.
typedef _Change = ({TimerSession? session, Alert? show})? Function(
    TimerSession? session);

/// The only writer of the session, unless the store is shared. State changes
/// are synchronous. Saves run in order on their own queue. Each reminder update
/// starts once its own save has finished, without waiting for earlier updates,
/// so a slow or stuck sink call never holds up later saves and the latest call
/// wins.
///
/// A [SharedTimerStore] takes the place of the reminder sink. Controls not yet
/// saved there are kept, so when another writer was first they are applied
/// again, as of their own times, to what that writer saved.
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
    _shared?.onChanged = () => _save('load the changed session', () async {
          await _reload();
          await _commitUnsaved();
        });
  }

  static const _maxConflicts = 10;

  final TimerStore _store;
  late final SharedTimerStore? _shared =
      _store is SharedTimerStore ? _store : null;
  final ReminderSink _reminders;
  final SessionFollower? _follower;
  final DateTime Function() _clock;

  TimerSettings _settings = const TimerSettings();
  TimerSession? _session;

  // Only with a shared store: what it holds as far as we know, and the controls
  // it doesn't hold yet, in order. [_session] is the one with the others
  // applied.
  StoredSession _stored = (session: null, revision: 0);
  final List<({DateTime at, _Change change})> _unsaved = [];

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

  /// Waiting for a switch, as of now.
  bool get isOver => session?.isOver(_clock()) ?? false;

  /// Zero unless [isOver].
  Duration get over => session?.over(_clock()) ?? Duration.zero;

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
    if (_shared != null) {
      if (_disposed) return;
      _settings = settings;
      notifyListeners();
      return _save('load session', _reload);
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
      // Nothing stored: stop any planned alerts. Those on screen stay.
      _followAlerts(AlertSchedule.empty, clearShown: false);
    } else {
      rescheduleReminders();
    }
    _syncTicker();
    notifyListeners();
  }

  /// Plans the alerts again without saving or counting as a control. Alerts
  /// already on screen stay. A shared store keeps its own alerts going.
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
    final started = TimerSession.start(_settings, now);
    _run(now, (_) => (session: started, show: null));
  }

  void stop() => _run(_clock(), (_) => (session: null, show: null));

  /// Starts the upcoming phase.
  void switchPhase() => _control((s, now) => s.switchPhase(now), samePhase: true);

  /// Passes over the upcoming phase.
  void skipUpcoming() =>
      _control((s, now) => s.skipUpcoming(now), samePhase: true);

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
    final now = _clock();
    _run(now, (s) {
      final next = s == null ? null : applyTap(s, tap);
      if (next == null) return null;
      return (session: next, show: alertAfter(tap, next, now));
    });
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
  /// With [samePhase] it only counts in the phase it was made in, with the same
  /// one upcoming: when it is applied again to what another writer saved, that
  /// writer may already have done it.
  void _control(
    TimerSession Function(TimerSession s, DateTime now) change, {
    bool Function(TimerSession s)? when,
    bool samePhase = false,
    SessionEvent event = SessionEvent.changed,
  }) {
    (Phase, Phase, int) place(TimerSession s) =>
        (s.phase, s.upcomingPhase, s.walkCycles);
    final now = _clock();
    final made = _catchUp(now);
    if (made == null) return;
    final madeIn = place(made);
    _run(now, (s) {
      final current = s?.at(now, catchUp: _catchUpRule);
      if (current == null) return null;
      if (when != null && !when(current)) return null;
      if (samePhase && place(current) != madeIn) return null;
      return (session: change(current, now), show: null);
    }, event: event);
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

  /// Applies [change] to the session at once, then saves it.
  void _run(DateTime now, _Change change,
      {SessionEvent event = SessionEvent.changed}) {
    final next = change(_session);
    if (next == null) return;
    final s = next.session;
    _session = s;
    if (_shared != null) {
      _unsaved.add((at: now, change: change));
      _save('save session', _commitUnsaved);
    } else {
      final saved = _save('save session', () => _store.saveSession(s));
      _followAlerts(_plan(s, now),
          show: next.show, plannedAt: now, after: saved);
    }
    _follower?.follow(s, event);
    _syncTicker();
    notifyListeners();
  }

  AlertSchedule _plan(TimerSession? s, DateTime now) =>
      s == null ? AlertSchedule.empty : planAlerts(s, now);

  /// [_stored] with the unsaved controls applied, as of the last one of them
  /// that did anything. Null if none did.
  ({TimerSession? session, Alert? show, DateTime at})? _replay() {
    ({TimerSession? session, Alert? show, DateTime at})? result;
    for (final c in _unsaved) {
      final next = c.change(result == null ? _stored.session : result.session);
      if (next == null) continue;
      result = (session: next.session, show: next.show, at: c.at);
    }
    return result;
  }

  /// Saves every unsaved control in one go. After an error they are kept for
  /// the next save.
  Future<void> _commitUnsaved() async {
    for (var conflicts = 0; _unsaved.isNotEmpty; conflicts++) {
      if (conflicts > _maxConflicts) {
        throw StateError('another writer was first every time');
      }
      final count = _unsaved.length;
      final next = _replay();
      if (next != null) {
        // Planned as of the control, so nothing due since then is lost.
        final revision = await _shared!.commit(
          base: _stored.revision,
          session: next.session,
          schedule: _plan(next.session, next.at),
          plannedAt: next.at,
          show: next.show,
        );
        if (revision == null) {
          await _reload();
          continue;
        }
        _stored = (session: next.session, revision: revision);
      }
      _unsaved.removeRange(0, count);
      return;
    }
  }

  /// Reads the shared store again and applies the unsaved controls to that.
  Future<void> _reload() async {
    _stored = await _shared!.load();
    if (_disposed) return;
    final next = _replay();
    final s = next == null ? _stored.session : next.session;
    _session = s?.at(_clock());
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
    if (_follower != null || _shared != null) return;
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
    _shared?.onChanged = null;
    _ticker?.cancel();
    _ticker = null;
    super.dispose();
  }
}
