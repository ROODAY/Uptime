import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'timer/timer_settings.dart';

/// The picture of [phase] for reminders. Android shows its small icon instead.
String phaseImageAsset(Phase phase) => 'assets/phase_${phase.name}.png';

/// Where the system finds [phaseImageAsset] on Windows, macOS and iOS. Null if
/// it isn't there.
String? phaseImageFile(Phase phase) {
  if (kIsWeb) return null;
  // Not the working directory: that depends on how the app was opened.
  final app = File(Platform.resolvedExecutable).parent.path;
  final String assets;
  if (Platform.isWindows) {
    assets = '$app\\data\\flutter_assets';
  } else if (Platform.isMacOS) {
    assets = '${File(app).parent.path}/Frameworks/App.framework/Resources'
        '/flutter_assets';
  } else if (Platform.isIOS) {
    assets = '$app/Frameworks/App.framework/flutter_assets';
  } else {
    return null;
  }
  final file = File('$assets/${phaseImageAsset(phase)}');
  return file.existsSync() ? file.path : null;
}

/// Sends an Apple reminder with the picture at [image]. Apple refuses the whole
/// reminder if it can't use the picture, so it is then sent without, if
/// [isCurrent] still holds.
Future<void> sendWithImage(
  String? image,
  Future<void> Function(List<DarwinNotificationAttachment>? attachments) send, {
  required bool Function() isCurrent,
}) async {
  if (image != null) {
    try {
      return await send([DarwinNotificationAttachment(image)]);
    } catch (error) {
      debugPrint('[ERROR] Failed to send a reminder with a picture: $error');
      if (!isCurrent()) return;
    }
  }
  await send(null);
}
