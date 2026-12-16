import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:Uptime/timer/timer_session.dart';

final t0 = DateTime.utc(2026, 1, 1, 9);
DateTime m(int n) => t0.add(Duration(minutes: n));

TimerSession fresh([TimerSettings settings = const TimerSettings()]) =>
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
    final s = fresh().addTime(const Duration(minutes: 10), m(5)).at(m(6))!;
    expect(s.remaining(m(6)), const Duration(minutes: 34));
  });

  test('skip', () {
    final s = fresh().skip(m(10));
    expect(s.phase, Phase.stand);
    expect(s.phaseEndsAt, m(40));
  });

  test('pause holds time', () {
    final s = fresh().pause(m(10));
    expect(s.at(m(100))!.remaining(m(100)), const Duration(minutes: 20));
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
    final s = fresh().pause(m(10)).skip(m(11));
    expect(s.isPaused, isTrue);
    expect(s.phase, Phase.stand);
    expect(s.remaining(m(11)), const Duration(minutes: 30));
  });

  test('catches up over many phases', () {
    final s = fresh().at(m(95))!;
    expect(s.phase, Phase.stand);
    expect(s.phaseEndsAt, m(120));
  });

  test('exact boundary', () {
    final s = fresh().at(m(30))!;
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

  test('expiry', () {
    expect(fresh().at(m(479)), isNotNull);
    expect(fresh().at(m(480)), isNull);
  });

  test('control extends expiry', () {
    final s = fresh().skip(m(60));
    expect(s.at(m(500)), isNotNull);
    expect(s.at(m(540)), isNull);
  });

  test('paused never expires', () {
    final s = fresh().pause(m(10));
    expect(s.at(t0.add(const Duration(days: 30))), isNotNull);
  });

  test('useSeconds', () {
    final s = fresh(const TimerSettings(useSeconds: true));
    expect(s.remaining(t0), const Duration(seconds: 30));
    expect(s.at(t0.add(const Duration(seconds: 30)))!.phase, Phase.stand);
  });

  test('JSON round trip', () {
    for (final settings in [
      const TimerSettings(),
      const TimerSettings(useSeconds: true, walkEnabled: true),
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
        expect(back.at(later)?.phase, s.at(later)?.phase);
        expect(back.at(later)?.remaining(later), s.at(later)?.remaining(later));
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
    json['settings'] = {'sitMinutes': 0, 'standMinutes': 0};
    final loaded = TimerSession.fromJson(json);
    expect(loaded.settings.sitMinutes, 30);
    expect(loaded.at(m(95)), isNotNull);
  }, timeout: const Timeout(Duration(seconds: 5)));

  test('negative walkCycles or pausedRemainingMs is rejected', () {
    final running = fresh().toJson()..['walkCycles'] = -1;
    expect(() => TimerSession.fromJson(running), throwsFormatException);
    final paused = fresh().pause(m(1)).toJson()..['pausedRemainingMs'] = -1;
    expect(() => TimerSession.fromJson(paused), throwsFormatException);
  });
}
