import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 【第六十三轮】腾讯视立方播放器（TXVodPlayer）在 Dart 侧的薄封装。
///
/// 设计要点：
/// - 不依赖任何第三方 Flutter 插件，只走 MethodChannel 与 PlatformView；
/// - 原生层用反射加载 LiteAVSDK_Player，SDK 缺失 / License 未配 / API 不匹配
///   时统一以 error 回传，播放页据此**自动回退 Exo 并保留当前进度**；
/// - 状态由原生 250ms 一次回传，控制条与进度保存复用既有链路。
class TencentValue {
  final bool initialized;
  final bool isPlaying;
  final Duration position;
  final Duration duration;
  final Duration buffered;
  final double aspectRatio;
  final String error;

  const TencentValue({
    this.initialized = false,
    this.isPlaying = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffered = Duration.zero,
    this.aspectRatio = 16 / 9,
    this.error = '',
  });
}

class TencentPlayback {
  static const MethodChannel _ch =
      MethodChannel('com.yetvplus.nativeapp/tencent');
  static const String viewType = 'com.yetvplus.tencent/player';

  final ValueNotifier<TencentValue> value =
      ValueNotifier<TencentValue>(const TencentValue());
  Timer? _fallbackTimer;
  bool _started = false;
  VoidCallback? onFallback;
  /// 起播超时（无 License 时原生不会给 initialized）：交给播放页回退 Exo
  static const Duration startTimeout = Duration(seconds: 8);

  TencentPlayback() {
    _ch.setMethodCallHandler(_onNative);
  }

  Future<void> _onNative(MethodCall call) async {
    if (call.method != 'onState') return;
    final Map<dynamic, dynamic> m =
        call.arguments is Map ? call.arguments as Map : <dynamic, dynamic>{};
    int ms(dynamic k) => (m[k] is num) ? (m[k] as num).round() : 0;
    final String err = '${m['error'] ?? ''}';
    final bool init = m['initialized'] == true;
    if (init) {
      _started = true;
      _fallbackTimer?.cancel();
    }
    if (err.isNotEmpty && !_started) {
      _fallbackTimer?.cancel();
      onFallback?.call();
    }
    value.value = TencentValue(
      initialized: init,
      isPlaying: m['isPlaying'] == true,
      position: Duration(milliseconds: ms('position')),
      duration: Duration(milliseconds: ms('duration')),
      buffered: Duration(milliseconds: ms('buffered')),
      aspectRatio: (m['aspectRatio'] is num)
          ? (m['aspectRatio'] as num).toDouble()
          : 16 / 9,
      error: err,
    );
  }

  Future<dynamic> _invoke(String method,
      [Map<String, dynamic> args = const <String, dynamic>{}]) async {
    try {
      return await _ch.invokeMethod(method, args);
    } on MissingPluginException catch (_) {
      return null;
    } on PlatformException catch (_) {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 是否具备腾讯内核运行条件（SDK 已落地 + License 可用）。
  Future<bool> available() async {
    final dynamic r = await _invoke('available');
    return r == true;
  }

  Future<void> configureLicence(String url, String key) =>
      _invoke('setLicence', <String, dynamic>{'url': url, 'key': key});

  /// 开始播放；超时或原生回 error 时通过 [onFallback] 让播放页回退 Exo。
  Future<void> start(String url, {required VoidCallback fallback}) async {
    _fallbackTimer?.cancel();
    _started = false;
    // 先挂回退：原生 start 可能在 invokeMethod 返回前就回传 error。
    onFallback = fallback;
    await _invoke('start', <String, dynamic>{'url': url});
    _fallbackTimer = Timer(startTimeout, () {
      if (!_started) fallback();
    });
  }

  Future<void> play() => _invoke('play');
  Future<void> pause() => _invoke('pause');
  Future<void> seek(Duration d) =>
      _invoke('seek', <String, dynamic>{'ms': d.inMilliseconds});
  Future<void> setSpeed(double v) =>
      _invoke('setSpeed', <String, dynamic>{'speed': v});
  Future<void> setSuperScale(String v) =>
      _invoke('setSuperScale', <String, dynamic>{'mode': v});
  Future<void> stop() => _invoke('stop');

  void dispose() {
    _fallbackTimer?.cancel();
    stop();
    _ch.setMethodCallHandler(null);
    value.dispose();
  }
}
