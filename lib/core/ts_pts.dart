import 'dart:io';
import 'dart:typed_data';

/// 一个 TS 分片的「播放器时间线 + 编码参数」指纹。
///
/// 网页端删掉 `#EXT-X-DISCONTINUITY` 后，hls.js 不仅会因 PTS 与时间线
/// 冲突丢弃分片，也会因编码参数（SPS / 分辨率 / PID）切换而丢弃。
/// 只拿 PTS 做单一信号时，源站若把广告 PTS 重写成连续，就会漏判 ——
/// 这正是「有时候能去广告、有时候不能」的主因之一。
class TsSegmentInfo {
  /// 首个 PES 的 33bit PTS（90kHz 刻度）；解析不到为 null。
  final int? pts;

  /// 编码参数指纹：视频/音频 PID 集合 + SPS 头若干字节。
  /// 同一条连续编码流里为常数；广告段通常是另一套参数。
  final String codecKey;
  const TsSegmentInfo(this.pts, this.codecKey);
}

/// 【第五十五轮 A 方案 / 第五十六轮增强】读取 TS 分片首个 PES 包的
/// 33bit PTS 与编码参数指纹。
///
/// 网页端「去广告」按钮真正生效的机制不是删广告 URL，而是删掉全部
/// `#EXT-X-DISCONTINUITY` 后，hls.js 按 `#EXTINF` 累加出连续时间线；
/// 广告分片内部自带的 PTS / 编码参数与这条时间线冲突，播放器自然
/// 丢弃/重缓冲（「闪一下」）。下载是逐片落盘再 remux，没有播放器
/// 时间线这一层，ffmpeg 按 duration 线性累加，广告片就写进 MP4。
///
/// 本类把「播放器看到的冲突」还原到数据层：分片已全部下载到本地
/// （AES-128 在落盘前已解密），解析每片首个 PTS / SPS，与 `#EXTINF`
/// 期望时间线比对即可定位广告段 —— 不依赖 URL 特征、不依赖广告秒数、
/// 不依赖播放源，每部片每集广告位置不同也能命中。
class TsPts {
  /// 返回首个 PTS（ticks，90kHz）；解析不到返回 null。
  /// 只读前 [limit] 字节，避免为 300+ 个分片各读整个文件。
  static Future<int?> firstPts(String path, {int limit = 96 * 1024}) async =>
      (await readInfo(path, limit: limit)).pts;

  static Future<TsSegmentInfo> readInfo(String path,
      {int limit = 96 * 1024}) async {
    try {
      final File f = File(path);
      final int len = await f.length();
      if (len < 188) return const TsSegmentInfo(null, '');
      final RandomAccessFile raf = await f.open();
      final Uint8List buf;
      try {
        buf = await raf.read(len < limit ? len : limit);
      } finally {
        await raf.close();
      }
      return _fromBytes(buf);
    } catch (_) {
      return const TsSegmentInfo(null, '');
    }
  }

  static TsSegmentInfo fromBytes(Uint8List buf) => _fromBytes(buf);

  /// 兼容 188 / 192 / 204 字节包长（204 带 16 字节前缀）。
  static TsSegmentInfo _fromBytes(Uint8List b) {
    for (final int size in const <int>[188, 192, 204]) {
      for (int off = 0; off < 16 && off < b.length; off += 4) {
        if (off + size > b.length) continue;
        if (b[off] != 0x47) continue;
        // 粗略确认包长：至少两个同步字节间隔 size
        if (off + 2 * size <= b.length && b[off + size] != 0x47) continue;
        final TsSegmentInfo info = _scan(b, off, size);
        if (info.pts != null || info.codecKey.isNotEmpty) return info;
      }
    }
    return _scan(b, 0, 188);
  }

  static TsSegmentInfo _scan(Uint8List b, int start, int size) {
    int? pts;
    final Set<int> videoPids = <int>{};
    final Set<int> audioPids = <int>{};
    String sps = '';
    for (int p = start; p + size <= b.length; p += size) {
      if (b[p] != 0x47) break; // 同步丢失，不再往后猜
      final int pid = ((b[p + 1] & 0x1F) << 8) | b[p + 2];
      if (pid == 0x1FFF || pid == 0) continue; // null / PAT
      final bool pusi = (b[p + 1] & 0x40) != 0;
      int q = p + 4;
      final bool afc = (b[p + 3] & 0x30) == 0x30 || (b[p + 3] & 0x30) == 0x20;
      if (afc) {
        final int al = b[q];
        q += 1 + al;
        if (q > p + size) continue;
      }
      if (q + 9 > b.length || b[q] != 0 || b[q + 1] != 0 || b[q + 2] != 1) {
        continue;
      }
      final int streamId = b[q + 3];
      if (streamId >= 0xE0 && streamId <= 0xEF) {
        videoPids.add(pid);
        // SPS：00 00 01 67，取后面 8 字节做指纹（profile / level / sps id）
        for (int k = q + 6; k + 12 < p + size && k + 12 < b.length; k++) {
          if (b[k] == 0 && b[k + 1] == 0 && b[k + 2] == 1 && b[k + 3] == 0x67) {
            final List<String> part = <String>[];
            for (int z = k + 4; z < k + 12; z++) {
              part.add(b[z].toRadixString(16).padLeft(2, '0'));
            }
            sps = part.join();
            break;
          }
        }
      } else if (streamId >= 0xC0 && streamId <= 0xDF) {
        audioPids.add(pid);
      }
      if (!pusi || pts != null) continue;
      final int flags = b[q + 7];
      final int ptsDts = (flags >> 6) & 0x03;
      if (ptsDts != 0x02 && ptsDts != 0x03) continue; // 无 PTS
      final int hlen = b[q + 8];
      if (q + 9 + 5 > b.length || hlen < 5) continue;
      final int a = b[q + 9], c = b[q + 10], d = b[q + 11], e = b[q + 12], g = b[q + 13];
      // PES PTS 标准五字节布局（ISO/IEC 13818-1）：
      //  a: '0010' + PTS[32..30] + marker
      //  c: PTS[29..22]          d: PTS[21..15] + marker
      //  e: PTS[14..7]           g: PTS[6..0]  + marker
      // marker 只在 a / d / g 的低位，c 与 e 是完整的 8 位数据，不能 >>1。
      if ((a & 0xF0) != 0x20 || (a & 0x01) != 1 ||
          (d & 0x01) != 1 || (g & 0x01) != 1) {
        continue;
      }
      final int high = (a >> 1) & 0x07; // PTS[32..30]
      final int mid = (c << 7) | (d >> 1); // PTS[29..15]
      final int low = (e << 7) | (g >> 1); // PTS[14..0]
      pts = (high << 30) | (mid << 15) | low;
    }
    final String key = '${videoPids.toList()..sort()}|'
        '${audioPids.toList()..sort()}|$sps';
    return TsSegmentInfo(pts, key);
  }
}
