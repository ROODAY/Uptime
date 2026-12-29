import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import 'apple_timer_stores.dart';
import 'phase_image.dart';
import 'timer/alert_schedule.dart';
import 'timer/alert_tap.dart';
import 'timer/timer_settings.dart';
import 'timer/timer_store.dart';

/// How far ahead iOS is given alerts. It keeps at most 64 for an app, and none
/// can replace another while the app is closed, so nudges would pile up.
const int maxNudgesAhead = 12;
const int maxSwitchesAhead = 16;

/// The alerts of [schedule] after [now] that iOS is given ahead of time.
List<Alert> alertsAhead(AlertSchedule schedule, DateTime now) {
  final alerts = <Alert>[];
  var nudges = 0;
  var switches = 0;
  for (final alert in schedule.after(now)) {
    alerts.add(alert);
    if (alert.kind == AlertKind.nudge && ++nudges == maxNudgesAhead) break;
    if (alert.kind == AlertKind.phaseSwitch && ++switches == maxSwitchesAhead) {
      break;
    }
  }
  return alerts;
}

/// What is special about reminders on macOS and iOS. macOS shows them from the
/// running app. iOS suspends the app in the background and runs none of its
/// code when an alert comes, so it is given the next ones ahead of time.
class AppleReminders {
  AppleReminders({
    required this.isIOS,
    DateTime Function() clock = DateTime.now,
    @visibleForTesting String? Function(Phase phase)? imageFile,
  })  : _clock = clock,
        _imageFile = imageFile ?? phaseImageFile;

  /// Null on other platforms.
  static AppleReminders? forPlatform() {
    if (kIsWeb || !(Platform.isMacOS || Platform.isIOS)) return null;
    return AppleReminders(isIOS: Platform.isIOS);
  }

  final bool isIOS;
  final DateTime Function() _clock;
  final String? Function(Phase phase) _imageFile;
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  Timer? _topUp;

  late final TimerStore store =
      isIOS ? IOSTimerStore(clock: _clock) : AppleTimerStore(clock: _clock);

  /// Where to turn notifications on.
  String get permissionMessage => isIOS
      ? 'Enable notifications for Uptime in Settings for reminders.'
      : 'Enable Uptime in System Settings → Notifications for reminders.';

  IOSFlutterLocalNotificationsPlugin? get _iOS =>
      _plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();

  MacOSFlutterLocalNotificationsPlugin? get _macOS =>
      _plugin.resolvePlatformSpecificImplementation<
          MacOSFlutterLocalNotificationsPlugin>();

  Future<bool> hasPermission() async {
    final options = isIOS
        ? await _iOS?.checkPermissions()
        : await _macOS?.checkPermissions();
    return options?.isEnabled == true;
  }

  /// Whether it was allowed. The answer may never come.
  Future<bool> requestPermission() async {
    try {
      final allowed = isIOS
          ? await _iOS?.requestPermissions(alert: true, badge: true, sound: true)
          : await _macOS?.requestPermissions(
              alert: true, badge: true, sound: true);
      return allowed == true;
    } catch (e) {
      _log('request notification permission', e);
      return false;
    }
  }

