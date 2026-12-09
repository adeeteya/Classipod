import 'package:window_manager/legacy.dart';

Future<void> setDesktopFullscreen(bool enabled) {
  // The compatibility API can find the hidden Windows startup window.
  // ignore: deprecated_member_use
  return windowManager.setFullScreen(enabled);
}
