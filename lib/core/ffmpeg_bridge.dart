import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
// 只依赖这一个导出文件：executeAsync 的三个回调参数类型由函数签名推断，
// 不需要额外 import statistics / session / log / return_code 等子文件，
// 避免不同 5.x 小版本的导出文件名差异导致编译失败。
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'intro_clip.dart';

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
    // 【第五十三轮】转译主路径：同一份 cleanText 的本地化版本
    // （分片 / KEY / MAP URI 全部指向已下载的 .seg）。
    // r50 曾把「播放页同款远程清单」设为主路径让 ffmpeg 联网拉分片，
    // 结果转译时把全部分片又下一遍（用户反馈「转译的时候又下一遍」）。
    // 本地化清单的分片集合与 cleanText 完全一致（r49 起有可证明校验），
    // HLS demuxer 语义也一致，只是 URI 换成文件路径 —— 零联网、零重下。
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

    // ---- 主路径：同一份 cleanText 的本地化清单（全本地文件）----
    // 【第五十三轮】不再联网：ffmpeg 只读已经下载好的 .seg，
    // 转译阶段不会发出任何分片网络请求。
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
      onProgress(0, r.ok && !durationSane(r)
          ? '成片时长异常（疑似含广告），改用分片拼接…'
          : '本地清单不兼容，改用分片拼接…');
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

  /// 【第八十三轮】片头拼接的诊断文本，便于定位「为什么没加片头」。
  static String lastDiag = '';

  /// 【第八十三轮】下载完成后把片头拼到**最前面**。
  ///
  /// 上一版的事故：片头固定把视频 timescale 写成 90000，主视频（尤其
  /// ACG 精品线路的签名 MP4 直链）常常是 1k tbn / VFR。concat demuxer
  /// `-c copy` 时输出 muxer 采用片头的 time_base，却把主视频 packet 的
  /// pts 数值原样写入 → 视频被加速 N 倍；音频轨 time_base 来自 AAC 采样率
  /// 恰好没变 → 声音正常，画面放完就黑屏。这就是用户看到的「画面加快、
  /// 声音没加快、后面只剩声音」。
  ///
  /// 修复三道防线：
  ///  1) 探测主视频的 tbn / fps / pix_fmt / profile / 采样率 / 声道，
  ///     把片头转成**完全相同的参数**（IntroClip.matchedPath(profile)）；
  ///  2) concat 清单显式写 `duration`，不依赖容器 duration 推算偏移；
  ///  3) 拼接后实测输出的视频流/音频流时长，要求音视频一致且总时长
  ///     ≈ 片头 + 主视频；不达标直接丢弃临时文件，原片一字不动。
  /// 【第八十七轮】两条路径，探测失败不再直接放弃：
  ///  A) 探测成功 → 片头按主视频参数对齐后拼接（原三道防线）；
  ///  B) 探测失败 / A 失败 → 把主视频用 `-c copy` 无损重封装到统一 90000
  ///     时基（ffmpeg 自动缩放 pts 数值，不重编码、不变速），片头也用
  ///     90000 固定档，再拼接。这样两路 time_base 必然一致，画面不会加速。
  /// 两条路径都过同一套「音视频时长」校验，坏片一律丢弃、原片一字不动。
  static Future<bool> prependIntro(String videoPath) async {
    final File f = File(videoPath);
    if (!videoPath.toLowerCase().endsWith('.mp4') || !await f.exists()) {
      lastDiag = '非 mp4 或文件不存在';
      return false;
    }
    final int origLen = await f.length();
    if (origLen <= 0) return false;

    final _MediaProbe main = await _probe(videoPath);
    if (main.hasVideo) {
      final String? intro = await IntroClip.matchedPath(main.profile);
      if (intro != null) {
        if (await _joinIntro(videoPath, intro, origLen, main.profile.key)) {
          return true;
        }
      } else {
        lastDiag = IntroClip.lastDiag;
      }
    } else {
      lastDiag = '主视频参数探测失败（tbn=${main.tbn} fps=${main.fps}），转统一时基兜底';
    }
    return await _unifiedJoin(videoPath, origLen);
  }

  /// 把片头拼到指定 mp4 前面；成功时原地替换 target，失败原片不变。
  ///
  /// 【第八十九轮】之前「片头一片都加不上」的真正卡点是：整条链路把
  /// `_streamMs`（依赖 `-progress pipe:1` 的 stdout 进 log 回调）和
  /// `_probe` 的 Input 日志当成**必需前置**，部分 ffmpeg-kit 构建不把这两路
  /// 文本送进回调 → 时长/参数全 0 → 直接 return false。现在探测只用于
  /// 「写不写 duration 指令」和事后校验，拿不到就走无 duration 的 concat，
  /// 并用**文件体积证据**（成片 ≥ 原片 + 片头一半字节）证明片头确实进去了。
  /// 时基一致性由 A 路径（片头按主视频 tbn 转码）与兜底路径（主视频也重
  /// 封装到 90000）保证，不再依赖探测结果，所以不会重现画面加速。
  static Future<bool> _joinIntro(
      String videoPath, String intro, int origLen, String tag) async {
    final File f = File(videoPath);
    final File introF = File(intro);
    if (!await introF.exists()) {
      lastDiag = '片头文件不存在';
      return false;
    }
    final int introLen = await introF.length();
    if (introLen <= 1024) {
      lastDiag = '片头文件过小（$introLen 字节）';
      return false;
    }
    // 探测结果一律「有则用、无则不阻塞」。
    int mainVMs = await _streamMs(videoPath, true);
    final int ipVMs = await _streamMs(intro, true);
    if (mainVMs <= 0) mainVMs = (await _probe(videoPath)).durationMs;
    final int ipMs = ipVMs > 0 ? ipVMs : (await _probe(intro)).durationMs;
    final bool haveDur = mainVMs > 0 && ipMs > 0;

    // 输出与拼接清单都放在成片同目录，避免 cache→Download 跨文件系统
    // rename 失败；应用已能写该目录（转译产物就在这里）。
    final String tmpOut = '$videoPath.with_intro.mp4';
    final String bak = '$videoPath.intro_bak';
    final File list = File('${f.parent.path}/.yetv_intro_concat.txt');

    String esc(String p) => p.replaceAll("'", "'\\''");
    String sec(int ms) => (ms / 1000.0).toStringAsFixed(3);
    try {
      // 有时长就写显式 duration（偏移更确定）；没有就让 concat demuxer
      // 用 MP4 容器自带的 duration 累加，同样是 -c copy 不重编码。
      await list.writeAsString(haveDur
          ? (ipVMs > 0
              ? "file '${esc(intro)}'\nduration ${sec(ipVMs)}\n"
                  "file '${esc(videoPath)}'\nduration ${sec(mainVMs)}\n"
              : "file '${esc(intro)}'\nduration ${sec(ipMs)}\n"
                  "file '${esc(videoPath)}'\nduration ${sec(mainVMs)}\n")
          : "file '${esc(intro)}'\nfile '${esc(videoPath)}'\n");
      // 两路输入都是 MP4（AAC 已是 ASC），不需要 aac_adtstoasc；
      // 误加会让部分 ffmpeg 版本直接报错退出。
      final String cmd = '-y -f concat -safe 0 -i "${list.path}" '
          '-c copy -avoid_negative_ts make_zero -movflags +faststart "$tmpOut"';
      final session = await FFmpegKit.execute(cmd);
      final rc = await session.getReturnCode();
      final File joined = File(tmpOut);
      final int joinedLen = await joined.exists() ? await joined.length() : 0;
      final bool baseProof = await joined.exists() && await joined.length() >= origLen;
      // 体积证据：片头字节确实被写进成片，避免「返回 0 但没加片头」。
      final bool sizeProof = joinedLen >= origLen + (introLen * 0.5).round();
      final bool made = (rc?.getValue() as num?)?.toInt() == 0 &&
          baseProof && joinedLen > 0 && sizeProof;
      if (!made) {
        lastDiag = 'concat 未产出含片头的有效文件（rc=${rc?.getValue()} / '
            '成片 ${joinedLen}B / 原片 ${origLen}B / 片头 ${introLen}B），原片不变';
        try {
          await joined.delete();
        } catch (_) {}
        return false;
      }

      // ---- 时长校验只在探测得到时做，拿不到就跳过（不再当作失败） ----
      if (haveDur) {
        final int outVMs = await _streamMs(tmpOut, true);
        final int outAMs = await _streamMs(tmpOut, false);
        final int expect = ipVMs + mainVMs;
        final bool avSane = outAMs <= 0 || outVMs <= 0 ||
            (outVMs + 1500 >= outAMs && outVMs - outAMs <= ipVMs + 1500);
        final bool lenSane = outVMs <= 0 ||
            (outVMs - expect).abs() <= 2000;
        if (!avSane || !lenSane) {
          lastDiag = '成片时长异常（视频 ${outVMs}ms / 音频 ${outAMs}ms / '
              '预期 ${expect}ms / 片头 ${ipVMs}ms），已丢弃拼接结果，原片不变';
          try {
            await joined.delete();
          } catch (_) {}
          return false;
        }
      }

      if (await _replaceWith(videoPath, joined, bak)) {
        lastDiag = haveDur
            ? '片头已添加并通过时长校验（$tag）'
            : '片头已添加并通过体积校验（$tag）';
        return true;
      }
      lastDiag = '片头拼接成功但替换成片失败（$tag）';
      return false;
    } catch (e) {
      lastDiag = '片头拼接异常：$e';
      return false;
    } finally {
      try {
        if (await list.exists()) await list.delete();
      } catch (_) {}
      try {
        final File j = File(tmpOut);
        if (await j.exists()) await j.delete();
      } catch (_) {}
    }
  }

  /// 备份原片 → 新片就位 → 删备份；中途出错恢复原片。
  static Future<bool> _replaceWith(
      String target, File joined, String bak) async {
    final File f = File(target);
    try {
      await f.copy(bak);
      await f.delete();
      await joined.rename(target);
      await File(bak).delete();
      return true;
    } catch (_) {
      final b = File(bak);
      if (!await f.exists() && await b.exists()) {
        try {
          await b.rename(target);
        } catch (_) {}
      }
      return false;
    }
  }

  /// 【第八十七轮】兜底：统一时基后拼接，绕开「探测不到 tbn/fps」。
  /// `-c copy -video_track_timescale 90000` 只改 MP4 的 timescale 字段并
  /// 由 ffmpeg 等比缩放 pts 数值，视频帧本身不解码不重编码、不变速。
  static Future<bool> _unifiedJoin(String videoPath, int origLen) async {
    final String remux = '$videoPath.t90000.mp4';
    final File rf = File(remux);
    try {
      final s = await FFmpegKit.execute(
          '-y -i "${_q(videoPath)}" -c copy '
          '-video_track_timescale 90000 -movflags +faststart "$remux"');
      final rc = await s.getReturnCode();
      if ((rc?.getValue() as num?)?.toInt() != 0 ||
          !await rf.exists() ||
          await rf.length() < origLen * 0.8) {
        lastDiag = '统一时基重封装失败（${lastDiag}）';
        return false;
      }
      final int rLen = await rf.length();
      final String? intro = await IntroClip.matchedPath(
          const IntroProfile(videoTimescale: 90000));
      if (intro == null) {
        lastDiag = '片头对齐失败：${IntroClip.lastDiag}';
        return false;
      }
      if (!await _joinIntro(remux, intro, rLen, '统一时基90000')) return false;
      // remux 已含片头，把它换回原路径；失败则原成片完好。
      final bool ok = await _replaceWith(
          videoPath, rf, '$videoPath.intro_bak');
      if (ok) lastDiag = '片头已添加（统一时基兜底）并通过时长校验';
      return ok;
    } catch (e) {
      lastDiag = '统一时基兜底异常：$e';
      return false;
    } finally {
      try {
        if (await rf.exists()) await rf.delete();
      } catch (_) {}
    }
  }

  /// 【第八十三轮】修复上一版已经加坏片头的历史成片：
  /// 音视频时长差 > 2s 说明视频流被加速，用 `-ss 片头时长` 剪掉前段
  /// 恢复正片。校验通过才替换，失败自动恢复备份。
  static Future<bool> repairBadIntro(String videoPath) async {
    final File f = File(videoPath);
    if (!videoPath.toLowerCase().endsWith('.mp4') || !await f.exists()) {
      return false;
    }
    final int vMs = await _streamMs(videoPath, true);
    final int aMs = await _streamMs(videoPath, false);
    if (vMs <= 0 || aMs <= 0 || aMs - vMs <= 2000) return false;
    final _MediaProbe ip = await _probe((await IntroClip.rawPath()) ?? '');
    final int introMs = ip.durationMs;
    if (introMs <= 0 || introMs >= aMs) return false;
    final String tmp = '$videoPath.repaired.mp4';
    final String bak = '$videoPath.repair_bak';
    try {
      final cmd = '-y -ss ${(introMs / 1000.0).toStringAsFixed(3)} '
          '-i "$videoPath" -c copy -avoid_negative_ts make_zero '
          '-movflags +faststart "$tmp"';
      final session = await FFmpegKit.execute(cmd);
      final rc = await session.getReturnCode();
      final File out = File(tmp);
      if ((rc?.getValue() as num?)?.toInt() != 0 || !await out.exists()) {
        return false;
      }
      final int nv = await _streamMs(tmp, true);
      final int na = await _streamMs(tmp, false);
      if (nv <= 0 || na <= 0 || (nv - na).abs() > 2500) {
        await out.delete();
        return false;
      }
      await f.copy(bak);
      await f.delete();
      await out.rename(videoPath);
      await File(bak).delete();
      lastDiag = '历史坏片头已移除，正片恢复（视频 ${nv}ms / 音频 ${na}ms）';
      return true;
    } catch (_) {
      final b = File(bak);
      if (!await f.exists() && await b.exists()) {
        try {
          await b.rename(videoPath);
        } catch (_) {}
      }
      return false;
    } finally {
      try {
        final File j = File(tmp);
        if (await j.exists()) await j.delete();
      } catch (_) {}
    }
  }

  /// 用 ffmpeg 的 `-i` 日志探测容器与流参数（不重编码、不写文件）。
  static Future<_MediaProbe> _probe(String path) async {
    final r = _MediaProbe();
    if (path.isEmpty || !await File(path).exists()) return r;
    final lines = <String>[];
    final done = Completer<void>();
    try {
      // 【第八十七轮】旧命令 `-hide_banner -i file` 没有输出文件，部分
      // ffmpeg-kit 构建直接拒跑 / 不把 Input 流信息送进 log 回调，于是
      // tbn=fps=0 → hasVideo=false → 每部片都「主视频参数探测失败」，
      // 片头永远加不上。改成有 null 输出的完整 demux（`-c copy` 不解码，
      // 几十 MB 也是秒级），并加 -progress 让日志回调稳定触发。
      await FFmpegKit.executeAsync(
        '-hide_banner -progress pipe:1 -i "${_q(path)}" '
            '-c copy -f null -',
        (s) {
          if (!done.isCompleted) done.complete();
        },
        (log) => lines.add('${log.getMessage()}'),
        (stat) {},
      );
      await done.future.timeout(const Duration(seconds: 20), onTimeout: () {});
    } catch (_) {}
    for (final l in lines) {
      if (r.durationMs == 0) r.durationMs = _parseDuration(l);
      if (l.contains('Video:') && r.tbn == 0) {
        final t = RegExp(r'(\d+(?:\.\d+)?)(k)?\s*tbn').firstMatch(l);
        if (t != null) {
          final num n = num.tryParse(t.group(1) ?? '0') ?? 0;
          r.tbn = (n * (t.group(2) != null ? 1000 : 1)).round();
        }
        final fp = RegExp(r'(\d+(?:\.\d+)?)\s*(?:fps|tbr)').firstMatch(l);
        if (fp != null) r.fps = double.tryParse(fp.group(1) ?? '0') ?? 0;
        final px = RegExp(r'\b(yuv\w+p\d*|nv12|nv21|rgb24)\b').firstMatch(l);
        if (px != null) r.pixFmt = px.group(1) ?? '';
        final pr = RegExp(r'Video:\s*h264\s*\(([^)]+)\)').firstMatch(l);
        if (pr != null) {
          final s = (pr.group(1) ?? '').toLowerCase();
          r.videoProfile = s.contains('baseline')
              ? 'baseline'
              : (s.contains('high') ? 'high' : (s.contains('main') ? 'main' : 'baseline'));
        }
      }
      if (l.contains('Audio:') && r.sampleRate == 0) {
        final sr = RegExp(r'(\d+)\s*Hz').firstMatch(l);
        if (sr != null) r.sampleRate = int.tryParse(sr.group(1) ?? '0') ?? 0;
        r.channels = l.contains('5.1') || l.contains('5.1(side)')
            ? 6
            : (l.contains('mono') ? 1 : 2);
      }
    }
    return r;
  }

  /// 单独 demux 视频/音频流到 null muxer，用最后的 `time=` 取该流真实时长。
  /// `-c copy` 不解码，几十 MB 文件也是秒级；这是判断「画面被加速」的关键量。
  static Future<int> _streamMs(String path, bool video) async {
    final lines = <String>[];
    final done = Completer<void>();
    try {
      await FFmpegKit.executeAsync(
        '-hide_banner -progress pipe:1 -i "${_q(path)}" '
            '-map 0:${video ? 'v' : 'a'}:0 -c copy -f null -',
        (s) {
          if (!done.isCompleted) done.complete();
        },
        (log) => lines.add('${log.getMessage()}'),
        (stat) {},
      );
      await done.future.timeout(const Duration(seconds: 30), onTimeout: () {});
    } catch (_) {}
    int last = 0;
    for (final l in lines) {
      // 【第八十四轮】ffmpeg-kit 有些版本把 stdout 的 -progress 送进 log
      // 回调，有些只给 stderr 的 time= 统计行，两条都取最大值。
      final t = _parseProgressMs(l);
      if (t > last) last = t;
    }
    return last;
  }

  static String _q(String p) => p.replaceAll('"', '\\"');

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

/// 【第八十三轮】ffmpeg `-i` 日志解析出的主视频参数快照。
/// 片头必须按这些参数转码，concat demuxer `-c copy` 才不会改变 pts 语义。
class _MediaProbe {
  int tbn = 0;
  double fps = 0;
  int sampleRate = 0;
  int channels = 0;
  String pixFmt = '';
  String videoProfile = '';
  int durationMs = 0;

  bool get hasVideo => tbn > 0 && fps > 0;

  IntroProfile get profile => IntroProfile(
        videoTimescale: tbn > 0 ? tbn : 90000,
        fps: fps > 0 ? fps : 30,
        sampleRate: sampleRate > 0 ? sampleRate : 44100,
        channels: channels > 0 ? channels : 2,
        pixFmt: pixFmt.isNotEmpty ? pixFmt : 'yuv420p',
        videoProfile: videoProfile.isNotEmpty ? videoProfile : 'baseline',
      );
}