  /// Throws if the plugin can't be set up. Also passes on the response that
  /// opened the app.
  Future<void> setUp(void Function(NotificationResponse) onResponse) async {
    // Permission is requested separately so setup never waits on the prompt.
    final settings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
      notificationCategories: _categories,
    );
    // Returns false even on success, as it isn't asked to prompt.
    await _plugin.initialize(
      InitializationSettings(iOS: settings, macOS: settings),
      onDidReceiveNotificationResponse: onResponse,
    );
    final launch = await _plugin.getNotificationAppLaunchDetails();
    final response = launch?.notificationResponse;
    if (launch?.didNotificationLaunchApp == true && response != null) {
      onResponse(response);
    }
  }

  // Buttons can't be chosen per alert, so every set is registered up front.
  static const _answer = 'answer';
  static const _warningMinutes = 'warning-min';
  static const _warningSeconds = 'warning-sec';

  List<DarwinNotificationCategory> get _categories => [
        for (final (id, buttons) in [
          (
            _answer,
            [
              (AlertAction.switchPhase, 'Switch'),
              (AlertAction.skip, 'Skip'),
              (AlertAction.pause, 'Pause'),
            ],
          ),
          for (final (id, unit) in [
            (_warningMinutes, 'min'),
            (_warningSeconds, 'sec'),
          ])
            (
              id,
              [
                (AlertAction.delay5, 'Delay 5 $unit'),
                (AlertAction.delay10, 'Delay 10 $unit'),
              ],
            ),
        ])
          DarwinNotificationCategory(id, actions: [
            for (final (action, label) in buttons)
              DarwinNotificationAction.plain(
                action.id,
                label,
                options: {
                  // Without this, iOS runs the action in a background isolate
                  // that can't reach the timer.
                  if (isIOS) DarwinNotificationActionOption.foreground,
                },
              ),
          ]),
      ];

  static String? _categoryOf(Alert alert) => switch (alert.kind) {
        AlertKind.warning => alert.unit == const Duration(seconds: 1)
            ? _warningSeconds
            : _warningMinutes,
        AlertKind.phaseOver || AlertKind.nudge => _answer,
        AlertKind.phaseSwitch => null,
      };

  static String _payloadOf(Alert alert) =>
      '${alert.control}|${alert.phaseEnd.millisecondsSinceEpoch}';

  /// Null unless a button was tapped.
  AlertTap? tapOf(NotificationResponse response) => response.actionId == null
      ? null
      : AlertTap.decode('${response.actionId}|${response.payload}', _clock());

  Future<void> _withDetails(
    Alert alert,
    bool Function() isCurrent,
    Future<void> Function(NotificationDetails details) send,
  ) =>
      sendWithImage(
        _imageFile(alert.icon),
        (attachments) {
          final details = DarwinNotificationDetails(
            categoryIdentifier: _categoryOf(alert),
            attachments: attachments,
          );
          return send(NotificationDetails(iOS: details, macOS: details));
        },
        isCurrent: isCurrent,
      );

  Future<void> show(int id, Alert alert, String body,
          {required bool Function() isCurrent}) =>
      _withDetails(
        alert,
        isCurrent,
        (details) => _plugin.show(id, alert.title, body, details,
            payload: _payloadOf(alert)),
      );

  Future<void> showTest(int id, String title, String body) async {
    // Otherwise macOS can silently update the previous test in history.
    if (!isIOS) await _plugin.cancel(id);
    const details = DarwinNotificationDetails();
    await _plugin.show(id, title, body,
        const NotificationDetails(iOS: details, macOS: details));
  }

  /// Gives iOS the alerts of [schedule] after [received] in place of those it
  /// has. While the app is open, [topUp] is called before they run out.
  Future<void> deliverAhead(
    AlertSchedule schedule, {
    required bool clearShown,
    required Alert? show,
    required DateTime received,
    required void Function() topUp,
  }) async {
    cancelTopUp();
    final now = _clock();
    final alerts = alertsAhead(schedule, received);
    final goesOn = schedule.period > Duration.zero && alerts.length > 1;
    if (goesOn) {
      // Between two alerts, so none is cancelled just as it comes.
      final last = alerts.last.at;
      final before = alerts[alerts.length - 2].at;
      final at = before.add(last.difference(before) ~/ 2);
      _topUp = Timer(at.difference(now), topUp);
    }
    final keep = await _aboutToShow(alerts);
    final shown = keep != null && clearShown
        ? await _plugin.getActiveNotifications()
        : const <ActiveNotification>[];
    // Sent together: iOS can suspend the app at any point between awaits.
    await Future.wait([
      if (keep != null) ...[
        // Those pending are all in [alerts], which replace them.
        for (final old in shown)
          if (old.id != null && old.id != keep) _plugin.cancel(old.id!),
      ] else if (clearShown)
        _plugin.cancelAll()
      else
        _plugin.cancelAllPendingNotifications(),
      if (show != null) _send(show, show.body(now), now),
      for (final alert in alerts)
        _send(
          alert,
          goesOn && alert == alerts.last && alert.kind == AlertKind.nudge
              ? '${alert.body(alert.at)} '
                  'This is the last reminder until you open Uptime.'
              : alert.body(alert.at),
          now,
        ),
    ]);
  }

  /// The id of an alert that is due but that iOS has yet to show, as it does so
  /// on the next whole second. It is not among [alerts], the ones after it, and
  /// is left for iOS to show. Null once a control has made it out of date.
  Future<int?> _aboutToShow(List<Alert> alerts) async {
    if (alerts.isEmpty) return null;
    try {
      final ids = {for (final alert in alerts) _idOf(alert)};
      for (final old in await _plugin.pendingNotificationRequests()) {
        if (!ids.contains(old.id) &&
            old.payload?.split('|').first == alerts.first.control) {
          return old.id;
        }
      }
    } catch (e) {
      debugPrint('[ERROR] Failed to read the planned reminders: $e');
    }
    return null;
  }

  void cancelTopUp() {
    _topUp?.cancel();
    _topUp = null;
  }

  /// iOS triggers have whole-second precision, so round up.
  static int _secondOf(Alert alert) =>
      (alert.at.millisecondsSinceEpoch / 1000).ceil();

  /// The same alert always has the same id, so giving it again replaces it.
  static int _idOf(Alert alert) => _secondOf(alert) % 0x7fffffff;

  Future<void> _send(Alert alert, String body, DateTime now) async {
    final id = _idOf(alert);
    try {
      // iOS drops a trigger that passes before it has processed the request.
      if (alert.at.difference(now) < const Duration(seconds: 2)) {
        return await show(id, alert, body, isCurrent: () => true);
      }
      await _withDetails(
        alert,
        () => true,
        (details) => _plugin.zonedSchedule(
          id,
          alert.title,
          body,
          tz.TZDateTime.fromMillisecondsSinceEpoch(
              tz.UTC, _secondOf(alert) * 1000),
          details,
          payload: _payloadOf(alert),
          androidScheduleMode: AndroidScheduleMode.exact, // Unused on iOS
        ),
      );
    } catch (e) {
      // Usually missing permission; they are given again once it is allowed.
      _log('schedule a reminder', e);
    }
  }

  void _log(String what, Object e) {
    // ignore: avoid_print
    print('[ERROR] Failed to $what: $e');
  }
}
