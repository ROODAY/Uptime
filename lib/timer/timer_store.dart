import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'timer_session.dart';

const String _settingsKey = 'timer_settings';
const String _sessionKey = 'timer_session';

abstract class TimerStore {
  Future<TimerSettings> loadSettings();
  Future<TimerSession?> loadSession();
  Future<void> saveSettings(TimerSettings settings);

  /// Null clears.
  Future<void> saveSession(TimerSession? session);
}

/// Developer options (`useSeconds`) are not saved in settings.
String _encodeSettings(TimerSettings settings) =>
    jsonEncode(settings.copyWith(useSeconds: false).toJson());

String _encodeSession(TimerSession session) => jsonEncode(session.toJson());

Map<String, Object?>? _decodeMap(Object? raw) {
  if (raw is! String) return null;
  try {
    final json = jsonDecode(raw);
    return json is Map<String, Object?> ? json : null;
  } catch (_) {
    return null;
  }
}

TimerSettings _decodeSettings(Object? raw) {
  final json = _decodeMap(raw);
  if (json == null) return const TimerSettings();
  try {
    return TimerSettings.fromJson(json);
  } catch (_) {
    return const TimerSettings();
  }
}

TimerSession? _decodeSession(Object? raw) {
  final json = _decodeMap(raw);
  if (json == null) return null;
  try {
    return TimerSession.fromJson(json);
  } catch (_) {
    return null;
  }
}

/// Saves JSON strings in shared preferences. Corrupt or mistyped values load
/// as defaults (settings) or null (session); they never throw.
class PrefsTimerStore implements TimerStore {
  @override
  Future<TimerSettings> loadSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return _decodeSettings(prefs.get(_settingsKey));
    } catch (e) {
      // ignore: avoid_print
      print('[ERROR] Failed to load timer settings: $e');
      return const TimerSettings();
    }
  }

  @override
  Future<TimerSession?> loadSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return _decodeSession(prefs.get(_sessionKey));
    } catch (e) {
      // ignore: avoid_print
      print('[ERROR] Failed to load timer session: $e');
      return null;
    }
  }

  @override
  Future<void> saveSettings(TimerSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    final ok = await prefs.setString(_settingsKey, _encodeSettings(settings));
    if (!ok) throw Exception('setString returned false');
  }

  @override
  Future<void> saveSession(TimerSession? session) async {
    final prefs = await SharedPreferences.getInstance();
    final ok = session == null
        ? await prefs.remove(_sessionKey)
        : await prefs.setString(_sessionKey, _encodeSession(session));
    if (!ok) throw Exception('preferences write returned false');
  }
}

/// Keeps everything in memory: for a second desktop copy, which must not
/// overwrite the first copy's data, and for tests.
class MemoryTimerStore implements TimerStore {
  String? _settings;
  String? _session;

  @override
  Future<TimerSettings> loadSettings() async => _decodeSettings(_settings);

  @override
  Future<TimerSession?> loadSession() async => _decodeSession(_session);

  @override
  Future<void> saveSettings(TimerSettings settings) async {
    _settings = _encodeSettings(settings);
  }

  @override
  Future<void> saveSession(TimerSession? session) async {
    _session = session == null ? null : _encodeSession(session);
  }
}
