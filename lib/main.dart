import 'package:flutter/material.dart';
import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'android_timer.dart';
import 'desktop_tray.dart';
import 'exact_alarm.dart';
import 'guide.dart';
import 'home_widget.dart';
import 'instance_lock.dart';
import 'rating.dart';
import 'reminders.dart';
import 'timer/timer_controller.dart';
import 'timer/timer_session.dart';
import 'timer/timer_store.dart';

const String _themeModeKey = 'theme_mode';

/// Applies a snooze from a macOS or iOS notification button to the running
/// session, in that session's own unit. Does nothing without a session. A null
/// [phaseEndMs] means the current phase, whichever that is.
void snoozeRunningSession(
    TimerController controller, int amount, int? phaseEndMs) {
  final session = controller.session;
  if (session == null) return;
  final by = session.settings.units(amount);
  if (phaseEndMs == null) {
    controller.addTime(by);
  } else {
    controller.snooze(phaseEndMs: phaseEndMs, by: by);
  }
}

/// Brings the window back from the tray. Safe to call any number of times.
void _openWindow() {
  DesktopTray.instance.showWindow().catchError((Object e) {
    print('[ERROR] Failed to show the window: $e');
  });
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  InstanceLock.acquire();
  try {
    await DesktopTray.instance.init();
  } catch (e) {
    print('[ERROR] Failed to initialize desktop tray: $e');
  }
  final reminders = Reminders();
  final TimerStore store = reminders.apple?.store ??
      (Platform.isAndroid
          ? AndroidTimerStore()
          : InstanceLock.isPrimary
              ? PrefsTimerStore()
              : MemoryTimerStore());
  final controller = TimerController(
    store: store,
    reminders: reminders,
    follower: reminders.apple,
  );
  try {
    await controller.load();
  } catch (e) {
    print('[ERROR] Failed to load the timer: $e');
  }
  if (Platform.isAndroid) repairAndroidReminders();
  final showGuide = await shouldShowGuide(
    usedBefore: controller.session != null ||
        (store is AndroidTimerStore && !store.startedEmpty),
  );
  runApp(MainApp(
    controller: controller,
    reminders: reminders,
    showGuide: showGuide,
    onGuideDone: () {
      markGuideSeen();
      _initReminders(controller, reminders);
    },
  ));
  // macOS and iOS ask for notifications here, so the guide comes first.
  if (!showGuide) _initReminders(controller, reminders);
}

/// After load, so a tap that launched the app finds its session. Not awaited:
/// it must never delay or prevent the app opening.
void _initReminders(TimerController controller, Reminders reminders) {
  try {
    reminders
        .init(
          onTap: controller.tap,
          onAppleDelay: (amount) =>
              snoozeRunningSession(controller, amount, null),
          onAppleSnooze: (amount, phaseEndMs) =>
              snoozeRunningSession(controller, amount, phaseEndMs),
          onOpen: _openWindow,
        )
        .catchError((Object e) {
      print('[ERROR] Failed to initialize reminders: $e');
    });
  } catch (e) {
    print('[ERROR] Failed to initialize reminders: $e');
  }
}

class MainApp extends StatefulWidget {
  const MainApp({
    super.key,
    required this.controller,
    required this.reminders,
    this.showGuide = false,
    this.onGuideDone,
  });

  final TimerController controller;
  final Reminders reminders;

  /// Whether the guide comes before the timer screen, which is what asks for
  /// notifications.
  final bool showGuide;
  final VoidCallback? onGuideDone;

  @override
  State<MainApp> createState() => _MainAppState();
}

class _MainAppState extends State<MainApp> {
  ThemeMode _themeMode = ThemeMode.system;
  late bool _showGuide = widget.showGuide;

  @override
  void initState() {
    super.initState();
    _loadThemeMode();
  }

  Future<void> _loadThemeMode() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_themeModeKey);
    if (stored == null) return;
    final mode = switch (stored) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    if (mounted) setState(() => _themeMode = mode);
  }

  Future<void> _setThemeMode(ThemeMode mode) async {
    setState(() => _themeMode = mode);
    // A second copy must not overwrite the first copy's saved theme.
    if (!InstanceLock.isPrimary) return;
    final prefs = await SharedPreferences.getInstance();
    final value = switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    await prefs.setString(_themeModeKey, value);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(brightness: Brightness.light),
      darkTheme: ThemeData(brightness: Brightness.dark),
      themeMode: _themeMode,
      home: _showGuide
          ? GuideScreen(onDone: () {
              setState(() => _showGuide = false);
              widget.onGuideDone?.call();
            })
          : UptimeScreen(
              controller: widget.controller,
              reminders: widget.reminders,
              themeMode: _themeMode,
              onThemeModeChanged: _setThemeMode,
            ),
    );
  }
}

