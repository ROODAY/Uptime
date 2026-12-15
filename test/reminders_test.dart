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
    });
  });
}
