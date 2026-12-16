import 'dart:async';

import 'package:Uptime/reminders.dart';
import 'package:Uptime/timer/reminder_plan.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/timezone.dart' as tz;

Reminder reminder(int id) => Reminder(
      id: id,
      kind: ReminderKind.phaseSwitch,
      at: DateTime.utc(2026, 1, 1, 9, id),
      phase: Phase.sit,
      clearAfter: const Duration(minutes: 1),
      useSeconds: false,
    );

Future<void> pump() => Future<void>.delayed(Duration.zero);

class Delivery {
  Delivery(this.ids, this.clearShown);
  final List<int> ids;
  final bool clearShown;
}

void main() {
  group('snooze action ids', () {
    test('round trip', () {
      final parsed = parseSnooze(snoozeActionId(5, 123));
      expect(parsed, isNotNull);
      expect(parsed!.amount, 5);
      expect(parsed.phaseEndMs, 123);
    });

    test('anything else is null', () {
      for (final bad in <String?>[null, '', 'delay5', 'delay5:x', 'other:1']) {
        expect(parseSnooze(bad), isNull, reason: '$bad');
      }
    });
  });

  test('tz.UTC works without initializing the timezone database', () {
    final at = tz.TZDateTime.from(DateTime.utc(2026, 1, 1, 9), tz.UTC);
    expect(at.millisecondsSinceEpoch,
        DateTime.utc(2026, 1, 1, 9).millisecondsSinceEpoch);
  });

  group('LatestOnly', () {
    test('never overlaps, finishes with the last, first sees it stale',
        () async {
      final queue = LatestOnly();
      var running = 0;
      var maxRunning = 0;
      final ran = <int>[];
      final firstCurrent = <bool>[];
      final gate = Completer<void>();

      Future<void> job(int n, bool Function() isCurrent) async {
        running++;
        maxRunning = running > maxRunning ? running : maxRunning;
        if (n == 1) {
          await gate.future;
          firstCurrent.add(isCurrent());
        } else {
          await pump();
        }
        ran.add(n);
        if (n == 3) expect(isCurrent(), isTrue);
        running--;
      }

      final f1 = queue.run((c) => job(1, c));
      final f2 = queue.run((c) => job(2, c));
      final f3 = queue.run((c) => job(3, c));
      await pump();
      gate.complete();
      await Future.wait([f1, f2, f3]);

      expect(maxRunning, 1);
      expect(firstCurrent, [false]);
      expect(ran.first, 1);
      expect(ran.last, 3);
      expect(ran, isNot(contains(2)));
    });

    test('keeps going after a job throws', () async {
      final queue = LatestOnly();
      await expectLater(
          queue.run((_) async => throw StateError('boom')), throwsStateError);
      var ran = false;
      await queue.run((_) async => ran = true);
      expect(ran, isTrue);
    });
  });

  group('Reminders before init', () {
    test('replaceAll waits for init, then delivers only the latest', () async {
      final deliveries = <Delivery>[];
      final initGate = Completer<void>();
      final r = Reminders(
        initPlatform: () => initGate.future,
        deliver: (plan, clearShown, isCurrent) async {
          deliveries.add(Delivery([for (final x in plan) x.id], clearShown));
        },
      );
      var done = 0;
      final calls = [
        r.replaceAll([reminder(1)], clearShown: true).then((_) => done++),
        r.replaceAll([reminder(2)], clearShown: false).then((_) => done++),
        r.replaceAll([reminder(3)], clearShown: false).then((_) => done++),
      ];
      await pump();
      expect(deliveries, isEmpty);
      expect(done, 0);
      expect(r.isReady, isFalse);

      initGate.complete();
      await r.init(onSnooze: (_, __) {}, onOpen: () {});
      await Future.wait(calls);

      expect(r.isReady, isTrue);
      expect(done, 3);
      expect(deliveries.length, 1);
      expect(deliveries.single.ids, [3]);
      // The earlier call asked to clear shown alerts; that must survive.
      expect(deliveries.single.clearShown, isTrue);
    });

    test('a failed init leaves it not ready and calls complete quietly',
        () async {
      final printed = <String>[];
      await runZoned(() async {
        var delivered = false;
        final r = Reminders(
          initPlatform: () async => throw StateError('no plugin'),
          deliver: (_, __, ___) async => delivered = true,
        );
        final waiting = r.replaceAll([reminder(1)]);
        await r.init(onSnooze: (_, __) {}, onOpen: () {});
        await waiting;
        await r.replaceAll([reminder(2)]);
        expect(r.isReady, isFalse);
        expect(delivered, isFalse);
      }, zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => printed.add(line)));
      expect(printed.any((l) => l.contains('no plugin')), isTrue);
    });

    test('a failed clear is retried by the next call', () async {
      final printed = <String>[];
      await runZoned(() async {
        final seen = <bool>[];
        var fail = true;
        final r = Reminders(
          initPlatform: () async {},
          deliver: (plan, clearShown, isCurrent) async {
            seen.add(clearShown);
            if (fail) {
              fail = false;
              throw StateError('cancel failed');
            }
          },
        );
        await r.init(onSnooze: (_, __) {}, onOpen: () {});
        await r.replaceAll([reminder(1)], clearShown: true);
        await r.replaceAll([reminder(2)], clearShown: false);
        await r.replaceAll([reminder(3)], clearShown: false);
        expect(seen, [true, true, false]);
      }, zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => printed.add(line)));
      expect(printed, isNotEmpty);
    });
  });

  group('permission changes', () {
    late bool notification;
    late bool exact;
    late Reminders r;

    Future<void> setUpReminders({bool init = true}) async {
      r = Reminders(
        initPlatform: () async {},
        deliver: (_, __, ___) async {},
        readPermissions: () async =>
            (notification: notification, exactAlarm: exact),
      );
      if (init) await r.init(onSnooze: (_, __) {}, onOpen: () {});
    }

    setUp(() {
      notification = false;
      exact = false;
    });

    test('false before init and before any delivery', () async {
      await setUpReminders(init: false);
      expect(await r.permissionsChanged(), isFalse);
      await r.init(onSnooze: (_, __) {}, onOpen: () {});
      expect(await r.permissionsChanged(), isFalse);
    });

    test('denied then granted reports true; unchanged reports false',
        () async {
      await setUpReminders();
      await r.replaceAll([reminder(1)]);
      expect(await r.permissionsChanged(), isFalse);
      notification = true;
      expect(await r.permissionsChanged(), isTrue);
      expect(await r.permissionsChanged(), isTrue);
    });

    test('the exact alarm permission counts too', () async {
      await setUpReminders();
      await r.replaceAll([reminder(1)]);
      exact = true;
      expect(await r.permissionsChanged(), isTrue);
    });

    test('a new delivery resets it', () async {
      await setUpReminders();
      await r.replaceAll([reminder(1)]);
      notification = true;
      await r.replaceAll([reminder(1)], clearShown: false);
      expect(await r.permissionsChanged(), isFalse);
    });

    group('exact alarms', () {
      late List<bool> seen;
      late Completer<void>? gate;

      setUp(() async {
        seen = [];
        gate = null;
        r = Reminders(
          initPlatform: () async {},
          deliver: (_, __, ___) async {
            seen.add(r.exactAlarmChanged);
            await gate?.future;
          },
          readPermissions: () async =>
              (notification: notification, exactAlarm: exact),
        );
        await r.init(onSnooze: (_, __) {}, onOpen: () {});
      });

      test('a delivery knows if they changed since the last one', () async {
        exact = true;
        await r.replaceAll([reminder(1)], clearShown: false);
        notification = true;
        await r.replaceAll([reminder(1)], clearShown: false);
        exact = false;
        await r.replaceAll([reminder(1)], clearShown: false);
        await r.replaceAll([reminder(1)], clearShown: false);
        expect(seen, [false, false, true, false]);
      });

      test('the change is kept for a newer call that overtakes', () async {
        await r.replaceAll([reminder(1)], clearShown: false);
        exact = true;
        gate = Completer<void>();
        final first = r.replaceAll([reminder(1)], clearShown: false);
        await pump();
        final second = r.replaceAll([reminder(1)], clearShown: false);
        gate!.complete();
        await Future.wait([first, second]);
        expect(seen, [false, true, true]);
      });
    });

    test('a failing read is false and never throws', () async {
      final bad = Reminders(
        initPlatform: () async {},
        deliver: (_, __, ___) async {},
        readPermissions: () async => throw StateError('no plugin'),
      );
      await bad.init(onSnooze: (_, __) {}, onOpen: () {});
      await bad.replaceAll([reminder(1)]);
      expect(await bad.permissionsChanged(), isFalse);
    });
  });

  group('Android alarms', () {
    final now = DateTime.utc(2026, 1, 1, 9);
    Reminder at(int ms, {ReminderKind kind = ReminderKind.phaseSwitch}) =>
        Reminder(
          id: 1,
          kind: kind,
          at: now.add(Duration(milliseconds: ms)),
          phase: Phase.sit,
          clearAfter: const Duration(minutes: 1),
          useSeconds: false,
        );

    test('due times round up, so none comes before its phase ends', () {
      expect(androidDue(at(0)), now);
      expect(androidDue(at(1)), now.add(const Duration(seconds: 1)));
      expect(androidDue(at(950)), now.add(const Duration(seconds: 1)));
      expect(androidDue(at(1000)), now.add(const Duration(seconds: 1)));
    });

    test('an id depends on kind and due time, not on place in the plan', () {
      final session = TimerSession.start(const TimerSettings(), now);
      final early = planReminders(session, now);
      final later =
          planReminders(session, now.add(const Duration(minutes: 40)));
      expect(later.length, lessThan(early.length));
      expect({for (final r in early) androidId(r)},
          containsAll([for (final r in later) androidId(r)]));
    });

    test('ids are unique, fit 32 bits and miss the test id', () {
      final ids = <int>{};
      var count = 0;
      for (final ms in [0, 1000, 249000, 1000 * 0x1fffffff]) {
        for (final kind in ReminderKind.values) {
          ids.add(androidId(at(ms, kind: kind)));
          count++;
        }
      }
      expect(ids.length, count);
      expect(ids.every((id) => id >= 0 && id <= 0x7fffffff), isTrue);
      // 999 is the test alert: no kind can produce it.
      expect(999 % 4, greaterThanOrEqualTo(ReminderKind.values.length));
    });

    test('a pending alarm due soon is left alone; the rest are set again', () {
      final soon = at(3000);
      final far = at(60000);
      final changes =
          androidChanges([soon, far], [androidId(soon), androidId(far)], now);
      expect(changes.cancel, isEmpty);
      expect(changes.set, [far]);
    });

    test('a pending alarm due soon is set again in a new mode', () {
      final soon = at(3000);
      final far = at(60000);
      final changes = androidChanges(
          [soon, far], [androidId(soon), androidId(far)], now,
          modeChanged: true);
      expect(changes.cancel, isEmpty);
      expect(changes.set, [soon, far]);
    });

    test('alarms missing from the saved list are set, even if due soon', () {
      final soon = at(3000);
      final far = at(60000);
      expect(androidChanges([soon, far], const [], now).set, [soon, far]);
    });

    test('an alert whose time has passed is not set again', () {
      final passed = at(-500);
      expect(androidChanges([passed], const [], now).set, isEmpty);
    });

    test('a pending alarm that has only just come due may still fire', () {
      final passed = at(-500);
      final changes = androidChanges([at(60000)], [androidId(passed)], now);
      expect(changes.cancel, isEmpty);
    });

    test('a phase that has just ended keeps its alarm until it fires', () {
      // Ended at 9:00:00.2 and is due at 9:00:01; it is now 9:00:00.6.
      final passed = at(200);
      final changes = androidChanges([at(60000)], [androidId(passed)],
          now.add(const Duration(milliseconds: 600)));
      expect(changes.cancel, isEmpty);
    });

    test('pending alarms outside the plan are cancelled', () {
      final keep = at(60000);
      final soon = androidId(at(3000));
      final far = androidId(at(90000));
      final old = androidId(at(-60000));
      // 1 and 1001 are ids from before they were made from the due time.
      final changes = androidChanges(
          [keep], [androidId(keep), soon, far, old, 1, 1001], now);
      expect(changes.cancel, [soon, far, old, 1, 1001]);
      expect(changes.set, [keep]);
    });

    test('an empty plan cancels every pending alarm', () {
      final pending = [androidId(at(-500)), androidId(at(3000)), 1];
      final changes = androidChanges(const [], pending, now);
      expect(changes.cancel, pending);
      expect(changes.set, isEmpty);
    });
  });

  group('DueReminders', () {
    final base = DateTime.utc(2026, 1, 1, 9);
    Reminder at(int id, int seconds,
            {ReminderKind kind = ReminderKind.phaseSwitch,
            Duration? clearAfter = const Duration(minutes: 1)}) =>
        Reminder(
          id: id,
          kind: kind,
          at: base.add(Duration(seconds: seconds)),
          phase: Phase.sit,
          clearAfter: clearAfter,
          useSeconds: false,
        );
    DateTime t(int seconds) => base.add(Duration(seconds: seconds));

    test('nothing due yet', () {
      final d = DueReminders([at(1, 10)]);
      expect(d.takeDue(t(5)), isNull);
      expect(d.untilNext(t(5)), const Duration(seconds: 5));
    });

    test('one due, returned once', () {
      final d = DueReminders([at(1, 10), at(2, 100)]);
      expect(d.takeDue(t(10))!.id, 1);
      expect(d.takeDue(t(11)), isNull);
      expect(d.untilNext(t(11)), const Duration(seconds: 89));
    });

    test('after a sleep only the latest due one is returned', () {
      final d = DueReminders([at(1, 10), at(2, 20), at(3, 30), at(4, 500)]);
      expect(d.takeDue(t(40))!.id, 3);
      expect(d.takeDue(t(41)), isNull);
      expect(d.untilNext(t(41)), const Duration(seconds: 459));
    });

    test('stale ones are dropped', () {
      final d = DueReminders([at(1, 10), at(2, 20)]);
      expect(d.takeDue(t(500)), isNull);
      expect(d.isEmpty, isTrue);
    });

    test('stopped is never stale', () {
      final d = DueReminders([
        at(1, 10),
        at(2, 20, kind: ReminderKind.stopped, clearAfter: null),
      ]);
      expect(d.takeDue(t(100000))!.id, 2);
    });

    test('a stopped alert beats stale ones before it', () {
      final d = DueReminders([
        at(2, 20, kind: ReminderKind.stopped, clearAfter: null),
        at(1, 10),
      ]);
      expect(d.takeDue(t(100000))!.kind, ReminderKind.stopped);
    });
  });
}