class UptimeScreen extends StatefulWidget {
  const UptimeScreen({
    super.key,
    required this.controller,
    required this.reminders,
    required this.themeMode,
    required this.onThemeModeChanged,
    this.exactAlarm,
    this.rating,
  });

  final TimerController controller;
  final Reminders reminders;

  /// Null uses the real one.
  final ExactAlarm? exactAlarm;

  /// Null uses the real one.
  final Rating? rating;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  @override
  State<UptimeScreen> createState() => _UptimeScreenState();
}

class _UptimeScreenState extends State<UptimeScreen> with WidgetsBindingObserver {
  bool developerMode = false;
  bool _didRequestPermissions = false;
  bool _wakelockOn = false;
  Future<void>? _permissionDialog;
  late final ExactAlarm _exactAlarm = widget.exactAlarm ?? ExactAlarm();
  late final Rating _rating = widget.rating ?? Rating();

  TimerController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    controller.addListener(_syncWakelock);
    _syncWakelock();
  }

  @override
  void didUpdateWidget(UptimeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_syncWakelock);
      controller.addListener(_syncWakelock);
      _syncWakelock();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      controller.appReturned();
      if (Platform.isAndroid) repairAndroidReminders();
      _maybeAskForRating();
    }
  }

  /// When the app is opened, but not on top of something else or while the
  /// timer waits for an answer.
  Future<void> _maybeAskForRating() => _rating.maybeAsk(
        isGoodMoment: () =>
            mounted &&
            !controller.isOver &&
            (ModalRoute.of(context)?.isCurrent ?? false),
      );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didRequestPermissions) {
      _didRequestPermissions = true;
      // macOS and iOS are asked during setup instead.
      if (widget.reminders.apple == null) {
        // Only a timer already there when the screen first builds counts.
        final running = controller.session != null;
        _requestNotificationPermission().then((_) {
          if (running) return _explainExactAlarm();
        }).then((_) => _maybeAskForRating());
      }
    }
  }

  /// On exactly when a session is running, not paused, and keeps the screen
  /// on. The plugin is only called when that changes.
  void _syncWakelock() {
    final s = controller.session;
    final wanted = s != null && !s.isPaused && s.settings.keepScreenOn;
    if (wanted == _wakelockOn) return;
    _wakelockOn = wanted;
    _setWakelock(wanted);
  }

  Future<bool> _requestNotificationPermission() async {
    try {
      return await _askForPermissions();
    } catch (e) {
      // For example another request is already pending: starting must work.
      print('[ERROR] Failed to request notification permission: $e');
      return false;
    }
  }

  Future<bool> _askForPermissions() async {
    if (widget.reminders.apple != null) {
      final problem = await widget.reminders.appleProblem();
      if (problem != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(problem)),
        );
      }
      return problem == null;
    }
    // Windows and Linux don't require notification permissions
    final platform = Theme.of(context).platform;
    if (platform == TargetPlatform.windows ||
        platform == TargetPlatform.linux) {
      return true;
    }

    if (platform == TargetPlatform.android) {
      // Request notification permission (required for Android 13+)
      final status = await Permission.notification.request();
      if (!status.isGranted) {
        if (mounted) {
          // Not awaited: starting doesn't wait for it, but the explanation does.
          _permissionDialog = showDialog<void>(
            context: context,
            builder:
                (context) => AlertDialog(
                  title: const Text('Notification Permission Required'),
                  content: const Text(
                    'Please enable notification permissions in settings to receive reminders.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('OK'),
                    ),
                  ],
                ),
          );
        }
        return false;
      }
      return true;
    }
    return false;
  }

  Future<void> _startTimer() async {
    // Ask first, but start whether or not it was granted.
    final hasPermission = await _requestNotificationPermission();
    if (!hasPermission && kDebugMode) {
      print('[DEBUG] Starting timer without notification permissions');
    }
    if (!mounted || controller.session != null) return;
    controller.start();
    _explainExactAlarm();
  }

  /// Once, after the notification request, and never on top of its dialog. It
  /// never stops the timer, so it is not awaited by Start.
  Future<void> _explainExactAlarm() async {
    try {
      await _permissionDialog;
      if (!mounted || !await _exactAlarm.shouldExplain() || !mounted) return;
      final answer = showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Reminders on time'),
          content: const Text(
            'Android can hold reminders back to save battery. Allow alarms for Uptime so they come on time. You can change this later in Settings.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Not now'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Open settings'),
            ),
          ],
        ),
      );
      await _exactAlarm.markExplained();
      if (await answer == true) await _exactAlarm.openSettings();
    } catch (e) {
      print('[ERROR] Failed to explain the exact alarm permission: $e');
    }
  }

  Future<void> _testNotification() async {
    if (widget.reminders.apple != null &&
        !await _requestNotificationPermission()) {
      return;
    }
    final sent = await widget.reminders.showTest();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(sent
            ? 'Test notification sent!'
            : 'Test notification could not be shown. Check that notifications are initialized and permitted.'),
      ),
    );
  }

  // Wake lock can fail on Linux desktops without an org.freedesktop.ScreenSaver
  // D-Bus service. A failure must not stop the timer from starting.
  Future<void> _setWakelock(bool enable) async {
    try {
      if (enable) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (e) {
      print('[ERROR] Failed to ${enable ? 'enable' : 'disable'} wake lock: $e');
    }
  }

  /// Android's back button on this screen.
  Future<void> _confirmLeave() async {
    final session = controller.session;
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Leave Uptime?'),
        content: session == null
            ? null
            : Text(session.isPaused
                ? 'Your timer stays paused.'
                : 'Your timer and reminders will keep going.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Stay'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Leave'),
          ),
        ],
      ),
    );
    if (leave == true) await SystemNavigator.pop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    controller.removeListener(_syncWakelock);
    if (_wakelockOn) _setWakelock(false);
    super.dispose();
  }

  /// Rounds up, so a fresh 30 minute phase reads 30:00, not 29:59.
  String _formatTime(Duration d) {
    final seconds = (d.inMilliseconds + 999) ~/ 1000;
    final h = seconds ~/ 3600;
    final m = (seconds ~/ 60 % 60).toString().padLeft(2, '0');
    final s = (seconds % 60).toString().padLeft(2, '0');
    // As Android's own clock on the widget.
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final screen = Scaffold(
      appBar: AppBar(
        title: const Text('Uptime'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Settings',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (context) => SettingsScreen(
                    themeMode: widget.themeMode,
                    onThemeModeChanged: widget.onThemeModeChanged,
                    exactAlarm: _exactAlarm,
                    rating: _rating,
                  ),
                ),
              );
            },
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final session = controller.session;
            return session != null
                ? _buildRunning(session)
                : _buildSetup(controller.settings);
          },
        ),
      ),
    );
    if (Theme.of(context).platform != TargetPlatform.android) return screen;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: screen,
    );
  }

  static final ButtonStyle _wideButton = ElevatedButton.styleFrom(
    textStyle: const TextStyle(fontSize: 20),
    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
  );

  IconData _phaseIcon(Phase phase) => switch (phase) {
        Phase.sit => Icons.airline_seat_recline_normal,
        Phase.stand => Icons.man,
        Phase.walk => Icons.directions_walk,
      };

  Widget _buildRunning(TimerSession session) {
    final useSeconds = session.settings.useSeconds;
    final isPaused = session.isPaused;
    final isOver = controller.isOver;
    final over = controller.over;
    final content = Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            height: 48,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(_phaseIcon(session.phase), size: 40),
                  const SizedBox(width: 8),
                  Text(
                    'Current Phase: ${session.phase.label}',
                    style: const TextStyle(
                      fontSize: 40,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
          SizedBox(
            height: 96,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                isOver
                    ? '${_formatTime(Duration(seconds: over.inSeconds))} over'
                    : _formatTime(controller.remaining),
                style: const TextStyle(
                  fontSize: 80,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ),
          // Always takes its space, so the buttons stay put.
          Visibility(
            visible: isOver,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: Text(
              'Next: ${session.upcomingPhase.label}',
              style: const TextStyle(fontSize: 24),
            ),
          ),
          const SizedBox(height: 24),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            alignment: WrapAlignment.center,
            children: [
              for (var min in [5, 10, 15])
                ElevatedButton(
                  onPressed: () =>
                      controller.addTime(session.settings.units(min)),
                  style: ElevatedButton.styleFrom(
                    textStyle: const TextStyle(fontSize: 20),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 16,
                    ),
                  ),
                  child: Text(
                    'Add $min ${useSeconds ? 'sec' : 'min'}',
                  ),
                ),
              ElevatedButton(
                onPressed: () async {
                  final field = TextEditingController();
                  final result = await showDialog<int>(
                    context: context,
                    builder: (dialogContext) {
                      return AlertDialog(
                        title: const Text('Custom Add Time'),
                        content: TextField(
                          controller: field,
                          keyboardType: TextInputType.number,
                          // Keeps the end time in range.
                          maxLength: 3,
                          decoration: InputDecoration(
                            counterText: '',
                            hintText: useSeconds ? 'Seconds' : 'Minutes',
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.of(dialogContext).pop(),
                            child: const Text('Cancel'),
                          ),
                          TextButton(
                            onPressed: () {
                              final val = int.tryParse(field.text);
                              if (val != null && val > 0) {
                                Navigator.of(dialogContext).pop(val);
                              }
                            },
                            child: const Text('OK'),
                          ),
                        ],
                      );
                    },
                  );
                  if (result != null) {
                    controller.addTime(session.settings.units(result));
                  }
                },
                style: ElevatedButton.styleFrom(
                  textStyle: const TextStyle(fontSize: 20),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 16,
                  ),
                ),
                child: const Text('Custom'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ElevatedButton(
                onPressed: controller.switchPhase,
                style: _wideButton,
                child: Text(isOver ? 'Switch' : 'Switch now'),
              ),
              if (isOver) ...[
                const SizedBox(width: 12),
                ElevatedButton(
                  onPressed: controller.skipUpcoming,
                  style: _wideButton,
                  child: const Text('Skip'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 40),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ElevatedButton(
                onPressed: isPaused ? controller.resume : controller.pause,
                style: ElevatedButton.styleFrom(
                  textStyle: const TextStyle(fontSize: 20),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 32,
                    vertical: 18,
                  ),
                ),
                child: Text(isPaused ? 'Resume' : 'Pause'),
              ),
              const SizedBox(width: 24),
              ElevatedButton(
                onPressed: controller.stop,
                style: ElevatedButton.styleFrom(
                  textStyle: const TextStyle(fontSize: 20),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 32,
                    vertical: 18,
                  ),
                ),
                child: const Text('Stop'),
              ),
            ],
          ),
        ],
      ),
    );
    // Centred when it fits; scrolls on a short screen instead of overflowing.
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: content,
        ),
      ),
    );
  }

  Widget _buildSetup(TimerSettings s) {
    final unit = s.useSeconds ? 'sec' : 'min';
    void update(TimerSettings next) => controller.updateSettings(next);
    // Saved values may lie outside a control's range: keep them drawable.
    double inRange(int v, double min, double max) =>
        v.toDouble().clamp(min, max);
    return ListView(
      children: [
        if (kDebugMode)
          Column(
            children: [
              SwitchListTile(
                title: const Text('Developer Mode'),
                value: developerMode,
                onChanged: (v) => setState(() => developerMode = v),
              ),
              if (developerMode) ...[
                SwitchListTile(
                  title: const Text(
                    'Use Seconds (instead of Minutes)',
                  ),
                  value: s.useSeconds,
                  onChanged: (v) => update(s.copyWith(useSeconds: v)),
                ),
                ElevatedButton(
                  onPressed: _testNotification,
                  child: const Text('Test Notification'),
                ),
                const SizedBox(height: 8),
              ],
            ],
          ),
        Row(
          children: [
            const Text('Sit'),
            const SizedBox(width: 8),
            Expanded(
              child: Slider(
                value: inRange(s.sitMinutes, 5, 120),
                min: 5,
                max: 120,
                divisions: 23,
                label: s.sitMinutes.toString(),
                onChanged: (v) => update(s.copyWith(sitMinutes: v.round())),
              ),
            ),
            Text('${s.sitMinutes} $unit'),
          ],
        ),
        Row(
          children: [
            const Text('Stand'),
            const SizedBox(width: 8),
            Expanded(
              child: Slider(
                value: inRange(s.standMinutes, 5, 120),
                min: 5,
                max: 120,
                divisions: 23,
                label: s.standMinutes.toString(),
                onChanged: (v) => update(s.copyWith(standMinutes: v.round())),
              ),
            ),
            Text('${s.standMinutes} $unit'),
          ],
        ),
        SwitchListTile(
          title: const Text('Enable Walk Phase'),
          subtitle: const Text('Adds a short walk every few cycles'),
          value: s.walkEnabled,
          onChanged: (v) => update(s.copyWith(walkEnabled: v)),
        ),
        if (s.walkEnabled) ...[
          Row(
            children: [
              const Text('Walk'),
              const SizedBox(width: 8),
              Expanded(
                child: Slider(
                  value: inRange(s.walkMinutes, 1, 30),
                  min: 1,
                  max: 30,
                  divisions: 29,
                  label: s.walkMinutes.toString(),
                  onChanged: (v) => update(s.copyWith(walkMinutes: v.round())),
                ),
              ),
              Text('${s.walkMinutes} $unit'),
            ],
          ),
          Row(
            children: [
              const Text('Walk every'),
              const SizedBox(width: 8),
              DropdownButton<int>(
                value: s.walkFrequency.clamp(1, 10),
                items: List.generate(10, (i) => i + 1)
                    .map((e) => DropdownMenuItem(
                          value: e,
                          child: Text('$e cycle${e > 1 ? 's' : ''}'),
                        ))
                    .toList(),
                onChanged: (v) => update(s.copyWith(walkFrequency: v ?? 1)),
              ),
            ],
          ),
        ],
        SwitchListTile(
          title: const Text('Keep Screen On'),
          subtitle: const Text('Prevent screen from sleeping while timer is running'),
          value: s.keepScreenOn,
          onChanged: (v) => update(s.copyWith(keepScreenOn: v)),
        ),
        SwitchListTile(
          title: const Text('Enable Warning Notification'),
          subtitle: const Text('Tells you shortly before a phase ends'),
          value: s.warningEnabled,
          onChanged: (v) => update(s.copyWith(warningEnabled: v)),
        ),
        if (s.warningEnabled)
          Row(
            children: [
              const Text('Warn before phase ends:'),
              const SizedBox(width: 8),
              Expanded(
                child: Slider(
                  value: inRange(s.warningTime, 1, 30),
                  min: 1,
                  max: 30,
                  divisions: 29,
                  label: s.warningTime.toString(),
                  onChanged: (v) => update(s.copyWith(warningTime: v.round())),
                ),
              ),
              Text('${s.warningTime} $unit'),
            ],
          ),
        // macOS and iOS never wait for a confirmed switch.
        if (widget.reminders.apple == null) ...[
          SwitchListTile(
            title: const Text('Confirm each switch'),
            subtitle:
                const Text("The timer waits until you say you've switched."),
            value: s.confirmSwitches,
            onChanged: (v) => update(s.copyWith(confirmSwitches: v)),
          ),
          if (s.confirmSwitches)
            Row(
              children: [
                const Text('Remind me every:'),
                const SizedBox(width: 8),
                Expanded(
                  child: Slider(
                    value: inRange(s.nudgeMinutes, 1, 30),
                    min: 1,
                    max: 30,
                    divisions: 29,
                    label: s.nudgeMinutes.toString(),
                    onChanged: (v) =>
                        update(s.copyWith(nudgeMinutes: v.round())),
                  ),
                ),
                Text('${s.nudgeMinutes} $unit'),
              ],
            ),
        ],
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text('Start with:'),
            const SizedBox(width: 8),
            DropdownButton<Phase>(
              value: s.startPhase == Phase.walk && !s.walkEnabled
                  ? Phase.sit
                  : s.startPhase,
              items: [
                const DropdownMenuItem(value: Phase.sit, child: Text('Sit')),
                const DropdownMenuItem(value: Phase.stand, child: Text('Stand')),
                if (s.walkEnabled)
                  const DropdownMenuItem(value: Phase.walk, child: Text('Walk')),
              ],
              onChanged: (v) => update(s.copyWith(startPhase: v ?? Phase.sit)),
            ),
          ],
        ),
        const SizedBox(height: 24),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            ElevatedButton(
              onPressed: _startTimer,
              child: const Text('Start'),
            ),
          ],
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}

