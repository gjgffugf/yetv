import 'dart:convert';
import 'dart:math' as math;
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:path_provider/path_provider.dart';

/// M3U8 去广告 —— 严格对齐网页端 `filterAdsFromM3U8`，默认开启，无开关。
///
/// 【第三十九轮修复「去广告把正片一起删了」】
/// 上一轮的错误做法：按 `#EXT-X-DISCONTINUITY` 把清单切段，累计每段
/// `#EXTINF` 时长，**只保留最长的一段（当作正片）**。这个假设是错的：
///   * 正片自己就常被 DISCONTINUITY 分段（多段正片 / 码率或分辨率切换 /
///     章节切换 / 广告插在正片中间把正片切成前后两半）
///     → 只留最长段会把正片大片丢掉，正是用户看到的「连正片一起去除」
///   * 若片头广告段比某段正片还长，甚至会保留广告、丢掉正片
/// 该启发式已**整体删除**，不再以任何形式按 DISCONTINUITY 丢分片。
///
/// 现在的规则（网页端原语义 + 一处安全增强）：
///   1. 遇到 `#EXT-X-DISCONTINUITY` 标记行：只删标记行，**分片照常保留**
///   2. 遇到 `#EXTINF:`：找到这个分片块真正的 URL 行再判关键字；
///      命中就删掉广告分片（下载删整块，在线播放严格照网页端只删
///      EXTINF 行 + URL 行两行）
///   3. 其余行原样保留
/// 增强点：URL 不一定紧跟 EXTINF，中间可能夹着 `#EXT-X-KEY` /
/// `#EXT-X-BYTERANGE` / DISCONTINUITY 等标签。向前定位真正的 URL 再判，
/// 且**夹着的 KEY 标签保留**（它持续作用于后续分片，删掉反而会破坏
/// AES 解密）。这与网页端 `i += 2` 在常见形态下结果完全一致。
///
/// 关键字：sponsor / /ad/ / /ads/ / advert / advertisement /
///         /adjump / redtraffic（大小写不敏感）
///
/// **明确取舍**：若某源的广告分片 URL 完全不带任何关键字，那部分广告
/// 会保留下来。这是有意的 —— 没有任何可靠信号能把它和正片区分开，
/// 宁可少去广告，也绝不删正片。数据完整性优先。
///
/// 两个使用点：
///   * 下载：`_downloadPlaylist` 用 [filter] 过滤后再解析分片，
///     广告分片不进队列，转译出的 MP4 不含广告
///   * 播放：[prepare] 把过滤后的清单写到本地文件、把相对 URL 补成
///     绝对 URL，再交给播放器
/// 下载侧拿到的「播放页同款干净清单」。
class CleanPlaylist {
  /// 已去广告、分片与 KEY URI 均已绝对化的清单文本。
  final String text;
  /// 该清单的来源地址（相对路径兜底用）。
  final String baseUrl;
  /// 被剔除的广告分片数（下载页「已跳过 N 个广告分片」展示）。
  final int removed;
  /// 【第四十二轮】剥离完成后**实际要下载**的分片 URL（已绝对化）。
  /// 下载侧以它为准建队列，并在开始前做一致性校验，杜绝解析分叉把
  /// 广告分片又带回下载队列。
  final List<String> segments;
  /// 剥离依据（诊断用）。
  final String reason;

  const CleanPlaylist({
    required this.text,
    required this.baseUrl,
    this.removed = 0,
    this.segments = const <String>[],
    this.reason = '',
  });

  static List<String> segmentsOf(String text) => text
      .split('\n')
      .map((String e) => e.trim())
      .where((String e) => e.isNotEmpty && !e.startsWith('#'))
      .toList();
}

/// 【第四十二轮】下载前剥离的结果，供下载页展示与自检。
class AdStripResult {
  /// 已剥离广告段的清单文本（尚未跑关键字规则/绝对化）。
  final String text;
  /// 被剥离的广告分片数。
  final int removed;
  /// 判定依据（诊断用，如 `cue` / `foreign-domain`）。
  final String reason;

  const AdStripResult(
      {required this.text, this.removed = 0, this.reason = ''});
}

/// 【第四十九轮】下载侧冻结的清单对：
///  * [text] 原始清单（已绝对化、**未剥离**）→ 决定「下哪些分片」
///  * [cleanText] 播放页同款干净清单（同一份 raw、同一 strip→filter→
///    absolutize 顺序）→ 决定「转译哪些分片」，即下载完成后才应用的剥离
/// 两者来自**同一次 _fetch**，避免滑动窗口源两次抓包不一致。
class RawPlaylist {
  final String text;
  final String cleanText;
  final String baseUrl;
  const RawPlaylist({
    required this.text,
    required this.cleanText,
    required this.baseUrl,
  });
}

/// 【第五十七轮】服务端去广告判定结果：只拿「服务端删了哪几片」，
/// 分片仍由 App 直连 CDN 下载，不经服务端、不占服务端流量。
class ServerAdResult {
  final bool valid;
  final Set<String> adSpecs;
  final String reason;
  const ServerAdResult(this.valid, this.adSpecs, this.reason);
}

/// 本地剥离的**标记**结果：广告分片 URL 集合 + 已剥离的干净清单文本。
/// 只影响「哪些分片写进本地化清单」，绝不影响「下哪些分片」。
class AdMarkResult {
  final String cleanText;
  final List<String> adUrls;
  final int removed;
  final String reason;
  const AdMarkResult({
    required this.cleanText,
    this.adUrls = const <String>[],
    this.removed = 0,
    this.reason = '',
  });
}

class _CleanOne {
  final String raw;
  final String text;
  final int removed;
  const _CleanOne(
      {required this.raw, required this.text, required this.removed});
}

/// 【第五十九轮】加强版去广告（超级过滤脚本）的返回结果。
class SuperFilterResult {
  final String text;
  final int removed;
  final String reason;
  const SuperFilterResult(
      {required this.text, this.removed = 0, this.reason = ''});
}

