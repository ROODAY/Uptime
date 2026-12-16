import 'dart:async';
import 'dart:convert';

import 'package:Uptime/android_timer.dart' show handleTap;
import 'package:Uptime/timer/alert_schedule.dart';
import 'package:Uptime/timer/alert_tap.dart';
import 'package:Uptime/timer/timer_controller.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:Uptime/timer/timer_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_shared_store.dart';

final t0 = DateTime.utc(2026, 1, 1, 9);
DateTime m(int minutes) => t0.add(Duration(minutes: minutes));

const auto = TimerSettings(confirmSwitches: false);
const walks = TimerSettings(walkEnabled: true, walkFrequency: 1);

class Call {
  Call(this.schedule, this.clearShown, this.show);
  final AlertSchedule schedule;
  final bool clearShown;
  final Alert? show;
}

class FakeSink implements ReminderSink {
  final calls = <Call>[];
  bool fail = false;

  @override
  Future<void> follow(AlertSchedule schedule,
      {bool clearShown = true, Alert? show}) async {
    calls.add(Call(schedule, clearShown, show));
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
  Future<void> follow(AlertSchedule schedule,
      {bool clearShown = true, Alert? show}) {
    calls.add(Call(schedule, clearShown, show));
    return calls.length == 1 ? gate.future : Future.value();
  }
}

/// Saves only once [gate] completes.
class SlowStore extends MemoryTimerStore {
  final gate = Completer<void>();

  @override
  Future<void> saveSession(TimerSession? session) async {
    await gate.future;
    return super.saveSession(session);
  }
}

class FakeFollower implements SessionFollower {
  final sessions = <TimerSession?>[];

  @override
  CatchUp get catchUp => CatchUp.everyPhase;

  @override
  void follow(TimerSession? session, SessionEvent event) =>
      sessions.add(session);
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

  Matcher sameSchedule(AlertSchedule schedule) => isA<AlertSchedule>()
      .having((x) => x.toJson(), 'JSON', schedule.toJson());
  final isEmptySchedule = sameSchedule(AlertSchedule.empty);

  AlertTap tapFor(AlertAction action, DateTime at) => AlertTap(
        action: action,
        control: c.session!.control,
        phaseEndMs: c.session!.phaseEndsAt!.millisecondsSinceEpoch,
        at: at,
      );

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
    expect(sink.calls.last.schedule,
        sameSchedule(s == null ? AlertSchedule.empty : planAlerts(s, now)));
  }

  test('every control updates both', () async {
    await c.load();
    c.start();
    await expectInSync();
    expect(sink.calls.last.schedule.once, isNotEmpty);
    now = m(2);
    c.addTime(const Duration(minutes: 5));
    await expectInSync();
    now = m(3);
    c.switchPhase();
    await expectInSync();
    expect(c.session!.phase, Phase.stand);
    now = m(4);
    c.pause();
    await expectInSync();
    expect(sink.calls.last.schedule, isEmptySchedule);
    now = m(5);
    c.resume();
    await expectInSync();
    expect(sink.calls.last.schedule.once, isNotEmpty);
    now = m(6);
    c.stop();
    await expectInSync();
    expect(sink.calls.last.schedule, isEmptySchedule);
    expect(sink.calls.last.clearShown, isTrue);
    expect(c.session, isNull);
    expect(c.remaining, Duration.zero);
  });

  test('natural switch does not reschedule, and its alert is still due',
      () async {
    await c.load();
    c.updateSettings(auto);
    c.start();
    await c.idle;
    final calls = sink.calls.length;
    now = m(30);
    c.refresh();
    await c.idle;
    expect(c.session!.phase, Phase.stand);
    expect(sink.calls.length, calls);
    final due = sink.calls.last.schedule.due(now, handled: m(29))!;
    expect((due.kind, due.title), (AlertKind.phaseSwitch, 'Time to stand'));
  });

  test('reopen and opening is not a control', () async {
    await c.load();
    c.updateSettings(auto);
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
    expect(c2.session!.control, c.session!.control);
    expect((await store.loadSession())!.lastControlAt, t0);
  });

