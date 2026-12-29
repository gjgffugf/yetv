import 'dart:convert';

/// 与 Kotlin 原版 data/Models.kt 字段一一对应。
/// 【第五十三轮】采集源 key → 中文名兜底表。
/// 服务端源名（/api/config/sources 或 adminConfig 的 SourceConfig.name）
/// 优先；普通用户拿不到管理接口时用它，详情页「选择源」不再显示
/// yzzy / lzm3u8 这类 key。
const Map<String, String> kSourceChineseNames = <String, String>{
  'yzzy': '优质资源', 'yzzyvip': '优质资源', '1080zyk': '1080资源',
  'lzzy': '量子资源', 'lzm3u8': '量子资源', 'lziapi': '量子资源',
  'dbzy': '豆瓣资源', 'apibdzy': '百度资源', 'doubanzy': '豆瓣资源',
  'jszy': '极速资源', 'jsm3u8': '极速资源',
  'ffzy': '非凡资源', 'ffzyapi': '非凡资源',
  'dytt': '电影天堂', 'dyttzy': '电影天堂', 'dyttm3u8': '电影天堂',
  'bfzy': '暴风资源', 'wolong': '卧龙资源', 'ikun': 'iKun资源',
  'mdzy': '魔都资源', 'modu': '魔都资源', 'maotai': '茅台资源',
  'hhzy': '豪华资源', 'hhm3u8': '豪华资源', 'suoni': '索尼资源',
  'wujin': '无尽资源', 'wjm3u8': '无尽资源', 'dbm3u8': '百度资源',
  'guangsu': '光速资源', 'gsm3u8': '光速资源', 'iqiyizy': '爱奇艺资源',
  'iqym3u8': '爱奇艺资源', 'ry': '如意资源', 'rycj': '如意资源',
  'zuid': '最大资源', 'zy360': '360资源', '360': '360资源',
  'wsyzy': '无水印资源', 'dadi': '大地资源', 'jyzy': '金鹰资源',
  'jinyingm3u8': '金鹰资源', 'kczy': '快车资源', 'kcm3u8': '快车资源',
  'sdzy': '闪电资源', 'sdm3u8': '闪电资源', 'bdxzy': '北斗星资源',
  'yhzy': '樱花资源', 'iku': 'U酷资源', 'ukuapi': 'U酷资源',
  'p2100': '飘零资源', 'mozhua': '魔爪资源', 'hongniu': '红牛资源',
  'hnm3u8': '红牛资源', 'kudian': '酷点资源', 'tangrenjie': '唐人街',
  'haiwaikan': '海外看', 'heimuer': '黑木耳',
  // 【第六十六轮】网页型源（无 MacCMS 采集接口，播放页 HTML 解析）
  'acgbibi': 'ACG 精品',
};

/// 【第五十三轮】源的显示名：服务端中文名 > 内置中文名 > source > key。
/// [names] 是 AppState 里从服务端拉到的 key→name 映射。
String sourceDisplayName(String key, String source, Map<String, String> names) {
  for (final String k in <String>[key, source]) {
    if (k.isEmpty) continue;
    final String n = (names[k] ?? '').trim();
    if (n.isNotEmpty) return n;
    final String? zh = kSourceChineseNames[k];
    if (zh != null) return zh;
    // key 可能是带后缀的变体（yzzy_1080 等）：长度足够才做包含匹配，
    // 避免单字母 key 被任意源名吞掉。
    final String low = k.toLowerCase();
    if (low.length >= 3) {
      for (final MapEntry<String, String> e in kSourceChineseNames.entries) {
        if (low.contains(e.key) || e.key.contains(low)) return e.value;
      }
    }
  }
  return source.isNotEmpty ? source : key;
}

class VideoItem {
  final String key;
  final String source;
  final String id;
  final String title;
  final String poster;
  final String year;
  final String rate;
  final String desc;
  final List<String> episodes;
  /// 采集源自带的豆瓣条目号（/api/search 实测字段 `douban_id`）。
  /// 用它按 id 精确查评分，比按片名模糊搜索准得多。
  final String doubanId;

