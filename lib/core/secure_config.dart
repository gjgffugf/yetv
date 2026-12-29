import 'package:flutter/services.dart';

/// 【第八十六轮】云端同步令牌的加密存储桥。
///
/// 明文 JWT 不进 Dart 源码、不进 SharedPreferences、不进仓库/交付包：
///  - 首次启动由原生侧用内置密文解出初始令牌，并立即用 Android
///    Keystore 的非导出 AES-256-GCM 密钥重新加密落盘；
///  - 之后每次取用只在内存里短暂出现，用于 Authorization 头；
///  - 用户在设置页粘贴新令牌时，同样只走 `setCloudToken` 加密落盘。
///
/// 这是「加密存储 + 混淆级内置」，APK 可反编译，不能替代令牌轮换。
class SecureConfig {
  SecureConfig._();
  static final SecureConfig instance = SecureConfig._();

  static const MethodChannel _channel =
      MethodChannel('com.yetvplus.nativeapp/system');

  String? _mem;

  Future<String> cloudToken() async {
    final v = _mem;
    if (v != null && v.isNotEmpty) return v;
    try {
      final String? got = await _channel.invokeMethod<String>('getCloudToken');
      _mem = got ?? '';
      return _mem!;
    } catch (_) {
      return '';
    }
  }

  /// 替换（轮换）令牌：立即加密落盘，内存同步更新。
  Future<bool> setCloudToken(String v) async {
    final t = v.trim();
    if (t.isEmpty) return false;
    try {
      final bool? ok =
          await _channel.invokeMethod<bool>('setCloudToken', {'value': t});
      if (ok == true) _mem = t;
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> clearCloudToken() async {
    _mem = null;
    try {
      await _channel.invokeMethod<void>('clearCloudToken');
    } catch (_) {}
  }
}
