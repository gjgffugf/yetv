import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

/// M3U8 去广告 —— 完全对齐网页端 `filterAdsFromM3U8` 的逻辑，默认开启，无开关。
///
/// 网页源码规则（逐条照搬，不改判定条件）：
///   1. 遇到 `#EXT-X-DISCONTINUITY` 先按段切开，累计每段 #EXTINF 时长，
///      只保留最长的一段（正片），其余整段是广告 —— 这是关键，
///      广告分片 URL 通常不含任何关键字，光删标记行根本没用
///   2. 遇到 `#EXTINF:` 时检查下一行 URL；命中任一广告关键字就
///      连 EXTINF 行 + URL 行一起跳过
///   3. 其余行原样保留
///
/// 关键字：sponsor / /ad/ / /ads/ / advert / advertisement /
///         /adjump / redtraffic（大小写不敏感）
///
/// 两个使用点：
///   * 下载：`_downloadPlaylist` 用 [filter] 过滤后再解析分片，
///     广告分片根本不进队列，转译出的 MP4 也不含广告（重点）
///   * 播放：[prepare] 把过滤后的清单写到本地文件、把相对 URL 补成
///     绝对 URL，再交给播放器，在线播放同样无广告
class M3u8AdFilter {
  M3u8AdFilter._();

  static const List<String> adKeywords = <String>[
    'sponsor',
    '/ad/',
    '/ads/',
    'advert',
    'advertisement',
    '/adjump',
    'redtraffic',
  ];

  static const String _ua =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Mobile Safari/537.36';

  /// 与网页端 `filterAdsFromM3U8(type, m3u8Content)` 等价。
  ///
  /// 【第三十八轮修复「下载剧集没有去广告」】旧版只做了两件事：
  /// 删 DISCONTINUITY 标记行 + 按 URL 关键字删分片。但国内采集源插广告
  /// 的主流做法是把广告段用 `#EXT-X-DISCONTINUITY` 整段塞进清单，分片
  /// URL 往往就是普通 `.ts`（不含 sponsor / /ad/ 等任何关键字）。
  /// 结果 filter() 什么都没删，下载出来的 MP4 自然带着广告。
  /// 网页端真正的规则是：按 DISCONTINUITY 切段，累计每段 #EXTINF 时长，
  /// **只保留最长的那一段（正片）**，其余整段丢弃；关键字规则作为补充。
  /// [dropAdSegments] 仅下载链路开启：在线播放保持网页端原语义
  /// （只删标记行，不丢段），避免某些源用 DISCONTINUITY 标记码率切换
  /// 时被误删内容；下载则必须整段丢掉广告，否则成品 MP4 带广告。
  static String filter(String m3u8Content, {bool dropAdSegments = true}) {
    if (m3u8Content.isEmpty) return '';
    final List<String> raw = m3u8Content.split('\n');

    bool isDisc(String l) {
      final String t = l.trim();
      return t.startsWith('#EXT-X-DISCONTINUITY') &&
          !t.startsWith('#EXT-X-DISCONTINUITY-SEQUENCE');
    }

    // 只对「媒体清单」做分段：master playlist 没有 #EXTINF，不能乱切。
    final bool isMedia = raw.any((String l) => l.trim().startsWith('#EXTINF:'));
    List<String> lines = raw;
    if (dropAdSegments && isMedia && raw.any(isDisc)) {
      final List<List<String>> parts = <List<String>>[<String>[]];
      for (final String l in raw) {
        if (isDisc(l)) {
          parts.add(<String>[]);
        } else {
          parts.last.add(l);
        }
      }
      double bestDur = -1;
      int bestIdx = 0;
      for (int p = 0; p < parts.length; p++) {
        double d = 0;
        for (final String l in parts[p]) {
          final String t = l.trim();
          if (t.startsWith('#EXTINF:')) {
            d += double.tryParse(t.substring(8).split(',').first.trim()) ?? 0;
          }
        }
        if (d > bestDur) {
          bestDur = d;
          bestIdx = p;
        }
      }
      // 播放列表级标签（#EXTM3U / VERSION / TARGETDURATION /
      // MEDIA-SEQUENCE / #EXT-X-KEY …）必须保留，否则 AES 分片解不开。
      final List<String> header = <String>[];
      for (final String l in raw) {
        final String t = l.trim();
        if (t.startsWith('#EXTINF:')) break;
        if (isDisc(l)) continue;
        if (t.isNotEmpty) header.add(l);
      }
      final List<String> kept = <String>[...header, ...parts[bestIdx]];
      if (raw.any((String l) => l.trim().startsWith('#EXT-X-ENDLIST')) &&
          !kept.any((String l) => l.trim().startsWith('#EXT-X-ENDLIST'))) {
        kept.add('#EXT-X-ENDLIST');
      }
      lines = kept;
    }

    // 关键字规则：即便没有 DISCONTINUITY，命中广告域名的分片也要删。
    final List<String> out = <String>[];
    int i = 0;
    while (i < lines.length) {
      final String line = lines[i];
      if (isDisc(line)) {
        i++;
        continue;
      }
      if (line.contains('#EXTINF:')) {
        if (i + 1 < lines.length) {
          final String next = lines[i + 1];
          final bool isAd = adKeywords.any(
              (String k) => next.toLowerCase().contains(k.toLowerCase()));
          if (isAd) {
            i += 2; // 跳过 EXTINF 行和 URL 行
            continue;
          }
        }
      }
      out.add(line);
      i++;
    }
    return out.join('\n');
  }