/// Set by release.yml. Empty in every other build.
const String _version = String.fromEnvironment('VERSION');
const String _buildNumber = String.fromEnvironment('BUILD');

const String _privacyPolicyUrl = 'https://rooday.com/Uptime/privacy.html';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.themeMode,
    required this.onThemeModeChanged,
    required this.exactAlarm,
    required this.rating,
  });

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final ExactAlarm exactAlarm;
  final Rating rating;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: ListView(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              'Appearance',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          RadioListTile<ThemeMode>(
            title: const Text('System default'),
            subtitle: const Text('Follow device light/dark setting'),
            value: ThemeMode.system,
            groupValue: themeMode,
            onChanged: (value) {
              if (value != null) {
                onThemeModeChanged(value);
                Navigator.of(context).pop();
              }
            },
          ),
          RadioListTile<ThemeMode>(
            title: const Text('Light'),
            value: ThemeMode.light,
            groupValue: themeMode,
            onChanged: (value) {
              if (value != null) {
                onThemeModeChanged(value);
                Navigator.of(context).pop();
              }
            },
          ),
          RadioListTile<ThemeMode>(
            title: const Text('Dark'),
            value: ThemeMode.dark,
            groupValue: themeMode,
            onChanged: (value) {
              if (value != null) {
                onThemeModeChanged(value);
                Navigator.of(context).pop();
              }
            },
          ),
          if (DesktopTray.isSupported) ...[
            const Divider(),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                'Window',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: DesktopTray.instance.closeToTray,
              builder: (context, closeToTray, _) => SwitchListTile(
                title: const Text('Close to system tray'),
                subtitle: const Text(
                  'Keep running in the tray when the window is closed, so reminders still fire',
                ),
                value: closeToTray,
                onChanged: (value) =>
                    DesktopTray.instance.setCloseToTray(value),
              ),
            ),
          ],
          if (exactAlarm.supported) _ExactAlarmSection(exactAlarm: exactAlarm),
          HomeWidgetSection(homeWidget: HomeWidget()),
          const Divider(),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              'About',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.help_outline),
            title: const Text('How Uptime works'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (context) => const HelpScreen()),
            ),
          ),
          if (rating.supported)
            ListTile(
              leading: const Icon(Icons.star_outline),
              title: const Text('Rate Uptime'),
              subtitle: const Text('On Google Play'),
              onTap: rating.openListing,
            ),
          ListTile(
            leading: const Icon(Icons.privacy_tip_outlined),
            title: const Text('Privacy policy'),
            subtitle: const Text('Uptime collects no data'),
            onTap: () => showDialog(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('Privacy policy'),
                content: const Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Uptime does not collect, store, or share any personal data. '
                      'There are no accounts, analytics, ads, or tracking. Your settings '
                      'stay on this device.',
                    ),
                    SizedBox(height: 16),
                    Text('Full policy:'),
                    SelectableText(_privacyPolicyUrl),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('OK'),
                  ),
                ],
              ),
            ),
          ),
          const ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('Version'),
            subtitle: Text(
                _version == '' ? 'Local build' : '$_version ($_buildNumber)'),
          ),
        ],
      ),
    );
  }
}

