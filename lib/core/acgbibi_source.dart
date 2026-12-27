import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:encrypt/encrypt.dart' as enc;

import 'models.dart';
import 'acg_web_session.dart';

/// 【第六十六轮】ACG 精品源（acgbibi / omofun 网页镜像）网页型适配器。
///
/// 它不是 MacCMS 采集接口，播放地址藏在三层里：
///   1. 播放页 /anime/{id}/play/{sid}/{n}.html → var player_aaaa（url 是
///      percent 编码的 32hex 凭据）
///   2. /static/player/mp4.js 把凭据拼进 iframe：
///      https://art.v2player.top:8989/player/?url=<token>&...
///   3. iframe 页里 url: playData('<base64密文>','<ivHex>')，由 common.js
///      用 AES-128-CBC（key=ABABEF777999CCCD 的 UTF8、iv=ivHex 的 Hex）
///      本地解出单文件签名 MP4 直链。
///
/// 没有 m3u8 清单，所以 HLS 去广告 / 分片下载 / 转译整套都用不上，
/// 落到本项目的直链下载分支（Range/206 断点续传天然支持）。
class AcgbibiSource {
  static const String key = 'acgbibi';
  static const String name = 'ACG 精品';
  static const String base = 'https://www.acgbibi.com';
  static const String playerBase = 'https://art.v2player.top:8989/player/';
  static const String imageBase = 'https://as.cfhls.top/';
  /// 【第七十轮】用户实测 200 且兑换成功的播放页作品 id（保底线路）。
  static const String defaultSampleHex = '83c1c20587c0759ed65ac76f';
  static const String defaultSampleUrl =
      'https://www.acgbibi.com/anime/83c1c20587c0759ed65ac76f/play/1/154.html';
  static const String ua =
      'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';
  static const String _aesKey = 'ABABEF777999CCCD';
  static const String _markerPrefix = 'acgbibi://play/';

  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 20),
    receiveTimeout: const Duration(seconds: 30),
    responseType: ResponseType.plain,
    validateStatus: (_) => true,
    headers: <String, dynamic>{
      'User-Agent': ua,
      'Accept': '*/*',
      'Referer': '$base/',
    },
  ));

  /// 【第七十一轮】JS 安全验证会话。
  /// 用户在设置页的可见 WebView 里点过「继续访问」后，webFetch 指向
  /// WebView 内的 fetch(credentials:'include')；所有 search / 索引 /
  /// episodes 请求因此自动走同一验证会话，不再只认写死的仙逆。
  static Future<String> Function(String url)? webFetch;
  static String cookie = '';
  static bool needsVerify = false;

  static bool isVerifyPage(String html) =>
      AcgWebSession.isVerifyPage(html);

  static void setCookie(String v) {
    cookie = v.trim();
    needsVerify = false;
  }

  /// 清空自动索引，让验证通过后的新会话重新建全站「标题→hex」映射。
  static void resetDiscovery() {
    // 已落盘的全站索引是验证会话的产物，不能清；只清映射缓存。
    _enById.clear();
  }

  /// 【第六十六轮补丁】最近一次搜索/探活的可见诊断，供设置页展示。
  /// 旧版把请求与解析异常全部静默吞掉，用户「开关开着但搜不到」时
  /// 无法判断是网络被拦、接口不存在，还是 HTML 结构对不上。
  static String lastDiagnosis = '尚未测试';
  static void _diag(String s) {
    lastDiagnosis = s;
  }

  /// 【手动绑定】网页端点开的播放页/详情页 URL 里必然带 hex 作品 id。
  /// 数字 id → 详情页的伪静态路由各站不同、无法从外部实测，与其继续猜，
  /// 不如让用户粘一条真实 URL，直接从里面取 hex 并复用同一页面抽集数。
  static String boundHex = '';
  static String boundTitle = '';
  /// 【第七十三轮】绑定页的真实剧名，避免绑定仙逆后所有作品都串成 172 集。
  static String boundVodName = '';

  /// 从用户粘贴的 URL 抽 hex；成功返回 hex，并立即抓该页抽一次集数。
  static Future<String> bindFromUrl(String raw) async {
    final s = raw.trim();
    final hex = _hexFromPath(Uri.tryParse(s)?.path ?? s) ??
        RegExp(r'[0-9a-fA-F]{16,40}', caseSensitive: false)
            .firstMatch(s)
            ?.group(0);
    if (hex == null || hex.isEmpty) {
      throw StateError('URL 里没找到作品 id（应含 /anime/ 后的一串字母数字）');
    }
    final r = await _getWithUri(s.startsWith('http') ? s : '$base$s');
    final pageHex = _playerHex(r.body) ?? _hexFromPath(r.realUri.toString()) ?? hex;
    final links = _playLinks(r.body, pageHex);
    boundHex = pageHex;
    boundVodName = _playerName(r.body);
    boundTitle = links.isEmpty ? '' : '（${links.length} 集）';
    return pageHex;
  }

  /// 【第六十九轮】自动「标题 → hex」索引。
  /// 真机诊断：数字 id / 拼音 en 的详情页路由全部 404，但
  /// /anime/{hex}/play/1/1.html 200 且页面自带 172 集链接。
  /// hex 只存在于站内 HTML 链接里，故从首页/分类/搜索页抓锚文本匹配。
  static final Map<String, String> _titleHex = <String, String>{};
  static String lastDiscoverTrace = '';

  static String _normTitle(String s) => s.toLowerCase().replaceAll(
      RegExp(r'''[\s\-_:：·,，.。!！?？\[\]【】()（）/\\]'''), '');

  /// 最长公共子串长度（中文标题相似度），限长避免 O(n²) 膨胀。
  static int _lcs(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    if (a.length > 60) a = a.substring(0, 60);
    if (b.length > 60) b = b.substring(0, 60);
    var prev = List<int>.filled(b.length + 1, 0);
    var best = 0;
    for (int i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0);
      for (int j = 1; j <= b.length; j++) {
        if (a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1)) {
          cur[j] = prev[j - 1] + 1;
          if (cur[j] > best) best = cur[j];
        }
      }
      prev = cur;
    }
    return best;
  }

  static final RegExp _animeHref = RegExp(
      r'''<a[^>]+href\s*=\s*["']([^"']*/anime/([0-9a-fA-F]{16,40})(?:/[^"']*)?)["'][^>]*>([\s\S]{0,160}?)</a>''',
      caseSensitive: false);

  /// 【第七十三轮】player_aaaa.vod_data 里的剧名是 JSON 字符串，
  /// 真机上常以 \u5b8c\u7f8e... 形式出现。旧版直接拿去和中文标题比对，
  /// 归一化后变成 u5b8cu7f8e... 必然匹配失败，把已命中的播放页丢弃。
  static String _jsonUnescape(String raw) {
    if (raw.isEmpty) return '';
    try {
      final v = jsonDecode('"$raw"');
      if (v is String) return v;
    } catch (_) {}
    return raw
        .replaceAllMapped(RegExp(r'\\u([0-9a-fA-F]{4})'),
            (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)))
        .replaceAll('\\/', '/')
        .replaceAll('\\"', '"');
  }

  static String _playerName(String html) => _jsonUnescape(
      RegExp(r'''"vod_name"\s*:\s*"([^"]+)"''', caseSensitive: false)
              .firstMatch(html)
              ?.group(1) ??
          '');

  /// 【第七十三轮】衍生标识：剧场版 / 第N季 / 年番 / 特别篇 / Part N。
  /// 「仙逆剧场版 弑仙之战」与「仙逆」是不同作品，不能因包含关系互相
  /// 命中，否则剧场版会拿到原版的 172 集（用户实测的集数还是原版的 bug）。
  /// 供详情页报错信息复用，避免外部重复实现标识规则。
  static String variantTagOf(String s) => _variantTag(s);

  static String _variantTag(String s) {
    final t = _normTitle(s);
    final tags = <String>{};
    if (RegExp(r'剧场版|剧场|movie|film|电影院').hasMatch(t)) {
      tags.add('movie');
    }
    if (RegExp(r'特别篇|特别编|ova|sp\b|番外').hasMatch(t)) tags.add('sp');
    if (t.contains('年番')) tags.add('yearly');
    const cn = <String, int>{
      '一': 1, '二': 2, '三': 3, '四': 4, '五': 5,
      '六': 6, '七': 7, '八': 8, '九': 9, '十': 10,
    };
    for (final m in RegExp(r'第?([0-9一二三四五六七八九十]+)(季|部|篇)')
        .allMatches(t)) {
      final raw = m.group(1)!;
      final n = int.tryParse(raw) ?? cn[raw];
      if (n != null) tags.add('${m.group(2)}$n');
    }
    for (final m in RegExp(r'part([0-9]+)|season([0-9]+)').allMatches(t)) {
      tags.add('s${m.group(1) ?? m.group(2)}');
    }
    final list = tags.toList()..sort();
    return list.join(',');
  }

  /// 剧名 / 索引标题是否同一部作品：衍生标识必须一致，再看名称包含或
  /// 最长公共子串。用于播放页二次校验，杜绝「剧场版 ↔ 原版」串集数。
  static bool titleMatches(String a, String b) {
    final x = _normTitle(a);
    final y = _normTitle(b);
    if (_variantTag(a) != _variantTag(b)) return false;
    if (x.isEmpty || y.isEmpty) return true;
    return x.contains(y) || y.contains(x) || _lcs(x, y) >= 2;
  }

  /// 【第七十一轮】从任意站内 HTML 抽出「标题线索 → hex」映射。
  /// 强信号：任何含 hex 的 <a> 块，其可见文本里的中文/英文 token 归属该
  /// hex（覆盖式）。弱信号：hex 前后 ±80 字符内**最近**的中文 token，
  /// putIfAbsent 不覆盖强信号。这样密集列表不会把隔壁作品的标题串到
  /// 当前 hex 上。结果可持久化，验证 WebView 销毁后仍然可用。
  static final RegExp _hexIn = RegExp(r'[0-9a-fA-F]{20,40}');
  static final RegExp _titleToken =
      RegExp(r'[\u4e00-\u9fa5]{2,}|[A-Za-z][A-Za-z0-9]{2,}');

  static Map<String, String> indexFromHtml(String html) {
    final body = html.replaceAll('\\/', '/');
    final out = <String, String>{};
    // ① 强信号：含 hex 的 <a> 块（href / data-url / 任意属性都认）
    for (final m in RegExp(r'<a\b[^>]*>[\s\S]{0,200}?</a>',
            caseSensitive: false).allMatches(body)) {
      final tag = m.group(0)!;
      final hm = _hexIn.firstMatch(tag);
      if (hm == null) continue;
      final hex = hm.group(0)!;
      final text =
          tag.replaceAll(RegExp(r'<[^>]*>'), ' ').replaceAll(hex, ' ');
      for (final t in _titleToken.allMatches(text)) {
        final tk = _normTitle(t.group(0) ?? '');
        if (tk.length >= 2 && tk.length <= 30) out[tk] = hex;
      }
    }
    // ② <a href="/anime/{hex}"> 锚文本（整段作为一条线索）
    for (final m in _animeHref.allMatches(body)) {
      final hex = m.group(2)!;
      final tk = _normTitle(
          (m.group(3) ?? '').replaceAll(RegExp(r'<[^>]*>'), ''));
      if (tk.length >= 2 && tk.length <= 30) out[tk] = hex;
    }
    // ③ 弱信号兜底：JS / data-* 里的裸 hex，只取最近的两个中文 token
    final seen = <String>{};
    for (final m in _hexIn.allMatches(body)) {
      final hex = m.group(0)!;
      if (!seen.add(hex)) continue;
      final from = (m.start - 80).clamp(0, body.length);
      final to = (m.end + 80).clamp(0, body.length);
      final raw = body.substring(from, to).replaceAll(RegExp(r'<[^>]*>'), ' ');
      final near = <MapEntry<int, String>>[];
      for (final t in _titleToken.allMatches(raw)) {
        final tk = _normTitle(t.group(0) ?? '');
        if (tk.length < 2 || tk.length > 30 || _hexIn.hasMatch(tk)) continue;
        final dist = (t.start - (m.start - from)).abs();
        near.add(MapEntry<int, String>(dist, tk));
      }
      near.sort((a, b) => a.key.compareTo(b.key));
      for (final e in near.take(2)) {
        out.putIfAbsent(e.value, () => hex);
      }
    }
    return out;
  }

  /// 由 WebView 验证会话批量抓取后灌入，并可由设置页落盘。
  static void loadIndex(Map<String, String> m) => _titleHex.addAll(m);
  static Map<String, String> exportIndex() =>
      Map<String, String>.from(_titleHex);

  /// 【第七十四轮】标题打分（索引 token / 搜索页锚文本共用）。
  /// 衍生标识不一致的条目压到 20 分，避免「剧场版」抢走原版 hex。
  static int _scoreTitle(String tk, String key, String tag) {
    var s = tk == key
        ? 100
        : (tk.contains(key) || key.contains(tk) ? 80 : _lcs(tk, key));
    if (_variantTag(tk) != tag && s > 20) s = 20;
    return s;
  }

  /// 【第七十四轮】搜索页里 `<a href="/anime/{hex}...">锚文本</a>` 全量清单。
  /// 关键修复：indexFromHtml 返回 Map<String,String>，一个标题 token 只能
  /// 存一个 hex——「完美世界」「完美世界剧场版」「完美世界第四季」这些同名
  /// 前缀条目会互相覆盖，导致正片 hex 根本进不了候选池（真机诊断里 6 个
  /// 候选全是衍生作品）。这里按 hex 去重直抽，锚文本完整保留衍生词。
  static final RegExp _animeLinkFull = RegExp(
      r'''<a[^>]*href\s*=\s*["']([^"']*/anime/([0-9a-fA-F]{16,40})(?:/[^"']*)?)["'][^>]*>([\s\S]{0,240}?)</a>''',
      caseSensitive: false);

  /// 【第七十四轮】返回按分数降序的 hex 候选（最多 12 个）。
  /// 候选同时来自落盘索引与搜索页直抽链接；单候选校验失败时 episodes
  /// 会依次试下一个，不再整集放弃。
  static Future<List<String>> discoverHexes(String title) async {
    final key = _normTitle(title);
    if (key.isEmpty) return <String>[];
    final tag = _variantTag(title);
    final enc = Uri.encodeComponent(title);
    // 首页可见分类：日漫/国漫/动画/剧场/特摄/美漫 → type/1~6。
    // 多抓几页能把正片、剧场版、各季的 hex 都收进打分池。
    final pages = <String>[
      '$base/',
      for (int i = 1; i <= 6; i++) '$base/type/$i.html',
      '$base/search/$enc-------------.html',
      '$base/index.php/vod/search.html?wd=$enc',
      '$base/search.html?wd=$enc',
    ];
    final trace = StringBuffer();
    final scores = <String, int>{};
    for (final u in pages) {
      try {
        final r = await _getWithUri(u);
        final idx = indexFromHtml(r.body);
        _titleHex.addAll(idx);
        var hits = 0;
        // 【第七十一轮】打分必须覆盖 _titleHex 全表（含 WebView 落盘的
        // 全站索引），否则验证会话抓到的其他动漫标题只被存下、不被命中。
        for (final e in _titleHex.entries) {
          final tk = e.key;
          hits++;
          final score = _scoreTitle(tk, key, tag);
          if (score >= 2 && score > (scores[e.value] ?? -1)) {
            scores[e.value] = score;
          }
        }
        // 【第七十四轮】同一页面直接用「hex → 完整锚文本」打分，
        // 不受 Map<标题,hex> 覆盖影响。锚文本带「剧场版/第四季」等
        // 衍生词，_scoreTitle 会正确降权，正片条目能进候选池。
        for (final m in _animeLinkFull.allMatches(r.body.replaceAll('\\/', '/'))) {
          final hex = m.group(2)!;
          final anchor = _jsonUnescape(
              (m.group(3) ?? '').replaceAll(RegExp(r'<[^>]*>'), ' ').trim());
          final tk = _normTitle(anchor);
          if (tk.isEmpty) continue;
          final score = _scoreTitle(tk, key, tag);
          if (score >= 2 && score > (scores[hex] ?? -1)) scores[hex] = score;
        }
        trace.writeln('  ${Uri.parse(u).path} → ${r.body.length}字符 / '
            'hex候选/索引${hits}条 / 当前最高'
            '${scores.values.isEmpty ? 0 : scores.values.reduce((a, b) => a > b ? a : b)}分');
      } catch (e) {
        trace.writeln('  ${Uri.parse(u).path} → $e');
      }
    }
    final ranked = scores.keys.toList()
      ..sort((a, b) => (scores[b] ?? 0).compareTo(scores[a] ?? 0));
    final out = ranked.take(12).toList();
    if (out.isNotEmpty) _titleHex[key] = out.first;
    trace.writeln("  衍生标识=${tag.isEmpty ? '无' : tag} / 候选 ${out.length} 个"
        '（打分池 ${ranked.length}）：'
        '${out.map((h) => '${h.substring(0, h.length > 8 ? 8 : h.length)}'
            '(${scores[h]})').join('、')}');
    lastDiscoverTrace = trace.toString();
    return out;
  }

  static Future<String?> discoverHex(String title) async {
    final list = await discoverHexes(title);
    return list.isEmpty ? null : list.first;
  }

  /// 【数字 id → 拼音 en】suggest 同时返回两者；详情页伪静态可能用 en。
  static final Map<String, String> _enById = <String, String>{};
  /// 【剧集候选逐项诊断】probe 会打印，一次就能对准真实详情页路径。
  static String lastEpisodesTrace = '';

  /// HTTP 响应体 + 重定向后的真实 URI（伪静态常把数字 id 重定向到 hex）。
  static Future<_HttpResult> _getWithUri(String url) async {
    // 优先 WebView 验证会话（带 cookie / UA / Referer，绕过混淆 JS）。
    final f = webFetch;
    if (f != null) {
      final body = await f(url);
      if (isVerifyPage(body)) {
        needsVerify = true;
        throw StateError('JS 安全验证未通过，请在设置页点「通过 JS 验证」');
      }
      return _HttpResult(body, Uri.parse(url));
    }
    _ensureDio();
    final r = await _dio.get<String>(url,
        options: cookie.isEmpty
            ? null
            : Options(headers: <String, dynamic>{'Cookie': cookie}));
    if (r.statusCode != 200) {
      throw StateError('HTTP ${r.statusCode} · ${Uri.parse(url).host}');
    }
    final body = r.data ?? '';
    if (isVerifyPage(body)) {
      needsVerify = true;
      throw StateError('JS 安全验证页（请用 WebView 通过验证）');
    }
    return _HttpResult(body, r.realUri);
  }

  static bool _dioReady = false;
  static void _ensureDio() {
    if (_dioReady) return;
    (_dio.httpClientAdapter as IOHttpClientAdapter).onHttpClientCreate =
        (client) {
      client.badCertificateCallback = (_, __, ___) => true;
      return client;
    };
    _dioReady = true;
  }

  /// 选集列表里放的是 marker，不是会过期的签名直链。
  static bool isMarker(String u) => u.startsWith(_markerPrefix);
  static String marker(String id, int sid, int n) =>
      '$_markerPrefix$id/$sid/$n';

  static Future<String> _get(String url) async =>
      (await _getWithUri(url)).body;

  static String _absPic(String raw) {
    String s = raw.trim();
    if (s.isEmpty) return '';
    if (s.startsWith('mac://')) s = s.substring(6);
    if (s.startsWith('//')) return 'https:$s';
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
    return imageBase + s.replaceAll(RegExp(r'^/+'), '');
  }

  /// 搜索：优先站内 suggest JSON，失败再抓 /search/{词}-------------.html。
  /// 每一步都写 lastDiagnosis，不再静默返回空表。
  static Future<List<VideoItem>> search(String q) async {
    final word = q.trim();
    if (word.isEmpty) {
      _diag('关键词为空');
      return <VideoItem>[];
    }
    final List<VideoItem> fromJson = await _searchSuggest(word);
    if (fromJson.isNotEmpty) {
      // 【第七十一轮】每搜一个词就顺手把该搜索页的 hex 索引灌进来，
      // 让「其他动漫」也能拿到自己的播放页，而不是只靠写死的那部。
      unawaited(_indexSearchPage(word));
      _diag('suggest 命中 ${fromJson.length} 条');
      return fromJson;
    }
    // 保留上一步的诊断，不被 HTML 分支覆盖。
    final String suggestDiag = lastDiagnosis;
    final List<VideoItem> fromHtml = await _searchHtml(word);
    if (fromHtml.isNotEmpty) {
      _diag('搜索页 HTML 命中 ${fromHtml.length} 条');
    } else if (suggestDiag.isNotEmpty &&
        suggestDiag != '尚未测试' &&
        !lastDiagnosis.contains(suggestDiag)) {
      _diag('$suggestDiag\n$lastDiagnosis');
    }
    return fromHtml;
  }

  /// 后台扩充全站索引；失败静默（验证页/手动绑定仍可兜底）。
  static Future<void> _indexSearchPage(String q) async {
    try {
      final u = '$base/search/${Uri.encodeComponent(q)}-------------.html';
      final r = await _getWithUri(u);
      final m = indexFromHtml(r.body);
      if (m.isNotEmpty) loadIndex(m);
    } catch (_) {}
  }

  static Future<List<VideoItem>> _searchSuggest(String q) async {
    final u = '$base/index.php/ajax/suggest?mid=1&wd=${Uri.encodeComponent(q)}&limit=30';
    String body;
    try {
      body = await _get(u);
    } catch (e) {
      _diag('suggest 请求失败：$e');
      return <VideoItem>[];
    }
    if (!body.trimLeft().startsWith('{')) {
      _diag('suggest 返回的不是 JSON（${body.length} 字符）：'
          '${body.substring(0, body.length > 300 ? 300 : body.length)}');
      return <VideoItem>[];
    }
    // 把结构片段直接打进诊断：点一次测试就能看到 id 字段长什么样，
    // 不必再 F12 抓包。
    _diag('suggest 响应片段：'
        '${body.substring(0, body.length > 500 ? 500 : body.length)}');
    try {
      final dynamic j = jsonDecode(body);
      if (j is! Map) return <VideoItem>[];
      final dynamic arr = j['list'] ?? j['data'] ?? j['results'];
      if (arr is! List) {
        _diag('suggest JSON 无 list/data/results 数组');
        return <VideoItem>[];
      }
      final out = <VideoItem>[];
      for (final e in arr) {
        if (e is! Map) continue;
        final m = Map<String, dynamic>.from(e);
        // 【实测修正】acgbibi 的 suggest 返回数字 id（18539 / 14912…）
        // 与拼音 en（xianniyiji…），而不是播放页用的 hex 作品 id。
        // hex 作品 id 只存在于详情页/播放页路径里，由 episodes() 二次抽取。
        final id = <String>[
          for (final k in const ['id', 'vod_id', 'vid'])
            if (m[k] != null) '${m[k]}'.trim(),
        ].firstWhere((s) => s.isNotEmpty, orElse: () => '');
        final en = '${m['en'] ?? m['vod_en'] ?? ''}'.trim();
        final linkId = id.isNotEmpty ? id : en;
        if (linkId.isEmpty || !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(linkId)) {
          continue;
        }
        if (en.isNotEmpty) _enById[linkId] = en;
        out.add(VideoItem(
          key: key,
          source: key,
          id: linkId,
          title: '${m['name'] ?? m['vod_name'] ?? ''}'.trim(),
          poster: _absPic('${m['pic'] ?? m['vod_pic'] ?? ''}'),
          year: '${m['vod_year'] ?? ''}'.trim(),
        ));
      }
      if (out.isEmpty) {
        _diag('$lastDiagnosis\n→ 返回 ${arr.length} 条，但没有可用的 id/en');
      } else {
        _diag('suggest 命中 ${out.length} 条（数字 id / 拼音 en）');
      }
      return out;
    } catch (e) {
      _diag('suggest 解析失败：$e');
      return <VideoItem>[];
    }
  }

  static Future<List<VideoItem>> _searchHtml(String q) async {
    final u = '$base/search/${Uri.encodeComponent(q)}-------------.html';
    String html;
    try {
      html = await _get(u);
    } catch (e) {
      _diag('搜索页请求失败：$e（URL $u）');
      return <VideoItem>[];
    }
    try {
      // 详情页可能是 /anime/{id}.html 或 /anime/{id}/，不把后缀写死。
      final re = RegExp(
          r'<a\b[^>]*href="(?:https?://[^"/]+)?(/anime/([0-9a-f]{16,40})(?:\.html|/)?)"[^>]*>([\s\S]{0,600}?)</a>',
          caseSensitive: false);
      final seen = <String>{};
      final out = <VideoItem>[];
      for (final m in re.allMatches(html)) {
        final id = m.group(2)!;
        if (!seen.add(id)) continue;
        final chunk = m.group(3) ?? '';
        String title = RegExp(r'title="([^"]+)"', caseSensitive: false)
                .firstMatch(m.group(0) ?? '')?.group(1) ??
            RegExp(r'alt="([^"]+)"', caseSensitive: false)
                .firstMatch(chunk)?.group(1) ??
            '';
        if (title.isEmpty) {
          title = chunk
              .replaceAll(RegExp(r'<[^>]*>'), ' ')
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();
        }
        final pic = RegExp(
                r'(?:data-original|data-src|src)="([^"]+\.(?:jpg|jpeg|png|webp)[^"]*)"',
                caseSensitive: false)
            .firstMatch(chunk)
            ?.group(1) ??
            '';
        out.add(VideoItem(
          key: key,
          source: key,
          id: id,
          title: title.isEmpty ? 'ACG 动漫 $id' : title,
          poster: _absPic(pic),
        ));
      }
      if (out.isEmpty) {
        // 宽松 href hex id 兜底：播放页路径已确认是 /anime/{hex id}/play/...，所以只要
        // 搜索结果里任何 href 含 hex 作品 id 就能构造，不必限定前缀。
        final loose = RegExp(
            r'href\s*=\s*["\x27]([^"\x27]*?([0-9a-f]{16,40})[^"\x27]*?)["\x27]',
            caseSensitive: false);
        for (final m in loose.allMatches(html)) {
          final href = m.group(1) ?? '';
          // 海报文件名也可能是 32 位 hex（…/296502356e3ac1d445acec40511f8213.webp），
          // 只认出现在 /anime/ 或 /play/ 路径里的，否则会造出假剧集。
          if (!href.contains('/anime/') && !href.contains('/play/')) continue;
          final id = m.group(2)!;
          if (!seen.add(id)) continue;
          final end = m.end + 800 > html.length ? html.length : m.end + 800;
          final tail = html.substring(m.end, end);
          final title = RegExp(r'(?:title|alt)="([^"]+)"',
                  caseSensitive: false)
              .firstMatch(tail)
              ?.group(1) ??
              '';
          final pic = RegExp(
                  r'(?:data-original|data-src|src)="([^"]+\.(?:jpg|jpeg|png|webp)[^"]*)"',
                  caseSensitive: false)
              .firstMatch(tail)
              ?.group(1) ??
              '';
          out.add(VideoItem(
            key: key,
            source: key,
            id: id,
            title: title.isEmpty ? 'ACG 动漫' : title,
            poster: _absPic(pic),
          ));
        }
      }
      if (out.isEmpty) {
        // 把页面里真实的链接形态打出来，一次就能对准正则。
        final hrefs = RegExp(r'href\s*=\s*["\x27]([^"\x27]+)["\x27]',
                caseSensitive: false)
            .allMatches(html)
            .map((m) => m.group(1) ?? '')
            .where((h) => h.contains('/') && !h.startsWith('#'))
            .take(12)
            .toList();
        _diag('搜索页返回 ${html.length} 字符，未匹配到 /anime/{hex id} 链接。\n'
            '页面链接样例：${hrefs.join("  |  ")}');
      }
      return out;
    } catch (e) {
      _diag('搜索页解析失败：$e');
      return <VideoItem>[];
    }
  }

  /// 剧集：suggest 给的是数字 id / 拼音 en，先请求详情页，再从 HTML 里
  /// 抽出真实的 /anime/{hex id}/play/{sid}/{n}.html 构造 marker。
  /// 【实测修正】旧版要求 v.id 本身是 32 位 hex（实测是 24 位），导致 suggest 结果全部被丢弃。
  static Future<List<String>> episodes(VideoItem v) async {
    final id = v.id.trim();
    if (id.isEmpty || !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
      return <String>[];
    }
    final en = _enById[id] ?? '';
    final trace = StringBuffer();
    // 手动绑定优先：直接用用户确认过的播放页，绕开数字 id → 伪静态路由。
    // 【第七十三轮】绑定页剧名与目标标题（含剧场版/季标识）不一致时跳过，
    // 避免绑定仙逆后所有作品都被塞成原版 172 集。
    final boundOk = boundHex.isNotEmpty &&
        (boundVodName.isEmpty || titleMatches(boundVodName, v.title));
    if (boundHex.isNotEmpty && !boundOk) {
      trace.writeln('  手动绑定跳过：绑定剧名=$boundVodName '
          '(${_variantTag(boundVodName)}) ≠ ${v.title} (${_variantTag(v.title)})');
    }
    if (boundOk) {
      try {
        final r = await _getWithUri('$base/anime/$boundHex/play/1/1.html');
        final links = _playLinks(r.body, boundHex);
        if (links.isNotEmpty) {
          final byHex = <String, Map<int, int>>{};
          for (final l in links) {
            final rec = byHex.putIfAbsent(l.hex, () => <int, int>{});
            if (!rec.containsKey(l.n) || l.sid == 1) rec[l.n] = l.sid;
          }
          final rec = byHex[boundHex] ?? byHex.values.first;
          final ns = rec.keys.toList()..sort();
          lastEpisodesTrace = '  手动绑定 hex=$boundHex → ${r.body.length}字符 / '
              '${links.length}条链接';
          return <String>[for (final n in ns) marker(boundHex, rec[n] ?? 1, n)];
        }
        lastEpisodesTrace = '  手动绑定 hex=$boundHex → ${r.body.length}字符 / 0条链接';
      } catch (e) {
        lastEpisodesTrace = '  手动绑定 hex=$boundHex → $e';
      }
    }
    final hexDirect = RegExp(r'^[0-9a-fA-F]{16,40}$').hasMatch(id) ? id : '';
    // 【实测修正】suggest 给的是数字 id（18531）或拼音 en，
    // 旧版拿它拼 /anime/{id}.html 全部落空 → 详情页 0 集。
    // 站点是 MacCMS 伪静态，标准 play/detail 路由通常重定向到
    // /anime/{hex}/play/...，Dio 的 realUri 会带回 hex。
    final candidates = <String>[
      if (hexDirect.isNotEmpty) '$base/anime/$hexDirect/play/1/1.html',
      '$base/index.php/vod/play/id/$id/sid/1/nid/1.html',
      '$base/index.php/vod/detail/id/$id.html',
      '$base/anime/$id.html',
      '$base/anime/$id/',
      if (en.isNotEmpty) ...<String>[
        '$base/index.php/vod/play/id/$en/sid/1/nid/1.html',
        '$base/anime/$en.html',
        '$base/anime/$en/',
      ],
    ];
    var failed = 0;
    String lastFail = '';
    for (final u in candidates) {
      try {
        final r = await _getWithUri(u);
        final html = r.body;
        final uriHex = _hexFromPath(r.realUri.toString());
        final pageHex = _playerHex(html) ?? uriHex ??
            (hexDirect.isNotEmpty ? hexDirect : null);
        final links = _playLinks(html, pageHex);
        trace.writeln('  ${Uri.parse(u).path} → ${html.length}字符 / '
            'real=${r.realUri.path} / 链接${links.length}条 / hex=${pageHex ?? '-'}');
        if (links.isEmpty) continue;
        final byHex = <String, Map<int, int>>{};
        for (final l in links) {
          final rec = byHex.putIfAbsent(l.hex, () => <int, int>{});
          if (!rec.containsKey(l.n) || l.sid == 1) rec[l.n] = l.sid;
        }
        String? bestHex = (pageHex != null && byHex.containsKey(pageHex))
            ? pageHex
            : null;
        if (bestHex == null) {
          var bestCount = 0;
          for (final e in byHex.entries) {
            if (e.value.length > bestCount) {
              bestCount = e.value.length;
              bestHex = e.key;
            }
          }
        }
        if (bestHex == null) continue;
        final rec = byHex[bestHex]!;
        final ns = rec.keys.toList()..sort();
        lastEpisodesTrace = trace.toString();
        return <String>[for (final n in ns) marker(bestHex, rec[n] ?? 1, n)];
      } catch (e) {
        failed++;
        lastFail = e.toString();
      }
    }
    if (failed > 0) {
      trace.writeln('  伪静态候选 $failed 个不可用（末次：$lastFail），不再逐条刷屏');
    }
    // 【第六十九轮】伪静态路由全 404 时，用站内 HTML 的「标题 → hex」索引
    // 拿到已验证可打开的播放页，再从该页自身抽集数（播放页自带 172 集）。
    final title = v.title.isNotEmpty ? v.title : id;
    final hexes = await discoverHexes(title);
    trace.writeln('自动索引：\n$lastDiscoverTrace');
    // 【第七十三轮】逐个候选请求播放页并做「剧名 + 衍生标识」二次校验；
    // 单个候选校验失败不再整集放弃，剧场版不会退回原版线路。
    // 【第七十四轮】C 档兜底：目标标题无衍生标识、候选全带衍生标识
    //（完美世界 → 剧场版/第一季…）时，取「主体同名且集数最多」的
    // 那个作为正片，避免剧场版 10 集或某季 59 集冒充整部。
    final tTag = _variantTag(title);
    final tk = _normTitle(title);
    String? fallbackHex;
    List<int>? fallbackNs;
    Map<int, int>? fallbackRec;
    for (final hex in hexes) {
      try {
        final r = await _getWithUri('$base/anime/$hex/play/1/1.html');
        final pn = _playerName(r.body);
        final matched = pn.isEmpty || title.isEmpty || titleMatches(pn, title);
        final links = _playLinks(r.body, _playerHex(r.body) ?? hex);
        final byHex = <String, Map<int, int>>{};
        for (final l in links) {
          final rec = byHex.putIfAbsent(l.hex, () => <int, int>{});
          if (!rec.containsKey(l.n) || l.sid == 1) rec[l.n] = l.sid;
        }
        final rec = byHex[hex] ??
            (byHex.values.isEmpty ? <int, int>{} : byHex.values.first);
        final ns = rec.keys.toList()..sort();
        final pnTag = _variantTag(pn);
        trace.writeln('  索引 hex=$hex → ${r.body.length}字符 / '
            '${links.length}条链接 / ${ns.length}集 / 剧名=$pn / '
            "标识=${pnTag.isEmpty ? '无' : pnTag}"
            "（期望${tTag.isEmpty ? '无' : tTag}） / 匹配=$matched");
        if (matched && ns.isNotEmpty) {
          lastEpisodesTrace = trace.toString();
          return <String>[for (final n in ns) marker(hex, rec[n] ?? 1, n)];
        }
        // C 档：仅目标无标识、候选带标识、主体同名时收集，
        // 最后取集数最多者。带标识的目标（剧场版/第N季）不走这里。
        final pnk = _normTitle(pn);
        if (tTag.isEmpty && pnTag.isNotEmpty && tk.isNotEmpty &&
            (pnk.contains(tk) || tk.contains(pnk)) && ns.isNotEmpty) {
          if (fallbackNs == null || ns.length > fallbackNs.length) {
            fallbackNs = ns;
            fallbackHex = hex;
            fallbackRec = rec;
          }
        }
      } catch (e) {
        trace.writeln('  索引 hex=$hex → $e');
      }
    }
    if (fallbackHex != null && fallbackNs != null) {
      final rec = fallbackRec ?? <int, int>{};
      trace.writeln('  C 档兜底：取主体同名且集数最多的 '
          '${fallbackHex.substring(0, 8)} → ${fallbackNs.length}集');
      lastEpisodesTrace = trace.toString();
      return <String>[
        for (final n in fallbackNs) marker(fallbackHex, rec[n] ?? 1, n)
      ];
    }
    // 【第七十轮】用户已实测 200 的播放页作为保底线路。
    // 【第七十三轮】只在标题与「仙逆」等价且无衍生标识时启用：
    // 剧场版 / 第N季不能再借这条拿到原版的 172 集。
    final vk = _normTitle(v.title);
    final vTag = _variantTag(v.title);
    if (vTag == _variantTag('仙逆') &&
        (vk.contains('仙逆') || '仙逆'.contains(vk))) {
      final h = defaultSampleHex;
      try {
        final r = await _getWithUri('$base/anime/$h/play/1/1.html');
        final links = _playLinks(r.body, _playerHex(r.body) ?? h);
        trace.writeln('  已验证线路 hex=$h → ${r.body.length}字符 / '
            '${links.length}条链接');
        if (links.isNotEmpty) {
          final byHex = <String, Map<int, int>>{};
          for (final l in links) {
            final rec = byHex.putIfAbsent(l.hex, () => <int, int>{});
            if (!rec.containsKey(l.n) || l.sid == 1) rec[l.n] = l.sid;
          }
          final rec = byHex[h] ?? byHex.values.first;
          final ns = rec.keys.toList()..sort();
          lastEpisodesTrace = trace.toString();
          return <String>[for (final n in ns) marker(h, rec[n] ?? 1, n)];
        }
      } catch (e) {
        trace.writeln('  已验证线路 → $e');
      }
    }
    trace.writeln('  仍未匹配：可在设置页「手动绑定播放页」粘贴网页端精品线路 URL');
    lastEpisodesTrace = trace.toString();
    return <String>[];
  }

  /// marker → 真实 MP4 直链。绝不缓存结果，每次播放/下载前重新兑换。
  static Future<String> resolve(String u) async {
    if (!isMarker(u)) return u;
    final parts = u.substring(_markerPrefix.length).split('/');
    if (parts.length < 3) throw StateError('精品线路地址格式错误');
    final id = parts[0];
    final sid = int.tryParse(parts[1]) ?? 1;
    final nid = int.tryParse(parts[2]) ?? 1;

    final html = await _get('$base/anime/$id/play/$sid/$nid.html');
    // 【实测修正】旧正则要求 var/const/let + 非贪婪到第一个 }，
    // 遇到 window.player_aaaa / 嵌套 vod_data 会直接落空。
    final pm = RegExp(r'player_aaaa\s*=\s*', caseSensitive: false)
        .firstMatch(html);
    if (pm == null) throw StateError('播放页缺少 player_aaaa');
    final open = html.indexOf('{', pm.end);
    if (open < 0) throw StateError('播放页 player_aaaa 无对象体');
    final dynamic data = jsonDecode(_balancedJson(html, open));
    if (data is! Map) throw StateError('player_aaaa 解析失败');
    final m = Map<String, dynamic>.from(data);
    String token;
    try {
      token = Uri.decodeComponent('${m['url'] ?? ''}');
    } catch (_) {
      token = '${m['url'] ?? ''}';
    }
    if (token.isEmpty) throw StateError('播放页凭据为空');

    final vod = m['vod_data'] is Map
        ? Map<String, dynamic>.from(m['vod_data'] as Map)
        : <String, dynamic>{};
    final pic = _absPic('${vod['vod_pic'] ?? ''}');
    final dm = RegExp(r'''dmid["':=\s]+(\d+)''').firstMatch(html);
    final values = <String, String>{
      'url': token,
      'dmid': dm?.group(1) ?? '',
      'next': '',
      'name': '${vod['vod_name'] ?? ''}',
      'sid': '$sid',
      'nid': '$nid',
      // _absPic 已给绝对地址，与 mp4.js「http 开头时 ph 留空」一致
      'ph': '',
      'h': base,
      'pic': pic,
    };
    final qs = <String>[
      for (final e in values.entries)
        '${e.key}=${Uri.encodeComponent(e.value)}'
    ].join('&');
    final iframe = await _get('$playerBase?$qs');

    final cm = RegExp(
            r"""playData\(\s*['"]([^'"]+)['"]\s*,\s*['"]([^'"]+)['"]\s*\)""",
            caseSensitive: false)
        .firstMatch(iframe);
    if (cm == null) throw StateError('播放器页缺少 playData 密文');
    final mp4 = _decrypt(cm.group(1)!, cm.group(2)!);
    if (!mp4.startsWith('http')) throw StateError('精品线路地址解析失败');
    return mp4.replaceAll('%3D%3D', '==');
  }

  /// 从 open 处的 `{` 起做括号配平，跳过字符串内的 `{`/`}`。
  /// player_aaaa 含嵌套 vod_data，非贪婪正则必然截断。
  static String _balancedJson(String s, int open) {
    var depth = 0;
    var inStr = false;
    var esc = false;
    for (int i = open; i < s.length; i++) {
      final ch = s[i];
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (ch == '\\') {
          esc = true;
        } else if (ch == '"') {
          inStr = false;
        }
        continue;
      }
      if (ch == '"') {
        inStr = true;
      } else if (ch == '{') {
        depth++;
      } else if (ch == '}') {
        depth--;
        if (depth == 0) return s.substring(open, i + 1);
      }
    }
    throw StateError('player_aaaa JSON 未闭合');
  }

  /// 【第六十六轮补丁】设置页一键探活：把「请求 → 解析 → 兑换」每一步
  /// 的结果摊开，用户截图贴回即可定位是网络被拦、接口不存在，还是
  /// HTML 结构对不上，不用再猜。
  static Future<String> probe() async {
    final sb = StringBuffer();
    for (final u in <String>[
      '$base/',
      '$base/index.php/ajax/suggest?mid=1&wd=%E4%BB%99%E9%80%86&limit=30',
      '$base/search/%E4%BB%99%E9%80%86-------------.html',
      '$base/anime/83c1c20587c0759ed65ac76f/play/1/154.html',
      '${playerBase}?url=bb1bf47922aa5fd7310208abde0560af',
    ]) {
      final uri = Uri.parse(u);
      try {
        final body = await _get(u);
        sb.writeln('✓ ${uri.host}${uri.path} → 200 / ${body.length} 字符');
      } catch (e) {
        sb.writeln('✗ ${uri.host}${uri.path} → $e');
      }
    }
    final r = await search('仙逆');
    sb.writeln('搜索「仙逆」→ ${r.length} 条');
    if (r.isEmpty) {
      sb.writeln('诊断：$lastDiagnosis');
    } else {
      final eps = await episodes(r.first);
      sb.writeln('首条「${r.first.title}」(id=${r.first.id}) → ${eps.length} 集');
      if (eps.isEmpty && lastEpisodesTrace.isNotEmpty) {
        sb.writeln('剧集候选：\n$lastEpisodesTrace');
      }
      if (eps.isNotEmpty) {
        try {
          final mp4 = await resolve(eps.first);
          sb.writeln('✓ 兑换成功 → ${mp4.substring(0, mp4.length > 70 ? 70 : mp4.length)}…');
        } catch (e) {
          sb.writeln('✗ 兑换失败：$e');
        }
      }
    }
    // 无论搜索是否命中，都用已知播放页验证一次「播放页 → iframe → AES 兑换」
    // 全链路，真机上 AES / 参数问题能一次暴露，不用等搜到片。
    try {
      final mp4 = await resolve(marker('83c1c20587c0759ed65ac76f', 1, 154));
      sb.writeln('✓ 已知片兑换成功 → '
          '${mp4.substring(0, mp4.length > 70 ? 70 : mp4.length)}…');
    } catch (e) {
      sb.writeln('✗ 已知片兑换失败：$e');
      try {
        final h = await _get(
            '$base/anime/83c1c20587c0759ed65ac76f/play/1/154.html');
        final i = h.toLowerCase().indexOf('player_aaaa');
        final start = i < 0 ? 0 : i;
        final end = start + 220 > h.length ? h.length : start + 220;
        sb.writeln('  播放页 player_aaaa 位置=$i 片段：${h.substring(start, end)}');
      } catch (_) {}
    }
    // 【第七十二轮】把验证会话产物直接写进一键测试诊断，
    // 「其他动漫搜不出」时一眼看出是没通过验证、cookie 失效还是索引没覆盖。
    final keys = exportIndex().keys.toList();
    sb.writeln('会话状态：索引 ${keys.length} 条 / '
        'cookie ${cookie.isEmpty ? '无' : '有'} / '
        'needsVerify=$needsVerify / '
        'webFetch=${webFetch == null ? '否' : '是'}');
    if (keys.isNotEmpty) {
      sb.writeln('索引样例：${keys.take(20).join('、')}');
    } else {
      sb.writeln('索引为空：请到「通过 JS 验证」点继续访问并抓取全站索引');
    }
    _diag(sb.toString().trim());
    return lastDiagnosis;
  }

  /// 与 common.js 的 playData 等价：AES-128-CBC / PKCS7 /
  /// key = Utf8('ABABEF777999CCCD') / iv = Hex(第二参数) 的 16 字节。
  /// encrypt 5.x 的 IV 没有 fromHex，只有 fromLength/fromUtf8/fromBase64
  /// 与 IV(Uint8List)，故自己把 32 位 hex 解成字节。
  static Uint8List _hexBytes(String hex) {
    final out = Uint8List(hex.length ~/ 2);
    for (int i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  /// 从路径里抽 /anime/{hex} 或纯 hex 段。
  static String? _hexFromPath(String path) => RegExp(
          r'(?:/anime/|^)([0-9a-fA-F]{16,40})(?:/|$)',
          caseSensitive: false)
      .firstMatch(path)
      ?.group(1);

  /// player_aaaa 里的 "id":"<hex>"（播放页一定带）。
  static String? _playerHex(String html) => RegExp(
          r'''"id"\s*:\s*"([0-9a-fA-F]{16,40})"''',
          caseSensitive: false)
      .firstMatch(html)
      ?.group(1);

  /// 抽剧集链接：兼容完整 /anime/{hex}/play/{sid}/{n}.html、
  /// JS 反转义后的形态、以及详情页里的相对 play/{sid}/{n}.html。
  static List<_PlayLink> _playLinks(String html, String? fallbackHex) {
    final s = html.replaceAll('\\/', '/');
    final links = <_PlayLink>[];
    final full = RegExp(
        r'/anime/([0-9a-fA-F]{16,40})/play/(\d+)/(\d+)\.html',
        caseSensitive: false);
    for (final m in full.allMatches(s)) {
      final n = int.tryParse(m.group(3) ?? '');
      if (n == null || n <= 0 || n >= 10000) continue;
      links.add(_PlayLink(m.group(1)!,
          int.tryParse(m.group(2) ?? '') ?? 1, n));
    }
    if (links.isEmpty && fallbackHex != null && fallbackHex.isNotEmpty) {
      final rel = RegExp(
          r'''(?:href|data-url|data-href)\s*=\s*["']?(?:anime/)?play/(\d+)/(\d+)\.html''',
          caseSensitive: false);
      for (final m in rel.allMatches(s)) {
        final n = int.tryParse(m.group(2) ?? '');
        if (n == null || n <= 0 || n >= 10000) continue;
        links.add(_PlayLink(fallbackHex, int.tryParse(m.group(1) ?? '') ?? 1, n));
      }
    }
    return links;
  }

  static String _decrypt(String cipherB64, String ivHex) {
    if (!RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(ivHex)) {
      throw StateError('播放器页 iv 格式错误');
    }
    final k = enc.Key.fromUtf8(_aesKey);
    final iv = enc.IV(_hexBytes(ivHex));
    final e = enc.Encrypter(enc.AES(k, mode: enc.AESMode.cbc, padding: 'PKCS7'));
    return e.decrypt64(cipherB64, iv: iv);
  }
}

class _HttpResult {
  final String body;
  final Uri realUri;
  const _HttpResult(this.body, this.realUri);
}

class _PlayLink {
  final String hex;
  final int sid;
  final int n;
  const _PlayLink(this.hex, this.sid, this.n);
}
