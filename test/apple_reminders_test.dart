import 'dart:async';
import 'dart:convert';

import 'package:Uptime/apple_reminders.dart';
import 'package:Uptime/apple_timer_stores.dart';
import 'package:Uptime/ios_timer_state.dart';
import 'package:Uptime/main.dart';
import 'package:Uptime/reminders.dart';
import 'package:Uptime/timer/alert_schedule.dart';
import 'package:Uptime/timer/timer_controller.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:Uptime/timer/timer_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const channel = MethodChannel('dexterous.com/flutter/local_notifications');

class FailingIOSStore extends IOSTimerStore {
  FailingIOSStore({this.settings = false, this.session = false});

  bool settings;
  bool session;

  @override
  Future<void> saveSettings(TimerSettings value) async {
    if (settings) throw Exception('disk full');
    return super.saveSettings(value);
  }

  @override
  Future<void> saveSession(TimerSession? value) async {
    if (session) throw Exception('disk full');
    return super.saveSession(value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late DateTime now;
  late bool enabled;
  late bool failInit;
  Completer<bool?>? prompt;
  Map<String, Object?>? launch;
  late Reminders reminders;
  late TimerController controller;

  const minute = Duration(minutes: 1);
  const walks = TimerSettings(
      sitMinutes: 45, standMinutes: 15, walkEnabled: true, walkFrequency: 2);

  List<MethodCall> of(String method) =>
      calls.where((c) => c.method == method).toList();
  List<String> titles(String method) =>
      [for (final c in of(method)) c.arguments['title'] as String];
  DateTime timeOf(MethodCall call) =>
      DateTime.parse(call.arguments['scheduledDateTimeISO8601']);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    enabled = true;
    failInit = false;
    prompt = null;
    launch = null;
    // The top-up timer and the plugin use the real time, so start there.
    now = DateTime.fromMillisecondsSinceEpoch(
        DateTime.now().millisecondsSinceEpoch,
        isUtc: true);
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'initialize':
          if (failInit) throw PlatformException(code: 'no');
          return false; // What Apple answers when it isn't asked to prompt.
        case 'requestPermissions':
          return prompt?.future;
        case 'checkPermissions':
          return {'isEnabled': enabled};
        case 'getNotificationAppLaunchDetails':
          return launch;
        case 'zonedSchedule':
          if (!enabled) throw PlatformException(code: 'Error 1');
      }
      return null;
    });
  });

  tearDown(() {
    controller.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  Future<void> settle() async {
    await pumpEventQueue();
    await controller.idle;
  }

  /// Opens the app the way main() does.
  Future<void> open(AppleReminders apple, [TimerStore? store]) async {
    reminders = Reminders(apple: apple, clock: () => now);
    controller = TimerController(
      store: store ?? apple.store,
      reminders: reminders,
      clock: () => now,
    );
    await controller.load(clearShown: reminders.plansAhead);
    await reminders.init(
      onTap: controller.tap,
      onOpen: () {},
    );
    await settle();
  }

  Future<void> openMacOS() {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    return open(AppleReminders(isIOS: false, clock: () => now));
  }

  Future<void> openIOS([TimerStore? store]) {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    IOSFlutterLocalNotificationsPlugin.registerWith();
    return open(AppleReminders(isIOS: true, clock: () => now), store);
  }

  Future<void> start([TimerSettings settings = const TimerSettings()]) async {
    controller.updateSettings(settings);
    controller.start();
    await settle();
  }

  Future<void> pass(Duration by) async {
    now = now.add(by);
    controller.refresh();
    await settle();
  }

  Map<String, Object?> response(String? action, String payload) => {
        'notificationId': 0,
        'actionId': action,
        'payload': payload,
        'notificationResponseType': (action == null
                ? NotificationResponseType.selectedNotification
                : NotificationResponseType.selectedNotificationAction)
            .index,
      };

  /// Taps [action] on a notification with [payload].
  Future<void> press(String? action, String payload) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(
          'didReceiveNotificationResponse', response(action, payload))),
      (_) {},
    );
    await settle();
  }

  /// What the alerts for the session as it is now carry.
  String payload() => '${controller.session!.control}|'
      '${controller.session!.phaseEndsAt!.millisecondsSinceEpoch}';

  Future<void> showScreen(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: UptimeScreen(
        controller: controller,
        reminders: reminders,
        themeMode: ThemeMode.system,
        onThemeModeChanged: (_) {},
      ),
    ));
    await tester.pump();
  }

  /// Lets saves and reminder updates made by the screen finish.
  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      await tester.runAsync(pumpEventQueue);
    }
  }

  Future<void> tap(WidgetTester tester, String label) async {
    // The setup list builds only what is on screen.
    if (find.text(label).evaluate().isEmpty) {
      await tester.scrollUntilVisible(find.text(label), 100,
          scrollable: find.byType(Scrollable).first);
    }
    await tester.ensureVisible(find.text(label));
    await tester.pump();
    await tester.tap(find.text(label));
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
  }

  for (final (name, openApp) in [('macOS', openMacOS), ('iOS', openIOS)]) {
    group(name, () {
      test('is ready although initialize returns false and the prompt hangs',
          () async {
        prompt = Completer();
        await openApp();
        expect(reminders.isReady, isTrue);
        final setup = of('initialize').single.arguments;
        expect(setup['requestAlertPermission'], isFalse);
        expect(of('requestPermissions'), hasLength(1));
        expect(await reminders.appleProblem(), isNull);
      });

      test('registers the same buttons the alerts plan', () async {
        await openApp();
        final categories = {
          for (final c in of('initialize').single.arguments
              ['notificationCategories'] as List)
            c['identifier']: [
              for (final a in c['actions'] as List)
                (a['identifier'], a['title'], (a['options'] as List).isEmpty),
            ],
        };
        final background = name == 'macOS';
        for (final (id, seconds) in [
          ('warning-min', false),
          ('warning-sec', true),
        ]) {
          final plan = planAlerts(
              TimerSession.start(TimerSettings(useSeconds: seconds), now), now);
          for (final (category, alert) in [
            (id, plan.once.first),
            ('answer', plan.once.last),
            ('answer', plan.repeating.single),
          ]) {
            expect(categories[category], [
              for (final a in alert.actions) (a.action.id, a.label, background),
            ]);
          }
        }
      });

      test('says where to enable notifications, or that setup failed',
          () async {
        enabled = false;
        await openApp();
        expect(await reminders.appleProblem(), contains('Settings'));
        controller.dispose();
        failInit = true;
        await openApp();
        expect(await reminders.appleProblem(),
            'Could not initialize notifications.');
      });

      test('the test notification is shown; macOS clears the last one first',
          () async {
        await openApp();
        calls.clear();
        expect(await reminders.showTest(), isTrue);
        expect(calls.map((c) => c.method),
            [if (name == 'macOS') 'cancel', 'show']);
        expect(calls.last.arguments['id'], 999);
      });

      test('waits, counting over, until switched', () async {
        await openApp();
        await start();
        await pass(minute * 42);
        expect(controller.isOver, isTrue);
        expect(controller.over, minute * 12);
        await press('switch', payload());
        expect(controller.session!.phase, Phase.stand);
        expect(controller.remaining, minute * 30);
      });

      test('Skip, Pause and Delay count once; an old alert does nothing',
          () async {
        await openApp();
        await start(walks);
        await pass(minute * 41);
        final warning = payload();
        await press('delay5', warning);
        await press('delay5', warning);
        expect(controller.remaining, minute * 9);
        await pass(minute * 10);
        await press('switch', warning);
        expect(controller.session!.phase, Phase.sit);
        final over = payload();
        await press('skip', over);
        expect(controller.remaining, minute * 45);
        await press('pause', over);
        expect(controller.session!.isPaused, isFalse);
        await press('pause', payload());
        expect(controller.session!.isPaused, isTrue);
      });

      test('a tap on the alert itself changes nothing', () async {
        await openApp();
        await start();
        await pass(minute * 31);
        final before = controller.session!.toJson();
        await press(null, payload());
        expect(controller.session!.toJson(), before);
      });

      test('a button that launched the app finds the saved session', () async {
        await openApp();
        await start();
        await pass(minute * 31);
        launch = {
          'notificationLaunchedApp': true,
          'notificationResponse': response('switch', payload()),
        };
        controller.dispose();
        now = now.add(minute);
        await openApp();
        expect(controller.session!.phase, Phase.stand);
        expect(controller.remaining, minute * 30);
      });

      test('confirming starts on after an update, then stays as chosen',
          () async {
        SharedPreferences.setMockInitialValues({
          'timer_settings': jsonEncode(
              const TimerSettings(sitMinutes: 45, confirmSwitches: false)
                  .toJson()),
        });
        await openApp();
        expect(controller.settings.confirmSwitches, isTrue);
        expect(controller.settings.sitMinutes, 45);
        controller.updateSettings(
            controller.settings.copyWith(confirmSwitches: false));
        await settle();
        controller.dispose();
        await openApp();
        expect(controller.settings.confirmSwitches, isFalse);
      });

      testWidgets('offers confirming and nudges', (tester) async {
        await tester.runAsync(openApp);
        await showScreen(tester);
        await tester.scrollUntilVisible(find.text('Remind me every:'), 100,
            scrollable: find.byType(Scrollable).first);
        expect(find.text('Confirm each switch'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('Start works without permission and shows the message',
          (tester) async {
        enabled = false;
        await tester.runAsync(openApp);
        await showScreen(tester);
        expect(find.byType(SnackBar), findsNothing);
        await tap(tester, 'Start');
        expect(find.text('Current Phase: Sit'), findsOneWidget);
        expect(
            find.text(name == 'macOS'
                ? 'Enable Uptime in System Settings → Notifications for reminders.'
                : 'Enable notifications for Uptime in Settings for reminders.'),
            findsOneWidget);
        controller.stop();
        await flush(tester);
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('the Test Notification button checks permission first',
          (tester) async {
        enabled = false;
        await tester.runAsync(openApp);
        await showScreen(tester);
        await tap(tester, 'Developer Mode');
        await tap(tester, 'Test Notification');
        expect(of('show'), isEmpty);
        expect(find.textContaining('Settings'), findsOneWidget);
        enabled = true;
        await tap(tester, 'Test Notification');
        expect(titles('show'), ['Test Notification']);
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      });
    });
  }

  group('macOS', () {
    test('shows alerts itself, one at a time, with buttons', () async {
      await openMacOS();
      calls.clear();
      // The warning is due in a moment; its timer is real.
      controller.updateSettings(const TimerSettings(
          sitMinutes: 6, warningTime: 5, useSeconds: true));
      controller.start();
      await settle();
      expect(of('zonedSchedule'), isEmpty);
      now = now.add(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      final shown = of('show').single.arguments;
      expect(calls[calls.length - 2].method, 'cancel');
      expect(shown['title'], 'Standing soon');
      expect(shown['platformSpecifics']['categoryIdentifier'], 'warning-sec');
      expect(shown['payload'], payload());
    });

    test('resumes a running timer after quitting', () async {
      await openMacOS();
      await start(walks);
      controller.dispose();
      now = now.add(minute * 50);
      await openMacOS();
      expect(controller.over, minute * 5);
    });
  });

  group('iOS', () {
    test('is given the warning, the end and 12 nudges', () async {
      await openIOS();
      await start();
      final all = of('zonedSchedule');
      final end = controller.session!.phaseEndsAt!;
      expect(all, hasLength(14));
      expect([
        for (final c in all)
          (timeOf(c).difference(end).inMilliseconds / 60000).round()
      ],
          [-5, 0, for (var i = 1; i <= 12; i++) i * 5]);
      expect(all.map((c) => c.arguments['title']),
          ['Standing soon', for (var i = 0; i < 13; i++) 'Time to stand']);
      expect(all[0].arguments['body'], '5 min of sitting left.');
      expect(all[1].arguments['body'], "You've been sitting for 30 min.");
      expect(all[2].arguments['body'], "You're 5 min over.");
      expect(all.last.arguments['body'],
          "You're 60 min over. This is the last reminder until you open Uptime.");
      expect([
        for (final c in all)
          c.arguments['platformSpecifics']['categoryIdentifier']
      ], ['warning-min', for (var i = 0; i < 13; i++) 'answer']);
      expect(all.map((c) => c.arguments['payload']).toSet(), {payload()});
      expect(all.map((c) => c.arguments['id']).toSet(), hasLength(14));
    });

    test('is given 16 phases when they switch by themselves', () async {
      await openIOS();
      await start(walks.copyWith(walkMinutes: 10, confirmSwitches: false));
      final all = of('zonedSchedule');
      expect(all, hasLength(32));
      var s = controller.session!;
      for (var i = 0; i < 16; i++) {
        final late = timeOf(all[i * 2 + 1]).difference(s.phaseEndsAt!);
        expect(late.inMilliseconds, inInclusiveRange(0, 999));
        expect(all[i * 2 + 1].arguments['title'],
            'Time to ${s.upcomingPhase.name}');
        s = s.onPhaseEnd();
      }
    });

    test('never more than 64, whatever the settings', () async {
      await openIOS();
      for (final confirm in [true, false]) {
        for (final frequency in [1, 10]) {
          final s = TimerSession.start(
              TimerSettings(
                  sitMinutes: 120,
                  walkEnabled: true,
                  walkFrequency: frequency,
                  nudgeMinutes: 1,
                  warningTime: 1,
                  confirmSwitches: confirm),
              now);
          expect(alertsAhead(planAlerts(s, now), now).length,
              lessThanOrEqualTo(64));
        }
      }
    });

    test('every control replaces what is planned; stop and pause clear it',
        () async {
      await openIOS();
      await start();
      for (final (change, planned) in [
        (controller.switchPhase, 14),
        (() => controller.addTime(minute * 5), 14),
        (controller.pause, 0),
        (controller.resume, 14),
        (controller.stop, 0),
      ]) {
        calls.clear();
        change();
        await settle();
        expect(calls.firstWhere((c) => !c.method.contains('Requests')).method,
          'cancelAll');
        expect(of('zonedSchedule'), hasLength(planned));
      }
    });

    test('a plain tick and a phase end plan nothing', () async {
      await openIOS();
      await start();
      calls.clear();
      await pass(minute);
      await pass(minute * 30);
      expect(calls, isEmpty);
    });

    test('planned again once permission is given', () async {
      enabled = false;
      prompt = Completer();
      await openIOS();
      await start();
      calls.clear();
      enabled = true;
      prompt!.complete(true);
      await settle();
      expect(of('zonedSchedule'), hasLength(14));
      expect(of('cancelAll'), isEmpty);
    });

    testWidgets('returning clears old alerts and plans 12 nudges from now',
        (tester) async {
      await tester.runAsync(openIOS);
      await tester.runAsync(start);
      await showScreen(tester);
      calls.clear();
      now = now.add(minute * 92);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await flush(tester);
      expect(calls.firstWhere((c) => !c.method.contains('Requests')).method,
          'cancelAll');
      expect(of('show'), isEmpty);
      final all = of('zonedSchedule');
      expect(all, hasLength(12));
      expect(all.first.arguments['body'], "You're 65 min over.");
      controller.stop();
      await flush(tester);
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    });

    test('opening clears old alerts and plans again without repeating them',
        () async {
      await openIOS();
      await start();
      controller.dispose();
      calls.clear();
      now = now.add(minute * 33);
      await openIOS();
      expect(controller.over, minute * 3);
      expect(of('cancelAll'), hasLength(1));
      expect(of('show'), isEmpty);
      expect(of('zonedSchedule'), hasLength(12));
    });

    // iOS shows an alert on the next whole second, so one due earlier in this
    // second is still waiting when the plan is replaced.
    group('an alert due earlier in this second', () {
      const ms = Duration(milliseconds: 1);
      const usual = TimerSettings();
      final cases = {
        'the end': (usual, minute * 30, 'Time to stand'),
        'the warning': (usual, minute * 25, 'Standing soon'),
        'a nudge': (usual, minute * 40, 'Time to stand'),
        'an automatic switch': (
          const TimerSettings(confirmSwitches: false),
          minute * 60,
          'Time to sit'
        ),
      };

      // What iOS holds, has on screen, and has shown so far.
      final waiting = <int, Map>{};
      final onScreen = <int, Map>{};
      final shown = <String>[];

      void display(Map alert) {
        onScreen[alert['id']] = alert;
        shown.add(alert['title']);
      }

      /// iOS shows what is due by [time].
      void passTo(DateTime time) {
        now = time;
        for (final id in waiting.keys.toList()..sort()) {
          if (id * 1000 <= now.millisecondsSinceEpoch) {
            display(waiting.remove(id)!);
          }
        }
      }

      setUp(() {
        waiting.clear();
        onScreen.clear();
        shown.clear();
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          final args = call.arguments;
          switch (call.method) {
            case 'zonedSchedule':
              waiting[args['id']] = args;
            case 'show':
              waiting.remove(args['id']);
              display(args);
            case 'cancel':
              waiting.remove(args);
              onScreen.remove(args);
            case 'cancelAll':
              waiting.clear();
              onScreen.clear();
            case 'cancelAllPendingNotifications':
              waiting.clear();
            case 'checkPermissions':
              return {'isEnabled': true};
            case 'pendingNotificationRequests' || 'getActiveNotifications':
              final from = call.method == 'getActiveNotifications'
                  ? onScreen
                  : waiting;
              return [
                for (final a in from.values)
                  {
                    for (final key in ['id', 'title', 'body', 'payload'])
                      key: a[key]
                  }
              ];
          }
          return null;
        });
      });

      /// Starts so that every alert is due 400 ms into a second.
      Future<DateTime> begin(TimerSettings settings) async {
        await openIOS();
        now = DateTime.fromMillisecondsSinceEpoch(
            now.millisecondsSinceEpoch ~/ 1000 * 1000 + 1400,
            isUtc: true);
        await start(settings);
        return now;
      }

      Future<void> comeBack() async {
        controller.refresh();
        controller.rescheduleReminders(clearShown: true);
        await settle();
      }

      for (final MapEntry(key: what, value: (settings, after, title))
          in cases.entries) {
        test('is shown once when opening and returning: $what', () async {
          final due = (await begin(settings)).add(after);
          passTo(due.add(ms * 100));
          final before = shown.length;
          controller.dispose();
          await openIOS();
          expect(onScreen, isEmpty);
          passTo(due.add(ms * 200));
          await comeBack();
          expect(shown.skip(before), isEmpty);
          passTo(due.add(ms * 600));
          expect(shown.skip(before), [title]);
          final planned = waiting.keys.toSet();
          passTo(due.add(ms * 700));
          await comeBack();
          expect(shown.skip(before), [title]);
          expect(onScreen, isEmpty);
          expect(waiting.keys.toSet(), containsAll(planned));
        });

        test('is shown once if iOS does so while the app opens: $what',
            () async {
          final due = (await begin(settings)).add(after);
          passTo(due.add(ms * 100));
          final before = shown.length;
          controller.dispose();
          reminders = Reminders(
              apple: AppleReminders(isIOS: true, clock: () => now),
              clock: () => now);
          controller = TimerController(
              store: reminders.apple!.store,
              reminders: reminders,
              clock: () => now);
          await controller.load(clearShown: true);
          passTo(due.add(ms * 700));
          await reminders.init(onTap: controller.tap, onOpen: () {});
          await settle();
          expect(shown.skip(before), [title]);
        });
      }

      test('goes when a control has answered it', () async {
        final due = (await begin(usual)).add(minute * 40);
        passTo(due.add(ms * 100));
        final before = shown.length;
        controller.switchPhase();
        await settle();
        await comeBack();
        passTo(due.add(ms * 700));
        expect(shown.skip(before), isEmpty);
        expect(onScreen, isEmpty);
      });

      test('goes when the timer stops or pauses', () async {
        for (final end in [() => controller.pause(), () => controller.stop()]) {
          final due = (await begin(usual)).add(minute * 40);
          passTo(due.add(ms * 100));
          end();
          await settle();
          expect(waiting, isEmpty);
          expect(onScreen, isEmpty);
          controller.dispose();
        }
        await openIOS();
      });

      test('is not made up when iOS never had it', () async {
        // The 12 nudges end after 90 minutes. Another would be due at 120.
        final began = await begin(usual);
        passTo(began.add(minute * 120 + ms * 100));
        final before = shown.length;
        controller.dispose();
        await openIOS();
        passTo(began.add(minute * 120 + ms * 700));
        expect(shown.skip(before), isEmpty);
      });
    });

    testWidgets('tops up between the last two alerts while the app stays open',
        (tester) async {
      await tester.runAsync(openIOS);
      final apple = AppleReminders(isIOS: true, clock: () => now);
      var toppedUp = 0;
      void deliver(TimerSettings settings) => unawaited(apple.deliverAhead(
          planAlerts(TimerSession.start(settings, now), now),
          clearShown: false,
          show: null,
          received: now,
          topUp: () => toppedUp++));

      // The last nudges come 85 and 90 minutes after the start.
      deliver(const TimerSettings());
      await tester.pump(minute * 87);
      expect(toppedUp, 0);
      await tester.pump(minute);
      expect(toppedUp, 1);

      now = now.add(minute * 88);
      deliver(const TimerSettings());
      apple.cancelTopUp();
      await tester.pump(minute * 100);
      expect(toppedUp, 1);
      debugDefaultTargetPlatformOverride = null;
    });

    test('alerts carry the phase picture, or go without if it is refused',
        () async {
      await openIOS();
      final asked = <Phase>[];
      final apple = AppleReminders(
        isIOS: true,
        clock: () => now,
        imageFile: (phase) {
          asked.add(phase);
          return phase == Phase.sit ? 'sit.png' : 'bad.png';
        },
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        final files = call.arguments?['platformSpecifics']?['attachments'];
        if (files is List && files.single['filePath'] == 'bad.png') {
          throw PlatformException(code: 'bad picture');
        }
        calls.add(call);
        return null;
      });
      calls.clear();
      final s = TimerSession.start(const TimerSettings(), now);
      await apple.deliverAhead(planAlerts(s, now),
          clearShown: true, show: null, received: now, topUp: () {});
      apple.cancelTopUp();
      // The warning shows the current phase, the others the upcoming one.
      expect(asked, [Phase.sit, for (var i = 0; i < 13; i++) Phase.stand]);
      final sent = of('zonedSchedule');
      expect(sent, hasLength(14));
      expect([
        for (final c in sent)
          c.arguments['platformSpecifics']['attachments'] != null
      ], [true, for (var i = 0; i < 13; i++) false]);
    });

    test('a paused session stays, with nothing planned', () async {
      await openIOS();
      await start();
      controller.pause();
      await settle();
      controller.dispose();
      now = now.add(const Duration(days: 30));
      calls.clear();
      await openIOS();
      expect(controller.session!.isPaused, isTrue);
      expect(of('zonedSchedule'), isEmpty);
    });
  });

  group('an iOS session saved by alpha.8', () {
    Future<void> saveOld(Map<String, Object?> changes) async {
      final json = TimerSession.start(
              const TimerSettings(confirmSwitches: false), now)
          .toJson()
        ..addAll(changes);
      for (final key in ['version', 'controls', 'phaseSpanMs']) {
        json.remove(key);
      }
      json['settings'] = {...json['settings'] as Map<String, Object?>}
        ..remove('confirmSwitches')
        ..remove('nudgeMinutes');
      SharedPreferences.setMockInitialValues(
          {'timer_session': jsonEncode(json)});
    }

    test('has no 8-hour rule, and stays automatic', () async {
      await saveOld({
        'lastControlAt':
            now.subtract(const Duration(hours: 20)).toIso8601String(),
      });
      now = now.add(minute * 40);
      await openIOS();
      expect(controller.session!.settings.confirmSwitches, isFalse);
      // New timers confirm.
      expect(controller.settings.confirmSwitches, isTrue);
      expect(controller.session!.phase, Phase.stand);
      expect(controller.remaining, minute * 20);
    });

    test('with a negative paused time is unreadable', () async {
      await saveOld(const {'phaseEndsAt': null, 'pausedRemainingMs': -1});
      await openIOS();
      expect(controller.session, isNull);
    });
  });

  group('a timer saved by v0.1.0-alpha.7', () {
    Future<void> saveOld({bool paused = false, String phase = 'Stand'}) =>
        IOSTimerState(
          phase: phase,
          phaseStart: now.subtract(minute * 10).toLocal(),
          durationSeconds: 20 * 60,
          remainingSeconds: 9 * 60,
          paused: paused,
          walkCycles: 1,
          settings: {
            'sitMinutes': 45,
            'standMinutes': 15,
            'walkEnabled': true,
            'walkMinutes': 3,
            'walkFrequency': 2,
            'startPhase': 'Stand',
            'useSeconds': false,
            'warningEnabled': true,
            'warningTime': 4,
            'keepScreenOn': true,
          },
        ).save();

    test('carries over once, running, with its settings', () async {
      await saveOld();
      await openIOS();
      final s = controller.session!;
      expect(s.phase, Phase.stand);
      expect(s.phaseEndsAt, now.add(minute * 10));
      expect(s.upcomingPhase, Phase.walk);
      for (final (settings, confirms) in [
        (s.settings, false),
        (controller.settings, true),
      ]) {
        expect(settings.toJson(), {
          'sitMinutes': 45,
          'standMinutes': 15,
          'walkEnabled': true,
          'walkMinutes': 3,
          'walkFrequency': 2,
          'startPhase': 'stand',
          'useSeconds': false,
          'warningEnabled': true,
          'warningTime': 4,
          'keepScreenOn': true,
          'confirmSwitches': confirms,
          'nudgeMinutes': 5,
        });
      }
      expect(await IOSTimerState.load(), isNull);
      controller.stop();
      await settle();
      controller.dispose();
      await openIOS();
      expect(controller.session, isNull);
    });

    test('carries over paused', () async {
      await saveOld(paused: true);
      await openIOS();
      expect(controller.session!.isPaused, isTrue);
      expect(controller.remaining, minute * 9);
    });

    for (final what in ['settings', 'session']) {
      test('a failed $what save still uses the timer and keeps it for next time',
          () async {
        await saveOld();
        await openIOS(FailingIOSStore(
            settings: what == 'settings', session: what == 'session'));
        expect(controller.remaining, minute * 10);
        expect(controller.settings.sitMinutes, 45);
        expect(await IOSTimerState.load(), isNotNull);
        controller.dispose();
        await openIOS();
        expect(controller.remaining, minute * 10);
        expect(controller.settings.sitMinutes, 45);
        expect(await IOSTimerState.load(), isNull);
      });
    }

    test('a later save finishes a failed import, so it does not come back',
        () async {
      await saveOld();
      final store = FailingIOSStore(settings: true);
      await openIOS(store);
      store.settings = false;
      controller.stop();
      await settle();
      expect(await IOSTimerState.load(), isNull);
      controller.dispose();
      await openIOS();
      expect(controller.session, isNull);
      expect(controller.settings.sitMinutes, 45);
    });

    test('unreadable data is ignored and cleared', () async {
      Future<void> check() async {
        await openIOS();
        expect(controller.session, isNull);
        expect(controller.settings.toJson(),
            const TimerSettings().toJson());
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.get('ios_running_timer'), isNull);
      }

      await saveOld(phase: 'Jump');
      await check();
      controller.dispose();
      for (final Object bad in ['{"phase":1}', 'x', 3]) {
        SharedPreferences.setMockInitialValues({'ios_running_timer': bad});
        await check();
        if (bad != 3) controller.dispose();
      }
    });
  });
}