/// Whether Android lets Uptime set exact alarms, checked again when the app
/// returns from Android's setting. Empty where there is no such setting.
class _ExactAlarmSection extends StatefulWidget {
  const _ExactAlarmSection({required this.exactAlarm});

  final ExactAlarm exactAlarm;

  @override
  State<_ExactAlarmSection> createState() => _ExactAlarmSectionState();
}

class _ExactAlarmSectionState extends State<_ExactAlarmSection>
    with WidgetsBindingObserver {
  bool _hasSetting = false;
  bool? _granted;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    try {
      final hasSetting = await widget.exactAlarm.hasSetting();
      if (mounted) setState(() => _hasSetting = hasSetting);
      if (!hasSetting) return;
      final granted = await widget.exactAlarm.isGranted();
      if (mounted) setState(() => _granted = granted);
    } catch (e) {
      print('[ERROR] Failed to check the exact alarm permission: $e');
    }
  }

  Future<void> _open() async {
    try {
      await widget.exactAlarm.openSettings();
    } catch (e) {
      print('[ERROR] Failed to open the exact alarm setting: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasSetting) return const SizedBox.shrink();
    final granted = _granted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        // Read out apart from the line below it, as the other headings are.
        Semantics(
          container: true,
          child: const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              'Permissions',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
        ListTile(
          title: const Text('Alarms & reminders'),
          subtitle: granted == null
              ? null
              : Text(granted
                  ? 'Allowed: reminders come on time'
                  : 'Not allowed: reminders may be late'),
          onTap: _open,
        ),
      ],
    );
  }
}
