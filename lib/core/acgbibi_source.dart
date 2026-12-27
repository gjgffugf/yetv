import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:encrypt/encrypt.dart' as enc;

import 'models.dart';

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

  /// 【第六十六轮补丁】最近一次搜索/探活的可见诊断，供设置页展示。
  /// 旧版把请求与解析异常全部静默吞掉，用户「开关开着但搜不到」时
  /// 无法判断是网络被拦、接口不存在，还是 HTML 结构对不上。
  static String lastDiagnosis = '尚未测试';
  static void _diag(String s) {
    lastDiagnosis = s;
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

  static Future<String> _get(String url) async {
    _ensureDio();
    final r = await _dio.get<String>(url);
    if (r.statusCode != 200) {
      throw StateError('HTTP ${r.statusCode} · ${Uri.parse(url).host}');
    }
    return r.data ?? '';
  }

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
        // 32hex 是 acgbibi 的作品 id 形态；也兼容 vod_en / vod_id 等别名。
        final id = <String>[
          for (final k in const ['vod_en', 'id', 'vod_id', 'en', 'vid'])
            if (m[k] != null) '${m[k]}'.trim(),
        ].firstWhere((s) => RegExp(r'^[0-9a-f]{32}$').hasMatch(s),
            orElse: () => '');
        if (id.isEmpty) continue;
        out.add(VideoItem(
          key: key,
          source: key,
          id: id,
          title: '${m['vod_name'] ?? m['name'] ?? ''}'.trim(),
          poster: _absPic('${m['vod_pic'] ?? m['pic'] ?? ''}'),
          year: '${m['vod_year'] ?? ''}'.trim(),
        ));
      }
      if (out.isEmpty) {
        _diag('$lastDiagnosis\n→ 返回 ${arr.length} 条，但没有 32hex 作品 id');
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
          r'<a\b[^>]*href="(?:https?://[^"/]+)?(/anime/([0-9a-f]{32})(?:\.html|/)?)"[^>]*>([\s\S]{0,600}?)</a>',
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
        // 宽松 href 32hex 兜底：播放页路径已确认是 /anime/{32hex}/play/...，所以只要
        // 搜索结果里任何 href 含 32hex 就能构造，不必限定前缀。
        final loose = RegExp(
            r'href\s*=\s*["\x27]([^"\x27]*?([0-9a-f]{32})[^"\x27]*?)["\x27]',
            caseSensitive: false);
        for (final m in loose.allMatches(html)) {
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
        _diag('搜索页返回 ${html.length} 字符，未匹配到 /anime/{32hex} 链接。\n'
            '页面链接样例：${hrefs.join("  |  ")}');
      }
      return out;
    } catch (e) {
      _diag('搜索页解析失败：$e');
      return <VideoItem>[];
    }
  }

  /// 剧集：详情页与播放页都试一遍，取 /anime/{id}/play/1/{n}.html。
  static Future<List<String>> episodes(VideoItem v) async {
    final id = v.id.trim();
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) return <String>[];
    for (final u in <String>[
      '$base/anime/$id.html',
      '$base/anime/$id/',
      '$base/anime/$id/play/1/1.html',
    ]) {
      try {
        final html = await _get(u);
        final re = RegExp(
            r'/anime/' + RegExp.escape(id) + r'/play/1/(\d+)\.html',
            caseSensitive: false);
        final set = <int>{};
        for (final m in re.allMatches(html)) {
          final n = int.tryParse(m.group(1) ?? '');
          if (n != null && n > 0 && n < 10000) set.add(n);
        }
        if (set.isEmpty) continue;
        final list = set.toList()..sort();
        return <String>[for (final n in list) marker(id, 1, n)];
      } catch (_) {}
    }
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
    final pm = RegExp(
            r'(?:var|const|let)\s+player_aaaa\s*=\s*(\{[\s\S]*?\})\s*;',
            caseSensitive: false)
        .firstMatch(html);
    if (pm == null) throw StateError('播放页缺少 player_aaaa');
    final dynamic data = jsonDecode(pm.group(1)!);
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
      sb.writeln('首条「${r.first.title}」→ ${eps.length} 集');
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
