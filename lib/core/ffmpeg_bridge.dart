import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
// 只依赖这一个导出文件：executeAsync 的三个回调参数类型由函数签名推断，
// 不需要额外 import statistics / session / log / return_code 等子文件，
// 避免不同 5.x 小版本的导出文件名差异导致编译失败。
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';

/// 内置 FFmpeg 桥接层。
///
/// 「内置」= 构建时把 ffmpeg-kit 的 .so 打进 APK（pub 依赖
/// `ffmpeg_kit_flutter_new`，社区维护的 FFmpegKit 续版；官方
/// `com.arthenica:ffmpeg-kit-*` 已于 2025-04 从 Maven Central 移除，
/// 不能再用）。运行时不依赖系统 ffmpeg、不依赖浏览器。
///
/// 转封装命令用 `-c copy`：不重编码，视频/音频编码、分辨率、帧率、
/// 码率、音轨、时间戳等所有属性原样保留，只把 MPEG-TS 换进 MP4 容器。
/// `-bsf:a aac_adtstoasc` 修 AAC ADTS 头（TS→MP4 常见兼容问题），
/// `-movflags +faststart` 把 moov 挪到文件头，便于边下边播/拖动。
class FFmpegBridge {
  static const _channel = MethodChannel('com.yetvplus.nativeapp/system');

  /// 手机公共 Download 目录（进 app 时 MainActivity 会检查并请求权限）
  static Future<String> downloadDir() async {
    try {
      final p = await _channel.invokeMethod<String>('getDownloadDir');
      if (p != null && p.isNotEmpty) return p;
    } catch (_) {}
    return '/storage/emulated/0/Download';
  }