  const VideoItem({
    this.key = '',
    this.source = '',
    this.id = '',
    this.title = '',
    this.poster = '',
    this.year = '',
    this.rate = '',
    this.desc = '',
    this.episodes = const [],
    this.doubanId = '',
  });

  VideoItem copyWith({
    String? poster,
    String? title,
    List<String>? episodes,
    String? desc,
    String? rate,
    String? year,
  }) =>
      VideoItem(
        key: key,
        source: source,
        id: id,
        title: title ?? this.title,
        poster: poster ?? this.poster,
        year: year ?? this.year,
        rate: rate ?? this.rate,
        desc: desc ?? this.desc,
        episodes: episodes ?? this.episodes,
        doubanId: doubanId,
      );

  /// 播放页往观看记录/下载任务里写的唯一标识。
  ///
  /// 【第四十轮修复「没看过却提示 1/2/9 集有记录」】
  /// 旧实现 `key.isNotEmpty ? key : '$source::$id'` 有致命缺陷：api.dart
  /// 解析时 key 的候选是 ['key','Key','source']，接口不给 key 时 videoKey
  /// 直接退化成**采集源名**（dyttzy / ruyi / ffzy / lzi…）。于是同一来源
  /// 的每一部影视共用 `wp_{source}_{集号}`，A 片看的第 1/2/9 集会显示到
  /// B 片的选集按钮上（用户截图实测）。
  /// 现在以「标题」为主键：片与片之间绝不串进度；同一部片切换采集源、
  /// 清晰度、变体时仍共享进度，切源后按钮上的已看比例不会消失。
  String get videoKey {
    final t = progressKeyForTitle(title);
    if (t.isNotEmpty) return t;
    final s = source.trim();
    final i = id.trim();
    if (s.isNotEmpty && i.isNotEmpty) return '$s::$i';
    final k = key.trim();
    return k.isNotEmpty ? k : s;
  }

  /// 标题归一化：去首尾空白、折叠内部空白、统一小写。
  /// 同时供 Prefs 做旧记录迁移，保证两处算出同一个 key。
  static String progressKeyForTitle(String raw) =>
      raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
}

class DoubanItem {
  final String id;
  final String title;
  final String poster;
  final String rate;
  final String year;

  const DoubanItem({
    this.id = '',
    this.title = '',
    this.poster = '',
    this.rate = '',
    this.year = '',
  });
}

/// 搜索整合：同名影片合并成一组，包含多个源
class SearchGroup {
  final String title;
  final String poster;
  final List<VideoItem> variants;

  const SearchGroup({
    this.title = '',
    this.poster = '',
    this.variants = const [],
  });

  VideoItem get best => variants.isEmpty ? const VideoItem() : variants.first;
  int get sourceCount => variants.length;

  /// 搜索结果里评分可能只在某个源上带，逐个找第一个非空的。
  String get rate {
    for (final VideoItem v in variants) {
      if (v.rate.isNotEmpty) return v.rate;
    }
    return '';
  }

  /// 【第八十一轮】网页型源（ACG 精品）被置顶为 best，但它不带简介，
  /// 直接读 best.desc 就变成「暂无简介」。组内任一采集源有简介就取它。
  String get desc {
    for (final VideoItem v in variants) {
      if (v.desc.isNotEmpty) return v.desc;
    }
    return '';
  }

  /// 同理，年份也常常只在采集源上带。
  String get year {
    for (final VideoItem v in variants) {
      if (v.year.isNotEmpty) return v.year;
    }
    return '';
  }

  /// 同名合并后可能来自多个采集源，去重收集所有 douban_id。
  /// 评分补全时逐个尝试，命中一个即可，避免某个源的 id 失效。
  List<String> get doubanIds {
    final seen = <String>{};
    final out = <String>[];
    for (final VideoItem v in variants) {
      if (v.doubanId.isNotEmpty && seen.add(v.doubanId)) {
        out.add(v.doubanId);
      }
    }
    return out;
  }
}

class DetailInfo {
  final VideoItem item;
  final List<String> episodes;

