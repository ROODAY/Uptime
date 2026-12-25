import 'package:Uptime/ios_notifications.dart';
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
  late IOSReminders reminders;
  late DateTime start;
  bool allowed = true;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    IOSFlutterLocalNotificationsPlugin.registerWith();
    calls.clear();
    allowed = true;
    start = DateTime.now();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'zonedSchedule' && !allowed) {
        throw PlatformException(code: 'Error 1');
      }
      return null;
    });
    reminders = IOSReminders(FlutterLocalNotificationsPlugin());
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  List<PlannedPhase> plan({
    String phase = 'Sit',
    int walkCycles = 0,
    bool walkEnabled = false,
    int walkFrequency = 2,
    int count = 3,
  }) => planPhases(
    phase: phase,
    start: start,
    durationSeconds: 1800,
    walkCycles: walkCycles,
    walkEnabled: walkEnabled,
    walkFrequency: walkFrequency,
    secondsFor: (p) => {'Sit': 1800, 'Stand': 1200, 'Walk': 300}[p]!,
    count: count,
  );

  Future<void> sync(List<PlannedPhase> phases, {bool warn = true}) =>
      reminders.sync(
        phases,
        warningSeconds: warn ? 300 : null,
        useSeconds: false,
      );

  List<MethodCall> scheduled() =>
      calls.where((c) => c.method == 'zonedSchedule').toList();

  DateTime timeOf(MethodCall call) =>
      DateTime.parse(call.arguments['scheduledDateTimeISO8601']);

  test('plans back-to-back phases', () {
    final phases = plan();
    expect(phases.map((p) => p.phase), ['Sit', 'Stand', 'Sit']);
    expect(phases.map((p) => p.next), ['Stand', 'Sit', 'Stand']);
    expect(phases[0].end, start.add(const Duration(seconds: 1800)));
    expect(phases[1].start, phases[0].end);
    expect(phases[1].end, start.add(const Duration(seconds: 3000)));
  });

  test('plans walks at the configured frequency', () {
    expect(plan(walkEnabled: true, count: 7).map((p) => p.phase), [
      'Sit', 'Stand', 'Sit', 'Stand', 'Walk', 'Sit', 'Stand', //
    ]);
    // One Sit/Stand cycle is already done, so this Stand leads to a walk.
    expect(
      plan(phase: 'Stand', walkCycles: 1, walkEnabled: true).map((p) => p.next),
      ['Walk', 'Sit', 'Stand'],
    );
  });

  test('schedules a warning and a switch for every planned phase', () async {
    final phases = plan();
    await sync(phases);
    final all = scheduled();
    expect(all, hasLength(6));
    expect(all.map((c) => c.arguments['id']).toSet(), hasLength(6));
    expect(
      all[0].arguments['platformSpecifics']['categoryIdentifier'],
      'warning-min',
    );
    final warnAt = phases[0].end.subtract(const Duration(seconds: 300));
    expect(timeOf(all[0]).difference(warnAt).inMilliseconds, inInclusiveRange(0, 999));
    expect(all[1].arguments['body'], contains('Stand'));
    expect(timeOf(all[1]).difference(phases[0].end).inMilliseconds, inInclusiveRange(0, 999));
    // iOS drops fractions, which would otherwise make reminders early.
    expect(all.every((c) => timeOf(c).millisecond == 0), isTrue);
  });

  test('stays below the 64 pending notifications iOS keeps', () async {
    await sync(plan(count: plannedPhaseCount));
    expect(scheduled().length, lessThanOrEqualTo(64));
  });

  test('skips warnings when they are turned off', () async {
    await sync(plan(), warn: false);
    expect(scheduled().map((c) => c.arguments['title']).toSet(), {
      'Phase switched',
    });
  });

  test('warns straight away when the warning time has already passed', () async {
    start = DateTime.now().subtract(const Duration(seconds: 1700));
    await sync(plan(count: 1));
    final shown = calls.singleWhere((c) => c.method == 'show').arguments;
    expect(shown['title'], 'Phase ending soon');
    expect(shown['payload'], isNotEmpty);
    expect(shown['platformSpecifics']['categoryIdentifier'], 'warning-min');
    expect(scheduled().single.arguments['title'], 'Phase switched');
  });

  test('only adds the new phase after one completes', () async {
    final phases = plan(count: 4);
    await sync(phases.sublist(0, 3));
    final switchId = scheduled()[1].arguments['id'];
    calls.clear();
    reminders.phaseCompleted();
    await sync(phases.sublist(1));
    expect(scheduled(), hasLength(2));
    // The switch reminder may not have fired yet, so it must survive.
    expect(
      calls.where((c) => c.method == 'cancel').map((c) => c.arguments),
      isNot(contains(switchId)),
    );
  });

  test('reset makes the next sync schedule everything again', () async {
    await sync(plan());
    calls.clear();
    reminders.reset();
    await sync(plan());
    expect(scheduled(), hasLength(6));
  });

  test('cancelling during a sync leaves nothing scheduled after it', () async {
    final plugin = FlutterLocalNotificationsPlugin();
    final syncing = sync(plan());
    reminders.reset();
    await Future.wait([syncing, plugin.cancelAll()]);
    expect(scheduled(), hasLength(6));
    expect(calls.last.method, 'cancelAll');
  });

  test('retries after permission is granted', () async {
    allowed = false;
    await sync(plan());
    calls.clear();
    allowed = true;
    await sync(plan());
    expect(scheduled(), hasLength(6));
  });

  test('accepts Delay only from the current phase', () async {
    final phases = plan();
    await sync(phases);
    final response = NotificationResponse(
      notificationResponseType:
          NotificationResponseType.selectedNotificationAction,
      actionId: 'delay5',
      payload: scheduled().first.arguments['payload'],
    );
    expect(isWarningFor(response, phases[0].end), isTrue);
    expect(isWarningFor(response, phases[1].end), isFalse);
  });

  test('Delay buttons bring the app to the foreground', () async {
    await FlutterLocalNotificationsPlugin().initialize(iOSSettings);
    final settings = calls.single.arguments;
    expect(settings['requestAlertPermission'], isFalse);
    final categories = settings['notificationCategories'] as List;
    expect(categories.map((c) => c['identifier']), [
      'warning-min',
      'warning-sec',
    ]);
    for (final category in categories) {
      for (final action in category['actions'] as List) {
        expect(action['options'], [1 << 2]);
      }
    }
  });

  test('sends the picture of the next phase, or of the current one in a warning',
      () async {
    reminders = IOSReminders(FlutterLocalNotificationsPlugin(),
        imageFile: (phase) => '/${phase.name}.png');
    await sync(plan(count: 1));
    expect([
      for (final c in scheduled())
        c.arguments['platformSpecifics']['attachments'][0]['filePath']
    ], ['/sit.png', '/stand.png']);
  });

  test('a refused picture leaves the reminder', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final details = (call.arguments as Map?)?['platformSpecifics'] as Map?;
      if (details?['attachments'] != null) {
        throw PlatformException(code: 'Error 101');
      }
      return null;
    });
    reminders = IOSReminders(FlutterLocalNotificationsPlugin(),
        imageFile: (_) => '/x.png');
    await sync(plan(count: 1), warn: false);
    expect([
      for (final c in scheduled())
        c.arguments['platformSpecifics']['attachments'] != null
    ], [true, false]);
    calls.clear();
    await sync(plan(count: 1), warn: false);
    expect(scheduled(), isEmpty);
  });
}
