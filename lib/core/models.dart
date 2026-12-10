import 'dart:convert';

/// 与 Kotlin 原版 data/Models.kt 字段一一对应。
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
  }) =>
      VideoItem(
        key: key,
        source: source,
        id: id,
        title: title ?? this.title,
        poster: poster ?? this.poster,
        year: year,
        rate: rate,
        desc: desc,
        episodes: episodes ?? this.episodes,
        doubanId: doubanId,
      );

  /// 播放页往观看记录/下载任务里写的唯一标识
  String get videoKey => key.isNotEmpty ? key : '$source::$id';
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
  const MainSection('动漫', 'tv', ['日本动画', '国产动画', '动画']),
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