  const DetailInfo({this.item = const VideoItem(), this.episodes = const []});
}

class SiteConfig {
  final String siteName;
  final String announcement;
  final String storageType;
  final bool enableRegister;
  final bool requireInvite;
  final String homeBackgroundImage;

  const SiteConfig({
    this.siteName = 'YETVPLUS',
    this.announcement = '',
    this.storageType = '',
    this.enableRegister = false,
    this.requireInvite = false,
    this.homeBackgroundImage = '',
  });
}

class SourceItem {
  final String key;
  final String name;
  final String api;
  final String detail;
  final String from;
  final bool disabled;
  final int weight;

  const SourceItem({
    this.key = '',
    this.name = '',
    this.api = '',
    this.detail = '',
    this.from = '',
    this.disabled = false,
    this.weight = 0,
  });

  bool get isCustom => from == 'custom';
}

class UserItem {
  final String username;
  final String role;
  final bool banned;

  const UserItem({this.username = '', this.role = 'user', this.banned = false});
}

/// 观看记录（纯本地）
class WatchRecord {
  final String videoKey;
  final String title;
  final String poster;
  final int episode;

  const WatchRecord({
    this.videoKey = '',
    this.title = '',
    this.poster = '',
    this.episode = 1,
  });

  Map<String, dynamic> toJson() => {
        'videoKey': videoKey,
        'title': title,
        'poster': poster,
        'episode': episode,
      };

  factory WatchRecord.fromJson(Map<String, dynamic> m) => WatchRecord(
        videoKey: m['videoKey'] ?? '',
        title: m['title'] ?? '',
        poster: m['poster'] ?? '',
        episode: (m['episode'] is int) ? m['episode'] : int.tryParse('${m['episode']}') ?? 1,
      );

  static String encode(List<WatchRecord> list) =>
      jsonEncode(list.map((e) => e.toJson()).toList());

  static List<WatchRecord> decode(String raw) {
    try {
      final arr = jsonDecode(raw) as List<dynamic>;
      return arr
          .whereType<Map<String, dynamic>>()
          .map(WatchRecord.fromJson)
          .toList();
    } catch (_) {
      return [];
    }
  }
}

/// 首页大栏目定义。豆瓣接口只认 movie / tv，动漫/综艺/纪录片靠 tag 区分。
class MainSection {
  final String name;
  final String type;
  final List<String> tags;

  const MainSection(this.name, this.type, this.tags);
}

const kMovieTags = ['热门', '最新', '经典', '豆瓣高分', '冷门佳片', '华语', '欧美', '韩国', '日本', '动作', '喜剧', '爱情', '科幻', '悬疑', '恐怖', '动画', '成长'];
const kTvTags = ['热门', '美剧', '英剧', '韩剧', '日剧', '国产剧', '港剧', '日本动画', '综艺', '纪录片'];

final List<MainSection> kMainSections = [
  const MainSection('电影', 'movie', kMovieTags),
  const MainSection('电视剧', 'tv', kTvTags),
  // 【第八十六轮】动漫分类数据改由 Bangumi `/calendar` 提供，
  // 三个子栏目是同一份日历的三种排序视角，不再请求服务端 /api/douban。
  const MainSection('动漫', 'tv', ['每日放送', '高分', '本周新番']),
  const MainSection('综艺', 'tv', ['综艺', '脱口秀']),
  const MainSection('纪录片', 'tv', ['纪录片', '人文']),
];

/// 主题色预设（与原生 THEME_PRESETS 对齐）
const List<MapEntry<String, int>> kThemePresets = [
  MapEntry('紫罗兰', 0xFF7C6BFF),
  MapEntry('海蓝', 0xFF2196F3),
  MapEntry('青绿', 0xFF00BFA5),
  MapEntry('琥珀', 0xFFFFB300),
  MapEntry('珊瑚', 0xFFFF7043),
  MapEntry('玫红', 0xFFE91E63),
  MapEntry('靛蓝', 0xFF3F51B5),
  MapEntry('石墨', 0xFF607D8B),
];
