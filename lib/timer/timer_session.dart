import 'package:flutter/foundation.dart';

import 'timer_settings.dart';

export 'timer_settings.dart';

/// UTC, truncated to milliseconds.
DateTime _utcMs(DateTime t) =>
    DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch, isUtc: true);

/// What becomes of a session once its phase end has passed.
enum CatchUp {
  /// Every missed phase is replayed.
  everyPhase,

  /// Only the next phase follows, in full from now.
  onePhase,
}

/// A running or paused sit/stand/walk session. Pure value: callers pass `now`.
@immutable
class TimerSession {
  /// alpha.8 ended a session this long after its last control.
  static const Duration _alpha8Limit = Duration(hours: 8);

  const TimerSession._({
    required this.settings,
    required this.phase,
    required this.walkCycles,
    required this.phaseEndsAt,
    required this.pausedRemaining,
    required this.lastControlAt,
    required this.controls,
    required this.phaseSpan,
    this.askedPhase,
    this.askedCycles,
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
      controls: 0,
      phaseSpan: settings.lengthOf(phase),
    );
  }

  final TimerSettings settings;
  final Phase phase;

  /// Completed stands since the last walk.
  final int walkCycles;

  /// Null when paused.
  final DateTime? phaseEndsAt;

  /// Null when running. Negative when paused over (confirming only): minus the
  /// time over.
  final Duration? pausedRemaining;
  final DateTime lastControlAt;

  /// Controls applied so far, one for each that changed the session.
  final int controls;

  /// From the start of the phase to its current end, pauses excluded.
  final Duration phaseSpan;

  /// Set only when Skip asks for another phase than the normal next one.
  final Phase? askedPhase;

  /// The [walkCycles] that go with [askedPhase].
  final int? askedCycles;

  bool get isPaused => phaseEndsAt == null;

  /// [askedPhase], else the normal next phase.
  Phase get upcomingPhase => _upcoming.$1;

  /// Tells a tap on an old alert from one on the current state.
  String get control => '${lastControlAt.millisecondsSinceEpoch}-$controls';

  (Phase, int) get _upcoming => askedPhase == null
      ? _nextAfter(phase, walkCycles)
      : (askedPhase!, askedCycles ?? walkCycles);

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

  /// Confirming, and the phase end is at or before [now]; also when paused over.
  bool isOver(DateTime now) {
    if (!settings.confirmSwitches) return false;
    if (isPaused) return pausedRemaining! <= Duration.zero;
    return !phaseEndsAt!.isAfter(_utcMs(now));
  }

  /// Zero unless [isOver].
  Duration over(DateTime now) {
    if (!isOver(now)) return Duration.zero;
    return isPaused ? -pausedRemaining! : _utcMs(now).difference(phaseEndsAt!);
  }

  Duration remaining(DateTime now) {
    final left = isPaused
        ? pausedRemaining!
        : phaseEndsAt!.difference(_utcMs(now));
    return left.isNegative ? Duration.zero : left;
  }

  /// Time in the phase so far, including time over.
  Duration spent(DateTime now) => phaseSpan + over(now) - remaining(now);

