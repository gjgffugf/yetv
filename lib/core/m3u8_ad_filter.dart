import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

/// M3U8 去广告 —— 完全对齐网页端 `filterAdsFromM3U8` 的逻辑，默认开启，无开关。
///
/// 网页源码规则（逐条照搬，不改判定条件）：
///   1. 跳过所有 `#EXT-X-DISCONTINUITY`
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
  static String filter(String m3u8Content) {
    if (m3u8Content.isEmpty) return '';
    final List<String> lines = m3u8Content.split('\n');
    final List<String> out = <String>[];
    int i = 0;
    while (i < lines.length) {
      final String line = lines[i];
      // 跳过 #EXT-X-DISCONTINUITY 标识
      if (line.contains('#EXT-X-DISCONTINUITY')) {
        i++;
        continue;
      }
      // 如果是 EXTINF 行，检查下一行 URL 是否包含广告关键字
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
      String clean = filter(raw);

      // 主清单：自己抓第一份子清单、同样过滤，再把子清单地址改成本地文件。
      // 否则播放器会去请求未过滤的原始子清单，广告又回来了。
      if (clean.contains('#EXT-X-STREAM-INF')) {
        final List<String> ls = clean.split('\n');
        for (int i = 0; i < ls.length; i++) {
          if (ls[i].trim().startsWith('#EXT-X-STREAM-INF') && i + 1 < ls.length) {
            final String subUrl = _resolve(base, ls[i + 1].trim());
            final String subClean = _absolutize(
                filter(await _fetch(subUrl)), Uri.parse(subUrl));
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
