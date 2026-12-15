import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'instance_lock.dart';

const String _closeToTrayKey = 'close_to_tray';

/// "Close to system tray" for Windows and Linux.
///
/// When enabled, closing the window hides it instead of quitting, so the
/// Timer-based reminders keep firing. The tray icon's menu shows the window
/// again or quits the app.
class DesktopTray with TrayListener, WindowListener {
  DesktopTray._();

  static final DesktopTray instance = DesktopTray._();

  static bool get isSupported => Platform.isWindows || Platform.isLinux;

  /// Whether closing the window hides it to the tray. Off by default.
  final ValueNotifier<bool> closeToTray = ValueNotifier<bool>(false);

  bool _trayCreated = false;

  /// Call once from main(), after WidgetsFlutterBinding.ensureInitialized().
  Future<void> init() async {
    if (!isSupported) return;
    await windowManager.ensureInitialized();
    windowManager.addListener(this);
    trayManager.addListener(this);

    final prefs = await SharedPreferences.getInstance();
    await setCloseToTray(prefs.getBool(_closeToTrayKey) ?? false, save: false);
  }

  Future<void> setCloseToTray(bool enabled, {bool save = true}) async {
    if (!isSupported) return;
    closeToTray.value = enabled;
    await windowManager.setPreventClose(enabled);
    if (enabled) {
      await _createTray();
    } else {
      await _destroyTray();
    }
    if (save && InstanceLock.isPrimary) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_closeToTrayKey, enabled);
    }
  }

  /// Brings the window back, e.g. after a notification is clicked.
  Future<void> showWindow() async {
    if (!isSupported) return;
    await windowManager.show();
    await windowManager.focus();
  }

  Future<void> _createTray() async {
    if (_trayCreated) return;
    try {
      // Windows tray icons must be .ico; Linux uses a PNG.
      await trayManager.setIcon(
        Platform.isWindows ? 'assets/tray_icon.ico' : 'assets/tray_icon.png',
      );
      if (Platform.isWindows) {
        // Not supported by the Linux AppIndicator backend.
        await trayManager.setToolTip('Uptime');
      }
      await trayManager.setContextMenu(
        Menu(
          items: [
            MenuItem(key: 'show', label: 'Show Uptime'),
            MenuItem.separator(),
            MenuItem(key: 'quit', label: 'Quit'),
          ],
        ),
      );
      _trayCreated = true;
    } catch (e) {
      print('[ERROR] Failed to create tray icon: $e');
    }
  }

  Future<void> _destroyTray() async {
    if (!_trayCreated) return;
    try {
      await trayManager.destroy();
    } catch (e) {
      print('[ERROR] Failed to remove tray icon: $e');
    }
    _trayCreated = false;
  }

  bool _quitting = false;

  Future<void> _quit() async {
    _quitting = true;
    await _destroyTray();
    await windowManager.setPreventClose(false);
    // Close the window normally (like the X button) rather than
    // windowManager.destroy(): on Windows, destroy() only posts a quit message
    // and the app then took ~6 seconds to exit, versus ~0.1 s for a close.
    await windowManager.close();
  }

  @override
  void onWindowClose() async {
    // window_manager reports every close, including the one _quit() starts.
    if (_quitting) return;
    if (closeToTray.value && _trayCreated) {
      await windowManager.hide();
    } else {
      // No tray icon to get the window back from: quit instead of hiding.
      await _quit();
    }
  }

  @override
  void onTrayIconMouseDown() {
    // Left click shows the window. On Linux, AppIndicator trays usually open
    // the menu on click instead, which has "Show Uptime".
    showWindow();
  }

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show':
        showWindow();
      case 'quit':
        _quit();
    }
  }
}
