import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import 'phase_image.dart';
import 'timer/timer_settings.dart';

/// iOS keeps at most 64 pending notifications, and each phase needs two.
const int plannedPhaseCount = 16;

final iOSSettings = InitializationSettings(
  iOS: DarwinInitializationSettings(
    // Permission is requested separately so setup never waits on the prompt.
    requestAlertPermission: false,
    requestBadgePermission: false,
    requestSoundPermission: false,
    notificationCategories: [
      for (final unit in ['min', 'sec'])
        DarwinNotificationCategory(
          'warning-$unit',
          actions: [
            for (final delay in [5, 10])
              DarwinNotificationAction.plain(
                'delay$delay',
                'Delay $delay $unit',
                // Without this, iOS runs the action in a background isolate
                // that can't reach the timer.
                options: {DarwinNotificationActionOption.foreground},
              ),
          ],
        ),
    ],
  ),
);

class PlannedPhase {
  const PlannedPhase({
    required this.phase,
    required this.next,
    required this.start,
    required this.end,
  });

  final String phase;
  final String next;
  final DateTime start;
  final DateTime end;
}

/// The current phase followed by the ones after it, if nobody touches the
/// timer. Must follow the same order as TimerSession.onPhaseEnd.
List<PlannedPhase> planPhases({
  required String phase,
  required DateTime start,
  required int durationSeconds,
  required int walkCycles,
  required bool walkEnabled,
  required int walkFrequency,
  required int Function(String phase) secondsFor,
  int count = plannedPhaseCount,
}) {
  final phases = <PlannedPhase>[];
  var seconds = durationSeconds;
  while (phases.length < count) {
    var next = phase == 'Sit' ? 'Stand' : 'Sit';
    if (phase == 'Stand' && walkEnabled) {
      walkCycles++;
      if (walkCycles >= walkFrequency) {
        next = 'Walk';
        walkCycles = 0;
      }
    }
    final end = start.add(Duration(seconds: seconds));
    phases.add(PlannedPhase(phase: phase, next: next, start: start, end: end));
    phase = next;
    start = end;
    seconds = secondsFor(phase);
  }
  return phases;
}

String _warningPayload(DateTime phaseEnd) =>
    'warning-${phaseEnd.millisecondsSinceEpoch}';

/// Whether [response] came from the warning for the phase ending at [phaseEnd].
bool isWarningFor(NotificationResponse response, DateTime phaseEnd) =>
    response.payload == _warningPayload(phaseEnd);

/// iOS suspends the app in the background, so reminders are handed to the
/// system ahead of time instead of being driven by the countdown.
class IOSReminders {
  IOSReminders(this._plugin, {String? Function(Phase phase)? imageFile})
      : _imageFile = imageFile ?? phaseImageFile;

  final FlutterLocalNotificationsPlugin _plugin;
  final String? Function(Phase phase) _imageFile;
  final Set<int> _scheduled = {};
  int _generation = 0;
  int _completed = 0; // Phases finished so far; keeps notification IDs unique

  IOSFlutterLocalNotificationsPlugin? get _iOS =>
      _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();

  Future<void> requestPermission() async {
    try {
      await _iOS?.requestPermissions(alert: true, badge: true, sound: true);
    } catch (error) {
      debugPrint('Failed to request notification permission: $error');
    }
  }

  Future<bool> hasPermission() async {
    final settings = await _iOS?.checkPermissions();
    return settings?.isEnabled == true;
  }

  int _warningId(int phaseNumber) => 1000 + phaseNumber * 2;
  int _switchId(int phaseNumber) => _warningId(phaseNumber) + 1;

  /// Forget what was scheduled. The caller cancels the notifications.
  void reset() {
    _generation++;
    _scheduled.clear();
  }

  /// Clear reminders that no longer apply. The switch reminder for the phase
  /// that just ended stays, since iOS may be about to show it.
  void phaseCompleted() {
    for (final id in [_warningId(_completed), _switchId(_completed - 1)]) {
      _scheduled.remove(id);
      _plugin.cancel(id).catchError((Object error) {
        debugPrint('[ERROR] Failed to clear iOS reminder: $error');
      });
    }
    _completed++;
  }

  /// Schedule whatever in [phases] isn't scheduled yet. The first entry must
  /// be the current phase. A null [warningSeconds] turns warnings off.
  Future<void> sync(
    List<PlannedPhase> phases, {
    required int? warningSeconds,
    required bool useSeconds,
  }) async {
    // Sent together: iOS can suspend the app at any point between awaits.
    final pending = <Future<void>>[];
    for (final (index, phase) in phases.indexed) {
      if (warningSeconds != null) {
        final warnAt = phase.end.subtract(Duration(seconds: warningSeconds));
        pending.add(_schedule(
          _warningId(_completed + index),
          'Phase ending soon',
          'Current phase (${phase.phase}) will end soon. Delay?',
          warnAt.isBefore(phase.start) ? phase.start : warnAt,
          phase.phase,
          category: useSeconds ? 'warning-sec' : 'warning-min',
          payload: _warningPayload(phase.end),
        ));
      }
      pending.add(_schedule(
        _switchId(_completed + index),
        'Phase switched',
        "It's time to ${phase.next}!",
        phase.end,
        phase.next,
      ));
    }
    await Future.wait(pending);
  }

  Future<void> _schedule(
    int id,
    String title,
    String body,
    DateTime time,
    String picture, {
    String? category,
    String? payload,
  }) async {
    if (!_scheduled.add(id)) return;
    final generation = _generation;
    Future<void> send(List<DarwinNotificationAttachment>? attachments) async {
      final details = NotificationDetails(
        iOS: DarwinNotificationDetails(
          categoryIdentifier: category,
          attachments: attachments,
        ),
      );
      // iOS drops a trigger that passes before it has processed the request,
      // so show a warning that is already due instead of scheduling it.
      if (category != null &&
          time.difference(DateTime.now()) < const Duration(seconds: 2)) {
        await _plugin.show(id, title, body, details, payload: payload);
        return;
      }
      await _plugin.zonedSchedule(
        id,
        title,
        body,
        _triggerTime(time),
        details,
        payload: payload,
        androidScheduleMode: AndroidScheduleMode.exact, // Unused on iOS
      );
    }

    try {
      await sendWithImage(
        _imageFile(Phase.values.byName(picture.toLowerCase())),
        send,
        isCurrent: () => generation == _generation && _scheduled.contains(id),
      );
    } catch (error) {
      // Usually missing permission. Leave it for the next sync to retry.
      if (generation == _generation) _scheduled.remove(id);
      debugPrint('[ERROR] Failed to schedule iOS reminder: $error');
    }
  }

  /// iOS triggers have whole-second precision and never fire if already past,
  /// so round up and keep at least a second of headroom.
  tz.TZDateTime _triggerTime(DateTime time) {
    final earliest = DateTime.now().add(const Duration(seconds: 1));
    final target = time.isBefore(earliest) ? earliest : time;
    return tz.TZDateTime.fromMillisecondsSinceEpoch(
      tz.UTC,
      (target.millisecondsSinceEpoch / 1000).ceil() * 1000,
    );
  }
}