  /// 统计被过滤掉的分片数，用于下载页提示。
  static int removedCount(String raw) {
    final int before = raw
        .split('\n')
        .where((String l) => l.trim().isNotEmpty && !l.trim().startsWith('#'))
        .length;
    final int after = filter(raw)
        .split('\n')
        .where((String l) => l.trim().isNotEmpty && !l.trim().startsWith('#'))
        .length;
    return (before - after).clamp(0, before);
  }

  static String _resolve(Uri base, String ref) {
    final String t = ref.trim();
    if (t.isEmpty) return t;
    if (t.startsWith('#')) return t;
    try {
      final Uri u = Uri.parse(t);
      if (u.hasScheme && (u.scheme == 'http' || u.scheme == 'https')) {
        return t;
      }
      return base.resolve(t).toString();
    } catch (_) {
      return t;
    }
  }

  /// 把过滤后的清单写成播放器可直接读的本地 .m3u8。
  ///
  /// 必须做 URL 绝对化：本地清单里的相对分片路径，ExoPlayer 会按
  /// `file://` 基准去找，必然 404。`#EXT-X-KEY` 的 URI 与 master
  /// playlist 的子清单地址同样要补成绝对 URL。
  static String _absolutize(String text, Uri base) {
    final List<String> lines = text.split('\n');
    final List<String> out = <String>[];
    for (final String raw in lines) {
      final String l = raw.trimRight();
      final String t = l.trim();
      if (t.isEmpty) {
        out.add(l);
      } else if (t.startsWith('#EXT-X-KEY')) {
        // URI="..." 里的密钥地址也要绝对化，否则 AES 分片解不开
        final RegExp re = RegExp(r'URI="([^"]+)"');
        final Match? m = re.firstMatch(l);
        if (m != null) {
          final String abs = _resolve(base, m.group(1)!);
          out.add(l.replaceRange(m.start, m.end, 'URI="$abs"'));
        } else {
          out.add(l);
        }
      } else if (t.startsWith('#')) {
        out.add(l); // 其余标签（含 EXTINF / STREAM-INF）原样保留
      } else {
        out.add(_resolve(base, t)); // 分片 / 子清单 URL
      }
    }
    return out.join('\n');
  }

  static Future<String> _fetch(String url) async {
    final Dio d = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 30),
      validateStatus: (_) => true,
      responseType: ResponseType.bytes,
      headers: <String, String>{'User-Agent': _ua, 'Accept': '*/*'},
    ));
    final Response<dynamic> r = await d.get<dynamic>(url);
    return utf8.decode(r.data as List<int>, allowMalformed: true);
  }

  /// 在线播放入口：返回「已经去广告」的可播放地址。
  /// 失败时静默回退原始 URL，绝不让播放页白屏。
  static Future<String> prepare(String originalUrl) async {
    try {
      final Uri base = Uri.parse(originalUrl);
      final String raw = await _fetch(originalUrl);
      String clean = filter(raw, dropAdSegments: false);

      // 主清单：自己抓第一份子清单、同样过滤，再把子清单地址改成本地文件。
      // 否则播放器会去请求未过滤的原始子清单，广告又回来了。
      if (clean.contains('#EXT-X-STREAM-INF')) {
        final List<String> ls = clean.split('\n');
        for (int i = 0; i < ls.length; i++) {
          if (ls[i].trim().startsWith('#EXT-X-STREAM-INF') && i + 1 < ls.length) {
            final String subUrl = _resolve(base, ls[i + 1].trim());
            final String subClean = _absolutize(
                filter(await _fetch(subUrl), dropAdSegments: false),
                Uri.parse(subUrl));
            final File sub = await _write(subClean, 'sub');
            ls[i + 1] = Uri.file(sub.path).toString();
            break;
          }
        }
        clean = ls.join('\n');
      } else {
        clean = _absolutize(clean, base);
      }

      final File f = await _write(clean, 'main');
      return Uri.file(f.path).toString();
    } catch (_) {
      return originalUrl;
    }
  }

  static Future<File> _write(String text, String suffix) async {
    final Directory d = await getTemporaryDirectory();
    final String name =
        'yetv_adfree_${suffix}_${DateTime.now().millisecondsSinceEpoch}.m3u8';
    final File f = File('${d.path}/$name');
    await f.writeAsString(text, flush: true);
    return f;
  }
}
