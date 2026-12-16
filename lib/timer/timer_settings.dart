import 'package:flutter/foundation.dart';

enum Phase {
  sit('Sit'),
  stand('Stand'),
  walk('Walk');

  const Phase(this.label);
  final String label;
}

@immutable
class TimerSettings {
  const TimerSettings({
    this.sitMinutes = 30,
    this.standMinutes = 30,
    this.walkEnabled = false,
    this.walkMinutes = 5,
    this.walkFrequency = 2,
    this.startPhase = Phase.sit,
    this.warningEnabled = true,
    this.warningTime = 5,
    this.keepScreenOn = false,
    this.useSeconds = false,
    this.confirmSwitches = false,
    this.nudgeMinutes = 5,
  });

  final int sitMinutes;
  final int standMinutes;
  final bool walkEnabled;
  final int walkMinutes;
  final int walkFrequency;
  final Phase startPhase;
  final bool warningEnabled;
  final int warningTime;
  final bool keepScreenOn;
  final bool useSeconds;

  /// Wait in a phase, counting over, until the user confirms the switch.
  final bool confirmSwitches;

  /// Minutes between reminders while a phase is over.
  final int nudgeMinutes;

  /// [n] seconds in seconds mode, otherwise [n] minutes.
  Duration units(int n) => useSeconds ? Duration(seconds: n) : Duration(minutes: n);

  Duration lengthOf(Phase phase) {
    switch (phase) {
      case Phase.sit:
        return units(sitMinutes);
      case Phase.stand:
        return units(standMinutes);
      case Phase.walk:
        return units(walkMinutes);
    }
  }

  TimerSettings copyWith({
    int? sitMinutes,
    int? standMinutes,
    bool? walkEnabled,
    int? walkMinutes,
    int? walkFrequency,
    Phase? startPhase,
    bool? warningEnabled,
    int? warningTime,
    bool? keepScreenOn,
    bool? useSeconds,
    bool? confirmSwitches,
    int? nudgeMinutes,
  }) {
    return TimerSettings(
      sitMinutes: sitMinutes ?? this.sitMinutes,
      standMinutes: standMinutes ?? this.standMinutes,
      walkEnabled: walkEnabled ?? this.walkEnabled,
      walkMinutes: walkMinutes ?? this.walkMinutes,
      walkFrequency: walkFrequency ?? this.walkFrequency,
      startPhase: startPhase ?? this.startPhase,
      warningEnabled: warningEnabled ?? this.warningEnabled,
      warningTime: warningTime ?? this.warningTime,
      keepScreenOn: keepScreenOn ?? this.keepScreenOn,
      useSeconds: useSeconds ?? this.useSeconds,
      confirmSwitches: confirmSwitches ?? this.confirmSwitches,
      nudgeMinutes: nudgeMinutes ?? this.nudgeMinutes,
    );
  }

  Map<String, Object?> toJson() => {
        'sitMinutes': sitMinutes,
        'standMinutes': standMinutes,
        'walkEnabled': walkEnabled,
        'walkMinutes': walkMinutes,
        'walkFrequency': walkFrequency,
        'startPhase': startPhase.name,
        'warningEnabled': warningEnabled,
        'warningTime': warningTime,
        'keepScreenOn': keepScreenOn,
        'useSeconds': useSeconds,
        'confirmSwitches': confirmSwitches,
        'nudgeMinutes': nudgeMinutes,
      };

  /// Missing, mistyped or below-1 numbers fall back to the defaults. A Walk start phase
  /// becomes Sit when walk is off.
  factory TimerSettings.fromJson(Map<String, Object?> json) {
    const d = TimerSettings();
    int intOf(String key, int fallback) {
      final v = json[key];
      return v is int && v >= 1 ? v : fallback;
    }

    bool boolOf(String key, bool fallback) {
      final v = json[key];
      return v is bool ? v : fallback;
    }

    final walkEnabled = boolOf('walkEnabled', d.walkEnabled);
    var startPhase = Phase.values.firstWhere(
      (p) => p.name == json['startPhase'],
      orElse: () => d.startPhase,
    );
    if (startPhase == Phase.walk && !walkEnabled) startPhase = Phase.sit;
    return TimerSettings(
      sitMinutes: intOf('sitMinutes', d.sitMinutes),
      standMinutes: intOf('standMinutes', d.standMinutes),
      walkEnabled: walkEnabled,
      walkMinutes: intOf('walkMinutes', d.walkMinutes),
      walkFrequency: intOf('walkFrequency', d.walkFrequency),
      startPhase: startPhase,
      warningEnabled: boolOf('warningEnabled', d.warningEnabled),
      warningTime: intOf('warningTime', d.warningTime),
      keepScreenOn: boolOf('keepScreenOn', d.keepScreenOn),
      useSeconds: boolOf('useSeconds', d.useSeconds),
      confirmSwitches: boolOf('confirmSwitches', d.confirmSwitches),
      nudgeMinutes: intOf('nudgeMinutes', d.nudgeMinutes),
    );
  }
}
