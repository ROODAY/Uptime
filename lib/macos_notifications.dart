import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'phase_image.dart';
import 'timer/timer_settings.dart';

/// Register both units up front since developer mode can change mid-session.
final macOSSettings = InitializationSettings(
  macOS: DarwinInitializationSettings(
    // Register the plugin without waiting on the system permission prompt.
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
              ),
          ],
        ),
    ],
  ),
);

/// Use the running countdown as the clock. A separate phase-switch timer
/// could fire twice, or fire while paused or after skipping a phase.
class MacOSReminders {
  MacOSReminders(this._plugin, {String? Function(Phase phase)? imageFile})
      : _imageFile = imageFile ?? phaseImageFile;

  final FlutterLocalNotificationsPlugin _plugin;
  final String? Function(Phase phase) _imageFile;
  int _generation = DateTime.now().microsecondsSinceEpoch;
  bool _warned = false;

  MacOSFlutterLocalNotificationsPlugin? get _macOS =>
      _plugin
          .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin
          >();

  Future<void> requestPermission() async {
    try {
      await _macOS?.requestPermissions(alert: true, badge: true, sound: true);
    } catch (error) {
      debugPrint('Failed to request notification permission: $error');
    }
  }

  Future<bool> hasPermission() async {
    final settings = await _macOS?.checkPermissions();
    return settings?.isEnabled == true;
  }

  /// [phase] is a phase's label.
  Future<void> _send(
    String phase,
    Future<void> Function(List<DarwinNotificationAttachment>? attachments) send,
  ) {
    final generation = _generation;
    return sendWithImage(
      _imageFile(Phase.values.byName(phase.toLowerCase())),
      send,
      isCurrent: () => generation == _generation,
    );
  }

  void reset() {
    _generation++;
    _warned = false;
  }

  bool isCurrentWarning(NotificationResponse response) =>
      _warned && response.payload == 'warning-$_generation';

  Future<void> checkWarning({
    required String phase,
    required int remaining,
    required int warningTime,
    required bool useSeconds,
  }) async {
    if (_warned ||
        remaining <= 0 ||
        remaining > warningTime * (useSeconds ? 1 : 60)) {
      return;
    }
    _warned = true;
    try {
      await _send(
        phase,
        (attachments) => _plugin.show(
          0,
          'Phase ending soon',
          'Current phase ($phase) will end soon. Delay?',
          NotificationDetails(
            macOS: DarwinNotificationDetails(
              categoryIdentifier: useSeconds ? 'warning-sec' : 'warning-min',
              attachments: attachments,
            ),
          ),
          payload: 'warning-$_generation',
        ),
      );
    } catch (error) {
      debugPrint('[ERROR] Failed to show macOS warning: $error');
    }
  }

  Future<void> switchPhase(String phase) async {
    reset();
    try {
      final generation = _generation;
      // Reusing a delivered ID silently updates the old notification on
      // macOS. Clear both records so each phase can present a fresh banner.
      await Future.wait([_plugin.cancel(0), _plugin.cancel(1)]);
      if (generation != _generation) return;
      await _send(
        phase,
        (attachments) => _plugin.show(
          1,
          'Phase switched',
          "It's time to $phase!",
          NotificationDetails(
            macOS: DarwinNotificationDetails(attachments: attachments),
          ),
        ),
      );
    } catch (error) {
      debugPrint('[ERROR] Failed to show macOS phase switch: $error');
    }
  }
}
