import 'dart:convert';

import 'package:dio/dio.dart';

import 'bangumi.dart';
import 'models.dart';
import 'prefs.dart';

/// 【第八十六轮】动漫分类数据由 Bangumi 提供；【第八十九轮】修复获取不到数据。
///
/// 链路：Bangumi `/calendar` 拿本季番剧（标题/评分/放送日/封面），
/// 转成首页用的 DoubanItem；用户点卡片后由 DetailPage 拿 title 调
/// Api.searchGrouped() 去请求真正的视频数据源（采集源 + ACG 精品精确
/// 绑定），所以 Bangumi 只负责「发现」，不负责「播放」。
///
/// 【第八十九轮真实原因】旧版只打 `https://api.bgm.tv/calendar` 一个端点，
/// 失败就返回空数组，且缓存只在内存里（进程一杀就没了），于是国内网络
/// 偶发 403 / 该端点下线时「动漫」栏目永远空白。现在：
///  * 依次尝试 `/calendar`、`/v0/calendar`、`/v0/calendar?type=2`，
///    兼容新旧 API 的字段形状；
///  * 成功即落盘缓存（Prefs.bangumiCalendarCache），任何失败都用上次
///    好数据兜底，不再白屏；
///  * 诊断写进 lastDiag，设置页/自检可直接看到卡在哪一步。
class BangumiCatalog {
  static const String calendarPath = '/calendar';
  static const String ua = BangumiSource.ua;