class _SuperSeg {
  final int index;
  final int startLine;
  final int endLine;
  final double duration;
  final bool hasDiscontinuity;
  final bool hasMap;
  double adScore = 0;
  bool isAd = false;
  /// 【第六十轮】按 DISCONTINUITY 切出的独立段编号，用于正片保护。
  final int discGroup;
  _SuperSeg({
    required this.index,
    required this.startLine,
    required this.endLine,
    required this.duration,
    required this.hasDiscontinuity,
    required this.hasMap,
    required this.discGroup,
  });
}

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

  static bool _isDisc(String l) {
    final String t = l.trim();
    return t.startsWith('#EXT-X-DISCONTINUITY') &&
        !t.startsWith('#EXT-X-DISCONTINUITY-SEQUENCE');
  }

  /// 【第四十七轮】结构化剥离的安全帽：删除量不得超过全清单分片的 30%。
  /// 正常贴片广告远低于此；超过说明清单异常（滑动窗口 / CUE 标记缺失 /
  /// host 分布被 CDN 轮换改变），此时宁可保留广告也绝不误删正片。
  static bool _overSafetyCap(int removed, List<String> lines) {
    final int total = lines
        .map((String e) => e.trim())
        .where((String e) => e.isNotEmpty && !e.startsWith('#'))
        .length;
    return total == 0 || removed * 100 > total * 30;
  }

  static bool _isAdUrl(String l) {
    final String t = l.trim();
    if (t.isEmpty || t.startsWith('#')) return false;
    final String lower = t.toLowerCase();
    return adKeywords.any((String k) => lower.contains(k.toLowerCase()));
  }

  /// [dropAdSegments] 区分两种块处理（**两者都不会丢正片**）：
  ///   * true：命中关键字时丢弃整个分片块（含夹着的标签）
  ///   * false（在线播放 / 下载侧现行）：严格照网页端，只跳过 EXTINF 行
  ///     + URL 行，夹在中间的 KEY 等标签保留
  ///
  /// 【第四十一轮】播放页与下载侧已统一走 false：下载以前走默认的
  /// true，会把夹着的 KEY 标签整块删掉（KEY 持续作用于后续分片），
  /// 规则也与播放页分叉。现在两条链路共用 `_cleanOne()` 这一个真源。
  static String filter(String m3u8Content,
      {bool dropAdSegments = true, bool keepDiscontinuity = false}) {
    if (m3u8Content.isEmpty) return '';
    final List<String> lines = m3u8Content.split('\n');
    final List<String> out = <String>[];

    int i = 0;
    while (i < lines.length) {
      final String line = lines[i];

      // 规则 1：只删 DISCONTINUITY 标记行本身，绝不丢它后面的分片。
      // 【第四十八轮】下载侧的本地化清单要交给 HLS demuxer 处理编码参数
      // 切换，需保留段边界；在线播放仍严格按网页端语义删除标记行。
      if (_isDisc(line)) {
        if (keepDiscontinuity) out.add(line);
        i++;
        continue;
      }

      if (line.trim().startsWith('#EXTINF:')) {
        // 规则 2：向前定位这个分片块真正的 URL 行（跳过夹着的标签）。
        int j = i + 1;
        while (j < lines.length) {
          final String t = lines[j].trim();
          if (t.startsWith('#EXTINF:')) {
            j = -1; // 畸形清单（上一块没有 URL）：放弃增强，退回逐行原版
            break;
          }
          if (t.isNotEmpty && !t.startsWith('#')) break;
          j++;
        }
        if (j >= 0 && j < lines.length && _isAdUrl(lines[j])) {
          // 【第五十四轮】不再在缺口处补 DISCONTINUITY。
          // r50 为消除「在线卡一下」补了它，等于显式告诉 ExoPlayer
          // 「这里允许时间戳/编码参数不连续，照播」，广告段被合法化 ——
          // 这正是「在线播放也有广告」的直接原因。网页端的去广告按钮
          // 恰恰相反：删掉**全部** DISC 行，让播放器按连续时间线累加，
          // 广告分片自身 PTS 与推算值冲突就被自然丢弃（网页端「闪一下」）。
          // 这里恢复网页端语义，播放页 / 下载侧共用本函数不分叉。
          if (dropAdSegments) {
            // 下载：整块丢弃（EXTINF + 夹着的标签 + 广告 URL）
            i = j + 1;
          } else {
            // 在线播放：照网页端 i += 2 的语义，删 EXTINF 与 URL 两行；
            // 夹在中间的标签保留（KEY 持续生效），DISC 标记按规则 1 删。
            for (int k = i + 1; k < j; k++) {
              if (keepDiscontinuity || !_isDisc(lines[k])) out.add(lines[k]);
            }
            i = j + 1;
          }
          continue;
        }
      }

      out.add(line);
      i++;
    }
    return out.join('\n');
  }

  /// 统计被过滤掉的分片数，用于下载页提示。
  /// 只数非 `#` 行（即分片 URL 行），正片分片一律不在计数内。
  static int removedCount(String raw) {
    final int before = raw
        .split('\n')
        .where((String l) => l.trim().isNotEmpty && !l.trim().startsWith('#'))
        .length;
    // 【第四十一轮】与播放页/_cleanOne 同口径（dropAdSegments:false），
    // 否则「已跳过 N 个广告分片」的统计和实际清单会分叉。
    final int after = filter(raw, dropAdSegments: false)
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
    // 【第四十一轮】与下载侧原 _dio 一致地忽略自签证书，避免把
    // 「原本能下载的源」变成抓清单失败。
    (d.httpClientAdapter as IOHttpClientAdapter).onHttpClientCreate = (c) {
      c.badCertificateCallback = (_, __, ___) => true;
      return c;
    };
    final Response<dynamic> r = await d.get<dynamic>(url);
    return utf8.decode(r.data as List<int>, allowMalformed: true);
  }

  /// 【第四十二轮】下载前剥离：在「任何分片请求发出之前」，把整段广告
  /// 从清单里删掉，再交给 [filter] 跑网页端关键字规则。
  ///
  /// 为什么需要它：关键字规则只能识别 URL 里带 sponsor / /ad/ … 的广告。
  /// 很多源用 `#EXT-X-DISCONTINUITY` 插一段**广告 CDN 域名**的分片，
  /// URL 全是普通 `.ts`，7 个关键字一个都不命中 —— 这正是「用了播放页
  /// 的去广告逻辑，下载下来还是有广告」的原因。
  ///
  /// 两个**不会误删正片**的数据驱动信号（不看时长、不看位置）：
  ///
  /// 1. SCTE-35 标准广告标记：`#EXT-X-CUE-OUT` / `#EXT-X-CUE-IN` 之间，
  ///    或 `#EXT-X-DATERANGE` 带 `SCTE35-OUT` 的分片块。这是插流规范本身
  ///    给出的信号，与正片无关。
  /// 2. 异域独立段：按 DISCONTINUITY 切段，统计全清单分片 URL 的 host；
  ///    某段的**全部**分片 host 都不是主体 host、且主体 host 的分片数至少
  ///    是该段的 4 倍（确保是少数派），才判为广告段。正片多 CDN 均衡时
  ///    各 host 数量接近，不触发；正片切分辨率/章节时 host 与主体一致，
  ///    也不触发。
  ///
  /// **绝不**回归第三十九轮那个「只保留最长段」的做法：这里只删被明确
  /// 标记为广告的段，其余段（无论长短、无论第几段）一律原样保留。
  static AdStripResult stripAdSegments(String raw) {
    if (raw.isEmpty) return const AdStripResult(text: '');
    final List<String> lines = raw.split('\n');

    // ---- 信号 1：CUE-OUT / CUE-IN 与 DATERANGE(SCTE35-OUT) ----
    // 【第四十七轮】必须先切出「闭合区间」再删：
    // 旧版从 CUE-OUT 起把 inAd 置 true，只有 CUE-IN 才置 false。
    // 很多源只给 CUE-OUT（CUE-IN 在下一份清单/下一个窗口），于是广告
    // 标记之后的**所有正片分片**都被 drop —— 这正是「剥离广告把正片
    // 也删了」。现在只处理有 CUE-IN 或以 DISCONTINUITY 段边界闭合的
    // 区间；到清单末尾仍未闭合的区间整体放弃，一个分片都不删。
    final List<List<int>> cueRanges = <List<int>>[];
    int cueStart = -1;
    for (int i = 0; i < lines.length; i++) {
      final String t = lines[i].trim();
      final bool cueOut = t.startsWith('#EXT-X-CUE-OUT') ||
          (t.startsWith('#EXT-X-DATERANGE') &&
              (t.toUpperCase().contains('SCTE35-OUT') ||
                  t.toUpperCase().contains('X-AD')));
      if (cueOut) {
        if (cueStart < 0) cueStart = i;
      } else if (cueStart >= 0 &&
          (t.startsWith('#EXT-X-CUE-IN') || _isDisc(t))) {
        cueRanges.add(<int>[cueStart, i]);
        cueStart = -1;
      }
    }
    if (cueStart >= 0) cueRanges.add(<int>[cueStart, lines.length]);

    final List<String> afterCue = <String>[];
    final List<bool> drop = List<bool>.filled(lines.length, false);
    int cueRemoved = 0;
    for (final List<int> r in cueRanges) {
      if (r[1] >= lines.length) continue; // 未闭合：宁可留广告，不删正片
      for (int i = r[0]; i < r[1]; i++) {
        final String t = lines[i].trim();
        if (t.isEmpty || t.startsWith('#')) continue;
        drop[i] = true;
        cueRemoved++;
        for (int j = i - 1; j >= 0 && i - j <= 4; j--) {
          final String p = lines[j].trim();
          if (p.startsWith('#EXTINF:')) {
            drop[j] = true;
            break;
          }
          if (p.isNotEmpty && !p.startsWith('#')) break;
        }
      }
    }
    for (int i = 0; i < lines.length; i++) {
      if (!drop[i]) afterCue.add(lines[i]);
    }

    // ---- 信号 2：DISCONTINUITY 分隔的「异域少数派」段 ----
    final List<List<String>> parts = <List<String>>[<String>[]];
    for (final l in afterCue) {
      if (_isDisc(l)) {
        parts.add(<String>[]);
      } else {
        parts.last.add(l);
      }
    }
    if (parts.length < 2) {
      if (_overSafetyCap(cueRemoved, lines)) {
        return AdStripResult(text: raw, removed: 0, reason: 'safety-cap');
      }
      return AdStripResult(
          text: afterCue.join('\n'),
          removed: cueRemoved,
          reason: cueRemoved > 0 ? 'cue' : '');
    }

    String _hostOf(String u) {
      try {
        return Uri.parse(u).host.toLowerCase();
      } catch (_) {
        return '';
      }
    }

    /// 简化的「注册域」（取 host 最后两段）。用于区分「正片自己的 CDN 池」
    /// 与「第三方广告 CDN」：正片换 CDN 通常仍是同一主域下的子域，
    /// 广告域名则完全无关。只作为安全约束，不单独用来删分片。
    String _registrable(String h) {
      final List<String> p = h.split('.');
      return p.length >= 2 ? '${p[p.length - 2]}.${p.last}' : h;
    }

    final Map<String, int> tally = <String, int>{};
    final Map<String, Set<int>> hostParts = <String, Set<int>>{};
    for (int pi = 0; pi < parts.length; pi++) {
      for (final l in parts[pi]) {
        final String t = l.trim();
        if (t.isEmpty || t.startsWith('#')) continue;
        final String h = _hostOf(t);
        if (h.isEmpty) continue;
        tally[h] = (tally[h] ?? 0) + 1;
        (hostParts[h] ??= <int>{}).add(pi);
      }
    }
    if (tally.isEmpty) {
      if (_overSafetyCap(cueRemoved, lines)) {
        return AdStripResult(text: raw, removed: 0, reason: 'safety-cap');
      }
      return AdStripResult(
          text: afterCue.join('\n'),
          removed: cueRemoved,
          reason: cueRemoved > 0 ? 'cue' : '');
    }
    String mainHost = '';
    int mainCount = 0;
    tally.forEach((String h, int n) {
      if (n > mainCount) {
        mainCount = n;
        mainHost = h;
      }
    });

    // 【第四十七轮】先收集候选段，再统一裁决。断点续传重新抓清单时，
    // 服务端可能返回滑动窗口 / 不同 CDN 节点，host 分布会变：若直接
    // 逐段删，某一段正片可能恰好满足「异域少数派」而被整段丢掉。
    final List<int> foreignCandidates = <int>[];
    for (int pi = 0; pi < parts.length; pi++) {
      final List<String> p = parts[pi];
      final List<String> segs = p
          .map((String e) => e.trim())
          .where((String e) => e.isNotEmpty && !e.startsWith('#'))
          .toList();
      bool foreign = false;
      if (segs.isNotEmpty && mainHost.isNotEmpty) {
        final Set<String> segHosts = <String>{};
        final bool allForeign = segs.every((String u) {
          final String h = _hostOf(u);
          if (h.isEmpty || h == mainHost) return false;
          segHosts.add(h);
          return true;
        });
        // 少数派约束 1：主体分片至少是该段的 2 倍。
        // 正片「后半程整体换 CDN」时两边数量接近，不会触发（样本 E）。
        // 片头 2 个广告 + 8 个正片分片这类常见形态可命中；
        // 真正的防误删靠下面的 30% 安全帽、段数上限与注册域约束。
        // 少数派约束 2：该段的 host 只被这一段使用（广告 CDN 只服务
        // 广告段）；若同一 host 也在别处出现，说明是正片 CDN 池，不删。
        final bool hostsExclusive = segHosts.every((String h) {
          final Set<int>? where = hostParts[h];
          return where != null && where.length == 1 && where.contains(pi);
        });
        // 少数派约束 3：异域 host 必须属于**不同的注册域**。
        // 正片自己的多 CDN / 瞬时切换一般仍是同一主域下的子域；
        // 只有完全无关的第三方域名才可能是广告 CDN。
        final String mainDomain = _registrable(mainHost);
        final bool otherDomain =
            segHosts.every((String h) => _registrable(h) != mainDomain);
        foreign = allForeign &&
            mainCount >= segs.length * 2 &&
            hostsExclusive &&
            otherDomain;
      }
      if (foreign) foreignCandidates.add(pi);
    }

    // 安全帽：结构化剥离（CUE + 异域段）总数不得超过全清单分片的 30%，
    // 且被删段不超过总段数的 1/3。正常贴片广告远低于这个比例；一旦
    // 超过，说明这次清单的 host/标记分布异常（常见于断点续传重抓的
    // 滑动窗口），整体放弃结构化剥离，只保留关键字规则 —— 宁可留广告。
    int foreignRemoved = 0;
    for (final int pi in foreignCandidates) {
      foreignRemoved += parts[pi]
          .map((String e) => e.trim())
          .where((String e) => e.isNotEmpty && !e.startsWith('#'))
          .length;
    }
    final bool safe = !_overSafetyCap(cueRemoved + foreignRemoved, lines) &&
        foreignCandidates.length * 3 <= parts.length;
    if (!safe) {
      // 返回原始清单：_cleanOne 仍会跑网页端关键字规则，只是不再做
      // 结构化剥离（本次清单的标记/host 分布不足以安全判定广告段）。
      return AdStripResult(text: raw, removed: 0, reason: 'safety-cap');
    }

    final List<String> out = <String>[];
    for (int pi = 0; pi < parts.length; pi++) {
      if (foreignCandidates.contains(pi)) continue; // 整段（含其标签）不写入
      if (pi > 0) out.add('#EXT-X-DISCONTINUITY'); // 还原段边界标记
      out.addAll(parts[pi]);
    }
    final int removed = cueRemoved + foreignRemoved;
    return AdStripResult(
      text: out.join('\n'),
      removed: removed,
      reason: foreignRemoved > 0
          ? 'foreign-domain'
          : (cueRemoved > 0 ? 'cue' : ''),
    );
  }

  /// 【第五十四轮】移植 MoonTVPlus 增强版 SuperFilterAdsFromM3U8 的
  /// 「解析结构 → 统计 → 多维打分 → 智能决策 → 重建」思路，作为
  /// 关键字 / CUE / 异域段之外的**补充**信号。
  ///
  /// 为什么需要：很多源把广告分片「改后缀」伪装成与正片完全相同的
  /// 命名（32hex.ts?hash=），URL 层无任何信号；但广告段通常是**独立
  /// 编码的少数派短段**，在段统计上仍有特征。
  ///
  /// 四个维度，至少命中 2 个才判广告段（降低误判）：
  ///  1. `# ppvod-ad-injected` 之类的显式注入标记
  ///  2. 段片数明显偏离主体中位数（<=60% 或 >=180%），且不是首/末段
  ///  3. 段内分片时长全为整秒短片（<=6s），而主体段存在非整秒时长
  ///  4. 该段的 URL 路径前缀在全清单占比 < 34%（广告 CDN 独立路径）
  ///
  /// 安全帽：删除分片 <= 全清单 30%、删段 <= 总段 1/3、至少保留 2 段；
  /// 任一不满足则整体放弃，**宁可留广告绝不删正片**。绝不回归
  /// 第三十九轮「只保留最长段」的做法。
  static String superStripSegments(String text) {
    if (text.isEmpty) return text;
    final List<String> lines = text.split('\n');
    final List<List<String>> parts = <List<String>>[<String>[]];
    for (final String l in lines) {
      if (_isDisc(l)) {
        parts.add(<String>[]);
      } else {
        parts.last.add(l);
      }
    }
    if (parts.length < 3) return text;

    List<String> _segs(List<String> p) => p
        .map((String e) => e.trim())
        .where((String e) => e.isNotEmpty && !e.startsWith('#'))
        .toList();
    double _dur(List<String> p) {
      double d = 0;
      for (final String l in p) {
        final String t = l.trim();
        if (t.startsWith('#EXTINF:')) {
          d += double.tryParse(t.substring(8).split(',').first.trim()) ?? 0;
        }
      }
      return d;
    }
    List<double> _durs(List<String> p) {
      final List<double> out = <double>[];
      for (final String l in p) {
        final String t = l.trim();
        if (t.startsWith('#EXTINF:')) {
          final double v =
              double.tryParse(t.substring(8).split(',').first.trim()) ?? 0;
          if (v > 0) out.add(v);
        }
      }
      return out;
    }
    String _prefix(String u) {
      try {
        final Uri x = Uri.parse(u);
        final List<String> s = x.pathSegments;
        if (x.host.isNotEmpty) {
          return s.length >= 2
              ? '${x.host}/${s[0]}/${s[1]}'
              : (s.isNotEmpty ? '${x.host}/${s[0]}' : x.host);
        }
        return s.isNotEmpty ? s[0] : u;
      } catch (_) {
        return u;
      }
    }

    final List<List<String>> segs =
        parts.map((List<String> p) => _segs(p)).toList();
    final List<int> counts = segs.map((List<String> s) => s.length).toList();
    final List<double> durations = parts.map(_dur).toList();
    final int totalSegs = counts.fold<int>(0, (int a, int b) => a + b);
    if (totalSegs <= 0) return text;

    final List<int> sorted = List<int>.from(counts)..sort();
    final int median = sorted[sorted.length ~/ 2];
    if (median <= 0) return text;

    // 主体段是否存在非整秒时长（广告段常是整齐的 3/4/5s 切片）
    bool mainHasFractional = false;
    for (int pi = 0; pi < parts.length; pi++) {
      if (segs[pi].isEmpty || counts[pi] < median ~/ 2) continue;
      for (final double d in _durs(parts[pi])) {
        if ((d - d.roundToDouble()).abs() > 0.001) mainHasFractional = true;
      }
    }

    final Map<String, int> prefixTally = <String, int>{};
    for (final List<String> s in segs) {
      for (final String u in s) {
        final String p = _prefix(u);
        prefixTally[p] = (prefixTally[p] ?? 0) + 1;
      }
    }

    final List<int> candidates = <int>[];
    for (int pi = 0; pi < parts.length; pi++) {
      if (segs[pi].isEmpty) continue;
      int score = 0;
      // 维度 1：显式注入标记
      if (parts[pi].any((String l) =>
          l.toLowerCase().contains('ppvod-ad-injected') ||
          l.toLowerCase().contains('ad-injected'))) {
        score += 2;
      }
      // 维度 2：段片数明显偏离主体，且不是首/末段
      if (pi > 0 && pi < parts.length - 1 &&
          (counts[pi] <= median * 0.6 || counts[pi] >= median * 1.8) &&
          durations[pi] <= 60) {
        score++;
      }
      // 维度 3：全为整秒短片，而主体段有非整秒时长
      final List<double> ds = _durs(parts[pi]);
      if (mainHasFractional && ds.isNotEmpty &&
          ds.every((double d) => d <= 6 && (d - d.roundToDouble()).abs() < 0.001)) {
        score++;
      }
      // 维度 4：路径前缀是少数派（占比 < 34%）
      final Map<String, int> local = <String, int>{};
      for (final String u in segs[pi]) {
        final String p = _prefix(u);
        local[p] = (local[p] ?? 0) + 1;
      }
      if (local.isNotEmpty &&
          local.keys.every((String p) =>
              (prefixTally[p] ?? 0) * 100 < totalSegs * 34)) {
        score++;
      }
      if (score >= 2) candidates.add(pi);
    }
    if (candidates.isEmpty) return text;
    int removed = 0;
    for (final int pi in candidates) removed += counts[pi];
    if (removed * 100 > totalSegs * 30 ||
        candidates.length * 3 > parts.length ||
        parts.length - candidates.length < 2) {
      return text; // 安全帽：本次统计不足以安全判定，整体放弃
    }
    final List<String> out = <String>[];
    for (int pi = 0; pi < parts.length; pi++) {
      if (candidates.contains(pi)) continue;
      if (pi > 0) out.add('#EXT-X-DISCONTINUITY');
      out.addAll(parts[pi]);
    }
    return out.join('\n');
  }


  /// 【第五十九轮】加强版去广告：MoonTVPlus 超级 M3U8 广告过滤脚本
  /// （后台 CustomAdFilterCode / SuperFilterAdsFromM3U8）的等价 Dart 移植。
  ///
  /// 与 [superStripSegments]（按 DISCONTINUITY 段做多维评分）不同，这份是
  /// **逐分片**的统计判定：解析结构 → avg/stdDev/p10/p90 → Z-score 时长
  /// 异常 + 位置异常 + 不连续标记综合打分 → 动态阈值裁决 → 重建并更新头部。
  ///
  /// 三处安全增强（不改脚本评分语义，只防止破坏既有能力）：
  ///   1. EXTINF 后向前定位真实 URL，夹着的 KEY / MAP / BYTERANGE 行一并
  ///      纳入保留行（脚本只认紧跟的下一行，遇夹标签会误删正片分片）
  ///   2. rebuild 额外保留 KEY / MAP / BYTERANGE 等持续生效标签，AES 不失效
  ///   3. 删除量 > 30% 或过滤后为空 → 整体放弃，宁可留广告绝不删正片
  static SuperFilterResult superFilterAdsFromM3U8(String content,
      {String? regexFilter}) {
    if (content.isEmpty) return const SuperFilterResult(text: '');
    try {
      String processed = content;
      if (regexFilter != null && regexFilter.isNotEmpty) {
        try {
          final RegExp re = RegExp(regexFilter, caseSensitive: false);
          processed = processed.replaceAllMapped(re, (_) => '');
        } catch (_) {}
      }
      final List<String> lines = processed.split('\n');
      final List<_SuperSeg> segments = <_SuperSeg>[];
      int headerMainCount = 0;
      bool disc = false;
      bool map = false;
      int idx = 0;
      int group = 0;
      for (int i = 0; i < lines.length; i++) {
        final String t = lines[i].trim();
        // 脚本 headers.main：前 10 行里的 #EXT 头信息（EXTINF 除外，
        // 否则短清单的靠前分片会被当成头部，rebuild 时被误删）。
        if (i < 10 && t.startsWith('#EXT') && !t.startsWith('#EXTINF:')) {
          headerMainCount++;
          continue;
        }
        if (t.startsWith('#EXT-X-MAP:')) {
          map = true;
          continue;
        }
        if (_isDisc(t)) {
          disc = true;
          group++;
          continue;
        }
        if (t.startsWith('#EXTINF:')) {
          final Match? m = RegExp(r'#EXTINF:([\d.]+)').firstMatch(t);
          int j = i + 1;
          bool found = false;
          while (j < lines.length) {
            final String u = lines[j].trim();
            if (u.startsWith('#EXTINF:')) break;
            if (u.isNotEmpty && !u.startsWith('#')) {
              found = true;
              break;
            }
            j++;
          }
          if (m != null && found) {
            segments.add(_SuperSeg(
              index: idx++,
              startLine: i,
              endLine: j,
              duration: double.tryParse(m.group(1)!) ?? 0,
              hasDiscontinuity: disc,
              hasMap: map,
              discGroup: group,
            ));
            disc = false;
            map = false;
            i = j;
          }
        }
      }
      if (segments.isEmpty) {
        return SuperFilterResult(text: processed, reason: 'super-no-segment');
      }

      // ---- calculateSegmentStats ----
      final List<double> durations =
          segments.map((_SuperSeg s) => s.duration).toList();
      final double total =
          durations.fold<double>(0, (double a, double b) => a + b);
      final double avg = total / durations.length;
      final double variance = durations
              .map((double d) => (d - avg) * (d - avg))
              .fold<double>(0, (double a, double b) => a + b) /
          durations.length;
      final double stdDev = math.sqrt(variance);
      final List<double> sorted = List<double>.from(durations)..sort();
      final double p10 = sorted[(durations.length * 0.1).floor()];
      // p90 脚本有统计但未参与判定，保留等价结构。
      // ignore: unused_local_variable
      final double p90 = sorted[(durations.length * 0.9).floor()];

      // ---- analyzeSegments ----
      final int n = segments.length;
      for (final _SuperSeg s in segments) {
        final double deviation = (s.duration - avg).abs();
        final double zScore = stdDev == 0 ? 0 : deviation / stdDev;
        final double durationAbnormality = math.min(1.0, zScore / 3);
        double positionFactor = 0;
        // 【第六十轮】只给带 DISCONTINUITY 的独立段算位置因子：
        // 正片片头/片尾常被切成短片，无 DISC 时该因子会误删正片。
        if (s.hasDiscontinuity) {
          if (s.index < 3 && s.duration < p10) {
            positionFactor = 0.8;
          } else if (s.index > n - 3 && s.duration < p10) {
            positionFactor = 0.5;
          }
        }
        final double discontinuityFactor = s.hasDiscontinuity ? 0.3 : 0;
        s.adScore = math.min(1.0,
            durationAbnormality * 0.6 +
                positionFactor * 0.3 +
                discontinuityFactor * 0.1);
        s.isAd = s.adScore > 0.65;
      }

      // ---- applyFilterDecision ----
      const double baseThreshold = 0.65;
      final double dynamicThreshold = avg == 0
          ? double.nan
          : math.min(0.8, math.max(0.5, baseThreshold - (stdDev / avg) * 0.2));
      // 脚本判定出的删除候选（先只做集合，不直接删）
      final Set<int> rawDrop = <int>{};
      for (int k = 0; k < segments.length; k++) {
        final _SuperSeg sgm = segments[k];
        if (sgm.isAd && sgm.adScore > dynamicThreshold) {
          rawDrop.add(k);
        } else if (sgm.duration < 1.0 && sgm.index > 3) {
          rawDrop.add(k);
        }
      }
      // 【第六十轮】正片保护：只删「DISC 独立段内成群的异常片」。
      // 孤立异常片、主体连续段内的分片一律保留 —— 正片场景切换、
      // 片头片尾的短分片几乎都是孤立或混在主体段里，不该被当作广告。
      final Map<int, List<int>> groups = <int, List<int>>{};
      for (int k = 0; k < segments.length; k++) {
        (groups[segments[k].discGroup] ??= <int>[]).add(k);
      }
      final Set<int> finalDrop = <int>{};
      groups.forEach((int g, List<int> ks) {
        final List<int> drops = ks.where(rawDrop.contains).toList();
        if (drops.length < 2) return;                    // 孤立片不删
        if (drops.length * 100 < ks.length * 60) return; // 非整段异常
        if (ks.any((int k) => segments[k].hasMap)) return; // fMP4 init 段
        finalDrop.addAll(drops);
      });
      final List<_SuperSeg> kept = <_SuperSeg>[];
      for (int k = 0; k < segments.length; k++) {
        if (!finalDrop.contains(k)) kept.add(segments[k]);
      }
      final int removed = finalDrop.length;
      // 【第六十轮】安全帽从 30% 收紧到 10%：贴片广告占比远低于此，
      // 超帽/清空一律整体放弃，宁可留广告绝不删正片。
      if (kept.isEmpty || removed * 100 > segments.length * 10) {
        return SuperFilterResult(
            text: processed, reason: 'super-safety-cap');
      }

      // ---- rebuildM3U8 ----
      final Set<int> keep = <int>{};
      for (int k = 0; k < headerMainCount; k++) keep.add(k);
      for (final _SuperSeg s in kept) {
        for (int k = s.startLine; k <= s.endLine; k++) keep.add(k);
      }
      const List<String> criticalTags = <String>[
        '#EXT-X-VERSION',
        '#EXT-X-TARGETDURATION',
        '#EXT-X-MEDIA-SEQUENCE',
        '#EXT-X-PLAYLIST-TYPE',
        '#EXT-X-ENDLIST',
        // 安全增强 2：持续生效标签，删了会破坏 AES 解密 / fMP4 解码
        '#EXT-X-KEY',
        '#EXT-X-MAP',
        '#EXT-X-BYTERANGE',
        '#EXT-X-DISCONTINUITY-SEQUENCE',
        '#EXT-X-INDEPENDENT-SEGMENTS',
        '#EXT-X-START',
        '#EXT-X-STREAM-INF',
        '#EXT-X-MEDIA',
      ];
      for (int k = 0; k < lines.length; k++) {
        final String t = lines[k].trim();
        if (criticalTags.any((String tag) => t.startsWith(tag))) keep.add(k);
      }
      final List<String> out = <String>[];
      for (int k = 0; k < lines.length; k++) {
        if (keep.contains(k)) out.add(lines[k]);
      }
      // updateM3U8Headers
      double maxDuration = 0;
      for (final _SuperSeg s in kept) {
        if (s.duration > maxDuration) maxDuration = s.duration;
      }
      for (int k = 0; k < out.length; k++) {
        if (out[k].trim().startsWith('#EXT-X-TARGETDURATION')) {
          out[k] = '#EXT-X-TARGETDURATION:${maxDuration.ceil()}';
          break;
        }
      }
      if (kept.first.index > 0) {
        for (int k = 0; k < out.length; k++) {
          if (out[k].trim().startsWith('#EXT-X-MEDIA-SEQUENCE')) {
            out[k] = '#EXT-X-MEDIA-SEQUENCE:${kept.first.index}';
            break;
          }
        }
      }
      return SuperFilterResult(
        text: out.join('\n'),
        removed: removed,
        reason: removed > 0 ? 'super-zscore' : '',
      );
    } catch (_) {
      // 降级方案：网页端基础过滤（删 DISC 行 + 关键字 EXTINF/URL 块）
      return SuperFilterResult(
        text: filter(content, dropAdSegments: false),
        reason: 'super-fallback',
      );
    }
  }

  /// 【第四十一轮】播放页与下载侧共用的「一份清单」处理结果。
  /// 下载侧不再自己写一套过滤差异，直接拿播放页同一条链路的产出。
  static Future<_CleanOne> _cleanOne(String url) async {
    final String raw = await _fetch(url);
    // 【第五十轮】顺序改为 **先绝对化、再判定**：
    //  * 网页端关键字 /ad/、/ads/、/adjump 需要完整路径，相对 URL
    //    （如 ads/pre.ts）在绝对化前永远命不中
    //  * stripAdSegments 的「异域广告段」要统计 host，相对 URL 的
    //    host 全为空，等于整条信号失效
    // 第四十八轮下载侧绝对化后判、播放页绝对化前判，正是两者分叉；
    // 现在两边统一在绝对化文本上判定，且仍共用同一套规则。
    final String abs = _absolutize(raw, Uri.parse(url));
    final AdStripResult stripped = stripAdSegments(abs);
    // 【第五十四轮】与 fetchRawForDownload 完全相同的顺序：
    // 绝对化 → CUE/异域段 → 多维段评分 → 网页端关键字规则。
    final String scored = superStripSegments(stripped.text);
    // 【第五十九轮】加强版去广告：逐分片 Z-score + 位置 + DISC 打分，
    // 动态阈值裁决后重建清单；与 fetchRawForDownload 同顺序同真源。
    final SuperFilterResult boosted = superFilterAdsFromM3U8(scored);
    final String clean = filter(boosted.text, dropAdSegments: false);
    return _CleanOne(
        raw: raw,
        text: clean,
        removed: stripped.removed +
            removedCount(boosted.text) +
            boosted.removed);
  }

  /// 下载侧入口：返回「播放页正在播的那份清单」——同一抓包方式、
  /// 同一过滤规则、master 子清单同样过滤、分片/KEY URL 已绝对化。
  /// 下载侧按它逐行取分片，做到「播放页播哪些分片就下哪些分片」，
  /// 不再出现「在线没广告、下载 MP4 里广告一秒没少」。
  static Future<CleanPlaylist> fetchCleanForDownload(String originalUrl) async {
    final _CleanOne first = await _cleanOne(originalUrl);
    String text = first.text;
    String baseUrl = originalUrl;
    int removed = first.removed;
    String reason = stripAdSegments(first.raw).reason;
    if (text.contains('#EXT-X-STREAM-INF')) {
      final List<String> ls = text.split('\n');
      for (int i = 0; i < ls.length; i++) {
        if (ls[i].trim().startsWith('#EXT-X-STREAM-INF') && i + 1 < ls.length) {
          // _absolutize 已把子清单地址补成绝对 URL
          final String subUrl = ls[i + 1].trim();
          final _CleanOne sub = await _cleanOne(subUrl);
          text = sub.text;
          baseUrl = subUrl;
          removed += sub.removed;
          final String r = stripAdSegments(sub.raw).reason;
          if (r.isNotEmpty) reason = r;
          break;
        }
      }
    }
    final bool isMaster = text.contains('#EXT-X-STREAM-INF');
    return CleanPlaylist(
      text: text,
      baseUrl: baseUrl,
      removed: removed,
      // master 未展开时不给分片列表，交给调用方报错，避免误把子清单
      // 地址当成视频分片下载。
      segments: isMaster ? const <String>[] : CleanPlaylist.segmentsOf(text),
      reason: reason,
    );
  }

  /// 在线播放入口：返回「已经去广告」的可播放地址。
  /// 失败时静默回退原始 URL，绝不让播放页白屏。
  /// 【第六十轮】服务端代理去广告已停用：代理清单常是另一个滑动窗口 /
  /// 不同清晰度，差集会把「窗口外没出现的正片分片」判成广告删掉。
  /// 现在只走本地去广告逻辑（结构化剥离 → 段评分 → 加强版 → 网页端规则）。
  static Future<String> prepare(String originalUrl) async {
    try {
      final _CleanOne first = await _cleanOne(originalUrl);
      String clean = first.text;
      // 主清单：自己抓第一份子清单、同样过滤，再把子清单地址改成本地文件。
      // 否则播放器会去请求未过滤的原始子清单，广告又回来了。
      if (clean.contains('#EXT-X-STREAM-INF')) {
        final List<String> ls = clean.split('\n');
        for (int i = 0; i < ls.length; i++) {
          if (ls[i].trim().startsWith('#EXT-X-STREAM-INF') && i + 1 < ls.length) {
            final String subUrl = ls[i + 1].trim();
            final String subClean = (await _cleanOne(subUrl)).text;
            final File sub = await _write(subClean, 'sub');
            ls[i + 1] = Uri.file(sub.path).toString();
            break;
          }
        }
        clean = ls.join('\n');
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

  /// 【第四十九轮】下载侧一次抓包产出两份清单：
  ///  * [RawPlaylist.text] 原始清单（绝对化、未剥离）→ 下全部分片
  ///  * [RawPlaylist.cleanText] **播放页同款**干净清单 → 下载完成后转译用
  ///
  /// 与播放页 [_cleanOne] **完全相同的顺序**：`_absolutize(原始 raw)` →
  /// `stripAdSegments` → `filter`，且用的是同一次 _fetch 的同一份 raw。
  /// 【第五十轮】两边一起改成绝对化后判定：关键字 /ads/ 与 host 统计
  /// 才真正生效（详见 _cleanOne 注释）。播放页会剥掉的分片，下载侧
  /// 一定也不会写进转译清单。
  /// keepDiscontinuity:true 只保留段边界标记给 HLS demuxer，分片集合与
  /// 播放页完全一致。
  /// [adFree] 只给在线播放用；下载侧传 false —— 【第六十一轮】下载
  /// 不再去除广告：cleanText 与原始清单逐字节相同，一片都不剥离。
  /// 在线播放仍走完整去广告链路（[prepare] / [_cleanOne] 一字未改）。
  static Future<RawPlaylist> fetchRawForDownload(String originalUrl,
      {bool adFree = true}) async {
    Future<RawPlaylist> one(String url) async {
      final String raw = await _fetch(url);
      final String abs = _absolutize(raw, Uri.parse(url));
      String cleanText = abs;
      if (adFree) {
        final AdStripResult stripped = stripAdSegments(abs);
        // 【第五十四轮】不再 keepDiscontinuity:true：播放页的 filter 删掉
        // 全部 DISC 行（网页端去广告语义），在线侧必须逐字节同源；
        // 否则本地化清单带着 DISC，ffmpeg 会把广告段当合法不连续段写进 MP4。
        final String scored = superStripSegments(stripped.text);
        // 【第五十九轮】与播放页 _cleanOne 完全相同的加强版过滤顺序，
        // cleanText 逐字节同源，不制造播放/在线分叉。
        final SuperFilterResult boosted = superFilterAdsFromM3U8(scored);
        cleanText = filter(boosted.text, dropAdSegments: false);
      }
      return RawPlaylist(
        text: abs,
        cleanText: cleanText,
        baseUrl: url,
      );
    }

    RawPlaylist rp = await one(originalUrl);
    if (rp.text.contains('#EXT-X-STREAM-INF')) {
      final List<String> ls = rp.text.split('\n');
      for (int i = 0; i < ls.length; i++) {
        if (ls[i].trim().startsWith('#EXT-X-STREAM-INF') && i + 1 < ls.length) {
          // 与 prepare()/_cleanOne 同样展开第一份子清单
          rp = await one(ls[i + 1].trim());
          break;
        }
      }
    }
    return rp;
  }

  /// 【第四十九轮】下载完成后的本地剥离裁决：只用两份冻结清单做差集，
  /// **不再自己跑一遍 stripAdSegments**（避免与播放页口径分叉）。
  /// 返回的 adUrls 仅用于展示/诊断，不影响下载队列；真正决定成片内容
  /// 的是 [cleanText] 被写进本地化清单 / concat 清单的那一步。
  static AdMarkResult markAdSegments(String rawText, String cleanText) {
    final Set<String> kept = CleanPlaylist.segmentsOf(cleanText).toSet();
    final List<String> ads = <String>[];
    for (final String u in CleanPlaylist.segmentsOf(rawText)) {
      if (!kept.contains(u)) ads.add(u);
    }
    return AdMarkResult(
        cleanText: cleanText, adUrls: ads, removed: ads.length, reason: 'player-aligned');
  }

  /// 【第五十七轮】服务端过滤结果：只拿「服务端删了哪几片」这个判定，
  /// 分片仍由 App 直连 CDN 下载（不经过服务端）。
  static ServerAdResult serverAdSpecs(String rawAbsText, String proxyText) {
    if (!proxyText.contains('#EXTM3U')) {
      return const ServerAdResult(false, <String>{}, '服务端代理未返回有效清单');
    }
    final Set<String> all = _specsOf(rawAbsText, unproxy: false);
    final Set<String> kept = _specsOf(proxyText, unproxy: true);
    if (all.isEmpty || kept.isEmpty) {
      return const ServerAdResult(
          false, <String>{}, '服务端代理清单无分片（可能是主清单）');
    }
    final Set<String> inter = kept.intersection(all);
    // 与原始清单不是同一份（换了清晰度/滑动窗口）→ 绝不拿它当判定。
    if (inter.length * 100 < kept.length * 50) {
      return const ServerAdResult(
          false, <String>{}, '服务端代理清单与本集清单不一致，已放弃');
    }
    final Set<String> ads = all.difference(kept);
    if (ads.isEmpty) {
      return const ServerAdResult(
          true, <String>{}, '服务端过滤未删分片（未配自定义脚本或该源无广告）');
    }
    // 删太多通常是代理只回了一份短窗口清单，不是真去广告。
    if (ads.length * 100 > all.length * 40) {
      return const ServerAdResult(
          false, <String>{}, '服务端删片比例异常，已放弃以防删正片');
    }
    return ServerAdResult(true, ads,
        '服务端过滤：剥离 ${ads.length} 片 / 共 ${all.length} 片');
  }

  /// 提取清单里的分片 spec（URL，BYTERANGE 片为 `URL|#EXT-X-BYTERANGE:...`）。
  /// 口径与 [dropSegmentsBySpec] / 下载队列完全一致。
  /// [unproxy] 为 true 时把代理 URL 里 `url=` 参数 decode 还原成源站 URL。
  static Set<String> _specsOf(String text, {bool unproxy = false}) {
    final List<String> lines = const LineSplitter()
        .convert(text)
        .map((String e) => e.trim())
        .where((String e) => e.isNotEmpty)
        .toList();
    final Set<String> out = <String>{};
    String range = '';
    bool pending = false;
    for (final String l in lines) {
      if (l.startsWith('#EXTINF:')) {
        pending = true;
        range = '';
      } else if (l.startsWith('#EXT-X-BYTERANGE')) {
        range = l;
      } else if (!l.startsWith('#') && pending) {
        final String u = unproxy ? _unproxyUrl(l) : l;
        if (u.isNotEmpty) out.add(range.isEmpty ? u : '$u|$range');
        pending = false;
        range = '';
      }
    }
    return out;
  }

  /// 代理型清单会把分片重写成 `/api/proxy-m3u8?url=<encoded>&source=...`。
  /// 这里把 `url=` 里的原始 CDN 地址还原出来（最多两层），用于和本地
  /// 原始清单做差集；不用于实际下载。
  static String _unproxyUrl(String line) {
    String u = line;
    for (int i = 0; i < 3; i++) {
      final Uri? uri = Uri.tryParse(u);
      if (uri == null) break;
      final String? inner = uri.queryParameters['url'];
      if (inner == null || inner.isEmpty) break;
      u = inner;
    }
    return u;
  }

  /// 【第五十五轮 A 方案】按 spec 口径从清单里剔除 PTS 冲突的广告分片。
  /// 与 `_transcriptFiles` / `_downloadAllSegments` 用完全相同的
  /// 「URL + 本片 BYTERANGE」spec，保证不串片；只删 `#EXTINF` 块，
  /// 其余标签（KEY / MAP / 头信息）原样保留。
  static String dropSegmentsBySpec(String text, Set<String> adSpecs) {
    if (adSpecs.isEmpty) return text;
    final List<String> lines = text.split('\n');
    final List<String> out = <String>[];
    int i = 0;
    while (i < lines.length) {
      final String t = lines[i].trim();
      if (!t.startsWith('#EXTINF:')) {
        out.add(lines[i]);
        i++;
        continue;
      }
      // 收集本片的 EXTINF + 中间标签 + URL 行
      final List<String> block = <String>[lines[i]];
      int j = i + 1;
      String range = '';
      while (j < lines.length) {
        final String u = lines[j].trim();
        if (u.isEmpty || u.startsWith('#')) {
          if (u.startsWith('#EXT-X-BYTERANGE')) range = u;
          block.add(lines[j]);
          j++;
          continue;
        }
        final String spec = range.isEmpty ? u : '$u|$range';
        if (adSpecs.contains(spec)) {
          block.clear(); // 广告片：整块不写入
        } else {
          block.add(lines[j]);
        }
        break;
      }
      out.addAll(block);
      i = j + 1;
    }
    return out.join('\n');
  }

  /// 【第四十八轮 A+B】把已剥离的清单**本地化**：
  /// 分片行 / KEY URI / MAP URI 全部改指向本地已下载的文件，BYTERANGE
  /// 因已按 range 切成独立文件而移除，末尾补 ENDLIST。
  /// 生成的清单由 ffmpeg 的 HLS demuxer 读取 —— 与在线播放器同语义，
  /// 编码参数切换、init 段、解密都由 demuxer 自己处理，不再「拍扁成
  /// URL 数组」导致静默丢段。
  ///
  /// [segFiles] key 是分片 URL（BYTERANGE 片为 `URL|#EXT-X-BYTERANGE:...`），
  /// [uriFiles] key 是清单里的 KEY/MAP URI 原文，两者缺一即报错阻止转译。
  static String localizePlaylist(
    String cleanText,
    Map<String, String> segFiles,
    Map<String, String> uriFiles,
  ) {
    final List<String> out = <String>[];
    String range = '';
    for (final String raw in cleanText.split('\n')) {
      final String l = raw.trimRight();
      final String t = l.trim();
      if (t.isEmpty) {
        out.add(l);
        continue;
      }
      if (t.startsWith('#EXTINF:')) {
        // BYTERANGE 只在 EXTINF 之后、本片 URL 之前有效；
        // 广告剥离可能留下孤立标签，不能让它污染下一片。
        range = '';
        out.add(l);
        continue;
      }
      if (t.startsWith('#EXT-X-BYTERANGE')) {
        range = t; // 分片已按 range 切成独立文件，标签不再需要
        continue;
      }
      if (t.startsWith('#EXT-X-KEY') || t.startsWith('#EXT-X-MAP')) {
        final RegExp re = RegExp(r'URI="([^"]+)"');
        final Match? m = re.firstMatch(l);
        if (m != null) {
          final String? local = uriFiles[m.group(1)!];
          if (local != null) {
            out.add(l.replaceRange(m.start, m.end, 'URI="$local"'));
            continue;
          }
        }
        out.add(l);
        continue;
      }
      if (t.startsWith('#')) {
        // 【第五十轮】本地化后分片是本地文件，原始 MEDIA-SEQUENCE /
        // DISCONTINUITY-SEQUENCE 会让 HLS demuxer 按旧序号推算时间戳；
        // 去掉后按清单行序累加，与「删广告处补 DISC」的处理一致。
        if (t.startsWith('#EXT-X-MEDIA-SEQUENCE') ||
            t.startsWith('#EXT-X-DISCONTINUITY-SEQUENCE')) {
          continue;
        }
        out.add(l);
        continue;
      }
      final String spec = range.isEmpty ? t : '$t|$range';
      final String? f = segFiles[spec];
      if (f == null) {
        throw StateError('本地化清单缺少分片文件：$spec（已阻止转译）');
      }
      out.add(f);
      range = '';
    }
    if (!out.any((String e) => e.trim() == '#EXT-X-ENDLIST')) {
      out.add('#EXT-X-ENDLIST');
    }
    return out.join('\n');
  }
}
