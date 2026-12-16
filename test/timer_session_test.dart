import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:Uptime/timer/timer_session.dart';

final t0 = DateTime.utc(2026, 1, 1, 9);
DateTime m(int n) => t0.add(Duration(minutes: n));

const auto = TimerSettings(confirmSwitches: false);

TimerSession fresh([TimerSettings settings = auto]) =>
    TimerSession.start(settings, t0);

void main() {
  test('start', () {
    final s = fresh();
    expect(s.phase, Phase.sit);
    expect(s.remaining(t0), const Duration(minutes: 30));
    expect(s.remaining(m(10)), const Duration(minutes: 20));
  });

  test('start on walk', () {
    final s = fresh(const TimerSettings(
        walkEnabled: true, startPhase: Phase.walk));
    expect(s.phase, Phase.walk);
    expect(s.remaining(t0), const Duration(minutes: 5));
    expect(s.onPhaseEnd().phase, Phase.sit);
  });

  test('added time survives a resync', () {
    final s = fresh().addTime(const Duration(minutes: 10), m(5)).at(m(6));
    expect(s.remaining(m(6)), const Duration(minutes: 34));
  });

  test('skip', () {
    final s = fresh().switchPhase(m(10));
    expect(s.phase, Phase.stand);
    expect(s.phaseEndsAt, m(40));
  });

  test('pause holds time', () {
    final s = fresh().pause(m(10));
    expect(s.at(m(100)).remaining(m(100)), const Duration(minutes: 20));
  });

  test('resume', () {
    final s = fresh().pause(m(10)).resume(m(100));
    expect(s.phaseEndsAt, m(120));
  });

  test('add while paused', () {
    final s = fresh().pause(m(10)).addTime(const Duration(minutes: 5), m(11));
    expect(s.isPaused, isTrue);
    expect(s.remaining(m(50)), const Duration(minutes: 25));
  });

  test('skip while paused', () {
    final s = fresh().pause(m(10)).switchPhase(m(11));
    expect(s.isPaused, isTrue);
    expect(s.phase, Phase.stand);
    expect(s.remaining(m(11)), const Duration(minutes: 30));
  });

  test('catches up over many phases', () {
    final s = fresh().at(m(95));
    expect(s.phase, Phase.stand);
    expect(s.phaseEndsAt, m(120));
  });

  test('exact boundary', () {
    final s = fresh().at(m(30));
    expect(s.phase, Phase.stand);
    expect(s.remaining(m(30)), const Duration(minutes: 30));
  });

  test('walk every 2 cycles', () {
    var s = fresh(const TimerSettings(walkEnabled: true));
    final phases = <Phase>[s.phase];
    for (var i = 0; i < 5; i++) {
      s = s.onPhaseEnd();
      phases.add(s.phase);
    }
    expect(phases,
        [Phase.sit, Phase.stand, Phase.sit, Phase.stand, Phase.walk, Phase.sit]);
  });

  test('useSeconds', () {
    final s = fresh(auto.copyWith(useSeconds: true));
    expect(s.remaining(t0), const Duration(seconds: 30));
    expect(s.at(t0.add(const Duration(seconds: 30))).phase, Phase.stand);
  });

  test('JSON round trip', () {
    for (final settings in [
      auto,
      auto.copyWith(useSeconds: true, walkEnabled: true),
    ]) {
      for (final s in [fresh(settings), fresh(settings).pause(m(1))]) {
        final back = TimerSession.fromJson(
            jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>);
        expect(back.isPaused, s.isPaused);
        expect(back.phase, s.phase);
        expect(back.phaseEndsAt, s.phaseEndsAt);
        expect(back.pausedRemaining, s.pausedRemaining);
        expect(back.settings.useSeconds, settings.useSeconds);
        final later = t0.add(const Duration(minutes: 95));
        expect(back.at(later).phase, s.at(later).phase);
        expect(back.at(later).remaining(later), s.at(later).remaining(later));
      }
    }
  });

  test('bad JSON', () {
    expect(() => TimerSession.fromJson({}), throwsFormatException);
    expect(TimerSettings.fromJson({}).sitMinutes, 30);
    expect(TimerSettings.fromJson({}).walkEnabled, isFalse);
  });

  test('walk start without walk', () {
    final s = TimerSettings.fromJson({'startPhase': 'walk', 'walkEnabled': false});
    expect(s.startPhase, Phase.sit);
  });

  test('settings JSON values below 1 use the defaults', () {
    final s = TimerSettings.fromJson({
      'sitMinutes': 0,
      'standMinutes': -3,
      'walkMinutes': 0,
      'walkFrequency': 0,
      'warningTime': -1,
    });
    expect(s.sitMinutes, 30);
    expect(s.standMinutes, 30);
    expect(s.walkMinutes, 5);
    expect(s.walkFrequency, 2);
    expect(s.warningTime, 5);
  });

  test('a loaded session with zero-length phases still resolves', () {
    final json = fresh().toJson();
    json['settings'] = {
      'sitMinutes': 0,
      'standMinutes': 0,
      'confirmSwitches': false,
    };
    final loaded = TimerSession.fromJson(json);
    expect(loaded.settings.sitMinutes, 30);
    expect(loaded.at(m(95)).phase, Phase.stand);
  }, timeout: const Timeout(Duration(seconds: 5)));

  test('negative walkCycles or pausedRemainingMs is rejected', () {
    final running = fresh().toJson()..['walkCycles'] = -1;
    expect(() => TimerSession.fromJson(running), throwsFormatException);
    final paused = fresh().pause(m(1)).toJson()..['pausedRemainingMs'] = -1;
    expect(() => TimerSession.fromJson(paused), throwsFormatException);
  });

  group('confirming', () {
    const c = TimerSettings(confirmSwitches: true);
    const w = TimerSettings(
        confirmSwitches: true, walkEnabled: true, walkFrequency: 1);

    Map<String, Object?> alpha8Json({required DateTime start}) => {
          'settings': {
            'sitMinutes': 30,
            'standMinutes': 30,
            'walkEnabled': false,
            'walkMinutes': 5,
            'walkFrequency': 2,
            'startPhase': 'sit',
            'warningEnabled': true,
            'warningTime': 5,
            'keepScreenOn': false,
            'useSeconds': false,
          },
          'phase': 'sit',
          'walkCycles': 0,
          'phaseEndsAt': start.add(const Duration(minutes: 30)).toIso8601String(),
          'pausedRemainingMs': null,
          'lastControlAt': start.toIso8601String(),
        };

    test('confirming stays in the phase and counts over', () {
      final s = TimerSession.start(c, t0).at(m(90));
      expect(s.phase, Phase.sit);
      expect(s.remaining(m(90)), Duration.zero);
      expect(s.over(m(90)), const Duration(minutes: 60));
      expect(s.isOver(m(90)), isTrue);
      expect(s.isOver(m(10)), isFalse);
      expect(s.over(m(10)), Duration.zero);
      expect(s.spent(m(90)), const Duration(minutes: 90));
      expect(s.spent(m(10)), const Duration(minutes: 10));
    });

    test('a late switch gives the next phase its full length', () {
      final s = TimerSession.start(c, t0).switchPhase(m(40));
      expect((s.phase, s.phaseEndsAt), (Phase.stand, m(70)));
      expect(s.phaseSpan, const Duration(minutes: 30));
    });

    test('skipping a stand starts a fresh sit', () {
      final s = TimerSession.start(c, t0).skipUpcoming(m(40));
      expect((s.phase, s.phaseEndsAt, s.askedPhase), (Phase.sit, m(70), null));
    });

    test('skipping a stand with a walk due asks for the walk', () {
      final s = TimerSession.start(w, t0).skipUpcoming(m(40));
      expect((s.phase, s.phaseEndsAt, s.upcomingPhase),
          (Phase.sit, m(30), Phase.walk));
      final again = s.skipUpcoming(m(41));
      expect((again.phase, again.phaseEndsAt), (Phase.sit, m(71)));
      expect(again.askedPhase, isNull);
      expect(s.switchPhase(m(41)).phase, Phase.walk);
      expect(s.switchPhase(m(41)).askedPhase, isNull);
    });

    test('skipping a walk while standing asks for the sit', () {
      final s = TimerSession.start(w, t0).switchPhase(m(30)).skipUpcoming(m(61));
      expect((s.phase, s.upcomingPhase), (Phase.stand, Phase.sit));
    });

    test('pause while over freezes the time over', () {
      final s = TimerSession.start(c, t0).pause(m(40));
      expect(s.over(m(500)), const Duration(minutes: 10));
      expect(s.resume(m(500)).over(m(502)), const Duration(minutes: 12));
    });

    test('add time while over counts from now', () {
      final s =
          TimerSession.start(c, t0).addTime(const Duration(minutes: 5), m(40));
      expect(s.phaseEndsAt, m(45));
      expect(s.phaseSpan, const Duration(minutes: 45));
    });

    test('add time before the end moves both', () {
      final s =
          TimerSession.start(c, t0).addTime(const Duration(minutes: 5), m(10));
      expect(s.phaseEndsAt, m(35));
      expect(s.phaseSpan, const Duration(minutes: 35));
    });

    test('controls while paused and over stay paused', () {
      final p = TimerSession.start(c, t0).pause(m(40));
      expect(p.switchPhase(m(50)).pausedRemaining, const Duration(minutes: 30));
      expect(p.addTime(const Duration(minutes: 5), m(50)).pausedRemaining,
          const Duration(minutes: 5));
      expect(p.skipUpcoming(m(50)).pausedRemaining, const Duration(minutes: 30));
    });

    test('every control counts, a no-op pause or resume does not', () {
      var s = TimerSession.start(c, t0);
      expect(s.controls, 0);
      expect(s.control, '${t0.millisecondsSinceEpoch}-0');
      s = s.addTime(const Duration(minutes: 1), m(1));
      expect(s.controls, 1);
      s = s.resume(m(2));
      expect(s.controls, 1);
      s = s.pause(m(3));
      expect(s.controls, 2);
      s = s.pause(m(4));
      expect(s.controls, 2);
      s = s.resume(m(5));
      expect(s.controls, 3);
      s = s.skipUpcoming(m(6));
      expect(s.controls, 4);
      s = s.switchPhase(m(7));
      expect(s.controls, 5);
      expect(s.control, '${m(7).millisecondsSinceEpoch}-5');
    });

    test('withSettings swaps the settings only', () {
      final s = TimerSession.start(c, t0).withSettings(c.copyWith(sitMinutes: 10));
      expect(s.settings.sitMinutes, 10);
      expect(s.phaseEndsAt, m(30));
      expect(s.controls, 0);
    });

    test('turning confirming off drops what only confirming has', () {
      final off = w.copyWith(confirmSwitches: false);
      final over = TimerSession.start(w, t0).skipUpcoming(m(40)).pause(m(40));
      expect(over.pausedRemaining, const Duration(minutes: -10));
      final s = over.withSettings(off);
      expect(s.pausedRemaining, Duration.zero);
      expect((s.askedPhase, s.askedCycles), (null, null));
      expect(s.upcomingPhase, Phase.stand);
      expect(TimerSession.fromJson(s.toJson()).toJson(), s.toJson());

      final kept = over.withSettings(w.copyWith(sitMinutes: 10));
      expect(kept.pausedRemaining, const Duration(minutes: -10));
      expect(kept.askedPhase, Phase.walk);
      final early = TimerSession.start(c, t0).pause(m(10)).withSettings(off);
      expect(early.pausedRemaining, const Duration(minutes: 20));
    });

    test('settings confirm unless told otherwise', () {
      expect(const TimerSettings().confirmSwitches, isTrue);
      expect(TimerSettings.fromJson({}).confirmSwitches, isTrue);
      expect(TimerSettings.fromJson({'confirmSwitches': false}).confirmSwitches,
          isFalse);
    });

    test('alpha.8: a negative paused time is not valid', () {
      final json = alpha8Json(start: t0)
        ..['phaseEndsAt'] = null
        ..['pausedRemainingMs'] = -1;
      expect(() => TimerSession.fromAlpha8(json, m(1)), throwsFormatException);
    });

    test('alpha.8: replays missed phases, then confirms', () {
      final s = TimerSession.fromAlpha8(alpha8Json(start: t0), m(70))!;
      expect((s.phase, s.phaseEndsAt, s.settings.confirmSwitches),
          (Phase.sit, m(90), true));
      expect(TimerSession.fromAlpha8(alpha8Json(start: t0), m(480)), isNull);
    });

    test('alpha.8: a paused session is kept, confirming', () {
      final json = alpha8Json(start: t0)
        ..['phaseEndsAt'] = null
        ..['pausedRemainingMs'] = const Duration(minutes: 7).inMilliseconds;
      final s = TimerSession.fromAlpha8(json, m(5000))!;
      expect(s.isPaused, isTrue);
      expect(s.pausedRemaining, const Duration(minutes: 7));
      expect(s.settings.confirmSwitches, isTrue);
    });

    test('automatic catches up over 30 days', () {
      final s = TimerSession.start(c.copyWith(confirmSwitches: false), t0)
          .at(t0.add(const Duration(days: 30)), catchUp: CatchUp.everyPhase);
      expect(s.phaseEndsAt!.isAfter(t0.add(const Duration(days: 30))), isTrue);
    });

    test('JSON round trip keeps every new field', () {
      final s = TimerSession.start(w.copyWith(nudgeMinutes: 7), t0)
          .addTime(const Duration(minutes: 3), m(1))
          .skipUpcoming(m(2));
      final json = jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>;
      expect(json['version'], 2);
      final back = TimerSession.fromJson(json);
      expect(back.controls, s.controls);
      expect(back.phaseSpan, s.phaseSpan);
      expect(back.askedPhase, Phase.walk);
      expect(back.askedCycles, 0);
      expect(back.settings.confirmSwitches, isTrue);
      expect(back.settings.nudgeMinutes, 7);
      expect(back.toJson(), s.toJson());
    });

    test('missing new fields fall back', () {
      final json = TimerSession.start(c, t0).toJson()
        ..remove('phaseSpanMs')
        ..remove('controls');
      final back = TimerSession.fromJson(json);
      expect(back.phaseSpan, const Duration(minutes: 30));
      expect(back.controls, 0);
    });

    test('negative pausedRemainingMs needs confirming', () {
      final over = TimerSession.start(c, t0).pause(m(40));
      expect(over.pausedRemaining, const Duration(minutes: -10));
      expect(TimerSession.fromJson(over.toJson()).pausedRemaining,
          const Duration(minutes: -10));
      final json = TimerSession.start(auto, t0)
          .pause(m(1))
          .toJson()
        ..['pausedRemainingMs'] = -1;
      expect(() => TimerSession.fromJson(json), throwsFormatException);
    });
  });
}