  /// 新旧 API 端点依次尝试；任一 200 且能解出条目即成功。
  static const List<String> _endpoints = <String>[
    'https://api.bgm.tv/calendar',
    'https://api.bgm.tv/v0/calendar',
    'https://api.bgm.tv/v0/calendar?type=2',
  ];

  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 15),
    responseType: ResponseType.plain,
    validateStatus: (_) => true,
    headers: <String, dynamic>{
      'User-Agent': ua,
      'Accept': 'application/json',
    },
  ));

  static String lastDiag = '尚未拉取';
  static List<DoubanItem> _cache = <DoubanItem>[];
  static int _cacheAt = 0;
  /// 落盘缓存已灌进内存（避免每次失败都重复读磁盘）。
  static bool _diskLoaded = false;

  static String _pickImage(dynamic images, [Map? e]) {
    if (images is String && images.startsWith('http')) return images;
    if (images is Map) {
      for (final k in const ['large', 'common', 'medium', 'grid', 'small']) {
        final v = images[k];
        if (v is String && v.startsWith('http')) return v;
      }
    }
    if (e != null) {
      for (final k in const ['image', 'cover', 'poster', 'pic']) {
        final v = e[k];
        if (v is String && v.startsWith('http')) return v;
      }
    }
    return '';
  }

  static String _title(Map e) {
    final cn = '${e['name_cn'] ?? ''}'.trim();
    final jp = '${e['name'] ?? ''}'.trim();
    return cn.isNotEmpty ? cn : jp;
  }

  static String _rate(dynamic rating, [Map? e]) {
    if (rating is num && rating > 0) return rating.toStringAsFixed(1);
    if (rating is Map) {
      final s = rating['score'];
      if (s is num && s > 0) return s.toStringAsFixed(1);
    }
    if (e != null) {
      final s = e['score'] ?? e['rating_score'];
      if (s is num && s > 0) return s.toStringAsFixed(1);
    }
    return '';
  }

  static String _year(dynamic airDate, [Map? e]) {
    String s = '$airDate';
    if (s.length < 4 && e != null) s = '${e['air_date'] ?? e['date'] ?? ''}';
    return s.length >= 4 ? s.substring(0, 4) : '';
  }

  /// 把新旧 API 的响应统一解成 DoubanItem 列表。
  static List<DoubanItem> _parse(dynamic j) {
    // /calendar 是 [{weekday:{...}, items:[...]}, ...]；
    // /v0/calendar 同样是数组，但 weekday 可能是 {en:"Mon"} 或字符串。
    final List<dynamic> groups = j is List
        ? j
        : (j is Map && j['data'] is List ? j['data'] as List : <dynamic>[]);
    final out = <DoubanItem>[];
    final seen = <String>{};
    for (final g in groups) {
      if (g is! Map) continue;
      final dynamic items = g['items'] ?? g['subjects'];
      if (items is! List) continue;
      for (final e in items) {
        if (e is! Map) continue;
        final id = '${e['id'] ?? ''}';
        final title = _title(e);
        if (id.isEmpty || title.isEmpty || !seen.add(id)) continue;
        out.add(DoubanItem(
          id: 'bgm:$id',
          title: title,
          poster: _pickImage(e['images'], e),
          rate: _rate(e['rating'], e),
          year: _year(e['air_date'], e),
        ));
      }
    }
    return out;
  }

  static List<DoubanItem> _decodeCache(String raw) {
    try {
      final a = jsonDecode(raw);
      if (a is! List) return <DoubanItem>[];
      return a
          .whereType<Map>()
          .map((m) => DoubanItem(
                id: '${m['id'] ?? ''}',
                title: '${m['title'] ?? ''}',
                poster: '${m['poster'] ?? ''}',
                rate: '${m['rate'] ?? ''}',
                year: '${m['year'] ?? ''}',
              ))
          .toList();
    } catch (_) {
      return <DoubanItem>[];
    }
  }

  static Future<List<DoubanItem>> _loadDisk(Prefs prefs) async {
    if (_diskLoaded) return _cache;
    _diskLoaded = true;
    final raw = await prefs.bangumiCalendarCache;
    final list = _decodeCache(raw);
    if (list.isNotEmpty) {
      _cache = list;
      _cacheAt = DateTime.now().millisecondsSinceEpoch;
      lastDiag = 'Bangumi 落盘缓存兜底：${list.length} 条';
    }
    return _cache;
  }

  static Future<void> _saveDisk(Prefs prefs, List<DoubanItem> list) async {
    try {
      await prefs.setBangumiCalendarCache(jsonEncode(list
          .map((d) => <String, String>{
                'id': d.id,
                'title': d.title,
                'poster': d.poster,
                'rate': d.rate,
                'year': d.year,
              })
          .toList()));
    } catch (_) {}
  }

  /// 拉取并按 tag 组织成不同片单（首页三个子栏目各有内容）。
  /// 24h 内存缓存 + 永久落盘兜底，网络失败也不再空白。
  static Future<List<DoubanItem>> calendar(String tag, {Prefs? prefs}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final p = prefs ?? Prefs();
    if (_cache.isNotEmpty &&
        now - _cacheAt < const Duration(hours: 24).inMilliseconds) {
      lastDiag = 'Bangumi 日历缓存命中：${_cache.length} 条';
      return _arrange(_cache, tag);
    }
    await _loadDisk(p);
    final errors = <String>[];
    for (final url in _endpoints) {
      try {
        final r = await _dio.get<String>(url);
        if (r.statusCode != 200) {
          errors.add('${url.split('/').last}: HTTP ${r.statusCode}');
          continue;
        }
        final dynamic j = jsonDecode(r.data ?? '');
        final out = _parse(j);
        if (out.isEmpty) {
          errors.add('${url.split('/').last}: 0 条');
          continue;
        }
        _cache = out;
        _cacheAt = now;
        await _saveDisk(p, out);
        lastDiag = 'Bangumi 日历 ${out.length} 条（$url）';
        return _arrange(out, tag);
      } catch (e) {
        errors.add('${url.split('/').last}: $e');
      }
    }
    if (_cache.isNotEmpty) {
      lastDiag = 'Bangumi 本次请求失败（${errors.join(' / ')}），用缓存 ${_cache.length} 条';
      return _arrange(_cache, tag);
    }
    lastDiag = 'Bangumi 动漫获取失败：${errors.join(' / ')}';
    return <DoubanItem>[];
  }

  /// 三个子栏目 = 三种排序视角，不做「猜测式」内容过滤。
  static List<DoubanItem> _arrange(List<DoubanItem> src, String tag) {
    final out = List<DoubanItem>.from(src);
    if (tag.contains('高分')) {
      double v(DoubanItem d) => double.tryParse(d.rate) ?? 0;
      out.sort((a, b) => v(b).compareTo(v(a)));
    } else if (tag.contains('新番')) {
      out.sort((a, b) => b.year.compareTo(a.year));
    }
    return out;
  }
}
