import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// 【第八十三轮】片头必须与主视频的流参数完全一致，否则 concat demuxer
/// 的 `-c copy` 会把第二个文件的视频 pts 数值按片头的 time_base 写进
/// muxer，视频被加速 N 倍、音频正常，放到后面就黑屏只剩声音。
class IntroProfile {
  final int videoTimescale;
  final double fps;
  final int sampleRate;
  final int channels;
  final String pixFmt;
  final String videoProfile;

  const IntroProfile({
    this.videoTimescale = 90000,
    this.fps = 30,
    this.sampleRate = 44100,
    this.channels = 2,
    this.pixFmt = 'yuv420p',
    this.videoProfile = 'baseline',
  });

  /// 缓存文件名后缀：参数不同的主视频各转一份，不复用错参数的片头。
  String get key =>
      '${videoTimescale}_${_num(fps)}_${sampleRate}_${channels}_${pixFmt}_$videoProfile';

  String get fpsArg => _num(fps);

  String get profileArgs =>
      '-profile:v $videoProfile -level 3.1 -video_track_timescale $videoTimescale';

  static String _num(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(3);
}

/// 【第七十七轮】片头素材（用户以 .txt 上传，实际是 HEVC/MP4，363863 字节）。
///
/// assets/ 已在 pubspec.yaml 整目录声明，rootBundle 能直接读到字节；
/// ffmpeg 不能读 asset 路径，所以先落到应用缓存目录拿绝对路径。
/// 源片头是 hvc1(HEVC)，而下载成片基本是 H.264/AAC —— concat demuxer
/// 的 `-c copy` 要求两路流参数兼容，故一次性把片头转成与主视频对齐的
/// H.264/AAC 参数并缓存；主视频永远不重编码。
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

  /// 与指定主视频参数完全对齐的 H.264/AAC 版本，按参数签名各转一次。
  static Future<String?> matchedPath(IntroProfile p) async {
    final raw = await rawPath();
    if (raw == null) return null;
    try {
      final dir = await _cache();
      final out = File('${dir.path}/yetv_intro_${p.key}.mp4');
      if (await out.exists() && await out.length() > 1024) {
        lastDiag = '片头转码缓存命中（${p.key}）';
        return out.path;
      }
      // video_track_timescale / fps / 音频采样率与声道 / profile / pix_fmt
      // 全部跟随主视频，concat 时两路流的 time_base 才完全一致。
      final cmd = '-y -i "$raw" '
          '-c:v libx264 -pix_fmt ${p.pixFmt} -r ${p.fpsArg} '
          '${p.profileArgs} '
          '-c:a aac -ar ${p.sampleRate} -ac ${p.channels} '
          '-movflags +faststart "${out.path}"';
      final session = await FFmpegKit.execute(cmd);
      final rc = await session.getReturnCode();
      final ok = (rc?.getValue() as num?)?.toInt() == 0 &&
          await out.exists() &&
          await out.length() > 1024;
      lastDiag = ok ? '片头已对齐主视频参数（${p.key}）' : '片头转码失败（跳过加片头）';
      return ok ? out.path : null;
    } catch (e) {
      lastDiag = '片头转码异常：$e';
      return null;
    }
  }
}
