import 'package:flutter/foundation.dart';

import 'timer_settings.dart';

export 'timer_settings.dart';

/// UTC, truncated to milliseconds.
DateTime _utcMs(DateTime t) =>
    DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch, isUtc: true);

/// What becomes of a session once its phase end has passed.
enum CatchUp {
  /// Every missed phase is replayed, until the session expires.
  untilExpiry,

  /// Every missed phase is replayed, without a limit.
  everyPhase,

  /// Only the next phase follows, in full from now.
  onePhase,
}

/// A running or paused sit/stand/walk session. Pure value: callers pass `now`.
@immutable
class TimerSession {
  static const Duration idleLimit = Duration(hours: 8);

  const TimerSession._({
    required this.settings,
    required this.phase,
    required this.walkCycles,
    required this.phaseEndsAt,
    required this.pausedRemaining,
    required this.lastControlAt,
  });

  factory TimerSession.start(TimerSettings settings, DateTime now) {
    final n = _utcMs(now);
    final phase = settings.startPhase == Phase.walk && !settings.walkEnabled
        ? Phase.sit
        : settings.startPhase;
    return TimerSession._(
      settings: settings,
      phase: phase,
      walkCycles: 0,
      phaseEndsAt: n.add(settings.lengthOf(phase)),
      pausedRemaining: null,
      lastControlAt: n,
    );
  }

  final TimerSettings settings;
  final Phase phase;

  /// Completed stands since the last walk.
  final int walkCycles;

  /// Null when paused.
  final DateTime? phaseEndsAt;

  /// Null when running.
  final Duration? pausedRemaining;
  final DateTime lastControlAt;

  bool get isPaused => phaseEndsAt == null;

  /// Null when paused: a paused session never expires.
  DateTime? get expiresAt => isPaused ? null : lastControlAt.add(idleLimit);

  Phase get nextPhase => _nextAfter(phase, walkCycles).$1;

  (Phase, int) _nextAfter(Phase from, int cycles) {
    switch (from) {
      case Phase.sit:
        return (Phase.stand, cycles);
      case Phase.stand:
        if (settings.walkEnabled) {
          final done = cycles + 1;
          if (done >= settings.walkFrequency) return (Phase.walk, 0);
          return (Phase.sit, done);
        }
        return (Phase.sit, cycles);
      case Phase.walk:
        return (Phase.sit, cycles);
    }
  }

  Duration remaining(DateTime now) {
    final left = isPaused
        ? pausedRemaining!
        : phaseEndsAt!.difference(_utcMs(now));
    return left.isNegative ? Duration.zero : left;
  }

  /// The session as of [now], or null once [now] is at or past [expiresAt]
  /// if [catchUp] is [CatchUp.untilExpiry].
  TimerSession? at(DateTime now, {CatchUp catchUp = CatchUp.untilExpiry}) {
    final n = _utcMs(now);
    final expiry = catchUp == CatchUp.untilExpiry ? expiresAt : null;
    if (expiry != null && !n.isBefore(expiry)) return null;
    var s = this;
    if (catchUp == CatchUp.onePhase) {
      final overdue = !isPaused && !phaseEndsAt!.isAfter(n);
      return overdue ? onPhaseEnd(nextStart: n) : this;
    }
    while (!s.isPaused && !s.phaseEndsAt!.isAfter(n)) {
      s = s.onPhaseEnd();
    }
    return s;
  }

  /// The next phase starts when this one ends, so catching up never drifts,
  /// unless [nextStart] is given.
  TimerSession onPhaseEnd({DateTime? nextStart}) {
    final end = phaseEndsAt;
    if (end == null) throw StateError('A paused session has no phase end.');
    final (next, cycles) = _nextAfter(phase, walkCycles);
    return TimerSession._(
      settings: settings,
      phase: next,
      walkCycles: cycles,
      phaseEndsAt: (nextStart ?? end).add(settings.lengthOf(next)),
      pausedRemaining: null,
      lastControlAt: lastControlAt,
    );
  }

  TimerSession addTime(Duration by, DateTime now) {
    final n = _utcMs(now);
    return TimerSession._(
      settings: settings,
      phase: phase,
      walkCycles: walkCycles,
      phaseEndsAt: phaseEndsAt?.add(by),
      pausedRemaining: pausedRemaining == null ? null : pausedRemaining! + by,
      lastControlAt: n,
    );
  }

  TimerSession skip(DateTime now) {
    final n = _utcMs(now);
    final (next, cycles) = _nextAfter(phase, walkCycles);
    final length = settings.lengthOf(next);
    return TimerSession._(
      settings: settings,
      phase: next,
      walkCycles: cycles,
      phaseEndsAt: isPaused ? null : n.add(length),
      pausedRemaining: isPaused ? length : null,
      lastControlAt: n,
    );
  }

  TimerSession pause(DateTime now) {
    if (isPaused) return this;
    final n = _utcMs(now);
    return TimerSession._(
      settings: settings,
      phase: phase,
      walkCycles: walkCycles,
      phaseEndsAt: null,
      pausedRemaining: remaining(n),
      lastControlAt: n,
    );
  }

  TimerSession resume(DateTime now) {
    if (!isPaused) return this;
    final n = _utcMs(now);
    return TimerSession._(
      settings: settings,
      phase: phase,
      walkCycles: walkCycles,
      phaseEndsAt: n.add(pausedRemaining!),
      pausedRemaining: null,
      lastControlAt: n,
    );
  }

  Map<String, Object?> toJson() => {
        'settings': settings.toJson(),
        'phase': phase.name,
        'walkCycles': walkCycles,
        'phaseEndsAt': phaseEndsAt?.toIso8601String(),
        'pausedRemainingMs': pausedRemaining?.inMilliseconds,
        'lastControlAt': lastControlAt.toIso8601String(),
      };

  /// Throws [FormatException] on missing or mistyped fields.
  factory TimerSession.fromJson(Map<String, Object?> json) {
    final settings = json['settings'];
    final phaseName = json['phase'];
    final cycles = json['walkCycles'];
    final ends = json['phaseEndsAt'];
    final paused = json['pausedRemainingMs'];
    final control = json['lastControlAt'];
    if (settings is! Map<String, Object?>) {
      throw const FormatException('settings missing or not an object');
    }
    final phase = Phase.values.where((p) => p.name == phaseName);
    if (phase.isEmpty) throw const FormatException('phase missing or unknown');
    if (cycles is! int || cycles < 0) {
      throw const FormatException('walkCycles not a non-negative int');
    }
    if (control is! String) {
      throw const FormatException('lastControlAt not a string');
    }
    if (ends != null && ends is! String) {
      throw const FormatException('phaseEndsAt not a string');
    }
    if (paused != null && (paused is! int || paused < 0)) {
      throw const FormatException('pausedRemainingMs not a non-negative int');
    }
    if ((ends == null) == (paused == null)) {
      throw const FormatException(
          'exactly one of phaseEndsAt and pausedRemainingMs is required');
    }
    return TimerSession._(
      settings: TimerSettings.fromJson(settings),
      phase: phase.first,
      walkCycles: cycles,
      phaseEndsAt: ends == null ? null : _utcMs(DateTime.parse(ends as String)),
      pausedRemaining: paused == null ? null : Duration(milliseconds: paused as int),
      lastControlAt: _utcMs(DateTime.parse(control)),
    );
  }
}
