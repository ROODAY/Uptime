import 'dart:convert';

import 'package:Uptime/android_timer.dart';
import 'package:Uptime/timer/alert_schedule.dart';
import 'package:Uptime/timer/alert_tap.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:Uptime/timer/widget_plan.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_shared_store.dart';

final t0 = DateTime.utc(2026, 1, 1, 9);
DateTime m(int minutes) => t0.add(Duration(minutes: minutes));

AlertTap tapOn(TimerSession s, AlertAction action, DateTime at) => AlertTap(
      action: action,
      control: s.control,
      phaseEndMs: s.phaseEndsAt!.millisecondsSinceEpoch,
      at: at,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('handleTap', () {
    late FakeBackend backend;
    late FakeSharedStore store;

    Future<TimerSession> running(TimerSettings settings) async {
      final s = TimerSession.start(settings, t0);
      await store.commit(
          base: 0, session: s, schedule: planAlerts(s, t0), plannedAt: t0);
      store.commits.clear();
      return s;
    }

    setUp(() {
      backend = FakeBackend();
      store = backend.open();
    });

    test('saves the session as of the tap, with its alerts', () async {
      final s = await running(const TimerSettings());
      await handleTap(store, tapOn(s, AlertAction.switchPhase, m(32)));
      final c = store.commits.single;
      expect((c.session!.phase, c.session!.phaseEndsAt), (Phase.stand, m(62)));
      expect(c.schedule.toJson(), planAlerts(c.session!, m(32)).toJson());
      expect((c.plannedAt, c.clearShown, c.show), (m(32), true, null));
    });

    test('the same tap twice applies once', () async {
      final s = await running(
          const TimerSettings(walkEnabled: true, walkFrequency: 1));
      final tap = tapOn(s, AlertAction.skip, m(31));
      await handleTap(store, tap);
      await handleTap(store, tap);
      expect(store.commits.length, 1);
      expect(store.commits.single.show!.title, 'Time to walk');
      expect(backend.session!.upcomingPhase, Phase.walk);
    });

    test('the same tap twice at once applies once', () async {
      final s = await running(const TimerSettings());
      final tap = tapOn(s, AlertAction.delay5, m(26));
      await Future.wait([handleTap(store, tap), handleTap(store, tap)]);
      expect(backend.session!.phaseEndsAt, m(35));
      expect(store.commits.length, 1);
    });

    test('a conflict is tried again on the newer session', () async {
      final s = await running(const TimerSettings());
      final other = backend.open();
      store.beforeCommit = () async {
        store.beforeCommit = null;
        // Same control and phase end, so the tap still applies.
        await other.commit(
            base: 1,
            session: s.withSettings(const TimerSettings(nudgeMinutes: 9)),
            schedule: planAlerts(s, m(26)),
            plannedAt: m(26));
      };
      await handleTap(store, tapOn(s, AlertAction.delay5, m(26)));
      expect(backend.session!.settings.nudgeMinutes, 9);
      expect(backend.session!.phaseEndsAt, m(35));
    });

    test('a conflict every time ends', () async {
      final s = await running(const TimerSettings());
      store.beforeCommit = () async => backend.revision++;
      await handleTap(store, tapOn(s, AlertAction.pause, m(31)));
      expect(store.commits, isEmpty);
    });

    test('completes and saves nothing when loading throws', () async {
      final s = await running(const TimerSettings());
      store.failLoad = true;
      await handleTap(store, tapOn(s, AlertAction.pause, m(31)));
      expect(store.commits, isEmpty);
    });

    group('from the widget', () {
      AlertTap tap(AlertAction a, DateTime at, [String control = 'none']) =>
          AlertTap(action: a, control: control, phaseEndMs: 0, at: at);

      test('start uses the saved settings, once', () async {
        await store.saveSettings(const TimerSettings(sitMinutes: 45));
        await handleTap(store, tap(AlertAction.start, m(1)));
        await handleTap(store, tap(AlertAction.start, m(2)));
        final c = store.commits.single;
        expect(c.session!.phaseEndsAt, m(46));
        expect(c.schedule.toJson(), planAlerts(c.session!, m(1)).toJson());
      });

      test('two starts at once make one timer', () async {
        await Future.wait([
          handleTap(store, tap(AlertAction.start, m(1))),
          handleTap(store, tap(AlertAction.start, m(1))),
        ]);
        expect(store.commits, hasLength(1));
      });

      test('stop leaves no session and no alerts', () async {
        await running(const TimerSettings());
        await handleTap(
            store, tapOn(backend.session!, AlertAction.pause, m(5)));
        store.commits.clear();
        await handleTap(
            store, tap(AlertAction.stop, m(6), backend.session!.control));
        final c = store.commits.single;
        expect((c.session, c.show), (null, null));
        expect(c.schedule.toJson(), AlertSchedule.empty.toJson());
      });

      test('the alert and the widget answering one phase count once', () async {
        final s = await running(const TimerSettings());
        await Future.wait([
          handleTap(store, tapOn(s, AlertAction.switchPhase, m(31))),
          handleTap(store, tapOn(s, AlertAction.switchPhase, m(31))),
        ]);
        expect(store.commits, hasLength(1));
        expect(backend.session!.phase, Phase.stand);
      });

      test('a start that loses to the app keeps the app\'s timer', () async {
        final other = backend.open();
        final s = TimerSession.start(const TimerSettings(sitMinutes: 60), t0);
        store.beforeCommit = () async {
          store.beforeCommit = null;
          await other.commit(
              base: 0, session: s, schedule: planAlerts(s, t0), plannedAt: t0);
        };
        await handleTap(store, tap(AlertAction.start, m(1)));
        expect(store.commits, isEmpty);
        expect(backend.session!.control, s.control);
      });
    });

    test('does nothing without a session', () async {
      final s = TimerSession.start(const TimerSettings(), t0);
      await handleTap(store, tapOn(s, AlertAction.pause, m(31)));
      expect(store.attempts, 0);
    });
  });

  group('on the channel', () {
    const channel = MethodChannel('com.rooday.uptime/timer');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;
    late Map<String, Object?> stored;
    late int cancelled;

    /// Run when `commit` arrives, before it is answered.
    void Function()? onCommit;

    List<MethodCall> named(String name) =>
        [for (final c in calls) if (c.method == name) c];

    AndroidTimerStore make() => AndroidTimerStore(
        clock: () => m(70), cancelOld: () async => cancelled++);

    Future<void> fromAndroid(String method, [Object? args]) async {
      await messenger.handlePlatformMessage(channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, args)), (_) {});
    }

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      calls = [];
      cancelled = 0;
      onCommit = null;
      stored = {'exists': false, 'revision': 0, 'session': null};
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'load':
            return stored;
          case 'commit':
            onCommit?.call();
            final args = call.arguments as Map;
            if (args['base'] != stored['revision']) return null;
            final revision = (args['base'] as int) + 1;
            stored = {
              'exists': true,
              'revision': revision,
              'session': args['session'],
            };
            return revision;
          case 'showTest':
            return true;
        }
        return null;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      channel.setMethodCallHandler(null);
    });

    /// Started at [t0] and saved by alpha.8, which had automatic phases only.
    String alpha8() {
      final json = TimerSession.start(
              const TimerSettings(confirmSwitches: false), t0)
          .toJson();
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

    test('commit sends the session, schedule and alert as JSON', () async {
      final s = TimerSession.start(const TimerSettings(), t0);
      final schedule = planAlerts(s, t0);
      final show = askAlert(s, m(31));
      final revision = await make().commit(
          base: 0, session: s, schedule: schedule, plannedAt: m(31), show: show);
      expect(revision, 1);
      expect(calls.single.arguments, {
        'base': 0,
        'session': jsonEncode(s.toJson()),
        'schedule': jsonEncode(schedule.toJson()),
        'plannedMs': m(31).millisecondsSinceEpoch,
        'clearShown': true,
        'show': jsonEncode(show.toJson()),
        'widget': jsonEncode(planWidget(s, m(31)).toJson()),
      });
    });

    test('commit sends null for no session, and returns null on a conflict',
        () async {
      final revision = await make().commit(
          base: 7,
          session: null,
          schedule: AlertSchedule.empty,
          plannedAt: t0,
          clearShown: false);
      expect(revision, isNull);
      expect(calls.single.arguments, {
        'base': 7,
        'session': null,
        'schedule': jsonEncode(AlertSchedule.empty.toJson()),
        'plannedMs': t0.millisecondsSinceEpoch,
        'clearShown': false,
        'show': null,
        'widget': null,
      });
    });

    test('startedEmpty only on the first launch', () async {
      final first = make();
      await first.load();
      expect(first.startedEmpty, isTrue);
      final second = make();
      await second.load();
      expect(second.startedEmpty, isFalse);
    });

    test('load reads the stored session and commits nothing', () async {
      final s = TimerSession.start(const TimerSettings(), t0);
      stored = {
        'exists': true,
        'revision': 4,
        'session': jsonEncode(s.toJson()),
      };
      final loaded = await make().load();
      expect(loaded.revision, 4);
      expect(loaded.session!.toJson(), s.toJson());
      expect(named('commit'), isEmpty);
      expect(cancelled, 0);
    });

    test('an unreadable session counts as none', () async {
      stored = {'exists': true, 'revision': 4, 'session': '{"phase":'};
      expect(await make().load(), (session: null, revision: 4));
    });

    test('takes over an alpha.8 timer once', () async {
      SharedPreferences.setMockInitialValues({'timer_session': alpha8()});
      onCommit = () => expect(cancelled, 1, reason: 'old alarms go first');
      final store = make();
      final loaded = await store.load();
      expect(loaded.revision, 1);
      expect((loaded.session!.phase, loaded.session!.phaseEndsAt),
          (Phase.sit, m(90)));
      expect(loaded.session!.settings.confirmSwitches, isTrue);
      final args = named('commit').single.arguments as Map;
      expect(args['base'], 0);
      expect(args['session'], jsonEncode(loaded.session!.toJson()));
      expect(args['schedule'],
          jsonEncode(planAlerts(loaded.session!, m(70)).toJson()));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('timer_session'), isFalse);

      expect((await store.load()).session!.toJson(), loaded.session!.toJson());
      expect(named('commit').length, 1);
      expect(cancelled, 1);
    });

    test('a take-over that comes second uses the first one', () async {
      SharedPreferences.setMockInitialValues({'timer_session': alpha8()});
      final theirs = TimerSession.start(const TimerSettings(), m(69));
      onCommit = () => stored = {
            'exists': true,
            'revision': 2,
            'session': jsonEncode(theirs.toJson()),
          };
      final loaded = await make().load();
      expect(loaded.revision, 2);
      expect(loaded.session!.toJson(), theirs.toJson());
      expect(named('commit').length, 1);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('timer_session'), isFalse);
    });

    test('a take-over that could not be saved keeps the old timer', () async {
      SharedPreferences.setMockInitialValues({'timer_session': alpha8()});
      onCommit = () => throw PlatformException(code: 'failed');
      final loaded = await make().load();
      expect(loaded.revision, 0);
      expect(loaded.session!.phaseEndsAt, m(90));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('timer_session'), isTrue);
    });

    test('old alarms that cannot be cancelled do not stop the take-over',
        () async {
      SharedPreferences.setMockInitialValues({'timer_session': alpha8()});
      final store = AndroidTimerStore(
          clock: () => m(70), cancelOld: () => throw Exception('no plugin'));
      expect((await store.load()).session!.phaseEndsAt, m(90));
    });

    test('changed from Android reaches the app', () async {
      var changed = 0;
      make().onChanged = () => changed++;
      await fromAndroid('changed');
      expect(changed, 1);
    });

    test('the test alert reports whether it was shown', () async {
      expect(await showAndroidTest('Title', 'Body'), isTrue);
      expect(calls.single.method, 'showTest');
      expect(calls.single.arguments, {'title': 'Title', 'body': 'Body'});
    });

    test('in the background: ready, one tap, done', () async {
      final s = TimerSession.start(const TimerSettings(), t0);
      stored = {
        'exists': true,
        'revision': 1,
        'session': jsonEncode(s.toJson()),
      };
      await timerBackgroundMain();
      expect([for (final c in calls) c.method], ['backgroundReady']);
      await fromAndroid('changed'); // Not for this one.
      calls.clear();
      await fromAndroid('tap', {
        'action': 'switch',
        'control': s.control,
        'phaseEndMs': s.phaseEndsAt!.millisecondsSinceEpoch,
        'atMs': m(32).millisecondsSinceEpoch,
      });
      expect([for (final c in calls) c.method],
          ['load', 'commit', 'addSwitch', 'backgroundDone']);
      final saved = TimerSession.fromJson(
          jsonDecode(stored['session'] as String) as Map<String, Object?>);
      expect((saved.phase, saved.phaseEndsAt), (Phase.stand, m(62)));
    });

    test('in the background: plans the widget without a commit', () async {
      final s = TimerSession.start(const TimerSettings(), t0);
      stored = {
        'exists': true,
        'revision': 4,
        'session': jsonEncode(s.toJson()),
      };
      await timerBackgroundMain();
      calls.clear();
      await fromAndroid('planWidget');
      expect([for (final c in calls) c.method],
          ['load', 'saveWidgetPlan', 'backgroundDone']);
      final args = calls[1].arguments as Map;
      expect(args['base'], 4);
      final plan = jsonDecode(args['widget'] as String) as Map;
      expect((plan['once'] as List).last, containsPair('state', 'over'));
    });

    group('counts a switch', () {
      Future<int> counted(TimerSession before, TimerSession? after,
          {int base = 1, required DateTime at}) async {
        stored = {
          'exists': true,
          'revision': 1,
          'session': jsonEncode(before.toJson()),
        };
        final store = make();
        await store.load();
        await store.commit(
            base: base,
            session: after,
            schedule: AlertSchedule.empty,
            plannedAt: at);
        return named('addSwitch').length;
      }

      final s = TimerSession.start(const TimerSettings(), t0);

      test('when the phase changes', () async {
        expect(await counted(s, s.switchPhase(m(32)), at: m(32)), 1);
      });

      test('not for other controls, a skip back to the same phase or Stop',
          () async {
        expect(await counted(s, s.pause(m(5)), at: m(5)), 0);
        expect(await counted(s, s.addTime(const Duration(minutes: 5), m(5)), at: m(5)), 0);
        expect(await counted(s, s.skipUpcoming(m(32)), at: m(32)), 0);
        expect(await counted(s, null, at: m(32)), 0);
      });

      test('not when another writer was first', () async {
        expect(await counted(s, s.switchPhase(m(32)), base: 0, at: m(32)), 0);
      });

      test('not for phases that ended by themselves: Android counts those',
          () async {
        final auto = TimerSession.start(
            const TimerSettings(confirmSwitches: false), t0);
        expect(auto.at(m(35)).phase, Phase.stand);
        expect(await counted(auto, auto.at(m(35)).pause(m(35)), at: m(35)), 0);
      });

      test('and a failure to count does not lose the save', () async {

        stored = {
          'exists': true,
          'revision': 1,
          'session': jsonEncode(s.toJson()),
        };
        final store = make();
        await store.load();
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'addSwitch') throw PlatformException(code: 'no');
          return 2;
        });
        expect(
            await store.commit(
                base: 1,
                session: s.switchPhase(m(32)),
                schedule: AlertSchedule.empty,
                plannedAt: m(32)),
            2);
        await pumpEventQueue();
      });
    });

    test('in the background: a tap it cannot read or save is still done',
        () async {
      await timerBackgroundMain();
      calls.clear();
      await fromAndroid('tap', {'action': 'dance'});
      expect([for (final c in calls) c.method], ['backgroundDone']);
      calls.clear();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'load') throw PlatformException(code: 'failed');
        return null;
      });
      await fromAndroid('tap', {
        'action': 'pause',
        'control': '1-0',
        'phaseEndMs': 1,
        'atMs': 1,
      });
      await fromAndroid('takeOver');
      expect([for (final c in calls) c.method],
          ['load', 'backgroundDone', 'load', 'backgroundDone']);
    });
  });
}
