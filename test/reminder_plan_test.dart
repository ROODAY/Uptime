import 'package:Uptime/timer/reminder_plan.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:flutter_test/flutter_test.dart';

final t0 = DateTime.utc(2026, 1, 1, 9);
DateTime m(int minutes) => t0.add(Duration(minutes: minutes));

void main() {
  List<Reminder> plan(TimerSession s, {DateTime? now}) =>
      planReminders(s, now ?? t0);

  test('first reminders', () {
    final r = plan(TimerSession.start(const TimerSettings(), t0));
    expect(r[0].id, 1);
    expect(r[0].kind, ReminderKind.warning);
    expect(r[0].at, m(25));
    expect(r[0].phase, Phase.sit);
    expect(r[0].clearAfter, const Duration(minutes: 5));
    expect(r[0].phaseEndMs, m(30).millisecondsSinceEpoch);
    expect(r[0].useSeconds, isFalse);
    expect(r[0].title, 'Phase ending soon');
    expect(r[0].body, 'Current phase (Sit) will end soon. Delay?');
    expect(r[1].id, 2);
    expect(r[1].kind, ReminderKind.phaseSwitch);
    expect(r[1].at, m(30));
    expect(r[1].phase, Phase.stand);
    expect(r[1].clearAfter, const Duration(minutes: 30));
    expect(r[1].phaseEndMs, isNull);
    expect(r[1].title, 'Phase switched');
    expect(r[1].body, "It's time to Stand!");
  });

  test('useSeconds is copied from the settings', () {
    final r = plan(TimerSession.start(
        const TimerSettings(useSeconds: true, sitMinutes: 600), t0));
    expect(r.first.useSeconds, isTrue);
  });

  test('ends with stopped', () {
    final r = plan(TimerSession.start(const TimerSettings(), t0));
    expect(r.last.kind, ReminderKind.stopped);
    expect(r.last.at, m(480));
    expect(r.last.clearAfter, isNull);
    expect(r.last.title, 'Uptime has stopped');
    expect(r.last.body,
        'No activity for 8 hours. Open the app to start again.');
    expect(r.where((e) => e.at.isAfter(m(480)) || e.at == m(480)).length, 1);
    expect(
        r.where((e) =>
            e.kind == ReminderKind.warning &&
            e.phaseEndMs! >= m(480).millisecondsSinceEpoch),
        isEmpty);
  });

  test('last switch clears at expiry', () {
    final r = plan(TimerSession.start(const TimerSettings(), t0));
    final last = r.lastWhere((e) => e.kind == ReminderKind.phaseSwitch);
    expect(last.at, m(450));
    expect(last.clearAfter, const Duration(minutes: 30));
  });

  test('one switch per boundary', () {
    final r = plan(TimerSession.start(const TimerSettings(), t0));
    final times = r
        .where((e) => e.kind == ReminderKind.phaseSwitch)
        .map((e) => e.at)
        .toList();
    expect(times.toSet().length, times.length);
    expect(times, [for (var i = 30; i <= 450; i += 30) m(i)]);
    expect([for (final e in r) e.id], [for (var i = 1; i <= r.length; i++) i]);
  });

  test('paused', () {
    final s = TimerSession.start(const TimerSettings(), t0).pause(m(3));
    expect(plan(s, now: m(4)), isEmpty);
  });

  test('warnings off', () {
    final r = plan(TimerSession.start(
        const TimerSettings(warningEnabled: false), t0));
    expect(r.where((e) => e.kind == ReminderKind.warning), isEmpty);
    expect(r.first.kind, ReminderKind.phaseSwitch);
  });

  test('phase not longer than warning', () {
    final r = plan(TimerSession.start(
        const TimerSettings(sitMinutes: 5, warningTime: 5), t0));
    expect(
        r.where((e) =>
            e.kind == ReminderKind.warning && e.phase == Phase.sit),
        isEmpty);
    expect(r.first.kind, ReminderKind.phaseSwitch);
    expect(r.first.at, m(5));
  });

  test('warning moment already passed', () {
    final s = TimerSession.start(const TimerSettings(), t0)
        .pause(m(27))
        .resume(m(40));
    final r = plan(s, now: m(40));
    expect(
        r.where((e) => e.kind == ReminderKind.warning && e.at.isBefore(m(43))),
        isEmpty);
    expect(r.first.kind, ReminderKind.phaseSwitch);
    expect(r.first.at, m(43));
  });

  test('added time brings a warning', () {
    final s = TimerSession.start(
            const TimerSettings(sitMinutes: 5, warningTime: 5), t0)
        .addTime(const Duration(minutes: 10), m(1));
    final r = plan(s, now: m(1));
    expect(r.first.kind, ReminderKind.warning);
    expect(r.first.phase, Phase.sit);
    expect(r.first.at, m(10));
    expect(r.first.clearAfter, const Duration(minutes: 5));
  });

  test('densest normal case', () {
    final r = plan(TimerSession.start(
        const TimerSettings(
          sitMinutes: 5,
          standMinutes: 5,
          walkEnabled: true,
          walkMinutes: 2,
          walkFrequency: 1,
          warningTime: 1,
        ),
        t0));
    expect(r.length, lessThanOrEqualTo(400));
    expect(r.last.kind, ReminderKind.stopped);
    expect(r.last.at, m(480));
    expect(r.where((e) => e.kind == ReminderKind.phaseSwitch).last.at,
        m(480 - 2));
  });

  test('seconds mode is capped', () {
    final r = plan(TimerSession.start(
        const TimerSettings(
            sitMinutes: 5, standMinutes: 5, useSeconds: true),
        t0));
    expect(r.length, 400);
    expect(r.last.kind, ReminderKind.stopped);
    expect(r.last.at, m(480));
    expect(r.last.id, 400);
    expect(r[398].at.isBefore(m(480)), isTrue);
  });

  test('expired session has no reminders', () {
    final s = TimerSession.start(const TimerSettings(), t0);
    expect(plan(s, now: m(480)), isEmpty);
  });
}
