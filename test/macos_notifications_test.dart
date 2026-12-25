import 'package:Uptime/macos_notifications.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late MacOSReminders reminders;
  bool enabled = false;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    calls.clear();
    enabled = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'checkPermissions') return {'isEnabled': enabled};
      if (call.method == 'initialize') return false;
      return null;
    });
    reminders = MacOSReminders(FlutterLocalNotificationsPlugin());
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  Future<void> tick(int seconds, {bool useSeconds = true}) =>
      reminders.checkWarning(
        phase: 'Sit',
        remaining: seconds,
        warningTime: 5,
        useSeconds: useSeconds,
      );

  test(
    'registers both action categories separately from authorization',
    () async {
      await FlutterLocalNotificationsPlugin().initialize(macOSSettings);
      final settings = calls.single.arguments;
      expect(settings['requestAlertPermission'], isFalse);
      expect(settings['requestSoundPermission'], isFalse);
      expect(settings['requestBadgePermission'], isFalse);
      final categories = settings['notificationCategories'] as List;
      expect(categories.map((c) => c['identifier']), [
        'warning-min',
        'warning-sec',
      ]);
      for (final category in categories) {
        final actions = category['actions'] as List;
        expect(actions.map((a) => a['identifier']), ['delay5', 'delay10']);
        final unit = category['identifier'] == 'warning-sec' ? 'sec' : 'min';
        expect(actions.map((a) => a['title']), [
          'Delay 5 $unit',
          'Delay 10 $unit',
        ]);
      }
      await reminders.requestPermission();
      expect(calls.last.method, 'requestPermissions');
      expect(calls.last.arguments['alert'], isTrue);
      expect(await reminders.hasPermission(), isFalse);
      enabled = true;
      expect(await reminders.hasPermission(), isTrue);
    },
  );

  test('warns once per phase and rejects a stale delay action', () async {
    await tick(6);
    expect(calls, isEmpty);
    await tick(5);
    await tick(4);
    final warning = calls.single.arguments;
    expect(warning['id'], 0);
    expect(warning['platformSpecifics']['categoryIdentifier'], 'warning-sec');
    final action = NotificationResponse(
      notificationResponseType:
          NotificationResponseType.selectedNotificationAction,
      payload: warning['payload'],
      actionId: 'delay5',
    );
    expect(reminders.isCurrentWarning(action), isTrue);
    await reminders.switchPhase('Stand');
    expect(calls.map((c) => c.method), ['show', 'cancel', 'cancel', 'show']);
    // Clearing ID 1 matters even when there was no warning. Otherwise the
    // next switch silently updates the old entry in Notification Center.
    expect(calls.where((c) => c.method == 'cancel').map((c) => c.arguments), [
      0,
      1,
    ]);
    expect(calls.last.arguments['id'], 1);
    expect(calls.last.arguments['body'], contains('Stand'));
    await tick(4);
    expect(reminders.isCurrentWarning(action), isFalse);
  });

  test('converts minutes and re-arms after extending or skipping', () async {
    await tick(301, useSeconds: false);
    await tick(299, useSeconds: false);
    expect(
      calls.single.arguments['platformSpecifics']['categoryIdentifier'],
      'warning-min',
    );
    reminders.reset();
    await tick(0);
    expect(calls, hasLength(1));
    await tick(300, useSeconds: false);
    expect(calls, hasLength(2));
  });

  test('stopping during cancellation suppresses a late switch', () async {
    final switching = reminders.switchPhase('Stand');
    reminders.reset();
    await switching;
    expect(calls.map((c) => c.method), ['cancel', 'cancel']);
  });

  test('sends the picture of the phase, and the reminder without it if refused',
      () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'show') return null;
      calls.add(call);
      if (call.arguments['platformSpecifics']['attachments'] != null) {
        throw PlatformException(code: 'Error 101');
      }
      return null;
    });
    reminders = MacOSReminders(FlutterLocalNotificationsPlugin(),
        imageFile: (phase) => '/${phase.name}.png');
    await reminders.switchPhase('Stand');
    expect(calls, hasLength(2));
    expect(calls.first.arguments['platformSpecifics']['attachments'][0]['filePath'],
        '/stand.png');
    expect(calls.last.arguments['platformSpecifics']['attachments'], isNull);
  });
}