  /// The session as of [now]. Confirming sessions never leave a phase by
  /// themselves.
  TimerSession at(DateTime now, {CatchUp catchUp = CatchUp.everyPhase}) {
    if (settings.confirmSwitches) return this;
    final n = _utcMs(now);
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
      controls: controls,
      phaseSpan: settings.lengthOf(next),
    );
  }

  TimerSession addTime(Duration by, DateTime now) {
    final n = _utcMs(now);
    final isLate = isOver(n);
    return TimerSession._(
      settings: settings,
      phase: phase,
      walkCycles: walkCycles,
      phaseEndsAt: isPaused
          ? null
          : isLate
              ? n.add(by)
              : phaseEndsAt!.add(by),
      pausedRemaining: !isPaused
          ? null
          : isLate
              ? by
              : pausedRemaining! + by,
      lastControlAt: n,
      controls: controls + 1,
      phaseSpan: isLate ? phaseSpan + over(n) + by : phaseSpan + by,
      askedPhase: askedPhase,
      askedCycles: askedCycles,
    );
  }

  /// Starts [upcomingPhase], in full from [now]. Paused stays paused.
  TimerSession switchPhase(DateTime now) {
    final n = _utcMs(now);
    final (next, cycles) = _upcoming;
    return _fresh(next, cycles, n);
  }

  /// Skips the upcoming phase: starts this phase again when the one after it
  /// is this phase, otherwise asks for the one after it.
  TimerSession skipUpcoming(DateTime now) {
    final n = _utcMs(now);
    final (u, c) = _upcoming;
    final (next, cycles) = _nextAfter(u, c);
    if (next == phase) return _fresh(phase, cycles, n);
    return TimerSession._(
      settings: settings,
      phase: phase,
      walkCycles: walkCycles,
      phaseEndsAt: phaseEndsAt,
      pausedRemaining: pausedRemaining,
      lastControlAt: n,
      controls: controls + 1,
      phaseSpan: phaseSpan,
      askedPhase: next,
      askedCycles: cycles,
    );
  }

  TimerSession _fresh(Phase next, int cycles, DateTime n) {
    final length = settings.lengthOf(next);
    return TimerSession._(
      settings: settings,
      phase: next,
      walkCycles: cycles,
      phaseEndsAt: isPaused ? null : n.add(length),
      pausedRemaining: isPaused ? length : null,
      lastControlAt: n,
      controls: controls + 1,
      phaseSpan: length,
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
      pausedRemaining: isOver(n) ? -over(n) : remaining(n),
      lastControlAt: n,
      controls: controls + 1,
      phaseSpan: phaseSpan,
      askedPhase: askedPhase,
      askedCycles: askedCycles,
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
      controls: controls + 1,
      phaseSpan: phaseSpan,
      askedPhase: askedPhase,
      askedCycles: askedCycles,
    );
  }

  /// The same session with other settings. Not a control. Without confirming
  /// there is no time over and no asked phase, so those are dropped.
  TimerSession withSettings(TimerSettings settings) {
    final confirms = settings.confirmSwitches;
    final paused = pausedRemaining;
    return TimerSession._(
      settings: settings,
      phase: phase,
      walkCycles: walkCycles,
      phaseEndsAt: phaseEndsAt,
      pausedRemaining: !confirms && paused != null && paused.isNegative
          ? Duration.zero
          : paused,
      lastControlAt: lastControlAt,
      controls: controls,
      phaseSpan: phaseSpan,
      askedPhase: confirms ? askedPhase : null,
      askedCycles: confirms ? askedCycles : null,
    );
  }

  Map<String, Object?> toJson() => {
        'version': 2,
        'settings': settings.toJson(),
        'phase': phase.name,
        'walkCycles': walkCycles,
        'phaseEndsAt': phaseEndsAt?.toIso8601String(),
        'pausedRemainingMs': pausedRemaining?.inMilliseconds,
        'lastControlAt': lastControlAt.toIso8601String(),
        'controls': controls,
        'phaseSpanMs': phaseSpan.inMilliseconds,
        'askedPhase': askedPhase?.name,
        'askedCycles': askedCycles,
      };

  /// Throws [FormatException] on missing or mistyped fields.
  factory TimerSession.fromJson(Map<String, Object?> json) {
    final settings = json['settings'];
    final phaseName = json['phase'];
    final cycles = json['walkCycles'];
    final ends = json['phaseEndsAt'];
    final paused = json['pausedRemainingMs'];
    final control = json['lastControlAt'];
    final controls = json['controls'];
    final span = json['phaseSpanMs'];
    final asked = json['askedPhase'];
    final askedCycles = json['askedCycles'];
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
    final parsed = TimerSettings.fromJson(settings);
    if (paused != null &&
        (paused is! int || (paused < 0 && !parsed.confirmSwitches))) {
      throw const FormatException('pausedRemainingMs not a non-negative int');
    }
    if ((ends == null) == (paused == null)) {
      throw const FormatException(
          'exactly one of phaseEndsAt and pausedRemainingMs is required');
    }
    if (controls != null && (controls is! int || controls < 0)) {
      throw const FormatException('controls not a non-negative int');
    }
    if (span != null && (span is! int || span < 0)) {
      throw const FormatException('phaseSpanMs not a non-negative int');
    }
    Phase? askedPhase;
    if (asked != null) {
      final match = Phase.values.where((p) => p.name == asked);
      if (match.isEmpty) throw const FormatException('askedPhase unknown');
      askedPhase = match.first;
      if (askedCycles is! int || askedCycles < 0) {
        throw const FormatException('askedCycles not a non-negative int');
      }
    }
    return TimerSession._(
      settings: parsed,
      phase: phase.first,
      walkCycles: cycles,
      phaseEndsAt: ends == null ? null : _utcMs(DateTime.parse(ends as String)),
      pausedRemaining: paused == null ? null : Duration(milliseconds: paused as int),
      lastControlAt: _utcMs(DateTime.parse(control)),
      controls: (controls as int?) ?? 0,
      phaseSpan: span == null
          ? parsed.lengthOf(phase.first)
          : Duration(milliseconds: span as int),
      askedPhase: askedPhase,
      askedCycles: askedPhase == null ? null : askedCycles as int,
    );
  }

  /// Reads JSON without `version`, as alpha.8 saved it: an automatic session.
  /// Throws [FormatException] like [TimerSession.fromJson].
  factory TimerSession.fromUnversioned(Map<String, Object?> json) {
    final settings = json['settings'];
    return TimerSession.fromJson({
      ...json,
      if (settings is Map<String, Object?>)
        'settings': {...settings, 'confirmSwitches': false},
    });
  }

  /// Reads a session saved by alpha.8 (JSON without `version`). Null when it
  /// had expired by [now]. Missed phases are replayed under the automatic rules,
  /// then the session is returned confirming. Throws [FormatException] like
  /// [TimerSession.fromJson], and when [json] has a version.
  static TimerSession? fromAlpha8(Map<String, Object?> json, DateTime now) {
    if (json.containsKey('version')) {
      throw const FormatException('not an alpha.8 session');
    }
    final old = TimerSession.fromUnversioned(json);
    final expired = !old.isPaused &&
        !_utcMs(now).isBefore(old.lastControlAt.add(_alpha8Limit));
    if (expired) return null;
    final replayed = old.at(now);
    return replayed.withSettings(
        replayed.settings.copyWith(confirmSwitches: true));
  }
}
