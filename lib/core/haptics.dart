import 'package:flutter/services.dart';

/// 全局触感反馈开关。
/// AppState 启动时从 Prefs 读入并同步到 [enabled]，设置页切换即时生效；
/// 关闭后所有点按 / 切页 / 玻璃开关的 selectionClick 统一短路。
class AppHaptics {
  AppHaptics._();

  static bool enabled = true;

  static void selectionClick() {
    if (!enabled) return;
    HapticFeedback.selectionClick();
  }
}
