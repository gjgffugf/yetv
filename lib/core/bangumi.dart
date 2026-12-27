import 'dart:convert';

import 'package:dio/dio.dart';

import 'prefs.dart';

/// 【第七十六轮】Bangumi 封面源，与豆瓣 / 采集源海报混合使用。
///
/// 站点首页友情链接里就挂着「Bangumi动漫」；ACG 精品源的海报经常解析
/// 不出来（搜索页卡片抽不到 img），豆瓣图床又常有防盗链，所以用
/// api.bgm.tv 的条目封面补位：命中就用 Bangumi，没命中保留原海报。
/// 结果按标题落盘缓存，同一部片不重复请求。
class BangumiSource {
  static const String apiBase = 'https://api.bgm.tv';
  /// Bangumi API 要求自定义 User-Agent，默认 UA 会被 403 拦掉。
  static const String ua =
      'YETVPlus/1.0 (Android; Flutter; +https://bgm.tv)';

  static final Map<String, String> _mem = <String, String>{};
  static Map<String, String> _disk = <String, String>{};
  static bool _loaded = false;
  /// 最近一次查询的可见诊断，供设置页/自检使用。
  static String lastDiag = '尚未查询';

  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 10),
    responseType: ResponseType.plain,
    validateStatus: (_) => true,
    headers: <String, dynamic>{
      'User-Agent': ua,
      'Accept': 'application/json',
    },
  ));

  static String _norm(String s) => s.toLowerCase().replaceAll(
      RegExp(r'''[\s\-_:：·,，.。!！?？\[\]【】()（）/\\]'''), '');

  static Future<void> _ensureLoaded(Prefs prefs) async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = await prefs.bangumiPosterMap;
      if (raw.isNotEmpty) {
        final m = jsonDecode(raw);
        if (m is Map) {
          _disk = m.map((k, v) => MapEntry<String, String>('$k', '$v'));
          _mem.addAll(_disk);
        }
      }
    } catch (_) {}
  }

  static Future<void> _save(Prefs prefs, String key, String url) async {
    _disk[key] = url;
    try {
      await prefs.setBangumiPosterMap(jsonEncode(_disk));
    } catch (_) {}
  }

  /// 最长公共子串，仅用于候选打分，不做「取最像的」猜测式绑定。
  static int _lcs(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    if (a.length > 60) a = a.substring(0, 60);
    if (b.length > 60) b = b.substring(0, 60);
    var prev = List<int>.filled(b.length + 1, 0);
    var best = 0;
    for (int i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0);
      for (int j = 1; j <= b.length; j++) {
        if (a[i - 1] == b[j - 1]) {
          cur[j] = prev[j - 1] + 1;
          if (cur[j] > best) best = cur[j];
        }
      }
      prev = cur;
    }
    return best;
  }

  static String _pickImage(dynamic images) {
    if (images is! Map) return '';
    for (final k in const ['large', 'common', 'medium', 'small', 'grid']) {
      final v = images[k];
      if (v is String && v.startsWith('http')) return v;
    }
    return '';
  }

  /// 按标题查 Bangumi 动画条目封面；找不到返回 ''。
  static Future<String> posterFor(String title, Prefs prefs) async {
    final key = _norm(title);
    if (key.isEmpty) return '';
    await _ensureLoaded(prefs);
    final cached = _mem[key];
    if (cached != null) {
      lastDiag = 'Bangumi 封面缓存命中：$title';
      return cached;
    }
    final url = '$apiBase/search/subject/${Uri.encodeComponent(title.trim())}'
        '?type=2&responseGroup=small&max_results=10';
    try {
      final r = await _dio.get<String>(url);
      if (r.statusCode != 200) {
        lastDiag = 'Bangumi HTTP ${r.statusCode}：$title';
        await _save(prefs, key, '');
        return '';
      }
      final dynamic j = jsonDecode(r.data ?? '');
      if (j is! Map) {
        lastDiag = 'Bangumi 返回非 JSON：$title';
        return '';
      }
      final arr = j['list'] ?? j['data'];
      if (arr is! List) {
        lastDiag = 'Bangumi 无 list：$title';
        await _save(prefs, key, '');
        return '';
      }
      String? best;
      var bestScore = 0;
      for (final e in arr) {
        if (e is! Map) continue;
        final cn = _norm('${e['name_cn'] ?? ''}');
        final jp = _norm('${e['name'] ?? ''}');
        var score = 0;
        if (cn == key || jp == key) {
          score = 100;
        } else if (cn.isNotEmpty &&
            (cn.contains(key) || key.contains(cn))) {
          score = 80;
        } else if (jp.isNotEmpty &&
            (jp.contains(key) || key.contains(jp))) {
          score = 70;
        } else {
          score = _lcs(cn, key) > _lcs(jp, key) ? _lcs(cn, key) : _lcs(jp, key);
        }
        final pic = _pickImage(e['images']);
        if (pic.isEmpty || score < 2 || score <= bestScore) continue;
        bestScore = score;
        best = pic;
      }
      lastDiag = best == null
          ? 'Bangumi 无匹配条目：$title（${arr.length} 条）'
          : 'Bangumi 命中：$title（${bestScore}分）';
      final out = best ?? '';
      await _save(prefs, key, out);
      return out;
    } catch (e) {
      lastDiag = 'Bangumi 请求失败：$title / $e';
      return '';
    }
  }

  /// 【混合海报】Bangumi 命中就用 Bangumi 封面，否则保留豆瓣 / 采集源原图。
  /// 只补「原图为空」或「明确指定 preferBangumi」的条目，避免全量请求。
  static Future<String> hybrid(String title, String original, Prefs prefs,
      {bool preferBangumi = false}) async {
    if (title.trim().isEmpty) return original;
    if (!preferBangumi && original.trim().isNotEmpty) return original;
    final b = await posterFor(title, prefs);
    return b.isNotEmpty ? b : original;
  }

  static int get cacheCount => _disk.length;
  static Map<String, String> exportCache() =>
      Map<String, String>.from(_disk);
}
