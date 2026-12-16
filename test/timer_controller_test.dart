import 'dart:async';

import 'package:Uptime/timer/reminder_plan.dart';
import 'package:Uptime/timer/timer_controller.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:Uptime/timer/timer_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final t0 = DateTime.utc(2026, 1, 1, 9);
DateTime m(int minutes) => t0.add(Duration(minutes: minutes));

class Call {
  Call(this.reminders, this.clearShown);
  final List<Reminder> reminders;
  final bool clearShown;
}

class FakeSink implements ReminderSink {
  final calls = <Call>[];
  bool fail = false;

  @override
  Future<void> replaceAll(List<Reminder> reminders,
      {bool clearShown = true}) async {
    calls.add(Call(reminders, clearShown));
    if (fail) throw Exception('sink failed');
  }
}

class ThrowingLoadStore extends MemoryTimerStore {
  @override
  Future<TimerSettings> loadSettings() async => throw Exception('bad file');

  @override
  Future<TimerSession?> loadSession() async => throw Exception('bad file');
}

class BlockedSink implements ReminderSink {
  final calls = <Call>[];
  final gate = Completer<void>();

  @override
  Future<void> replaceAll(List<Reminder> reminders,
      {bool clearShown = true}) {
    calls.add(Call(reminders, clearShown));
    return calls.length == 1 ? gate.future : Future.value();
  }
}

class FailingStore extends MemoryTimerStore {
  @override
  Future<void> saveSession(TimerSession? session) async {
    throw Exception('disk full');
  }
}

