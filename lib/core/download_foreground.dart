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
}
