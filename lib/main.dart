import 'package:flutter/material.dart';

import 'dart:io';
import 'features/settings/notification_access.dart';
import 'app/app.dart';
import 'app/controller.dart';
import 'features/player/system_audio_handler.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = AppController();
  await initializeSystemAudio(controller.player);
  if (Platform.isAndroid) {
    final player = controller.player;
    NotificationAccess.onFirstPlayback(
      player,
      () => player.playing && !player.loading,
    );
  }
  runApp(LxApp(controller: controller));
  controller.restore();
}