void main() {
  late DateTime now;
  late MemoryTimerStore store;
  late FakeSink sink;
  late TimerController c;

  TimerController make([TimerStore? s]) => TimerController(
      store: s ?? store, reminders: sink, clock: () => now);

  Future<Map<String, Object?>?> storedJson() async =>
      (await store.loadSession())?.toJson();

  List<Map<String, Object?>> planJson(List<Reminder> rs) => [
        for (final r in rs)
          {
            'id': r.id,
            'kind': r.kind,
            'at': r.at,
            'phase': r.phase,
            'ms': r.phaseEndMs
          }
      ];

  setUp(() {
    now = t0;
    store = MemoryTimerStore();
    sink = FakeSink();
    c = make();
  });

  tearDown(() => c.dispose());

  Future<void> expectInSync() async {
    await c.idle;
    expect(await storedJson(), c.session?.toJson());
    final s = c.session;
    final expected = s == null ? <Reminder>[] : planReminders(s, now);
    expect(planJson(sink.calls.last.reminders), planJson(expected));
  }

  test('every control updates both', () async {
    await c.load();
    c.start();
    await expectInSync();
    expect(sink.calls.last.reminders, isNotEmpty);
    now = m(2);
    c.addTime(const Duration(minutes: 5));
    await expectInSync();
    now = m(3);
    c.skip();
    await expectInSync();
    expect(c.session!.phase, Phase.stand);
    now = m(4);
    c.pause();
    await expectInSync();
    expect(sink.calls.last.reminders, isEmpty);
    now = m(5);
    c.resume();
    await expectInSync();
    expect(sink.calls.last.reminders, isNotEmpty);
    now = m(6);
    c.stop();
    await expectInSync();
    expect(sink.calls.last.reminders, isEmpty);
    expect(sink.calls.last.clearShown, isTrue);
    expect(c.session, isNull);
    expect(c.remaining, Duration.zero);
  });

  test('natural switch does not reschedule', () async {
    await c.load();
    c.start();
    await c.idle;
    final calls = sink.calls.length;
    now = m(30);
    c.refresh();
    await c.idle;
    expect(c.session!.phase, Phase.stand);
    expect(sink.calls.length, calls);
  });

  test('reopen and opening is not a control', () async {
    await c.load();
    c.start();
    await c.idle;
    final c2 = TimerController(
        store: store, reminders: sink = FakeSink(), clock: () => m(45));
    addTearDown(c2.dispose);
    await c2.load();
    expect(c2.session!.phase, Phase.stand);
    expect(c2.remaining, const Duration(minutes: 15));
    await c2.idle;
    expect(sink.calls.length, 1);
    expect(sink.calls.single.clearShown, isFalse);
    expect(c2.session!.expiresAt, m(480));
    await c2.idle;
    expect((await store.loadSession())!.expiresAt, m(480));
  });

  test('reopen after expiry clears the stored session', () async {
    await c.load();
    c.start();
    await c.idle;
    final c2 = TimerController(
        store: store, reminders: sink = FakeSink(), clock: () => m(500));
    addTearDown(c2.dispose);
    await c2.load();
    await c2.idle;
    expect(c2.session, isNull);
    expect(await store.loadSession(), isNull);
    expect(sink.calls, isEmpty);
  });

  test('load with no stored session clears orphaned reminders', () async {
    await c.load();
    await c.idle;
    expect(sink.calls.length, 1);
    expect(sink.calls.single.reminders, isEmpty);
    expect(sink.calls.single.clearShown, isFalse);
  });

  test('load survives stores whose loads throw', () async {
    final c2 = make(ThrowingLoadStore());
    addTearDown(c2.dispose);
    await c2.load();
    await c2.idle;
    expect(c2.settings.sitMinutes, 30);
    expect(c2.session, isNull);
    expect(sink.calls.single.clearShown, isFalse);
  });

  test('load does nothing once disposed', () async {
    final c2 = make();
    final f = c2.load();
    c2.dispose();
    await f;
    expect(sink.calls, isEmpty);
  });

  test('a blocked sink call does not hold up later saves or sink calls',
      () async {
    final blocked = BlockedSink();
    final c2 = TimerController(
        store: store, reminders: blocked, clock: () => now);
    addTearDown(c2.dispose);
    c2.start();
    await pumpEventQueue();
    expect(blocked.calls.length, 1);
    c2.stop();
    await pumpEventQueue();
    expect(await store.loadSession(), isNull);
    expect(blocked.calls.length, 2);
    expect(blocked.calls.last.reminders, isEmpty);
    blocked.gate.complete();
    await c2.idle;
  });

  test('expires while open', () async {
    await c.load();
    c.start();
    await c.idle;
    final calls = sink.calls.length;
    now = m(480);
    c.refresh();
    await c.idle;
    expect(c.session, isNull);
    expect(await store.loadSession(), isNull);
    expect(sink.calls.length, calls);
  });

  test('control on an expired session ends it without a sink call', () async {
    await c.load();
    c.start();
    await c.idle;
    final calls = sink.calls.length;
    now = m(481);
    c.addTime(const Duration(minutes: 5));
    await c.idle;
    expect(c.session, isNull);
    expect(await store.loadSession(), isNull);
    expect(sink.calls.length, calls);
  });

  test('snooze applies once', () async {
    await c.load();
    c.start();
    now = m(26);
    final end = m(30).millisecondsSinceEpoch;
    c.snooze(phaseEndMs: end, by: const Duration(minutes: 5));
    c.snooze(phaseEndMs: end, by: const Duration(minutes: 5));
    expect(c.remaining, const Duration(minutes: 9));
    await expectInSync();
  });

  test('stale snooze changes nothing', () async {
    c.snooze(phaseEndMs: m(30).millisecondsSinceEpoch,
        by: const Duration(minutes: 5));
    await c.idle;
    expect(c.session, isNull);
    expect(sink.calls, isEmpty);

    await c.load();
    c.start();
    await c.idle;
    final calls = sink.calls.length;
    now = m(31); // sit ended, stand now
    c.snooze(
        phaseEndMs: m(30).millisecondsSinceEpoch,
        by: const Duration(minutes: 5));
    expect(c.session!.phaseEndsAt, m(60));
    now = m(32);
    c.pause();
    await c.idle;
    final paused = sink.calls.length;
    c.snooze(
        phaseEndMs: m(60).millisecondsSinceEpoch,
        by: const Duration(minutes: 5));
    await c.idle;
    expect(c.remaining, const Duration(minutes: 28));
    expect(sink.calls.length, paused);
    expect(calls, lessThan(paused));
  });

  test('control after a missed boundary applies to the new phase', () async {
    await c.load();
    c.start();
    now = m(35);
    c.addTime(const Duration(minutes: 5));
    expect(c.session!.phase, Phase.stand);
    expect(c.session!.phaseEndsAt, m(65));
    await expectInSync();
  });

  test('settings persist, except useSeconds', () async {
    await c.load();
    c.updateSettings(const TimerSettings(
        walkEnabled: true, sitMinutes: 45, useSeconds: true));
    await c.idle;
    expect(c.settings.useSeconds, isTrue);
    final c2 = make();
    addTearDown(c2.dispose);
    await c2.load();
    expect(c2.settings.walkEnabled, isTrue);
    expect(c2.settings.sitMinutes, 45);
    expect(c2.settings.useSeconds, isFalse);
  });

  test('a saved session keeps its own useSeconds', () async {
    await c.load();
    c.updateSettings(const TimerSettings(useSeconds: true));
    c.start();
    await c.idle;
    final c2 = make();
    addTearDown(c2.dispose);
    await c2.load();
    expect(c2.session!.settings.useSeconds, isTrue);
    expect(c2.settings.useSeconds, isFalse);
  });

  test('settings edits leave a running session alone', () async {
    await c.load();
    c.start();
    now = m(1);
    final before = c.remaining;
    c.updateSettings(const TimerSettings(sitMinutes: 5, standMinutes: 5));
    expect(c.remaining, before);
    await c.idle;
    expect(sink.calls.length, 2);
  });

  test('walk turned off moves a walk start phase to sit', () async {
    await c.load();
    c.updateSettings(
        const TimerSettings(walkEnabled: true, startPhase: Phase.walk));
    c.updateSettings(c.settings.copyWith(walkEnabled: false));
    expect(c.settings.startPhase, Phase.sit);
    c.start();
    expect(c.session!.phase, Phase.sit);
  });

  test('rescheduleReminders replans without saving', () async {
    await c.load();
    c.start();
    await c.idle;
    final calls = sink.calls.length;
    now = m(10);
    final stored = await storedJson();
    c.rescheduleReminders();
    await c.idle;
    expect(sink.calls.length, calls + 1);
    expect(sink.calls.last.clearShown, isFalse);
    expect(planJson(sink.calls.last.reminders),
        planJson(planReminders(c.session!, now)));
    expect(await storedJson(), stored);
    expect(c.session!.lastControlAt, t0);

    c.pause();
    await c.idle;
    c.rescheduleReminders();
    await c.idle;
    expect(sink.calls.last.reminders, isEmpty);
    expect(sink.calls.last.clearShown, isFalse);
  });

  test('rescheduleReminders without a session does nothing', () async {
    await c.load();
    await c.idle;
    sink.calls.clear();
    c.rescheduleReminders();
    await c.idle;
    expect(sink.calls, isEmpty);
  });

  test('failing save or sink does not break the controls', () async {
    final bad = FailingStore();
    final c2 = make(bad);
    addTearDown(c2.dispose);
    sink.fail = true;
    await c2.load();
    c2.start();
    c2.addTime(const Duration(minutes: 1));
    await c2.idle;
    expect(c2.session, isNotNull);
    expect(sink.calls.length, 3);
    c2.stop();
    await c2.idle;
    expect(c2.session, isNull);
  });

  test('notifies listeners on controls', () async {
    var n = 0;
    c.addListener(() => n++);
    await c.load();
    c.start();
    expect(n, greaterThan(0));
  });

  group('PrefsTimerStore', () {
    test('corrupt values give defaults and null', () async {
      SharedPreferences.setMockInitialValues({
        'timer_settings': 'not json',
        'timer_session': 'not json',
      });
      final s = PrefsTimerStore();
      expect((await s.loadSettings()).sitMinutes, 30);
      expect(await s.loadSession(), isNull);
    });

    test('wrong shape or type gives defaults and null', () async {
      for (final v in <Object>['[1,2]', '"x"', '{"phase":"sit"}', 5, true]) {
        SharedPreferences.setMockInitialValues({
          'timer_settings': v,
          'timer_session': v,
        });
        final s = PrefsTimerStore();
        expect((await s.loadSettings()).sitMinutes, 30);
        expect(await s.loadSession(), isNull);
      }
    });

    test('round trip, and null clears', () async {
      SharedPreferences.setMockInitialValues({});
      final s = PrefsTimerStore();
      final session = TimerSession.start(const TimerSettings(), t0);
      await s.saveSession(session);
      await s.saveSettings(const TimerSettings(sitMinutes: 20));
      expect((await s.loadSession())!.toJson(), session.toJson());
      expect((await s.loadSettings()).sitMinutes, 20);
      await s.saveSession(null);
      expect(await s.loadSession(), isNull);
    });
  });
}
