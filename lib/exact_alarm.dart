import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _explainedKey = 'exact_alarm_explained';

/// Android's exact alarm permission, asked about once. Without it Android may
/// hold reminders back, so the app explains once and then leaves it to Settings.
class ExactAlarm {
  ExactAlarm({
    Future<bool> Function()? isGranted,
    Future<void> Function()? openSettings,
    @visibleForTesting bool? supported,
  })  : _isGranted = isGranted ?? (() => Permission.scheduleExactAlarm.isGranted),
        // request() opens Android's own page for this permission.
        _openSettings =
            openSettings ?? (() => Permission.scheduleExactAlarm.request()),
        supported = supported ?? (!kIsWeb && Platform.isAndroid);

  final Future<bool> Function() _isGranted;
  final Future<void> Function() _openSettings;

  /// Android only.
  final bool supported;

  // Set from the moment someone is told yes, so a second question asked before
  // the answer is saved gets no.
  bool _claimed = false;

  /// True once at most: supported, not granted and never explained. Any failure
  /// is logged and counts as no.
  Future<bool> shouldExplain() async {
    if (!supported || _claimed) return false;
    _claimed = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final explained = prefs.getBool(_explainedKey) ?? false;
      if (!explained && !await _isGranted()) return true;
    } catch (e) {
      _log('check the exact alarm permission', e);
    }
    _claimed = false;
    return false;
  }

  /// Remembers the explanation was shown, whatever the answer.
  Future<void> markExplained() async {
    _claimed = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_explainedKey, true);
    } catch (e) {
      _log('save that the exact alarm permission was explained', e);
    }
  }

  Future<bool> isGranted() => _isGranted();

  Future<void> openSettings() => _openSettings();
}

void _log(String what, Object e) {
  // ignore: avoid_print
  print('[ERROR] Failed to $what: $e');
}
