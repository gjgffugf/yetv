import 'package:flutter/services.dart';

/// 后台下载前台服务桥接：常驻通知显示实时进度与实时网速。
///
/// Android 13+ 的 POST_NOTIFICATIONS 是运行时权限，[requestPermission]
/// 会在首次启动下载时申请；即使用户拒绝，下载本身照常进行，只是没有通知。
/// 前台服务把进程优先级提上来，app 退到后台后 Dart 侧的 Dio 任务继续跑。
class DownloadForeground {
  DownloadForeground._();

  static const MethodChannel _ch =
      MethodChannel('com.yetvplus.nativeapp/system');

  static Future<bool> requestPermission() async {
    try {
      return await _ch.invokeMethod<bool>('requestNotificationPermission') ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> start() async {
    try {
      await _ch.invokeMethod<void>('startDownloadForeground');
    } catch (_) {}
  }

  static Future<void> update({
    required String title,
    required int percent,
    required String speed,
    required bool active,
  }) async {
    try {
      await _ch.invokeMethod<void>('updateDownloadNotification', <String, dynamic>{
        'title': title,
        'percent': percent.clamp(0, 100),
        'speed': speed,
        'active': active,
      });
    } catch (_) {}
  }

  static Future<void> stop() async {
    try {
      await _ch.invokeMethod<void>('stopDownloadForeground');
    } catch (_) {}
  }

  /// 【第三十八轮】下载视频 + 转译真正完成后，发一条「前台消息弹窗」：
  /// 高优先级的 heads-up 通知（即使 App 在后台也会弹出），点击打开 App。
  /// 与常驻进度通知分开的独立 channel，不会覆盖进行中任务的进度。
  static Future<void> complete({
    required String title,
    required String message,
  }) async {
    try {
      await _ch.invokeMethod<void>('notifyDownloadComplete', <String, dynamic>{
        'title': title,
        'message': message,
      });
    } catch (_) {}
  }
}
