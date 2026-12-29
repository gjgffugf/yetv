import 'dart:convert';

import 'package:dio/dio.dart';

import 'bangumi.dart';
import 'models.dart';

/// 【第八十六轮】动漫分类数据改由 Bangumi 提供。
///
/// 链路：Bangumi `/calendar` 拿本季番剧（标题/评分/放送日/封面），
/// 转成首页用的 DoubanItem；用户点卡片后由 DetailPage 拿 title 调
/// Api.searchGrouped() 去请求真正的视频数据源（采集源 + ACG 精品精确
/// 绑定），所以 Bangumi 只负责「发现」，不负责「播放」。
///
/// 旧 API `/calendar` 返回按星期分组的数组：
/// [{weekday:{cn,en,id}, items:[{id,name,name_cn,images:{large},
///   rating:{score},air_date,eps}]}, ...]
/// 该端点不需要鉴权，但必须带自定义 User-Agent。
class BangumiCatalog {
  static const String calendarPath = '/calendar';
  static const String ua = BangumiSource.ua;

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

  static String _pickImage(dynamic images) {
    if (images is! Map) return '';
    for (final k in const ['large', 'common', 'medium', 'grid', 'small']) {
      final v = images[k];
      if (v is String && v.startsWith('http')) return v;
    }
    return '';
  }

  static String _title(Map e) {
    final cn = '${e['name_cn'] ?? ''}'.trim();
    final jp = '${e['name'] ?? ''}'.trim();
    return cn.isNotEmpty ? cn : jp;
  }

  static String _rate(dynamic rating) {
    if (rating is! Map) return '';
    final s = rating['score'];
    if (s is num && s > 0) return s.toStringAsFixed(1);
    return '';
  }

  static String _year(dynamic airDate) {
    final s = '$airDate';
    return s.length >= 4 ? s.substring(0, 4) : '';
  }

  /// 拉取并按 tag 组织成不同片单（首页三个子栏目各有内容）。
  /// 24h 内存缓存，切栏目不重复请求。
  static Future<List<DoubanItem>> calendar(String tag) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_cache.isNotEmpty && now - _cacheAt < const Duration(hours: 24).inMilliseconds) {
      lastDiag = 'Bangumi 日历缓存命中：${_cache.length} 条';
      return _arrange(_cache, tag);
    }
    try {
      final r = await _dio.get<String>('${BangumiSource.apiBase}$calendarPath');
      if (r.statusCode != 200) {
        lastDiag = 'Bangumi 日历 HTTP ${r.statusCode}';
        return <DoubanItem>[];
      }
      final dynamic j = jsonDecode(r.data ?? '');
      if (j is! List) {
        lastDiag = 'Bangumi 日历返回非数组';
        return <DoubanItem>[];
      }
      final out = <DoubanItem>[];
      final seen = <String>{};
      var weekday = 0;
      for (final g in j) {
        if (g is! Map) continue;
        final wd = g['weekday'];
        if (wd is Map) weekday = (wd['id'] as num?)?.toInt() ?? weekday;
        final items = g['items'];
        if (items is! List) continue;
        for (final e in items) {
          if (e is! Map) continue;
          final id = '${e['id'] ?? ''}';
          final title = _title(e);
          if (id.isEmpty || title.isEmpty || !seen.add(id)) continue;
          out.add(DoubanItem(
            id: 'bgm:$id',
            title: title,
            poster: _pickImage(e['images']),
            rate: _rate(e['rating']),
            year: _year(e['air_date']),
          ));
        }
      }
      _cache = out;
      _cacheAt = now;
      lastDiag = 'Bangumi 日历 ${out.length} 条（末组 weekday=$weekday）';
      return _arrange(out, tag);
    } catch (e) {
      lastDiag = 'Bangumi 日历失败：$e';
      return <DoubanItem>[];
    }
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
