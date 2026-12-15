import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The running timer, saved because iOS may close the app in the background
/// while its reminders are still scheduled.
class IOSTimerState {
  const IOSTimerState({
    required this.phase,
    required this.phaseStart,
    required this.durationSeconds,
    required this.remainingSeconds,
    required this.paused,
    required this.walkCycles,
    required this.settings,
  });

  static const _key = 'ios_running_timer';

  final String phase;
  final DateTime phaseStart;
  final int durationSeconds;
  final int remainingSeconds;
  final bool paused;
  final int walkCycles;

  /// The settings the timer was started with.
  final Map<String, dynamic> settings;

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode({
        'phase': phase,
        'phaseStart': phaseStart.microsecondsSinceEpoch,
        'durationSeconds': durationSeconds,
        'remainingSeconds': remainingSeconds,
        'paused': paused,
        'walkCycles': walkCycles,
        'settings': settings,
      }),
    );
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }

  static Future<IOSTimerState?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_key);
    if (stored == null) return null;
    try {
      final json = jsonDecode(stored) as Map<String, dynamic>;
      return IOSTimerState(
        phase: json['phase'] as String,
        phaseStart: DateTime.fromMicrosecondsSinceEpoch(
          json['phaseStart'] as int,
        ),
        durationSeconds: json['durationSeconds'] as int,
        remainingSeconds: json['remainingSeconds'] as int,
        paused: json['paused'] as bool,
        walkCycles: json['walkCycles'] as int,
        settings: json['settings'] as Map<String, dynamic>,
      );
    } catch (error) {
      debugPrint('[ERROR] Ignoring unreadable saved timer: $error');
      return null;
    }
  }
}
