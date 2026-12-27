import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// 【第七十七轮】片头素材（用户以 .txt 上传，实际是 HEVC/MP4，363863 字节）。
///
/// assets/ 已在 pubspec.yaml 整目录声明，rootBundle 能直接读到字节；
/// ffmpeg 不能读 asset 路径，所以先落到应用缓存目录拿绝对路径。
/// 源片头是 hvc1(HEVC)，而下载成片基本是 H.264/AAC —— concat demuxer
/// 的 `-c copy` 要求两路流参数兼容，故一次性把片头转成 H.264/AAC
/// 基线参数并缓存；主视频永远不重编码。
class IntroClip {
  static const String assetPath = 'assets/intro.mp4';
  static String lastDiag = '尚未准备';

  static Future<Directory> _cache() async => getTemporaryDirectory();

  /// 把 asset 落到缓存，返回原始 HEVC 片头绝对路径。
  static Future<String?> rawPath() async {
    try {
      final dir = await _cache();
      final f = File('${dir.path}/yetv_intro_raw.mp4');
      if (await f.exists() && await f.length() > 1024) return f.path;
      final data = await rootBundle.load(assetPath);
      await f.writeAsBytes(data.buffer.asUint8List(
          data.offsetInBytes, data.lengthInBytes));
      lastDiag = '片头素材已落盘：${f.path}';
      return f.path;
    } catch (e) {
      lastDiag = '片头素材读取失败：$e';
      return null;
    }
  }

  /// 与主流 MP4 成片参数兼容的 H.264/AAC 版本，只转一次。
  static Future<String?> matchedPath() async {
    final raw = await rawPath();
    if (raw == null) return null;
    try {
      final dir = await _cache();
      final out = File('${dir.path}/yetv_intro_h264.mp4');
      if (await out.exists() && await out.length() > 1024) {
        lastDiag = '片头转码缓存命中';
        return out.path;
      }
      // video_track_timescale 与 HLS→MP4 的常见值对齐，concat 时间戳更稳。
      final cmd = '-y -i "$raw" '
          '-c:v libx264 -pix_fmt yuv420p -r 30 -profile:v baseline '
          '-c:a aac -ar 44100 -ac 2 -video_track_timescale 90000 '
          '-movflags +faststart "${out.path}"';
      final session = await FFmpegKit.execute(cmd);
      final rc = await session.getReturnCode();
      final ok = (rc?.getValue() as num?)?.toInt() == 0 &&
          await out.exists() &&
          await out.length() > 1024;
      lastDiag = ok ? '片头已转 H.264/AAC' : '片头转码失败（跳过加片头）';
      return ok ? out.path : null;
    } catch (e) {
      lastDiag = '片头转码异常：$e';
      return null;
    }
  }
}