  test('load with no stored session clears orphaned reminders', () async {
    await c.load();
    await c.idle;
    expect(sink.calls.length, 1);
    expect(sink.calls.single.schedule, isEmptySchedule);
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
    expect(blocked.calls.last.schedule, isEmptySchedule);
    blocked.gate.complete();
    await c2.idle;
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
    c.updateSettings(auto);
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
    c.updateSettings(auto);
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
    expect(sink.calls.last.schedule, sameSchedule(planAlerts(c.session!, now)));
    expect(await storedJson(), stored);
    expect(c.session!.lastControlAt, t0);

    c.pause();
    await c.idle;
    c.rescheduleReminders();
    await c.idle;
    expect(sink.calls.last.schedule, isEmptySchedule);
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

  group('confirming', () {
    test('a session outlives 8 hours, with nudges still planned', () async {
      await c.load();
      c.start();
      await c.idle;
      now = m(9 * 60);
      c.refresh();
      expect(c.session!.phase, Phase.sit);
      expect(c.session!.over(now), const Duration(minutes: 510));
      final schedule = sink.calls.last.schedule;
      expect(schedule.nextAfter(now), m(9 * 60 + 5));
      expect(schedule.due(now, handled: m(9 * 60 - 1))!.body(now),
          "You're 510 min over.");
      c.rescheduleReminders();
      await c.idle;
      expect(sink.calls.last.schedule.nextAfter(now), m(9 * 60 + 5));
    });

    test('an automatic session outlives 8 hours too', () async {
      await c.load();
      c.updateSettings(auto);
      c.start();
      await c.idle;
      now = m(9 * 60 + 10);
      c.refresh();
      expect((c.session!.phase, c.remaining),
          (Phase.sit, const Duration(minutes: 20)));
      expect(sink.calls.last.schedule.nextAfter(now), m(9 * 60 + 25));
    });

    test('switching 10 min over plans the stand from now', () async {
      await c.load();
      c.start();
      now = m(40);
      c.switchPhase();
      expect((c.session!.phase, c.session!.phaseEndsAt), (Phase.stand, m(70)));
      await expectInSync();
      final schedule = sink.calls.last.schedule;
      expect([for (final a in schedule.once) a.at], [m(65), m(70)]);
      expect(sink.calls.last.clearShown, isTrue);
      expect(sink.calls.last.show, isNull);
    });

    for (final byTap in [false, true]) {
      test('Skip with a walk due, ${byTap ? 'on an alert' : 'in the app'}',
          () async {
        await c.load();
        c.updateSettings(walks);
        c.start();
        now = m(42);
        byTap ? c.tap(tapFor(AlertAction.skip, now)) : c.skipUpcoming();
        expect(c.session!.phase, Phase.sit);
        expect(c.session!.upcomingPhase, Phase.walk);
        await expectInSync();
        expect(sink.calls.last.clearShown, isTrue);
        final show = sink.calls.last.show;
        if (byTap) {
          expect(show!.title, 'Time to walk');
          expect(show.body(now), "You've been sitting for 42 min.");
          expect(show.control, c.session!.control);
        } else {
          expect(show, isNull);
        }
      });
    }

    test('a tapped Skip that starts a fresh phase shows nothing', () async {
      await c.load();
      c.start();
      now = m(42);
      c.tap(tapFor(AlertAction.skip, now));
      expect(c.session!.phaseEndsAt, m(72));
      await expectInSync();
      expect(sink.calls.last.show, isNull);
    });

    test('a tap delivered twice applies once', () async {
      await c.load();
      c.updateSettings(walks);
      c.start();
      now = m(31);
      final tap = tapFor(AlertAction.skip, now);
      c.tap(tap);
      await c.idle;
      final calls = sink.calls.length;
      final after = c.session!.toJson();
      now = m(32);
      c.tap(tap);
      await c.idle;
      expect(c.session!.toJson(), after);
      expect(await storedJson(), after);
      expect(sink.calls.length, calls);
    });

    test('a tap counts from when it was made', () async {
      await c.load();
      c.start();
      now = m(33);
      c.tap(tapFor(AlertAction.switchPhase, m(32)));
      expect((c.session!.phase, c.session!.phaseEndsAt), (Phase.stand, m(62)));
      await expectInSync();
    });

    test('a tap without a session does nothing', () async {
      await c.load();
      await c.idle;
      sink.calls.clear();
      c.tap(AlertTap(
          action: AlertAction.pause, control: 'x-1', phaseEndMs: 1, at: now));
      await c.idle;
      expect(c.session, isNull);
      expect(sink.calls, isEmpty);
    });

    test('reopening shows it over, leaving shown alerts', () async {
      await c.load();
      c.start();
      await c.idle;
      final c2 = TimerController(
          store: store, reminders: sink = FakeSink(), clock: () => m(47));
      addTearDown(c2.dispose);
      await c2.load();
      await c2.idle;
      expect(c2.session!.phase, Phase.sit);
      expect(c2.session!.over(m(47)), const Duration(minutes: 17));
      expect(sink.calls.single.clearShown, isFalse);
      expect(sink.calls.single.show, isNull);
      expect(sink.calls.single.schedule.nextAfter(m(47)), m(50));
    });

    test('an alert that comes due during the save is shown', () async {
      final slow = SlowStore();
      final c2 = make(slow);
      addTearDown(c2.dispose);
      c2.start();
      now = m(30);
      slow.gate.complete();
      await c2.idle;
      expect(sink.calls.single.show!.kind, AlertKind.phaseOver);
    });
  });

  group('with a shared store', () {
    late FakeBackend backend;
    late FakeSharedStore app;
    late FakeSharedStore background;

    setUp(() async {
      backend = FakeBackend();
      app = backend.open();
      background = backend.open();
      c.dispose();
      c = make(app);
      await c.load();
      c.start();
      await c.idle;
      app.commits.clear();
      app.attempts = 0;
    });

    tearDown(() => expect(sink.calls, isEmpty));

    void expectSaved() {
      expect(backend.session?.toJson(), c.session?.toJson());
    }

    test('controls are saved with their alerts', () async {
      now = m(31);
      c.switchPhase();
      now = m(32);
      await c.idle;
      final saved = app.commits.single;
      expect((saved.base, saved.plannedAt), (1, m(31)));
      expect(saved.session!.phaseEndsAt, m(61));
      expect(saved.schedule, sameSchedule(planAlerts(saved.session!, m(31))));
      expect((saved.clearShown, saved.show), (true, null));
      c.stop();
      await c.idle;
      expect(backend.raw, isNull);
      expect(app.commits.last.schedule, isEmptySchedule);
    });

    test('an automatic phase that ends during the save keeps its alert',
        () async {
      c.stop();
      c.updateSettings(auto);
      c.start();
      await c.idle;
      app.commits.clear();
      final gate = Completer<void>();
      app.beforeCommit = () => gate.future;
      now = m(5);
      c.addTime(const Duration(minutes: 1));
      c.addTime(const Duration(minutes: 1));
      now = m(32);
      c.refresh();
      gate.complete();
      await c.idle;
      final saved = app.commits.last;
      expect(saved.schedule.due(now, handled: saved.plannedAt)!.title,
          'Time to stand');
      expect(c.session!.phase, Phase.stand);
    });

    test('opening commits nothing', () async {
      final c2 = make(backend.open());
      addTearDown(c2.dispose);
      now = m(40);
      await c2.load();
      c2.rescheduleReminders();
      await c2.idle;
      expect(c2.session!.over(now), const Duration(minutes: 10));
      expect(backend.revision, 1);
    });

    test('a tap saved before a pause: both count', () async {
      backend.notify = false;
      final tap = tapFor(AlertAction.delay5, m(26));
      await handleTap(background, tap);
      now = m(27);
      c.pause();
      await c.idle;
      expect(c.session!.isPaused, isTrue);
      expect(c.remaining, const Duration(minutes: 8));
      expectSaved();
    });

    test('changed updates the session without a commit', () async {
      var notified = 0;
      c.addListener(() => notified++);
      now = m(31);
      await handleTap(background, tapFor(AlertAction.switchPhase, now));
      await c.idle;
      expect((c.session!.phase, c.session!.phaseEndsAt), (Phase.stand, m(61)));
      expect(notified, greaterThan(0));
      expect(app.attempts, 0);
      // The next control builds on it at once.
      c.addTime(const Duration(minutes: 5));
      await c.idle;
      expect(app.attempts, 1);
      expect(backend.session!.phaseEndsAt, m(66));
    });

    test('a control made during a commit survives a conflict', () async {
      final gate = Completer<void>();
      app.beforeCommit = () => gate.future;
      final tap = tapFor(AlertAction.delay10, m(26));
      now = m(26);
      c.addTime(const Duration(minutes: 5));
      await pumpEventQueue();
      expect(app.attempts, 1);
      await handleTap(background, tap);
      now = m(27);
      c.addTime(const Duration(minutes: 1));
      gate.complete();
      await c.idle;
      expect(c.session!.phaseEndsAt, m(46));
      expect(c.session!.controls, 3);
      expectSaved();
    });

    test('a control made during a commit is saved after it', () async {
      final gate = Completer<void>();
      app.beforeCommit = () => gate.future;
      c.addTime(const Duration(minutes: 5));
      await pumpEventQueue();
      c.addTime(const Duration(minutes: 1));
      gate.complete();
      await c.idle;
      expect(backend.session!.phaseEndsAt, m(36));
      expect(app.commits.length, 2);
      expectSaved();
    });

    test('a control that no longer applies is dropped', () async {
      backend.notify = false;
      await handleTap(background, tapFor(AlertAction.pause, m(31)));
      now = m(32);
      c.pause();
      await c.idle;
      expect(c.session!.controls, 1);
      expect(c.session!.over(now), const Duration(minutes: 1));
      expect(app.commits, isEmpty);
      expectSaved();
    });

    test('Switch on an alert and in the app: one switch', () async {
      backend.notify = false;
      await handleTap(background, tapFor(AlertAction.switchPhase, m(31)));
      now = m(32);
      c.switchPhase();
      await c.idle;
      expect((c.session!.phase, c.session!.phaseEndsAt), (Phase.stand, m(61)));
      expect(app.commits, isEmpty);
      expectSaved();
    });

    test('Skip on an alert and in the app passes over one phase', () async {
      c.stop();
      c.updateSettings(walks);
      c.start();
      await c.idle;
      backend.notify = false;
      await handleTap(background, tapFor(AlertAction.skip, m(31)));
      now = m(32);
      c.skipUpcoming();
      await c.idle;
      expect((c.session!.phase, c.session!.upcomingPhase),
          (Phase.sit, Phase.walk));
      expectSaved();
    });

    test('Delay on an alert and Switch in the app both count', () async {
      backend.notify = false;
      await handleTap(background, tapFor(AlertAction.delay5, m(26)));
      now = m(27);
      c.switchPhase();
      await c.idle;
      expect((c.session!.phase, c.session!.phaseEndsAt), (Phase.stand, m(57)));
      expect(c.session!.controls, 2);
      expectSaved();
    });

    test('two Switches in the app both count after a Delay on an alert',
        () async {
      backend.notify = false;
      await handleTap(background, tapFor(AlertAction.delay5, m(26)));
      now = m(27);
      c.switchPhase();
      now = m(28);
      c.switchPhase();
      await c.idle;
      expect((c.session!.phase, c.session!.phaseEndsAt), (Phase.sit, m(58)));
      expect(c.session!.controls, 3);
      expectSaved();
    });

    test('a Switch that could not be saved is not repeated after a tap',
        () async {
      backend.notify = false;
      final tap = tapFor(AlertAction.switchPhase, m(31));
      app.beforeCommit = () => throw Exception('disk full');
      now = m(32);
      c.switchPhase();
      await c.idle;
      app.beforeCommit = null;
      await handleTap(background, tap);
      now = m(33);
      c.addTime(const Duration(minutes: 5));
      await c.idle;
      expect((c.session!.phase, c.session!.phaseEndsAt), (Phase.stand, m(66)));
      expectSaved();
    });

    test('stop wins over a tap', () async {
      backend.notify = false;
      await handleTap(background, tapFor(AlertAction.delay5, m(26)));
      c.stop();
      await c.idle;
      expect(c.session, isNull);
      expect(backend.raw, isNull);
    });

    test('a commit that fails is not retried, and is saved with the next',
        () async {
      app.beforeCommit = () => throw Exception('disk full');
      now = m(3);
      c.addTime(const Duration(minutes: 5));
      await c.idle;
      expect(app.attempts, 1);
      expect(c.session!.phaseEndsAt, m(35));
      expect(backend.session!.phaseEndsAt, m(30));
      app.beforeCommit = null;
      c.addTime(const Duration(minutes: 1));
      await c.idle;
      expect(app.attempts, 2);
      expect(backend.session!.phaseEndsAt, m(36));
      expectSaved();
    });

    test('a conflict every time ends, and the timer carries on', () async {
      app.beforeCommit = () async => backend.revision++;
      c.addTime(const Duration(minutes: 5));
      await c.idle;
      expect(app.attempts, lessThan(20));
      expect(c.session!.phaseEndsAt, m(35));
    });

    test('a failed load is made up for by the next control', () async {
      final store = backend.open()..failLoad = true;
      final c2 = make(store);
      addTearDown(c2.dispose);
      await c2.load();
      expect(c2.session, isNull);
      store.failLoad = false;
      c2.start();
      await c2.idle;
      expect(store.commits.single.base, 1);
    });

    test('a tapped Skip that asks for a walk shows it', () async {
      c.stop();
      c.updateSettings(walks);
      c.start();
      now = m(31);
      c.tap(tapFor(AlertAction.skip, now));
      await c.idle;
      expect(app.commits.last.show!.title, 'Time to walk');
    });
  });

  group('with a follower', () {
    late FakeFollower follower;

    TimerController following(TimerStore s) {
      follower = FakeFollower();
      final c2 = TimerController(
          store: s, reminders: sink, follower: follower, clock: () => now);
      addTearDown(c2.dispose);
      return c2;
    }

    test('a session started with confirming settings switches by itself',
        () async {
      await store.saveSettings(const TimerSettings());
      final c2 = following(store);
      await c2.load();
      expect(c2.settings.confirmSwitches, isFalse);
      c2.updateSettings(const TimerSettings(confirmSwitches: true));
      c2.start();
      now = m(30);
      c2.refresh();
      await c2.idle;
      expect((c2.session!.phase, c2.remaining),
          (Phase.stand, const Duration(minutes: 30)));
      expect((await store.loadSettings()).confirmSwitches, isFalse);
      expect((await store.loadSession())!.settings.confirmSwitches, isFalse);
      expect(
          follower.sessions
              .whereType<TimerSession>()
              .any((s) => s.settings.confirmSwitches),
          isFalse);
      expect(sink.calls, isEmpty);
    });

    test('starting before loading does not confirm either', () {
      final c2 = following(store)..start();
      expect(c2.session!.settings.confirmSwitches, isFalse);
    });

    test('a saved confirming session is loaded automatic', () async {
      await store.saveSession(TimerSession.start(const TimerSettings(), t0));
      now = m(40);
      final c2 = following(store);
      await c2.load();
      expect((c2.session!.phase, c2.remaining),
          (Phase.stand, const Duration(minutes: 20)));
      expect(follower.sessions.first!.settings.confirmSwitches, isFalse);
    });
  });

  group('PrefsTimerStore', () {
    String alpha8() {
      final json = TimerSession.start(auto, t0).toJson();
      final settings = {...json['settings'] as Map<String, Object?>}
        ..remove('confirmSwitches')
        ..remove('nudgeMinutes');
      return jsonEncode({
        'settings': settings,
        for (final key in [
          'phase',
          'walkCycles',
          'phaseEndsAt',
          'pausedRemainingMs',
          'lastControlAt',
        ])
          key: json[key],
      });
    }

    test('an alpha.8 session is replayed once, then confirms', () async {
      SharedPreferences.setMockInitialValues({'timer_session': alpha8()});
      now = m(70);
      final s = PrefsTimerStore(clock: () => now);
      final loaded = make(s);
      addTearDown(loaded.dispose);
      await loaded.load();
      expect((loaded.session!.phase, loaded.session!.phaseEndsAt),
          (Phase.sit, m(90)));
      expect(loaded.session!.settings.confirmSwitches, isTrue);
      expect(loaded.session!.settings.nudgeMinutes, 5);
      // Without any control, it is over when opened again, not replayed.
      now = m(500);
      final again = await s.loadSession();
      expect((again!.phase, again.phaseEndsAt), (Phase.sit, m(90)));
      expect(again.isOver(now), isTrue);
    });

    test('an alpha.8 session past its 8 hours stays ended', () async {
      SharedPreferences.setMockInitialValues({'timer_session': alpha8()});
      now = m(480);
      final loaded = make(PrefsTimerStore(clock: () => now));
      addTearDown(loaded.dispose);
      await loaded.load();
      expect(loaded.session, isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.get('timer_session'), isNull);
    });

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