  /// 进入 app 时调用：未授予「所有文件访问」则弹系统设置页。
  static Future<bool> ensureDownloadPermission() async {
    try {
      return await _channel.invokeMethod<bool>('ensureDownloadPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> hasDownloadPermission() async {
    try {
      return await _channel.invokeMethod<bool>('hasDownloadPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 输出文件名清洗 + 截断（同 download_service：String 没有 take()）
  static String safeName(String s) {
    final cleaned = s.replaceAll(RegExp(r'[/\\:*?"<>|\r\n\s]+'), '_');
    final r = cleaned.runes.toList();
    return r.length <= 70 ? cleaned : String.fromCharCodes(r.take(70));
  }

  /// 从 ffmpeg 进度行里的 `time=HH:MM:SS.xx` 解析已处理时长（毫秒）
  static int _parseTime(String line) {
    final m = RegExp(r'time=\s*(\d+):(\d+):(\d+\.?\d*)').firstMatch(line);
    if (m == null) return 0;
    final h = int.tryParse(m.group(1) ?? '0') ?? 0;
    final mi = int.tryParse(m.group(2) ?? '0') ?? 0;
    final sec = double.tryParse(m.group(3) ?? '0') ?? 0;
    return ((h * 3600 + mi * 60 + sec) * 1000).round();
  }

  /// 从 `-progress pipe:1` 的 `out_time_ms` / `out_time_us` 解析已处理时长。
  /// ffmpeg-kit 有些版本把 stdout 也送进 log 回调，有些只给 stderr 的
  /// `time=` 统计行；这里三条都兼容，取第一条命中的。
  static int _parseProgressMs(String line) {
    final ms = RegExp(r'out_time_ms=\s*(\d+)').firstMatch(line);
    if (ms != null) return int.tryParse(ms.group(1) ?? '0') ?? 0;
    final us = RegExp(r'out_time_us=\s*(\d+)').firstMatch(line);
    if (us != null) return (int.tryParse(us.group(1) ?? '0') ?? 0) ~/ 1000;
    return _parseTime(line);
  }

  /// 从 ffmpeg 日志里的 `Duration: HH:MM:SS.xx` 解析总时长（毫秒）
  static int _parseDuration(String line) {
    final m = RegExp(r'Duration:\s*(\d+):(\d+):(\d+\.?\d*)').firstMatch(line);
    if (m == null) return 0;
    final h = int.tryParse(m.group(1) ?? '0') ?? 0;
    final mi = int.tryParse(m.group(2) ?? '0') ?? 0;
    final sec = double.tryParse(m.group(3) ?? '0') ?? 0;
    return ((h * 3600 + mi * 60 + sec) * 1000).round();
  }

  /// 把已下载的 m3u8 分片转成 .mp4，输出到手机 Download 目录。
  /// [concatList] 存在时优先用 concat demuxer 逐个读分片（时间戳正确累加，
  /// 不会片尾跳回片头）；否则退回单个合并 .ts 并强制重新生成 PTS。
  /// [onProgress] 回调 0~100（或 -1 表示失败）；返回生成的 mp4 路径。
  /// 一次转译的结果：是否成功 + ffmpeg 报告的输出时长（毫秒）。
  /// 输出时长用于与「剥离后清单 #EXTINF 累加值」比对，能直接证伪
  /// 「成片里混进了清单外的分片（广告）」。
  static Future<String?> convertTsToMp4(
    String input, {
    String? concatList,
    // 【第五十轮】主清单：播放页 prepare() 同款绝对化清单，分片是远程
    // 绝对 URL，交给 ffmpeg HLS demuxer 联网拉取。与 ExoPlayer 拿到的
    // 清单逐字节相同，是「在线能去广告、下载不能」最后一个分叉点的解药。
    String? localPlaylist,
    // 第二层：同一份清单的本地化版本（指向已下载的 .seg）
    String? offlinePlaylist,
    required String title,
    // 【第三十一轮】由过滤后的 m3u8 清单 #EXTINF 累加而来，精确且立即可用。
    // 旧版只能等 ffmpeg 打印 `Duration:` 才知道分母，而 `-c copy` 常在一行
    // 日志都没打完时就结束 → 界面长时间停在「正在解析时长…」然后直接
    // 跳「转译成功」，中间完全没有百分比。
    int knownDurationMs = 0,
    required void Function(int percent, String message) onProgress,
  }) async {
    final f = File(input);
    if (!await f.exists()) {
      onProgress(-1, '源文件不存在');
      return null;
    }

    final dir = await downloadDir();
    final out = '$dir/${safeName(title)}.mp4';
    final bool useConcat = concatList != null && File(concatList).existsSync();
    final bool useMain = localPlaylist != null && File(localPlaylist).existsSync();
    final bool useOffline =
        offlinePlaylist != null && File(offlinePlaylist).existsSync();

    /// 成片时长不得超过「剥离后清单累加时长」的 115%。
    /// 超了就说明 ffmpeg 实际写进去的分片比干净清单多 —— 广告还在，
    /// 直接判失败并降级，绝不把这个 MP4 交给用户。
    bool durationSane(_ConvertOutcome r) {
      if (!r.ok) return false;
      if (knownDurationMs <= 0 || r.producedMs <= 0) return true;
      return r.producedMs <= knownDurationMs * 1.15;
    }

    Future<void> dropHalf() async {
      try {
        final File half = File(out);
        if (await half.exists()) await half.delete();
      } catch (_) {}
    }

    // ---- 主路径：与在线播放逐字节相同的清单，ffmpeg 联网拉分片 ----
    // 放开 http/https/tcp/tls 协议；-allowed_extensions ALL 兼顾降级层。
    if (useMain) {
      final String hlsCmd = '-y -progress pipe:1 -allowed_extensions ALL '
          '-protocol_whitelist file,crypto,data,http,https,tcp,tls '
          '-f hls -i "$localPlaylist" '
          '-c copy -bsf:a aac_adtstoasc -movflags +faststart "$out"';
      final _ConvertOutcome r =
          await _runConvert(hlsCmd, out, knownDurationMs, onProgress);
      if (durationSane(r)) {
        await _removeTs(input);
        onProgress(100, '转译完成');
        return out;
      }
      await dropHalf();
      onProgress(0, r.ok && !durationSane(r)
          ? '成片时长异常（疑似含广告），改用本地分片…'
          : '在线清单不兼容，改用本地分片…');
    }

    // ---- 第二层：同一份 cleanText 的本地化清单（全本地文件）----
    if (useOffline) {
      final String hlsCmd = '-y -progress pipe:1 -allowed_extensions ALL '
          '-protocol_whitelist file,crypto,data -f hls -i "$offlinePlaylist" '
          '-c copy -bsf:a aac_adtstoasc -movflags +faststart "$out"';
      final _ConvertOutcome r =
          await _runConvert(hlsCmd, out, knownDurationMs, onProgress);
      if (durationSane(r)) {
        await _removeTs(input);
        onProgress(100, '转译完成');
        return out;
      }
      await dropHalf();
      onProgress(0, '本地清单不兼容，改用分片拼接…');
    }

    // ---- 第三层：concat demuxer，只写 transcript 里的正片 ----
    // -c copy 不重编码；每个 TS 分片自带从 0 开始的 PCR/PTS，
    // concat demuxer 按 duration 累加时间戳，不会片尾跳回片头。
    final String cmd = useConcat
        ? '-y -progress pipe:1 -f concat -safe 0 -i "$concatList" -c copy '
            '-bsf:a aac_adtstoasc -movflags +faststart "$out"'
        : '-y -progress pipe:1 -fflags +genpts -avoid_negative_ts make_zero '
            '-i "$input" -c copy -bsf:a aac_adtstoasc '
            '-movflags +faststart "$out"';
    final _ConvertOutcome r =
        await _runConvert(cmd, out, knownDurationMs, onProgress);
    if (!durationSane(r)) {
      await dropHalf();
      onProgress(-1, '成片时长超出干净清单（疑似含广告），已阻止生成');
      return null;
    }
    await _removeTs(input);
    onProgress(100, '转译完成');
    return out;
  }

  static Future<void> _removeTs(String input) async {
    if (!input.toLowerCase().endsWith('.ts')) return;
    try {
      await File(input).delete();
    } catch (_) {}
  }

  /// 执行一次 ffmpeg 命令。
  /// `-progress pipe:1` 输出 `out_time_ms=`，配合已知分母直接算真实 %；
  /// 不关 -nostats：stderr 的 `time=` 仍是 log 回调的兜底来源。
  ///
  /// 【第五十轮】两处硬防御：
  ///  1) 命令开始前删掉同名旧 MP4，并用 mtime 校验输出确属本次生成，
  ///     杜绝「上一次含广告的文件」冒充本次成功（改了很多轮却毫无
  ///     变化的经典原因）。
  ///  2) 记录 ffmpeg 报告的产出时长，供上层与干净清单时长比对。
  static Future<_ConvertOutcome> _runConvert(
    String cmd,
    String out,
    int knownDurationMs,
    void Function(int percent, String message) onProgress,
  ) async {
    final int startedAt = DateTime.now().millisecondsSinceEpoch - 1500;
    try {
      final File old = File(out);
      if (await old.exists()) await old.delete();
    } catch (_) {}
    int totalMs = knownDurationMs > 0 ? knownDurationMs : 0;
    int last = 0;
    int producedMs = 0;
    onProgress(0, totalMs > 0 ? '正在转译… 0%' : '正在转译…');

    // 用 completion 回调拿返回码，不依赖 executeAsync 的返回类型
    final done = Completer<int>();
    await FFmpegKit.executeAsync(
      cmd,
      (session) async {
        final rc = await session.getReturnCode();
        int v = -1;
        try {
          v = (rc?.getValue() as num?)?.toInt() ?? -1;
        } catch (_) {
          try {
            v = int.tryParse('${rc?.getValue()}') ?? -1;
          } catch (_) {
            v = -1;
          }
        }
        if (!done.isCompleted) done.complete(v);
      },
      (log) {
        final msg = '${log.getMessage()}';
        if (totalMs <= 0) {
          final d = _parseDuration(msg);
          if (d > 0) totalMs = d;
        }
        // 【第二十八轮】statistics 回调在部分 ffmpeg-kit 版本上不触发，
        // 这里直接从日志的 `time=` 兜底算实时百分比，保证进度条真的会动。
        if (totalMs > 0) {
          final t = _parseProgressMs(msg);
          if (t > producedMs) producedMs = t;
          if (t > 0) {
            final p = (t * 100 ~/ totalMs).clamp(0, 99);
            if (p > last) {
              last = p;
              onProgress(p, '正在转译… $p%');
            }
          }
        }
      },
      (stat) {
        if (totalMs <= 0) return;
        int t = 0;
        try {
          t = (stat.getTime() as num).toInt();
        } catch (_) {
          return;
        }
        if (t <= 0) return;
        if (t > producedMs) producedMs = t;
        final p = (t * 100 ~/ totalMs).clamp(0, 99);
        if (p > last) {
          last = p;
          onProgress(p, '正在转译… $p%');
        }
      },
    );

    final code = await done.future.timeout(
      const Duration(minutes: 30),
      onTimeout: () => -1,
    );
    if (code != 0) {
      onProgress(-1, '转译失败（FFmpeg 返回 $code）');
      return const _ConvertOutcome(false, 0);
    }
    final mp4 = File(out);
    if (!await mp4.exists() || await mp4.length() == 0) {
      onProgress(-1, '转译未生成有效文件（检查 Download 写入权限）');
      return const _ConvertOutcome(false, 0);
    }
    // 输出必须是本次命令新写的，旧文件一律不算成功
    try {
      final int mtime = (await mp4.lastModified()).millisecondsSinceEpoch;
      if (mtime < startedAt) {
        onProgress(-1, '输出文件不是本次生成的（已丢弃旧文件）');
        await mp4.delete();
        return const _ConvertOutcome(false, 0);
      }
    } catch (_) {}
    return _ConvertOutcome(true, producedMs);
  }
}

/// 一次转译的结果：是否成功 + ffmpeg 报告的产出时长（毫秒）。
class _ConvertOutcome {
  final bool ok;
  final int producedMs;
  const _ConvertOutcome(this.ok, this.producedMs);
}
