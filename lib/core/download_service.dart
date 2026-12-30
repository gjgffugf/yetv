import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'ffmpeg_bridge.dart';
import 'm3u8_ad_filter.dart';
import 'acgbibi_source.dart';
import 'pts_ad_detector.dart';
import 'download_foreground.dart';
import 'zip_writer.dart';

/// 【第九十三轮】并行分段不可用或长时间零进度时，抛给
/// _downloadDirectOnce 立刻降级单线程，不进入外层「整段重试」。
class _ParallelFallback implements Exception {
  final String reason;
  const _ParallelFallback(this.reason);
  @override
  String toString() => reason;
}

enum DownloadStatus {
  queued, running, paused, completed, failed, converting, zipping
}

/// 整合下载里的单集子进度（下载页一个任务里显示多条进度条）。
class BundleChild {
  final String episodeName;
  int percent;
  int speedBps;
  String message;
  bool done;
  bool failed;
  /// 该集下载/转译完成后的成品路径：整合下载暂停后继续、或重启恢复时
  /// 直接复用，不重复下载。
  String filePath;
  /// 【第三十五轮】每集原始元数据：暂停→继续 / 重启恢复时据此重建
  /// NewDownload，不再依赖内存里的 items 列表。
  final String url;
  final int episodeIndex;
  final String videoKey;
  final String title;
  final String poster;
  final String source;
  BundleChild({
    required this.episodeName,
    this.percent = 0,
    this.speedBps = 0,
    this.message = '',
    this.done = false,
    this.failed = false,
    this.filePath = '',
    this.url = '',
    this.episodeIndex = 0,
    this.videoKey = '',
    this.title = '',
    this.poster = '',
    this.source = '',
  });
  Map<String, dynamic> toJson() => {
        'episodeName': episodeName,
        'percent': percent,
        'message': message,
        'done': done,
        'failed': failed,
        'filePath': filePath,
        'url': url,
        'episodeIndex': episodeIndex,
        'videoKey': videoKey,
        'title': title,
        'poster': poster,
        'source': source,
      };
  factory BundleChild.fromJson(Map<String, dynamic> m) => BundleChild(
        episodeName: m['episodeName'] ?? '',
        percent: m['percent'] ?? 0,
        message: m['message'] ?? '',
        done: m['done'] ?? false,
        failed: m['failed'] ?? false,
        filePath: m['filePath'] ?? '',
        url: m['url'] ?? '',
        episodeIndex: m['episodeIndex'] ?? 0,
        videoKey: m['videoKey'] ?? '',
        title: m['title'] ?? '',
        poster: m['poster'] ?? '',
        source: m['source'] ?? '',
      );
  NewDownload toNewDownload() => NewDownload(
        videoKey: videoKey,
        title: title,
        poster: poster,
        source: source,
        episodeIndex: episodeIndex,
        episodeName: episodeName,
        url: url,
      );
}

/// 播放页「立即下载」提交的一条
class NewDownload {
  final String videoKey;
  final String title;
  final String poster;
  final String source;
  final int episodeIndex;
  final String episodeName;
  final String url;

  const NewDownload({
    required this.videoKey,
    required this.title,
    required this.poster,
    required this.source,
    required this.episodeIndex,
    required this.episodeName,
    required this.url,
  });
}

class DownloadTask {
  final String id;
  final String videoKey;
  final String title;
  final String poster;
  final String source;
  final int episodeIndex;
  final String episodeName;
  /// 【第六十六轮】网页型源运行期会被换成签名 MP4 直链，故改为可变。
  String url;
  /// 兑换前的 marker：持久化始终写它，重启/续传时重新兑换，签名不会过期。
  final String originUrl;
  DownloadStatus status;
  int percent; // 0~100；-1 表示总大小未知
  int downloadedBytes;
  int totalBytes;
  int speedBps;
  String message;
  int segDone;
  int segTotal;
  String filePath;
  /// 转译（m3u8→mp4）进度 0~100，-1 表示失败
  int convertPercent;
  String convertMessage;
  /// 最终输出到手机 Download 目录的 mp4 路径
  String outputPath;
  /// ffmpeg concat demuxer 清单（m3u8 分片），转译完成后随分片目录一起删除
  String concatPath;
  /// 【第五十轮】转译主清单：播放页 prepare() 同款绝对化清单，
  /// ffmpeg 联网拉分片，与 ExoPlayer 拿到的清单逐字节相同。
  String localPlaylistPath;
  /// 第二层降级：同一份 cleanText 的本地化版本（指向已下载的 .seg）。
  String offlinePlaylistPath;
  /// 【第三十一轮】过滤广告后清单的 #EXTINF 累加时长（毫秒）。
  /// 交给 ffmpeg 作为转译进度分母，不再等日志里的 Duration: 行。
  int durationMs;
  /// 整合下载（多集 → 一个 ZIP 任务）
  bool isBundle;
  List<BundleChild> bundleChildren;
  String zipPath;
  int zipPercent;
  String zipMessage;
  /// 【第三十八轮】任务创建时间（毫秒时间戳）：下载页显示「添加于」，
  /// 并据此结合当前速度估算预计剩余时间。
  int createdAt;
  /// 本次下载过滤掉的广告分片数：卡片上明确展示「已去除 N 个广告」。
  int adRemoved;
  /// 【第五十一轮】转译中断标记：分片与冻结清单都还在本地，
  /// 点「重新转译」即可，无需重新下载。
  bool reconvertReady;
  /// 【第五十六轮】内容级去广告的诊断原因（未去除广告时展示），
  /// 避免「有时灵有时不灵」时只能靠猜。
  String adReason;
  /// 【第七十七轮】片头已拼接标记：重启/续传不重复加片头。
  bool introAttached;

  DownloadTask({
    required this.id,
    required this.videoKey,
    required this.title,
    required this.poster,
    required this.source,
    required this.episodeIndex,
    required this.episodeName,
    required this.url,
    this.status = DownloadStatus.queued,
    this.percent = 0,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.speedBps = 0,
    this.message = '',
    this.segDone = 0,
    this.segTotal = 0,
    this.filePath = '',
    this.convertPercent = 0,
    this.convertMessage = '',
    this.outputPath = '',
    this.concatPath = '',
    this.localPlaylistPath = '',
    this.offlinePlaylistPath = '',
    this.durationMs = 0,
    this.isBundle = false,
    List<BundleChild>? bundleChildren,
    this.zipPath = '',
    this.zipPercent = 0,
    this.zipMessage = '',
    int? createdAt,
    this.adRemoved = 0,
    this.reconvertReady = false,
    this.adReason = '',
    this.introAttached = false,
  })  : createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch,
        bundleChildren = bundleChildren ?? <BundleChild>[],
        originUrl = AcgbibiSource.isMarker(url) ? url : '';

  bool get active =>
      status == DownloadStatus.running ||
      status == DownloadStatus.queued ||
      status == DownloadStatus.converting ||
      status == DownloadStatus.zipping;

  Map<String, dynamic> toJson() => {
        'id': id,
        'videoKey': videoKey,
        'title': title,
        'poster': poster,
        'source': source,
        'episodeIndex': episodeIndex,
        'episodeName': episodeName,
        'url': originUrl.isNotEmpty ? originUrl : url,
        'status': status.name,
        'percent': percent,
        'downloadedBytes': downloadedBytes,
        'totalBytes': totalBytes,
        'message': message,
        'segDone': segDone,
        'segTotal': segTotal,
        'filePath': filePath,
        // 转译态字段必须持久化：否则重启后 outputPath/concatPath 丢失，
        // 离线播放按钮消失、后台转译进度归零。
        'convertPercent': convertPercent,
        'convertMessage': convertMessage,
        'outputPath': outputPath,
        'concatPath': concatPath,
        'localPlaylistPath': localPlaylistPath,
        'offlinePlaylistPath': offlinePlaylistPath,
        'durationMs': durationMs,
        'isBundle': isBundle,
        'bundleChildren': bundleChildren.map((e) => e.toJson()).toList(),
        'zipPath': zipPath,
        'zipPercent': zipPercent,
        'zipMessage': zipMessage,
        'createdAt': createdAt,
        'adRemoved': adRemoved,
        'reconvertReady': reconvertReady,
        'adReason': adReason,
        'introAttached': introAttached,
      };

  factory DownloadTask.fromJson(Map<String, dynamic> m) => DownloadTask(
        id: m['id'] ?? '',
        videoKey: m['videoKey'] ?? '',
        title: m['title'] ?? '',
        poster: m['poster'] ?? '',
        source: m['source'] ?? '',
        episodeIndex: m['episodeIndex'] ?? 0,
        episodeName: m['episodeName'] ?? '',
        url: m['url'] ?? '',
        status: DownloadStatus.values.firstWhere(
          (e) => e.name == m['status'],
          orElse: () => DownloadStatus.paused,
        ),
        percent: m['percent'] ?? 0,
        downloadedBytes: m['downloadedBytes'] ?? 0,
        totalBytes: m['totalBytes'] ?? 0,
        message: m['message'] ?? '',
        segDone: m['segDone'] ?? 0,
        segTotal: m['segTotal'] ?? 0,
        filePath: m['filePath'] ?? '',
        convertPercent: m['convertPercent'] ?? 0,
        convertMessage: m['convertMessage'] ?? '',
        outputPath: m['outputPath'] ?? '',
        concatPath: m['concatPath'] ?? '',
        localPlaylistPath: m['localPlaylistPath'] ?? '',
        offlinePlaylistPath: m['offlinePlaylistPath'] ?? '',
        durationMs: m['durationMs'] ?? 0,
        isBundle: m['isBundle'] ?? false,
        bundleChildren: (m['bundleChildren'] as List<dynamic>? ?? [])
            .whereType<Map<String, dynamic>>()
            .map(BundleChild.fromJson)
            .toList(),
        zipPath: m['zipPath'] ?? '',
        zipPercent: m['zipPercent'] ?? 0,
        zipMessage: m['zipMessage'] ?? '',
        createdAt: m['createdAt'] ?? 0,
        adRemoved: m['adRemoved'] ?? 0,
        reconvertReady: m['reconvertReady'] ?? false,
        adReason: m['adReason'] ?? '',
        introAttached: m['introAttached'] ?? false,
      );

  static String encode(List<DownloadTask> list) =>
      jsonEncode(list.map((e) => e.toJson()).toList());

  static List<DownloadTask> decode(String raw) {
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map<String, dynamic>>()
          .map(DownloadTask.fromJson)
          .toList();
    } catch (_) {
      return [];
    }
  }
}

/// 【第四十八轮 A+B】一次任务冻结的清单快照：
/// 原始清单（全部分片）+ 干净清单（已剥离广告）+ 广告 URL 标记。
/// 断点续传只读它，不重抓、不重判；剥离规则改了也只需重算本地化清单。
class FrozenManifest {
  final String rawText;
  final String cleanText;
  final String baseUrl;
  final List<String> adUrls;
  final int removed;
  final String reason;
  /// 【第五十五轮】PTS 内容级检测判定的广告 spec 集合，下载完成后回写冻结。
  /// 断点续传 / 重新转译复用同一份判定，不重判、不重抓、不重下。
  final List<String> ptsAdSpecs;
  /// 【第五十六轮】由 r55 旧冻结清单读回时置 true：强制用新算法重判，
  /// 但**不重抓清单、不重下分片**（同一份 rawText / seg 缓存仍有效）。
  final bool reDetect;
  /// 【第五十七轮】服务端代理判定删掉的分片数；>0 时以服务端判定为准，
  /// 不再叠加客户端 PTS/编码指纹检测，避免两套判定互相覆盖。
  final int serverRemoved;
  final String serverPath;
  const FrozenManifest({
    required this.rawText,
    required this.cleanText,
    required this.baseUrl,
    this.adUrls = const <String>[],
    this.removed = 0,
    this.reason = '',
    this.ptsAdSpecs = const <String>[],
    this.reDetect = false,
    this.serverRemoved = 0,
    this.serverPath = '',
  });
  FrozenManifest withPtsAdSpecs(List<String> specs) => FrozenManifest(
        rawText: rawText,
        cleanText: cleanText,
        baseUrl: baseUrl,
        adUrls: adUrls,
        removed: removed,
        reason: reason,
        ptsAdSpecs: specs,
        reDetect: false,
        serverRemoved: serverRemoved,
        serverPath: serverPath,
      );
}

class _PtsDone {
  final List<String> specs;
  final String reason;
  final bool conclusive;
  const _PtsDone(this.specs, this.reason, {this.conclusive = true});
}

/// HLS 感知解析出的一个分片（BYTERANGE / KEY / IV / 序号全部带上）。
class _SegItem {
  final String file;
  final String url;
  final String spec;
  final String? keyUrl;
  final Uint8List? ivOverride;
  final int seq;
  final int? rangeLen;
  final int? rangeOff;
  final bool isAd;
  const _SegItem({
    required this.file,
    required this.url,
    required this.spec,
    this.keyUrl,
    this.ivOverride,
    this.seq = 0,
    this.rangeLen,
    this.rangeOff,
    this.isAd = false,
  });
}

/// 下载引擎：应用私有目录、串行队列、断点续传、m3u8 分片 + AES-128 解密、
/// 实时进度与网速、暂停 / 继续 / 取消，列表持久化。
class DownloadService extends ChangeNotifier {
  static const _storeKey = 'yetvplus_dl';
  final List<DownloadTask> tasks = [];
  final Map<String, CancelToken> _tokens = {};
  bool _pumping = false;
  /// 【第八十二轮】正在后台跑「转译 / 发布 / 加片头」的任务数。
  /// 这些后处理已脱离串行泵，但前台服务要等它们结束才能停。
  int _postProcessing = 0;
  /// 国内连 TikTok/Akamai CDN 偶发连接重置：直链下载失败最多重试 3 次，
  /// 每次请求连接/接收超时 15s，断点续传从已落盘字节继续。
  static const int _directMaxRetries = 3;
  static const Duration _directTimeout = Duration(seconds: 15);
  /// 正在执行中的整合下载任务 id，防止 resume/重复触发启动多个 _runBundle。
  final Set<String> _activeBundles = <String>{};
  Directory? _dir;

  late final Dio _dio;
  static const _ua =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Mobile Safari/537.36';

  DownloadService() {
    _dio = Dio(BaseOptions(
      // 【第四十三轮】后台弱网/Doze 恢复时，30s 连接超时会让「长时间不动」
      // 更明显；缩到 15s，交给 _withRetry 的 4 次退避尽快换连接重试。
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 60),
      validateStatus: (_) => true,
      responseType: ResponseType.stream,
    ));
    (_dio.httpClientAdapter as IOHttpClientAdapter).onHttpClientCreate = (c) {
      c.badCertificateCallback = (_, __, ___) => true;
      return c;
    };
  }

  /// 【第三十一轮】历史兼容方法（设置页早已移除线程开关），不再被下载链路调用。
  /// 多集并发只用于「整合下载」，由 bundleConcurrency 单独控制。
  // ignore: unused_element
  Future<int> _threads() async => 1;

  /// 【第八十九轮】强制全速下载：不接受任何降速/单线程设置。
  /// 直链按 8 段 Range 并行，m3u8 分片按 8 路并发；配合已落地的
  /// 前台服务 + PARTIAL_WAKE_LOCK + WIFI_MODE_FULL_HIGH_PERF 保活。
  static const int kFullSpeedThreads = 8;
  Future<int> _fullSpeedThreads() async => kFullSpeedThreads;

  /// 【第三十五轮】整合下载固定单线程（用户要求：默认单线程、
  /// 设置中移除并发设置）。保留方法名以免牵动 _runBundle。
  Future<int> _bundleConcurrency() async => 1;

  Future<Directory> get dir async {
    if (_dir != null) return _dir!;
    final base = await getApplicationDocumentsDirectory();
    _dir = await Directory('${base.path}/downloads').create(recursive: true);
    return _dir!;
  }

  /// 启动时恢复：未完成的一律记为「已暂停」，点继续会跳过磁盘上已有的分片
  Future<void> restore() async {
    final sp = await SharedPreferences.getInstance();
    final list = DownloadTask.decode(sp.getString(_storeKey) ?? '[]');
    tasks
      ..clear()
      ..addAll(list.map((t) {
        // 整合任务是「一次性的多集 + 打包」流程，重启后子任务上下文已丢，
        // 直接标记为中断，避免卡在永远跑不动的 running / zipping。
        if (t.isBundle &&
            (t.status == DownloadStatus.running ||
                t.status == DownloadStatus.queued ||
                t.status == DownloadStatus.converting ||
                t.status == DownloadStatus.zipping)) {
          // 【第三十五轮】元数据已持久化，重启后标记暂停，点「继续」即可
          // 从已完成集续跑并重新打包，不再强制重创建任务。
          t.status = DownloadStatus.paused;
          t.speedBps = 0;
          t.message = '已暂停（重启恢复）· 点继续续跑';
        } else if (t.status == DownloadStatus.running || t.status == DownloadStatus.queued) {
          t.status = DownloadStatus.paused;
          t.speedBps = 0;
          t.message = '已暂停（重启恢复）';
        } else if (t.status == DownloadStatus.converting) {
          // 【第五十一轮】转译中断：分片目录与冻结清单都还在，
          // 不再伪装成「已完成」并叫用户重新下载；只标记待重新转译。
          t.status = DownloadStatus.completed;
          t.speedBps = 0;
          t.convertPercent = 0;
          t.convertMessage = '转译中断，分片已保留';
          t.message = '转译中断 · 点「重新转译」即可，无需重新下载';
          t.reconvertReady = true;
        }
        return t;
      }));
    notifyListeners();
  }

  Future<void> _persist() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_storeKey, DownloadTask.encode(tasks));
  }

  int _lastNotiPush = 0;

  void _notify() {
    // 节流：下载回调很密，避免每字节都触发整页重建
    notifyListeners();
    _pushForeground();
  }

  /// 通知刷新单独节流（800ms）。【第三十五轮】通知也显示所有任务的
  /// 总进度（与右下角圆环同口径），不再是「某一个下载任务」的进度。
  void _pushForeground() {
    final int now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastNotiPush < 800) return;
    _lastNotiPush = now;
    final active = <DownloadTask>[];
    int totalSpeed = 0;
    for (final DownloadTask t in tasks) {
      if (t.status == DownloadStatus.running ||
          t.status == DownloadStatus.converting ||
          t.status == DownloadStatus.zipping ||
          t.status == DownloadStatus.queued ||
          t.status == DownloadStatus.paused) {
        active.add(t);
        totalSpeed += t.speedBps;
      }
    }
    // 没有任何活跃任务：全部完成 → 100%；空列表 → 不刷 ongoing 通知
    final bool allDone = active.isEmpty &&
        tasks.isNotEmpty &&
        tasks.every((t) => t.status == DownloadStatus.completed);
    double sum = 0;
    int convertingCount = 0;
    for (final t in active) {
      final int v = (t.status == DownloadStatus.converting)
          ? t.convertPercent
          : (t.status == DownloadStatus.zipping ? t.zipPercent : t.percent);
      sum += (v > 0 ? v : 0) / 100.0;
      if (t.status == DownloadStatus.converting ||
          t.status == DownloadStatus.zipping) convertingCount++;
    }
    final int p = active.isEmpty
        ? (allDone ? 100 : 0)
        : ((sum / active.length) * 100).round().clamp(0, 100);
    final String speed = totalSpeed > 0
        ? formatSpeed(totalSpeed)
        : (convertingCount > 0 && active.isNotEmpty
            ? '处理中 $convertingCount 项'
            : '');
    DownloadForeground.update(
      title: active.length > 1
          ? 'YETV PLUS · ${active.length} 个任务'
          : (active.length == 1 ? active.first.title : 'YETV PLUS 下载'),
      percent: p,
      speed: speed,
      active: active.isNotEmpty,
    );
  }

  /// 入队；返回真正新增的任务数（同 url 去重）
  int enqueue(List<NewDownload> items) {
    int added = 0;
    final known = tasks.map((t) => t.url).toSet();
    for (final n in items) {
      if (n.url.isEmpty || known.contains(n.url)) continue;
      known.add(n.url);
      tasks.insert(
        0,
        DownloadTask(
          id: '${DateTime.now().millisecondsSinceEpoch}_${added}_${n.episodeIndex}',
          videoKey: n.videoKey,
          title: n.title,
          poster: n.poster,
          source: n.source,
          episodeIndex: n.episodeIndex,
          episodeName: n.episodeName,
          url: n.url,
          status: DownloadStatus.queued,
          message: '等待中',
        ),
      );
      added++;
    }
    if (added > 0) {
      _persist();
      _notify();
      _pump();
    }
    return added;
  }

  /// 【第三十一轮】整合下载：多集 → 下载页只显示「一个任务」，
  /// 内部按 bundleConcurrency（默认 2）并发下载，全部完成后自动打包成
  /// `{剧集名}(01-12集).zip` 放到手机公共 Download 目录。
  int enqueueBundle(List<NewDownload> items, {required String zipName}) {
    if (items.isEmpty) return 0;
    final known = tasks.map((t) => t.url).toSet();
    final use = items
        .where((n) => n.url.isNotEmpty && !known.contains(n.url))
        .toList();
    if (use.isEmpty) return 0;
    final id = 'bundle_${DateTime.now().millisecondsSinceEpoch}';
    final t = DownloadTask(
      id: id,
      videoKey: use.first.videoKey,
      title: zipName,
      poster: use.first.poster,
      source: use.first.source,
      episodeIndex: use.first.episodeIndex,
      episodeName: '共 ${use.length} 集',
      url: 'bundle://$id',
      status: DownloadStatus.running,
      isBundle: true,
      bundleChildren: use
          .map((n) => BundleChild(
                episodeName: n.episodeName,
                // 存下 url/元信息：暂停→继续、重启恢复时从这里重建子任务
                // （不依赖内存里的 items，也不依赖外部传参）。
                url: n.url,
                episodeIndex: n.episodeIndex,
                videoKey: n.videoKey,
                title: n.title,
                poster: n.poster,
                source: n.source,
              ))
          .toList(),
      message: '正在整合下载…',
    );
    tasks.insert(0, t);
    _persist();
    _notify();
    unawaited(_runBundle(t));
    return use.length;
  }

  void _syncBundle(DownloadTask t) {
    if (!tasks.contains(t)) return;
    final cs = t.bundleChildren;
    if (cs.isEmpty) return;
    int sum = 0;
    int speed = 0;
    int done = 0;
    for (final c in cs) {
      sum += c.percent;
      speed += c.speedBps;
      if (c.done) done++;
    }
    t.percent = (sum / cs.length).round().clamp(0, 99);
    t.speedBps = speed;
    t.message = '整合下载 $done/${cs.length} 集';
    _notify();
  }

  /// 【第三十五轮】整合下载支持「暂停 / 继续」：
  ///  * 每集的 url/元数据存在 bundleChildren 里，续跑从这里重建 NewDownload；
  ///  * 已经下载完成且文件仍在的集直接复用 filePath，跳过不重复下；
  ///  * 单线程串行（_bundleConcurrency 固定 1），worker 每取一集前检查
  ///    主任务是否被暂停，暂停即退出，不进入压缩阶段；
  ///  * resume 重新调用本方法，把 done 的集.collect 起来一起打包。
  Future<void> _runBundle(DownloadTask t) async {
    if (_activeBundles.contains(t.id)) return; // 已在跑，避免重复
    _activeBundles.add(t.id);
    try {
      await DownloadForeground.requestPermission();
      await DownloadForeground.start();

      // 从持久化的子元数据重建；跳过已完成且成品还在的集。
      final kids = t.bundleChildren;
      final items = kids.map((c) => c.toNewDownload()).toList();
      if (items.isEmpty) return;

      final files = List<String?>.filled(items.length, null);
      for (var i = 0; i < kids.length; i++) {
        final c = kids[i];
        if (c.done && c.filePath.isNotEmpty && File(c.filePath).existsSync()) {
          files[i] = c.filePath;
          c.percent = 100;
          c.speedBps = 0;
        }
      }
      int next = 0;
      final timers = <Timer>[];

      Future<void> worker() async {
        while (true) {
          if (!tasks.contains(t) || t.status == DownloadStatus.paused) break;
          final int i = next++;
          if (i >= items.length) break;
          if (files[i] != null) continue; // 已完成，跳过
          final n = items[i];
          final child = DownloadTask(
            id: '${t.id}_c$i',
            videoKey: n.videoKey,
            title: n.title,
            poster: n.poster,
            source: n.source,
            episodeIndex: n.episodeIndex,
            episodeName: n.episodeName,
            url: n.url,
            status: DownloadStatus.queued,
            message: '等待中',
          );
          final tm = Timer.periodic(const Duration(milliseconds: 300), (_) {
            if (!tasks.contains(t)) return;
            final c = t.bundleChildren[i];
            c.percent = child.status == DownloadStatus.completed
                ? 100
                : child.percent.clamp(0, 100);
            c.speedBps = child.speedBps;
            c.message = child.message;
            _syncBundle(t);
          });
          timers.add(tm);
          try {
            // 整合下载的每集只是子任务：不发 heads-up / 不弹应用内弹窗，
            // 等整个 ZIP 打包完成由主任务统一提醒一次。
            // 【第八十二轮】整合下载要拿到转译后的成片才能打包，
            // 子任务的后处理必须同步等待；普通队列任务才并行放行。
            await _run(child, announce: false, awaitPostProcess: true);
          } catch (_) {}
          tm.cancel();
          final c = t.bundleChildren[i];
          c.done = child.status == DownloadStatus.completed;
          c.failed = child.status == DownloadStatus.failed;
          c.percent = c.done ? 100 : c.percent;
          c.speedBps = 0;
          c.message = child.message;
          final p = child.outputPath.isNotEmpty ? child.outputPath : child.filePath;
          files[i] = (p.isNotEmpty && File(p).existsSync()) ? p : null;
          c.filePath = files[i] ?? '';
          await _persist();
          _syncBundle(t);
        }
      }

      final int conc = (await _bundleConcurrency())
          .clamp(1, math.max(1, items.length));
      await Future.wait(List<Future<void>>.generate(conc, (_) => worker()));
      for (final tm in timers) {
        tm.cancel();
      }
      // 暂停 / 取消：停在这里，等 resume 再跑，不进入压缩。
      if (!tasks.contains(t) || t.status == DownloadStatus.paused) {
        await _persist();
        return;
      }

      final entries = <ZipEntry>[];
      for (var i = 0; i < files.length; i++) {
        final p = files[i];
        if (p == null) continue;
        entries.add(ZipEntry(path: p, name: '${items[i].episodeName}.mp4'));
      }
      if (entries.isEmpty) {
        t.status = DownloadStatus.failed;
        t.message = '整合下载失败：没有可用的视频文件';
        await _persist();
        _notify();
        return;
      }

      t.status = DownloadStatus.zipping;
      t.percent = 0;
      t.zipPercent = 0;
      t.zipMessage = '正在压缩… 0%';
      t.message = t.zipMessage;
      await _persist();
      _notify();

      try {
        final dlDir = await FFmpegBridge.downloadDir();
        final outPath = '$dlDir/${ZipWriter.safeName(t.title)}';
        await ZipWriter.writeStore(
          outPath: outPath,
          entries: entries,
          onProgress: (p) {
            if (!tasks.contains(t)) return;
            t.zipPercent = p;
            t.percent = p;
            t.zipMessage = '正在压缩… $p%';
            t.message = t.zipMessage;
            _notify();
          },
        );
        // 【第四十轮】ZIP 写成功后再删打包前的单集 MP4，避免「删了却没包成」。
        // 只删本次 entries 实际引用的成品文件；删除失败不影响任务完成态。
        final removed = <String>{};
        for (final e in entries) {
          try {
            final f = File(e.path);
            // 绝不误删刚生成的 ZIP 本身
            if (e.path == outPath) continue;
            if (await f.exists()) {
              await f.delete();
              removed.add(e.path);
            }
          } catch (_) {}
        }
        // 清掉子项里已经失效的路径，防止重启恢复时复用到不存在的文件。
        for (final c in t.bundleChildren) {
          if (removed.contains(c.filePath)) c.filePath = '';
        }
        t.zipPath = outPath;
        t.outputPath = outPath;
        t.zipPercent = 100;
        t.zipMessage = '压缩完成';
        t.percent = 100;
        t.status = DownloadStatus.completed;
        t.message = removed.isEmpty
            ? '已打包 ${entries.length} 集 → ${t.title}'
            : '已打包 ${entries.length} 集 → ${t.title}（已清理 ${removed.length} 个原文件）';
        _announceCompleted(t);
      } catch (e) {
        t.status = DownloadStatus.failed;
        t.zipMessage = '压缩失败：$e';
        t.message = t.zipMessage;
      } finally {
        await _persist();
        _notify();
        await DownloadForeground.update(
          title: '整合下载完成',
          percent: 100,
          speed: '',
          active: false,
        );
      }
    } finally {
      _activeBundles.remove(t.id);
      unawaited(_maybeStopForeground());
    }
  }

  void pause(String id) {
    final t = _byId(id);
    if (t == null) return;
    // 整合下载：取消所有 `${id}_cN` 子任务 token，正在跑的 _run 会中断，
    // _runBundle 的 worker 检测到主任务 paused 即退出，不进入压缩。
    if (t.isBundle) {
      for (final k in _tokens.keys.toList()) {
        if (k.startsWith('${id}_c')) {
          _tokens[k]?.cancel('paused');
          _tokens.remove(k);
        }
      }
    }
    _tokens[id]?.cancel('paused');
    _tokens.remove(id);
    if (t.status != DownloadStatus.completed) {
      t.status = DownloadStatus.paused;
      t.speedBps = 0;
      t.message = '已暂停';
      // 未完成的集不算失败：暂停只是中断，继续时会断点续传。
      if (t.isBundle) {
        for (final c in t.bundleChildren) {
          if (!c.done) c.failed = false;
        }
      }
      _persist();
      _notify();
    }
  }

  void resume(String id) {
    final t = _byId(id);
    if (t == null || t.status == DownloadStatus.completed) return;
    if (t.isBundle) {
      t.status = DownloadStatus.running;
      t.message = '继续整合下载…';
      _persist();
      _notify();
      unawaited(_runBundle(t)); // 从 bundleChildren 续跑，已完成集直接复用
      return;
    }
    t.status = DownloadStatus.queued;
    t.message = '等待中';
    _persist();
    _notify();
    _pump();
  }

  Future<void> cancel(String id) async {
    // 整合下载：把所有 `${id}_cN` 子任务的 CancelToken 一并取消，
    // 否则主任务从列表移除后子任务还会继续下载、继续压缩。
    for (final k in _tokens.keys.toList()) {
      if (k.startsWith('${id}_c')) _tokens[k]?.cancel('bundle-canceled');
    }
    _tokens[id]?.cancel('canceled');
    _tokens.remove(id);
    final t = _byId(id);
    if (t != null) {
      try {
        final f = File(await _partPath(t));
        if (await f.exists()) await f.delete();
        final segDir = Directory('${(await dir).path}/seg_${t.id}');
        if (await segDir.exists()) await segDir.delete(recursive: true);
      } catch (_) {}
      tasks.removeWhere((e) => e.id == id);
      await _persist();
      _notify();
    }
  }

  Future<void> removeCompleted(String id) async {
    tasks.removeWhere((e) => e.id == id && e.status == DownloadStatus.completed);
    await _persist();
    _notify();
  }

  /// 圆环点击「已完成」时清空完成态记录，圆环随之自动消失。
  Future<void> clearCompleted() async {
    final before = tasks.length;
    tasks.removeWhere((e) => e.status == DownloadStatus.completed);
    if (tasks.length == before) return;
    await _persist();
    _notify();
  }

  DownloadTask? _byId(String id) {
    for (final t in tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// 【第四十七轮】分片缓存目录。冻结清单与它同目录、同生命周期，
  /// cancel(id) 删除目录时一起清掉。
  Future<Directory> _segDirOf(DownloadTask t) async =>
      Directory('${(await dir).path}/seg_${t.id}');

  File _frozenFile(Directory segDir) => File('${segDir.path}/manifest.json');

  /// 一次任务只抓一次「原始」清单、只在本地标记一次广告，并把三者
  /// 冻结到磁盘。断点续传复用它：很多源每次请求 m3u8 会返回滑动窗口 /
  /// 不同 CDN 节点，重新抓会与已缓存的分片对不上。
  /// 【第四十九轮】schema 校验：r48 冻结的 cleanText 由下载侧自己判定
  /// （口径与播放页分叉），必须作废重抓，否则升级后旧的续传任务里
  /// 广告还在。第四十七轮那种只有 text/segments 的格式同样作废。
  /// 【第六十一轮】下载侧彻底不去广告：保留全部分片、不剥离、不检测、
  /// 不显示任何去广告诊断；在线播放的去广告功能独立保留。
  static const bool _kDownloadAdFree = false;
  /// 旧冻结 schema（含剥离标记/PTS 判定）必须作废重抓，避免升级后
  /// 旧的续传任务继续按旧清单删正片。
  static const String _legacyFrozenSchema = 'v57-server-adfilter';
  static const String _frozenSchema = 'v61-no-download-adfilter';

  Future<FrozenManifest?> _readFrozen(DownloadTask t) async {
    try {
      final f = _frozenFile(await _segDirOf(t));
      if (!await f.exists()) return null;
      final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final String schema = (m['schema'] ?? '') as String;
      // 【第五十六轮】r55 的冻结清单内容仍可用，但判定结果可能是
      // 被永久固化的空结论，必须重判一次（不重抓、不重下）。
      // 【第五十七轮】r56 冻结清单内容仍可用（分片缓存有效），标记重判
      // 让升级后的任务有机会走一次服务端判定，但绝不重抓、不重下。
      // 【第六十一轮】旧 schema 一律作废重抓（重抓会清旧分片缓存），
      // 不再对 r55/r56 做 reDetect 放行，杜绝旧剥离结果残留。
      const bool reDetect = false;
      if (schema == _legacyFrozenSchema || schema != _frozenSchema) return null;
      final String raw = (m['rawText'] ?? '') as String;
      final String clean = (m['cleanText'] ?? '') as String;
      if (raw.isEmpty || clean.isEmpty) return null;
      final List<String> ads = ((m['adUrls'] ?? const <dynamic>[]) as List)
          .map((dynamic e) => e.toString())
          .toList();
      final Set<String> adSet = ads.toSet();
      final List<String> rawSegs = CleanPlaylist.segmentsOf(raw);
      final List<String> cleanSegs = CleanPlaylist.segmentsOf(clean);
      if (rawSegs.isEmpty || cleanSegs.isEmpty) return null;
      final Set<String> rawSet = rawSegs.toSet();
      // 干净清单里的每一片必须真实存在于原始清单，且未被标成广告
      for (final String u in cleanSegs) {
        if (adSet.contains(u) || !rawSet.contains(u)) return null;
      }
      return FrozenManifest(
        rawText: raw,
        cleanText: clean,
        baseUrl: (m['baseUrl'] ?? t.url) as String,
        adUrls: ads,
        removed: (m['removed'] ?? 0) as int,
        reason: (m['reason'] ?? '') as String,
        ptsAdSpecs: ((m['ptsAdSpecs'] ?? const <dynamic>[]) as List)
            .map((dynamic e) => e.toString())
            .toList(),
        reDetect: reDetect,
        serverRemoved: (m['serverRemoved'] ?? 0) as int,
        serverPath: (m['serverPath'] ?? '') as String,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _freeze(DownloadTask t, FrozenManifest cp) async {
    final Directory segDir = await _segDirOf(t);
    await segDir.create(recursive: true);
    final File f = _frozenFile(segDir);
    final File tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(<String, dynamic>{
      'schema': _frozenSchema,
      'rawText': cp.rawText,
      'cleanText': cp.cleanText,
      'baseUrl': cp.baseUrl,
      'removed': cp.removed,
      'adUrls': cp.adUrls,
      'reason': cp.reason,
      'ptsAdSpecs': cp.ptsAdSpecs,
      'serverRemoved': cp.serverRemoved,
      'serverPath': cp.serverPath,
    }), flush: true);
    await tmp.rename(f.path);
  }

  Future<String> _partPath(DownloadTask t) async =>
      '${(await dir).path}/${_safe(t.title)}_${t.episodeIndex + 1}.part';

  Future<String> _finalPath(DownloadTask t, String ext) async =>
      '${(await dir).path}/${_safe(t.title)}_${t.episodeIndex + 1}$ext';

  /// 文件名清洗 + 截断。
  /// 注意：Dart 的 String 没有 take()（take 是 Iterable 的方法），
  /// 上一版写成 replaceAll(...).take(60).toString() 会直接编译不过。
  /// 用 runes 截断还能避免把 emoji / 代理对切成半个字符。
  static String _safe(String s) {
    final cleaned = s.replaceAll(RegExp(r'[/\\:*?"<>|\s]+'), '_');
    final r = cleaned.runes.toList();
    return r.length <= 60 ? cleaned : String.fromCharCodes(r.take(60));
  }

  /// 串行泵：同一时间只跑一个任务，其余排队
  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    // 【第二十八轮：后台下载】启动前台服务保住进程，并申请通知权限。
    // 失败（模拟器 / 权限被拒）不影响下载本身，只是没有常驻通知。
    await DownloadForeground.requestPermission();
    await DownloadForeground.start();
    try {
      while (true) {
        DownloadTask? next;
        for (final t in tasks) {
          if (t.status == DownloadStatus.queued) {
            next = t;
            break;
          }
        }
        if (next == null) break;
        await _run(next);
      }
    } finally {
      _pumping = false;
      // 【第八十二轮】队列清空时若还有后处理在跑，通知保持 ongoing，
      // 由 _postProcess 的 finally 在最后一个后处理结束时发完成态。
      if (_postProcessing == 0) {
        await DownloadForeground.update(
          title: '全部任务已完成',
          percent: 100,
          speed: '',
          active: false,
        );
      }
      await _maybeStopForeground();
    }
  }

  /// 【第四十三轮】没有活跃任务时停掉前台服务，让 Service.onDestroy
  /// 释放 CPU/WiFi 唤醒锁，避免下载完仍持续耗电。
  Future<void> _maybeStopForeground() async {
    if (_activeBundles.isNotEmpty) return;
    // 【第八十二轮】后处理并行时前台服务不能提前停，否则 Service.onDestroy
    // 释放唤醒锁，转译/拼片头可能在 Doze 下被打断。
    if (_postProcessing > 0) return;
    if (tasks.any((t) => t.active)) return;
    await DownloadForeground.stop();
  }

  /// 当前任务是否是 m3u8：有些采集源的剧集地址不带 `.m3u8` 后缀
  /// （如 `?url=...` / 重写路径），旧版因此错走「直链下载」分支，把
  /// 整个播放列表当成视频文件存下来 —— 这既没有去广告也没有转译。
  /// 这里改用「先抓一小段内容判断是否 #EXTM3U」，不依赖 URL 后缀。
  Future<bool> _detectM3u8(DownloadTask t, CancelToken token) async {
    if (t.url.contains('.m3u8')) return true;
    final low = t.url.toLowerCase();
    for (final e in const ['.mp4', '.mkv', '.avi', '.flv', '.mov', '.webm']) {
      if (low.contains(e)) return false;
    }
    try {
      final r = await _dio.get<ResponseBody>(
        t.url,
        cancelToken: token,
        options: Options(
          responseType: ResponseType.stream,
          connectTimeout: _directTimeout,
          receiveTimeout: _directTimeout,
          headers: {'User-Agent': _ua, 'Accept': '*/*'},
        ),
      );
      final buf = <int>[];
      await for (final c in r.data!.stream) {
        buf.addAll(c);
        if (buf.length >= 512) break;
      }
      final head = utf8.decode(buf, allowMalformed: true).trimLeft();
      return head.startsWith('#EXTM3U');
    } catch (_) {
      return false;
    }
  }

  Future<void> _run(DownloadTask t,
      {bool announce = true, bool awaitPostProcess = false}) async {
    t.status = DownloadStatus.running;
    t.speedBps = 0;
    t.message = '正在连接…';
    _persist();
    _notify();

    final token = CancelToken();
    _tokens[t.id] = token;
    bool isPlaylist = false;
    try {
      // 【第六十六轮】网页型源：marker → 签名 MP4 直链（每次运行重新兑换，
      // 且 toJson 仍写回 marker，重启/续传不会拿过期签名去请求）。
      if (AcgbibiSource.isMarker(t.url)) {
        t.message = '正在解析精品线路…';
        _notify();
        t.url = await AcgbibiSource.resolve(t.url);
      }
      isPlaylist = await _detectM3u8(t, token);
      if (isPlaylist) {
        await _downloadM3u8(t, token);
      } else {
        await _downloadDirect(t, token);
      }
      if (t.status == DownloadStatus.running) {
        t.percent = 100;
        t.speedBps = 0;
        // 【第七十七轮】mp4 结构（ACG 精品解析出的签名 MP4 直链、以及
        // 其他直链单文件）本身已是成品容器，绝不进转译；只有 m3u8/TS
        // 合并产物才需要 ffmpeg 转封装。
        final bool mp4Direct =
            t.filePath.toLowerCase().endsWith('.mp4') ||
                t.url.toLowerCase().contains('mime_type=video_mp4');
        // m3u8 合并出来的是 .ts：自动启动内置 ffmpeg 转封装成 mp4
        final needConvert = !mp4Direct &&
            (t.filePath.toLowerCase().endsWith('.ts') ||
                t.url.contains('.m3u8') || isPlaylist);
        if (needConvert && t.filePath.isNotEmpty) {
          t.status = DownloadStatus.converting;
          t.convertPercent = 0;
          t.convertMessage = '正在转译…';
          t.message = '正在转译…';
        } else {
          t.status = DownloadStatus.completed;
          t.message = '已完成';
        }
        await _persist();
        _notify();
        // 【第八十二轮】成片/分片已落盘，转译、发布、加片头都不再占着
        // 串行泵：立刻放行队列里的下一个影视下载任务，后处理在后台跑。
        // 整合下载的子任务例外（awaitPostProcess=true），必须等成片才能打包。
        if (awaitPostProcess) {
          await _postProcess(t, announce);
        } else {
          unawaited(_postProcess(t, announce));
        }
      }
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        // pause / cancel 已在外面改好状态，这里不覆盖
        if (t.status == DownloadStatus.running) {
          t.status = DownloadStatus.paused;
          t.message = '已暂停';
        }
      } else {
        t.status = DownloadStatus.failed;
        t.message = '下载失败：${e.message ?? e.type.name}';
      }
    } catch (e) {
      if (t.status == DownloadStatus.running) {
        t.status = DownloadStatus.failed;
        t.message = '下载失败：$e';
      }
    } finally {
      _tokens.remove(t.id);
      t.speedBps = 0;
      await _persist();
      _notify();
    }
  }

  /// 【第八十二轮】下载完成后的纯本地后处理（转译 / 发布到 Download /
  /// 加片头 / 完成通知）。与串行泵解耦，可和下一个影视下载任务同时进行。
  /// 全程不联网，不占带宽；失败也不推翻已完成态，最差是「没加片头」。
  Future<void> _postProcess(DownloadTask t, bool announce) async {
    _postProcessing++;
    try {
      if (t.status == DownloadStatus.converting) await _convert(t);
      // 【第七十九轮】mp4 直链成片发布到公共 Download 目录，
      // 再在最终文件上加片头（片头只加一次，顺序不能反）。
      if (t.status == DownloadStatus.completed) {
        await _publishDirectMp4(t);
        if (!t.introAttached) await _attachIntro(t);
      }
      // 只有真正 completed 才发，暂停 / 失败 / 取消都不打扰用户。
      if (announce && t.status == DownloadStatus.completed) {
        _announceCompleted(t);
      }
    } catch (e) {
      // 后处理异常不把已下载好的成片判为失败，仅留个可读提示。
      if (t.status == DownloadStatus.converting) {
        t.status = DownloadStatus.completed;
        t.reconvertReady = true;
        t.message = '转译未完成 · 点「重新转译」即可，无需重新下载';
      }
    } finally {
      _postProcessing--;
      t.speedBps = 0;
      await _persist();
      _notify();
      // 最后一个后处理结束且队列已空时，才收尾前台服务与完成通知。
      if (_postProcessing == 0 && !_pumping) {
        await DownloadForeground.update(
          title: '全部任务已完成',
          percent: 100,
          speed: '',
          active: false,
        );
      }
      await _maybeStopForeground();
    }
  }

  /// 【第七十九轮】mp4 直链不转译后，成片原本留在应用私有 downloads
  /// 目录，用户去公共 Download 找不到。这里发布到与转译产物相同的目录
  /// `/storage/emulated/0/Download/{title}_{集号}.mp4`；写不进去（如未授予
  /// 所有文件访问权限）就静默保留私有目录成品，绝不丢文件。
  /// 历史已完成的任务在 restore 后也会走一遍，旧文件一样能找回来。
  Future<void> _publishDirectMp4(DownloadTask t) async {
    if (t.isBundle) return;
    final String src = t.outputPath.isNotEmpty ? t.outputPath : t.filePath;
    if (src.isEmpty || !src.toLowerCase().endsWith('.mp4')) return;
    final String dlDir = await FFmpegBridge.downloadDir();
    // 转译产物本来就在公共目录；重复发布也无害，直接跳过。
    if (src.startsWith(dlDir)) return;
    final File f = File(src);
    if (!await f.exists()) return;
    final int len = await f.length();
    if (len <= 0) return;
    final String name =
        '${FFmpegBridge.safeName('${t.title}_${t.episodeIndex + 1}')}.mp4';
    final String dst = '$dlDir/$name';
    try {
      final File out = File(dst);
      if (await out.exists()) await out.delete();
      await f.copy(dst);
      // 复制不完整就不删源、不改路径，避免把可用成片弄丢。
      if (!await out.exists() || await out.length() != len) return;
      await f.delete();
      t.filePath = dst;
      t.outputPath = dst;
      await _persist();
    } catch (_) {
      // 公共目录不可写：保留私有目录成品，路径不变。
    }
  }

  /// 【第七十九轮】启动时把历史已完成的私有目录 mp4 也补发到 Download。
  Future<void> publishExisting() async {
    for (final DownloadTask t in List<DownloadTask>.from(tasks)) {
      if (t.status == DownloadStatus.completed) {
        await _publishDirectMp4(t);
        // 【第八十三轮】上一版片头 time_base 不对，会产出「画面加速、
        // 后面黑屏只剩声音」的坏成片。启动补发时顺手体检一次：
        // 只有音视频时长差 > 2s 才会被判定并剪掉坏片头，正常片零开销。
        final String p = t.outputPath.isNotEmpty ? t.outputPath : t.filePath;
        if (t.introAttached && p.toLowerCase().endsWith('.mp4')) {
          try {
            if (await FFmpegBridge.repairBadIntro(p)) {
              t.outputPath = p;
              t.filePath = p;
              // 坏片头被剪掉后，用对齐参数重新补加，而不是留个没片头的正片。
              t.introAttached = false;
              t.message = '已完成 · 已修复片头时间戳';
              await _persist();
            }
          } catch (_) {}
        }
        // 【第八十四轮】上一版跳过加片头也落 introAttached=true，那批成片
        // 以及刚修复好的历史片都永远补不上。启动时统一体检补加一次。
        if (!t.introAttached) await _attachIntro(t);
      }
    }
  }

  /// 【第七十七轮】给已下载好的成片在最前面加片头。
  /// 找得到最终 mp4 才处理；拼接由 FFmpegBridge.prependIntro 保证
  /// 「原片不重编码、时间戳顺延、失败自动恢复」，这里只管状态与落盘。
  Future<void> _attachIntro(DownloadTask t) async {
    if (t.isBundle) return; // ZIP 打包任务里的单集已在各自完成时处理
    final String p = t.outputPath.isNotEmpty ? t.outputPath : t.filePath;
    if (p.isEmpty || !p.toLowerCase().endsWith('.mp4')) return;
    try {
      t.message = '正在添加片头…';
      _notify();
      final bool ok = await FFmpegBridge.prependIntro(p);
      // 【第八十四轮】上一版「无论成功与否都置 true」导致被三道防线
      // 跳过的成片再也不会补加片头。现在只有真加上才落标记，失败保留
      // false 并把原因写进 message，下次启动 publishExisting 会重试。
      if (ok) {
        t.introAttached = true;
        t.outputPath = p;
        t.filePath = p;
        t.message = '已完成 · 已添加片头';
      } else {
        t.introAttached = false;
        t.message = '已完成 · 片头未加（${FFmpegBridge.lastDiag}）';
      }
      await _persist();
    } catch (_) {
      t.introAttached = false;
      t.message = '已完成 · 片头未加（处理异常）';
    } finally {
      _notify();
    }
  }

  /// 完成通知 + 应用内弹窗事件（MainShell 订阅 completionNotice）。
  final ValueNotifier<String> completionNotice = ValueNotifier<String>('');
  final Set<String> _announced = <String>{};
  void _announceCompleted(DownloadTask t) {
    if (_announced.contains(t.id)) return;
    _announced.add(t.id);
    final String name = t.episodeName.isEmpty
        ? t.title
        : '${t.title} · ${t.episodeName}';
    const String ad = ''; // 【第六十一轮】下载不再去除广告，通知不带去广告文案
    unawaited(DownloadForeground.complete(
      title: '下载完成：$name',
      message: '视频已下载并转译完成$ad，可离线播放',
    ));
    completionNotice.value =
        '${DateTime.now().millisecondsSinceEpoch}|$name|$ad';
  }

  /// 下载完成后：调用内置 ffmpeg 把 .ts 转封装成 .mp4（-c copy，属性不变）
  Future<void> _convert(DownloadTask t) async {
    try {
      final out = await FFmpegBridge.convertTsToMp4(
        t.filePath,
        // 【第五十三轮】不再传远程清单：转译只读本地 .seg，零联网。
        offlinePlaylist: t.offlinePlaylistPath.isEmpty
            ? null
            : t.offlinePlaylistPath,
        concatList: t.concatPath.isEmpty ? null : t.concatPath,
        title: '${t.title}_${t.episodeIndex + 1}',
        knownDurationMs: t.durationMs,
        onProgress: (p, msg) {
          t.convertPercent = p;
          t.convertMessage = msg;
          t.message = msg;
          _notify();
        },
      );
      if (out != null && t.status == DownloadStatus.converting) {
        // 转译成功后才删分片与清单（之前在合并完就删了，concat 根本读不到）
        final String anyList =
            t.concatPath.isNotEmpty ? t.concatPath : t.localPlaylistPath;
        if (anyList.isNotEmpty) {
          try {
            await Directory(File(anyList).parent.path).delete(recursive: true);
          } catch (_) {}
        }
        t.concatPath = '';
        t.localPlaylistPath = '';
        t.offlinePlaylistPath = '';
        t.outputPath = out;
        t.filePath = out;
        t.convertPercent = 100;
        t.convertMessage = '转译完成';
        t.message = '转译完成 · 已保存到 Download';
        t.status = DownloadStatus.completed;
        t.reconvertReady = false;
      } else if (t.status == DownloadStatus.converting) {
        // 【第五十一轮】转译失败但分片与三份清单都还在，
        // 标记「待重新转译」，不把整条任务判为失败、不清空路径。
        t.message = '转译未完成 · 点「重新转译」即可，无需重新下载';
        t.status = DownloadStatus.completed;
        t.reconvertReady = true;
      }
    } catch (e) {
      if (t.status == DownloadStatus.converting) {
        t.convertMessage = '转译失败：$e';
        t.message = '转译失败 · 点「重新转译」即可，无需重新下载';
        t.status = DownloadStatus.completed;
        t.reconvertReady = true;
      }
    }
  }

  /// 【第五十一轮】转译中断后「只重新转译」：分片与冻结清单已在本地，
  /// 不重新抓清单、不重新下载任何分片。失败时若本地文件已缺失，
  /// 明确提示需要重新下载，不会静默重下。
  Future<void> reconvert(String id) async {
    final DownloadTask? t = _byId(id);
    if (t == null || !t.reconvertReady) return;
    final FrozenManifest? cp = await _readFrozen(t);
    if (cp == null) {
      t.reconvertReady = false;
      t.status = DownloadStatus.failed;
      t.message = '本地清单已丢失，需重新下载';
      await _persist();
      _notify();
      return;
    }
    try {
      await _rebuildTranscriptOnly(t, cp);
    } catch (e) {
      t.reconvertReady = false;
      t.status = DownloadStatus.failed;
      t.message = '无法重新转译：$e';
      await _persist();
      _notify();
      return;
    }
    t.status = DownloadStatus.converting;
    t.convertPercent = 0;
    t.convertMessage = '正在重新转译…';
    t.message = '正在重新转译…（复用已下载分片）';
    t.reconvertReady = false;
    await _persist();
    _notify();
    await DownloadForeground.requestPermission();
    await DownloadForeground.start();
    await _convert(t);
    if (t.status == DownloadStatus.completed && t.outputPath.isNotEmpty) {
      _announceCompleted(t);
    }
    await _persist();
    _notify();
    unawaited(_maybeStopForeground());
  }

  /// 【第五十一轮】只重建转译所需的三份清单，不联网、不下载任何分片。
  /// 依据冻结的原始清单按与 [_downloadAllSegments] 完全相同的
  /// 「序号 + URL 哈希」规则还原本地 .seg 路径，逐一校验后生成主清单 /
  /// 本地化清单 / concat 清单，并复用同一份可证明的剥离校验。
  Future<void> _rebuildTranscriptOnly(
      DownloadTask t, FrozenManifest cp) async {
    final Directory segDir = await _segDirOf(t);
    final Map<String, String> segFiles = <String, String>{};
    final Map<String, String> uriFiles = <String, String>{};
    final List<String> lines = const LineSplitter()
        .convert(cp.rawText)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    String range = '';
    int idx = 0;
    for (final String l in lines) {
      if (l.startsWith('#EXT-X-KEY') || l.startsWith('#EXT-X-MAP')) {
        final String? uri = RegExp(r'URI="([^"]+)"').firstMatch(l)?.group(1);
        if (uri != null) {
          final String abs = _resolve(cp.baseUrl, uri);
          final String p = '${segDir.path}/uri_${_segHash(abs)}.bin';
          uriFiles[uri] = p;
          uriFiles[abs] = p;
        }
      } else if (l.startsWith('#EXT-X-BYTERANGE')) {
        range = l;
      } else if (l.startsWith('#EXTINF:')) {
        range = '';
      } else if (!l.startsWith('#')) {
        final String spec = range.isEmpty ? l : '$l|$range';
        final String file = '${segDir.path}/${idx}-${_segHash(spec)}.seg';
        segFiles[spec] = file;
        final File f = File(file);
        if (!await f.exists() || await f.length() == 0) {
          throw StateError('分片不完整，需重新下载');
        }
        idx++;
        range = '';
      }
    }
    if (segFiles.isEmpty) throw StateError('冻结清单没有分片，需重新下载');
    // 【第五十六轮】重新转译时若上次是「放弃类空结论」，用新算法重判
    // 一次；分片与清单都还在本地，不会重新下载。
    cp = await _ensurePtsAds(t, cp, segDir, segFiles, lines);
    for (final String p in uriFiles.values.toSet()) {
      final File f = File(p);
      if (!await f.exists() || await f.length() == 0) {
        throw StateError('密钥/初始化段缺失，需重新下载');
      }
    }
    // 【第五十五轮】复用冻结的 PTS 判定结果，不重判、不重下。
    final String effectiveClean =
        M3u8AdFilter.dropSegmentsBySpec(cp.cleanText, cp.ptsAdSpecs.toSet());
    t.adRemoved = _kDownloadAdFree ? cp.removed + cp.ptsAdSpecs.length : 0;
    final String mainText = effectiveClean;
    final String localText =
        M3u8AdFilter.localizePlaylist(effectiveClean, segFiles, uriFiles);
    final List<String> transcript = _transcriptFiles(effectiveClean, segFiles);
    final Set<String> writtenFiles = CleanPlaylist.segmentsOf(localText).toSet();
    final Set<String> cleanFiles = transcript.toSet();
    final Set<String> adFiles = segFiles.values.toSet().difference(cleanFiles);
    if (writtenFiles.length != cleanFiles.length ||
        writtenFiles.difference(cleanFiles).isNotEmpty ||
        writtenFiles.intersection(adFiles).isNotEmpty) {
      throw StateError('本地清单校验失败（缺分片，已阻止转译）');
    }
    final File local = File('${segDir.path}/local.m3u8');
    await local.writeAsString(mainText, flush: true);
    t.localPlaylistPath = local.path;
    final File offline = File('${segDir.path}/local_offline.m3u8');
    await offline.writeAsString(localText, flush: true);
    t.offlinePlaylistPath = offline.path;
    final int cleanMs = _extinfTotalMs(effectiveClean);
    if (cleanMs > 0) t.durationMs = cleanMs;
    final StringBuffer list = StringBuffer();
    for (final String p in transcript) {
      if (adFiles.contains(p)) {
        throw StateError('降级清单混入非清单分片：$p（已阻止转译）');
      }
      list.writeln("file '$p'");
    }
    final File concat = File('${segDir.path}/concat.txt');
    await concat.writeAsString(list.toString(), flush: true);
    t.concatPath = concat.path;
    t.filePath = local.path;
    t.message = '清单已重建 · 准备重新转译（复用 ${segFiles.length} 个分片）';
  }

  /// 直链（mp4 等）：服务器支持 Range 且设置了多线程时，按线程数分段并行下载；
  /// 不支持则回退单线程断点续传。
  /// 【第八十二轮】国内连 TikTok/Akamai 单文件 MP4 偶发 Connection reset。
  /// 外层整段重试 3 次：每次重新探测长度、重新读已落盘字节数，从断点
  /// 续传，不会把已下载的部分重复写入；单次连接/接收超时 15s。
  /// 暂停/取消不重试，立即抛出让状态机收敛。
  Future<void> _downloadDirect(DownloadTask t, CancelToken token) async {
    int attempt = 0;
    while (true) {
      try {
        await _downloadDirectOnce(t, token);
        return;
      } catch (e) {
        if (token.isCancelled ||
            (e is DioException && e.type == DioExceptionType.cancel) ||
            attempt >= _directMaxRetries) {
          rethrow;
        }
        attempt++;
        t.message = '连接中断，重试 $attempt/$_directMaxRetries…';
        t.speedBps = 0;
        _notify();
        await Future<void>.delayed(Duration(milliseconds: 400 * attempt));
      }
    }
  }

  /// 【第九十三轮】并行分段不可用 / 长时间零进度：立刻降级单线程流式，
  /// 不再让 8 路请求干等 15s×4 重试，也不再把已下载的分段重下。
  Future<void> _downloadDirectOnce(DownloadTask t, CancelToken token) async {
    final threads = await _fullSpeedThreads();
    final part = File(await _partPath(t));
    int existing = 0;
    if (await part.exists()) existing = await part.length();

    // 先探测总长度 + 是否支持 Range
    int total = 0;
    bool rangeOk = false;
    try {
      final head = await _dio.head(
        t.url,
        cancelToken: token,
        options: Options(
          headers: {'User-Agent': _ua, 'Accept': '*/*'},
          responseType: ResponseType.plain,
          connectTimeout: _directTimeout,
          receiveTimeout: _directTimeout,
        ),
      );
      total = int.tryParse(head.headers['content-length']?.first ?? '') ?? 0;
      final ar = head.headers['accept-ranges']?.first ?? '';
      rangeOk = total > 1024 * 1024 && ar.toLowerCase() == 'bytes';
    } catch (_) {}

    if (rangeOk && threads > 1) {
      try {
        await _downloadDirectParallel(t, token, part, total, threads);
      } on _ParallelFallback catch (e) {
        if (token.isCancelled) rethrow;
        // 干净降级：清掉不完整残留，从头走单线程流式（实时进度 + 断点续传）。
        await _clearSegmentParts(t.id);
        if (await part.exists()) await part.delete();
        t.downloadedBytes = 0;
        t.percent = 0;
        t.speedBps = 0;
        t.totalBytes = total;
        t.message = '并行不可用，已切单线程续传（${e.reason}）';
        _notify();
        await _downloadDirectSingle(t, token, part, 0);
        // 服务器不给 content-length 时，保留 HEAD 探测到的总大小，
        // 否则卡片会显示「0 B / 未知大小」而不是 603 MB。
        if (t.totalBytes <= 0) t.totalBytes = total;
      }
    } else {
      await _downloadDirectSingle(t, token, part, existing);
    }

    final ext = _extOf(t.url);
    final finalFile = File(await _finalPath(t, ext));
    if (await finalFile.exists()) await finalFile.delete();
    await part.rename(finalFile.path);
    t.filePath = finalFile.path;
    t.totalBytes = await finalFile.length();
  }

  /// 清掉某任务的所有分段临时文件（降级单线程前用）。
  Future<void> _clearSegmentParts(String id) async {
    try {
      final d = await dir;
      await for (final e in d.list()) {
        if (e is File && e.path.contains('seg_${id}_') &&
            e.path.endsWith('.bin')) {
          try {
            await e.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<void> _downloadDirectSingle(
      DownloadTask t, CancelToken token, File part, int existing) async {
    final resp = await _dio.get<ResponseBody>(
      t.url,
      cancelToken: token,
      options: Options(
        responseType: ResponseType.stream,
        connectTimeout: _directTimeout,
        receiveTimeout: _directTimeout,
        headers: {
          'User-Agent': _ua,
          'Accept': '*/*',
          if (existing > 0) 'Range': 'bytes=$existing-',
        },
      ),
    );
    if (resp.statusCode != 200 && resp.statusCode != 206) {
      throw DioException(
          requestOptions: resp.requestOptions,
          response: resp,
          message: 'HTTP ${resp.statusCode}');
    }
    final len = int.tryParse(resp.headers['content-length']?.first ?? '') ?? 0;
    t.totalBytes = (resp.statusCode == 206 ? existing : 0) + (len > 0 ? len : 0);
    t.downloadedBytes = existing;
    t.message = '正在下载…';
    await _streamTo(resp, part, t, existing, null);
  }

  /// 【第九十三轮】8 段 Range 并行，但不再「整段写完才记进度」：
  ///  * 每收到一个 chunk 就累计 downloadedBytes / speedBps / percent；
  ///  * 已完整落盘的分段直接复用，重试不重下已完成的段；
  ///  * 服务器忽略 Range / 403 / 416 / 8 秒零进度 → 抛 _ParallelFallback
  ///    立刻降级单线程，避免「0 B / 0% 一直不动」。
  Future<void> _downloadDirectParallel(DownloadTask t, CancelToken token,
      File part, int total, int threads) async {
    final chunk = (total / threads).ceil();
    final parts = <File>[];
    t.totalBytes = total;
    t.message = '正在下载… $threads 线程';

    int cursor = 0;
    final ranges = <List<int>>[];
    while (cursor < total) {
      final e = (cursor + chunk - 1).clamp(0, total - 1);
      ranges.add([cursor, e]);
      cursor = e + 1;
    }

    final dirPath = (await dir).path;
    for (var i = 0; i < ranges.length; i++) {
      parts.add(File('$dirPath/seg_${t.id}_$i.bin'));
    }

    // 已完整落盘的分段直接复用；不完整的删掉重下。
    int doneBytes = 0;
    final pending = <int>[];
    for (var i = 0; i < ranges.length; i++) {
      final want = ranges[i][1] - ranges[i][0] + 1;
      final f = parts[i];
      final has = await f.exists() ? await f.length() : 0;
      if (has == want) {
        doneBytes += has;
      } else {
        if (await f.exists()) await f.delete();
        pending.add(i);
      }
    }
    t.downloadedBytes = doneBytes;
    t.percent = (doneBytes * 100 ~/ total).clamp(0, 100);
    t.speedBps = 0;
    _notify();

    // 局部 token：零进度看门狗只掐分段请求，不影响任务自身的暂停/取消。
    final segToken = CancelToken();
    int lastBytes = doneBytes;
    int idleTicks = 0;
    bool noProgress = false;
    final Timer watchdog =
        Timer.periodic(const Duration(seconds: 2), (tm) {
      if (token.isCancelled) {
        if (!segToken.isCancelled) segToken.cancel('任务暂停');
        return;
      }
      if (t.downloadedBytes > lastBytes) {
        lastBytes = t.downloadedBytes;
        idleTicks = 0;
      } else {
        idleTicks++;
        if (idleTicks >= 4 && !noProgress) {
          noProgress = true;
          segToken.cancel('并行零进度');
        }
      }
    });

    int lastTick = DateTime.now().millisecondsSinceEpoch;
    int since = 0;
    void onChunk(int n) {
      if (token.isCancelled) {
        if (!segToken.isCancelled) segToken.cancel('任务暂停');
        return;
      }
      t.downloadedBytes += n;
      since += n;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastTick >= 500) {
        t.speedBps = (since * 1000 / (now - lastTick)).round();
        since = 0;
        lastTick = now;
        t.percent = (t.downloadedBytes * 100 ~/ total).clamp(0, 100);
        t.message = '正在下载… $threads 线程';
        _notify();
      }
    }

    try {
      // 分批并发，避免一次开过多连接把内存打满
      const wave = 8;
      for (var base = 0; base < pending.length; base += wave) {
        final end = (base + wave).clamp(0, pending.length);
        await Future.wait(List.generate(end - base, (k) async {
          final i = pending[base + k];
          final r = ranges[i];
          final resp = await _withRetry<Response<ResponseBody>>(() async {
            return _dio.get<ResponseBody>(
              t.url,
              cancelToken: segToken,
              options: Options(
                responseType: ResponseType.stream,
                connectTimeout: _directTimeout,
                receiveTimeout: _directTimeout,
                headers: {
                  'User-Agent': _ua,
                  'Accept': '*/*',
                  'Range': 'bytes=${r[0]}-${r[1]}',
                },
              ),
            );
          }, segToken);
          // 返回 200 说明服务器忽略了 Range（会重复写整片），必须降级。
          if (resp.statusCode != 206) {
            throw _ParallelFallback('分段 ${i + 1} HTTP ${resp.statusCode}');
          }
          final f = parts[i];
          final sink = f.openWrite();
          try {
            await for (final c in resp.data!.stream) {
              sink.add(c);
              onChunk(c.length);
            }
            await sink.flush();
            await sink.close();
          } catch (_) {
            try {
              await sink.close();
            } catch (_) {}
            rethrow;
          }
        }));
      }

      // 长度校验：不完整就当网络中断，交给外层重试（已完成段会复用）。
      for (var i = 0; i < ranges.length; i++) {
        final want = ranges[i][1] - ranges[i][0] + 1;
        final got = await parts[i].exists() ? await parts[i].length() : 0;
        if (got != want) {
          throw StateError('分段 ${i + 1} 不完整（$got/$want）');
        }
      }

      // 合并阶段字节数不再增长，先停看门狗，避免被误判成「零进度」而降级重下。
      watchdog.cancel();

      // 按 Range 顺序流式合并，不把 600MB 整段读进内存。
      if (await part.exists()) await part.delete();
      final sink = part.openWrite(mode: FileMode.append);
      for (final f in parts) {
        await for (final c in f.openRead()) {
          sink.add(c);
        }
      }
      await sink.flush();
      await sink.close();
      for (final f in parts) {
        try {
          await f.delete();
        } catch (_) {}
      }
      t.downloadedBytes = total;
      t.percent = 99;
      t.message = '正在合并分段…';
      _notify();
    } catch (e) {
      if (token.isCancelled) rethrow;
      if (e is _ParallelFallback) {
        if (!segToken.isCancelled) segToken.cancel('并行降级');
        await Future<void>.delayed(const Duration(milliseconds: 250));
        rethrow;
      }
      if (noProgress) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        throw _ParallelFallback('并行 8 秒零进度');
      }
      rethrow;
    } finally {
      watchdog.cancel();
    }
  }

  Future<void> _streamTo(Response<ResponseBody> resp, File part,
      DownloadTask t, int existing, void Function(int)? onBytes) async {
    final sink = part.openWrite(mode: FileMode.append);
    int lastTick = DateTime.now().millisecondsSinceEpoch;
    int since = 0;
    int lastNotify = 0;
    await for (final c in resp.data!.stream) {
      sink.add(c);
      t.downloadedBytes += c.length;
      since += c.length;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastTick >= 500) {
        t.speedBps = (since * 1000 / (now - lastTick)).round();
        since = 0;
        lastTick = now;
        if (t.totalBytes > 0) {
          t.percent = (t.downloadedBytes * 100 ~/ t.totalBytes).clamp(0, 100);
        }
        t.message = '正在下载…';
      }
      if (now - lastNotify > 200) {
        lastNotify = now;
        _notify();
      }
    }
    await sink.flush();
    await sink.close();
  }

  /// m3u8：兼容主清单嵌套一层；#EXT-X-KEY METHOD=AES-128 自动取密钥解密。
  ///
  /// 【第四十八轮 A+B 融合】抓清单与播放页仍共用同一 `_fetch` /
  /// `_absolutize`，但下载侧抓的是**原始**清单：先下全部分片，再按冻结
  /// 标记在本地剥离广告、生成 HLS 本地化清单交给 ffmpeg。
  /// 旧版（第四十一/四十二轮）下载侧直接拿「剥离后清单」建队列，
  /// 滑动窗口 / 时效签名 / BYTERANGE / MAP 等语义丢失，正是
  /// 「播放时没事、一下载就少画面」的根因。
  Future<void> _downloadM3u8(DownloadTask t, CancelToken token) async {
    // 【第四十九轮】冻结「原始清单 + 播放页同款干净清单」，先下**全部**
    // 分片；剥离只在下载完成后、生成转译清单时应用。
    t.message = '正在准备清单…';
    _notify();
    FrozenManifest? cp = await _readFrozen(t);
    if (cp == null) {
      // 确实要重抓：先清掉旧分片缓存，避免新旧清单的 $i-hash 互相
      // 复用（同一索引可能对应完全不同的分片）。
      final Directory segDir = await _segDirOf(t);
      if (await segDir.exists()) await segDir.delete(recursive: true);
      // 【第六十一轮】下载不去广告：原始清单即转译清单，全部分片一片不删。
      // 在线播放的去广告链路（_cleanOne/prepare）完全不受影响。
      final RawPlaylist rp = await M3u8AdFilter.fetchRawForDownload(
          t.url, adFree: _kDownloadAdFree);
      final String cleanText = rp.cleanText;
      final AdMarkResult mark =
          M3u8AdFilter.markAdSegments(rp.text, cleanText);
      cp = FrozenManifest(
        rawText: rp.text,
        cleanText: cleanText,
        baseUrl: rp.baseUrl,
        adUrls: mark.adUrls,
        removed: mark.removed,
        reason: '',
        serverRemoved: 0,
        serverPath: '',
      );
      t.adReason = '';
      await _freeze(t, cp);
      final int n = CleanPlaylist.segmentsOf(cp.rawText).length;
      t.message = '清单检查完成 · 待下载 $n 个分片';
    } else {
      t.message = '断点续传 · 复用已冻结清单（${CleanPlaylist.segmentsOf(cp.rawText).length} 个分片）';
    }
    t.adRemoved = 0;
    _notify();
    await _downloadAllSegments(t, cp, token);
  }

  /// 【第四十八轮 A+B 融合】
  /// 1) HLS 感知解析冻结的**原始**清单，BYTERANGE / MAP / KEY / IV / 序号
  ///    全部带进队列；2) 下载**全部**分片（广告片也在内）到本地，原子落盘；
  /// 3) 数据全在本地后按冻结标记生成 HLS 本地化清单（已剥离广告，URI
  ///    全部指向本地文件）；4) 另写 concat.txt 作降级。
  /// ffmpeg 主路径读本地化清单，HLS demuxer 与在线播放器同语义。
  Future<void> _downloadAllSegments(
      DownloadTask t, FrozenManifest cp, CancelToken token) async {
    final Directory segDir = await _segDirOf(t);
    await segDir.create(recursive: true);
    final List<String> lines = const LineSplitter()
        .convert(cp.rawText)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    final Set<String> adSet = cp.adUrls.toSet();
    final Map<String, String> segFiles = <String, String>{};
    final Map<String, String> uriFiles = <String, String>{};
    final List<_SegItem> items = <_SegItem>[];
    final Set<String> uriToFetch = <String>{};
    int mediaSeq = 0;
    int totalDurationMs = 0;
    String? keyUrl;
    Uint8List? ivBytes;
    String range = '';

    for (final String l in lines) {
      if (l.startsWith('#EXT-X-MEDIA-SEQUENCE')) {
        mediaSeq = int.tryParse(l.split(':').last.trim()) ?? 0;
      } else if (l.startsWith('#EXT-X-KEY')) {
        final String method =
            RegExp(r'METHOD=([^,]+)').firstMatch(l)?.group(1) ?? '';
        final String? uri = RegExp(r'URI="([^"]+)"').firstMatch(l)?.group(1);
        if (method == 'AES-128' && uri != null) {
          final String abs = _resolve(cp.baseUrl, uri);
          keyUrl = abs;
          uriToFetch.add(abs);
          uriFiles[uri] = abs;
          final String? ivStr =
              RegExp(r'IV=0x([0-9A-Fa-f]+)').firstMatch(l)?.group(1);
          ivBytes = ivStr != null ? _hexToBytes(ivStr) : null;
        } else {
          keyUrl = null;
          ivBytes = null;
        }
      } else if (l.startsWith('#EXT-X-MAP')) {
        final String? uri = RegExp(r'URI="([^"]+)"').firstMatch(l)?.group(1);
        if (uri != null) {
          final String abs = _resolve(cp.baseUrl, uri);
          uriToFetch.add(abs);
          uriFiles[uri] = abs;
        }
      } else if (l.startsWith('#EXT-X-BYTERANGE')) {
        range = l;
      } else if (l.startsWith('#EXTINF:')) {
        range = ''; // BYTERANGE 只在本片 EXTINF 之后有效
        // 累加原始清单全部分片时长；剥离后的真实分母由干净清单单独算。
        final double v =
            double.tryParse(l.substring(8).split(',').first.trim()) ?? 0;
        totalDurationMs += (v * 1000).round();
      } else if (!l.startsWith('#')) {
        final String spec = range.isEmpty ? l : '$l|$range';
        final String name = '${items.length}-${_segHash(spec)}.seg';
        final String file = '${segDir.path}/$name';
        segFiles[spec] = file;
        int? rangeLen;
        int? rangeOff;
        if (range.isNotEmpty) {
          final List<String> p = range.split(':').last.trim().split('@');
          rangeLen = int.tryParse(p[0].trim());
          if (p.length > 1) rangeOff = int.tryParse(p[1].trim());
        }
        items.add(_SegItem(
          file: file,
          url: _resolve(cp.baseUrl, l),
          spec: spec,
          keyUrl: keyUrl,
          ivOverride: ivBytes,
          seq: mediaSeq + items.length,
          rangeLen: rangeLen,
          rangeOff: rangeOff,
          // BYTERANGE 片不参与广告标记（同 URL 多 range 会误伤正片），
          // 宁可少去广告，绝不删正片。
          isAd: range.isEmpty && adSet.contains(l),
        ));
        range = '';
      }
    }
    if (items.isEmpty) throw StateError('m3u8 中没有分片');

    // KEY / MAP 资源本地化（同一地址只取一次，原子落盘）
    final Map<String, Uint8List> keyCache = <String, Uint8List>{};
    for (final String u in uriToFetch) {
      final File f = File('${segDir.path}/uri_${_segHash(u)}.bin');
      uriFiles[u] = f.path;
      if (!await f.exists() || await f.length() == 0) {
        final Uint8List data = await _fetchBytes(u, token);
        final File tmp = File('${f.path}.tmp');
        await tmp.writeAsBytes(data, flush: true);
        if (await f.exists()) await f.delete();
        await tmp.rename(f.path);
      }
      keyCache[u] = await f.readAsBytes();
    }
    // 清单里 URI 原文（相对路径）也要能映射到本地文件
    for (final MapEntry<String, String> e in List<MapEntry<String, String>>.of(uriFiles.entries)) {
      if (e.value.endsWith('.bin') && e.key.startsWith('http')) continue;
      final String abs = _resolve(cp.baseUrl, e.key);
      if (uriFiles.containsKey(abs)) uriFiles[e.key] = uriFiles[abs]!;
    }

    final int threads = await _fullSpeedThreads();
    final int markedAds = items.where((_SegItem e) => e.isAd).length;
    t.segTotal = items.length;
    t.durationMs = totalDurationMs;
    t.message = _kDownloadAdFree
        ? '共 ${items.length} 个分片（已标记 $markedAds 个广告片）· $threads 线程'
        : '共 ${items.length} 个分片 · $threads 线程';
    _notify();

    int done = 0;
    int lastTick = DateTime.now().millisecondsSinceEpoch;
    int bytesSinceTick = 0;
    int writtenBefore = 0;

    // 每批 threads 个并发拉取；内容寻址 + 原子落盘，断点续传跳过已完成片
    for (var base = 0; base < items.length; base += threads) {
      final int end = (base + threads).clamp(0, items.length);
      await Future.wait(List.generate(end - base, (k) async {
        final int i = base + k;
        final _SegItem it = items[i];
        final File segFile = File(it.file);
        if (await segFile.exists() && await segFile.length() > 0) return;
        Uint8List data = await _fetchSegBytes(it, token);
        final String? ku = it.keyUrl;
        if (ku != null && keyCache.containsKey(ku)) {
          final Uint8List kb = keyCache[ku]!;
          final Uint8List iv = it.ivOverride ?? _seqIv(it.seq);
          final crypter = enc.Encrypter(
            enc.AES(enc.Key(kb), mode: enc.AESMode.cbc, padding: 'PKCS7'),
          );
          data = Uint8List.fromList(
            crypter.decryptBytes(enc.Encrypted(data), iv: enc.IV(iv)),
          );
        }
        final File tmp = File('${it.file}.tmp');
        await tmp.writeAsBytes(data, flush: true);
        if (await segFile.exists()) await segFile.delete();
        await tmp.rename(segFile.path);
      }));

      for (var i = base; i < end; i++) {
        final int len = await File(items[i].file).length();
        done++;
        writtenBefore += len;
        t.segDone = done;
        t.downloadedBytes = writtenBefore;
        bytesSinceTick += len;
        t.percent = (done * 100 ~/ items.length).clamp(0, 100);
      }
      final int now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastTick >= 400) {
        t.speedBps = (bytesSinceTick * 1000 / (now - lastTick)).round();
        bytesSinceTick = 0;
        lastTick = now;
        t.message = '分片 $done / ${items.length} · $threads 线程';
        _notify();
      }
    }

    // ---- 下载完成，此刻才应用剥离 ----
    // 【第五十五轮 A 方案】内容级 PTS 检测：分片已全部在本地（AES 已
    // 解密），解析每片首个 PES 的 33bit PTS，与 #EXTINF 累加的期望
    // 时间线比对。广告段自带独立 PTS 轴，形成「夹在两个变化点之间的
    // 短平台」，正是网页端删掉 DISC 后播放器丢弃的那一段。
    // 不依赖广告 URL 特征、不依赖广告秒数、不挑源与集数。
    // 判定结果回写冻结清单，断点续传 / 重新转译复用，绝不重判。
    cp = await _ensurePtsAds(t, cp, segDir, segFiles, lines);
    final Set<String> ptsSpecs = cp.ptsAdSpecs.toSet();
    t.adRemoved = _kDownloadAdFree ? cp.removed + ptsSpecs.length : 0;
    _notify();

    // PTS 冲突的分片从清单里剔除后才进入转译。cleanText 与播放页
    // 同源，但网页端默认规则只删 DISC 行（关键字常命中 0 片），
    // 所以这一步才是真正把广告从成片里拿掉的那一刀。
    final String effectiveClean =
        M3u8AdFilter.dropSegmentsBySpec(cp.cleanText, ptsSpecs);
    final String mainText = effectiveClean;
    final String localText = M3u8AdFilter.localizePlaylist(
        effectiveClean, segFiles, uriFiles);

    // 【第四十九轮】可证明的剥离校验：转译清单里的分片必须且只能是
    // cleanText 的分片，其余已下载文件一律视为广告片不得进入转译。
    // 按「URL + 本片 BYTERANGE」的 spec 口径算，否则同 URL 多 range
    // 的源会把 cleanFiles 算空，误报并阻止转译（r49 首版踩过）。
    // 这样「下全部分片」与「转译只吃正片」被硬绑定，
    // ffmpeg 无论走主路径还是 concat 降级，都不可能把广告写进 MP4。
    final List<String> transcript = _transcriptFiles(effectiveClean, segFiles);
    final Set<String> writtenFiles = CleanPlaylist.segmentsOf(localText).toSet();
    final Set<String> cleanFiles = transcript.toSet();
    final Set<String> adFiles =
        items.map((_SegItem e) => e.file).toSet().difference(cleanFiles);
    if (writtenFiles.length != cleanFiles.length ||
        writtenFiles.difference(cleanFiles).isNotEmpty ||
        writtenFiles.intersection(adFiles).isNotEmpty) {
      throw StateError('转译清单校验失败（缺分片，已阻止转译）');
    }

    final File local = File('${segDir.path}/local.m3u8');
    await local.writeAsString(mainText, flush: true);
    t.localPlaylistPath = local.path;

    // 第二层：同一份 cleanText 的本地化版本（分片/KEY/MAP 指向 .seg）
    final File offline = File('${segDir.path}/local_offline.m3u8');
    await offline.writeAsString(localText, flush: true);
    t.offlinePlaylistPath = offline.path;

    // 转译进度分母用**剥离后**清单的 #EXTINF 累加，才是真实成片时长
    final int cleanMs = _extinfTotalMs(effectiveClean);
    if (cleanMs > 0) t.durationMs = cleanMs;

    // 降级 concat demuxer 清单：与本地化清单**同一份 transcript 真源**，
    // 不再自己重新解析 cleanText（BYTERANGE 口径曾两次分叉）。
    final StringBuffer list = StringBuffer();
    for (final String p in transcript) {
      if (adFiles.contains(p)) {
        throw StateError('降级清单混入非清单分片：$p（已阻止转译）');
      }
      list.writeln("file '$p'");
    }
    final File concat = File('${segDir.path}/concat.txt');
    await concat.writeAsString(list.toString(), flush: true);
    t.concatPath = concat.path;

    t.filePath = local.path;
    t.totalBytes = writtenBefore;
    // 分片目录要留到转译完成，本地化清单与 concat 都指着它
  }

  /// 【第五十六轮】下载完成后 / 重新转译前统一跑一次内容级检测。
  /// 分片已在本地，只读前 96KB 解析 PTS 与编码指纹，不联网、不重下。
  /// 可信空结论（明确无广告段）才固化；放弃类结论只记诊断原因，
  /// 下次「重新转译」会重判，避免一次误放弃毁掉整集。
  Future<FrozenManifest> _ensurePtsAds(DownloadTask t, FrozenManifest cp,
      Directory segDir, Map<String, String> segFiles, List<String> lines) async {
    // 【第六十一轮】下载侧不再做内容级去广告检测：不读分片、不判定、
    // 不写 pts_ads.json、不写诊断原因，全部分片原样进入转译。
    if (!_kDownloadAdFree) return cp;
    if (cp.ptsAdSpecs.isNotEmpty) return cp;
    // 【第五十七轮】服务端已给出判定（删了片）→ 以服务端为准，
    // 不再跑客户端检测叠加，避免两套规则互相覆盖、误删正片。
    if (cp.serverRemoved > 0) {
      t.adReason = cp.reason.isNotEmpty
          ? cp.reason
          : '服务端过滤已剥离 ${cp.serverRemoved} 片';
      return cp;
    }
    final File doneFile = _ptsDoneFile(segDir);
    if (cp.reDetect && await doneFile.exists()) {
      try { await doneFile.delete(); } catch (_) {}
    }
    if (!cp.reDetect && await doneFile.exists()) {
      final _PtsDone done = await _readPtsDone(segDir);
      t.adReason = done.reason;
      return cp.withPtsAdSpecs(done.specs);
    }
    final List<PtsSample> samples = <PtsSample>[];
    for (final MapEntry<String, String> e in segFiles.entries) {
      samples.add(PtsSample(
          spec: e.key,
          file: e.value,
          durationMs: _segDurationMs(lines, e.key)));
    }
    final PtsAdResult pr = await PtsAdDetector.detect(samples);
    t.adReason = pr.reason;
    await _writePtsDone(segDir, pr.adSpecs.toList(), pr.reason,
        conclusive: pr.conclusive);
    final FrozenManifest next = cp.withPtsAdSpecs(pr.adSpecs.toList());
    if (pr.conclusive) await _freeze(t, next);
    if (pr.adSpecs.isNotEmpty) {
      t.message = '内容级剥离：${pr.reason}';
      _notify();
    }
    return next;
  }

  /// 【第五十五轮】PTS 判定结果单独落一份标记文件：
  /// 冻结清单还没回写就中断时，也不会在续传时重新判定。
  File _ptsDoneFile(Directory segDir) => File('${segDir.path}/pts_ads.json');

  Future<void> _writePtsDone(Directory segDir, List<String> specs,
      String reason, {bool conclusive = true}) async {
    // 【第五十六轮】放弃类结论绝不固化：否则该集再也不会重判，
    // 表现为「有时候能去广告、有时候不能」。
    if (!conclusive) return;
    try {
      final File f = _ptsDoneFile(segDir);
      final File tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(<String, dynamic>{
        'specs': specs,
        'reason': reason,
        'conclusive': true,
      }), flush: true);
      await tmp.rename(f.path);
    } catch (_) {}
  }

  Future<_PtsDone> _readPtsDone(Directory segDir) async {
    try {
      final File f = _ptsDoneFile(segDir);
      if (!await f.exists()) return const _PtsDone(<String>[], '');
      final Map<String, dynamic> m =
          jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return _PtsDone(
          ((m['specs'] ?? const <dynamic>[]) as List)
              .map((dynamic e) => e.toString())
              .toList(),
          (m['reason'] ?? '') as String,
          conclusive: (m['conclusive'] ?? true) as bool);
    } catch (_) {
      return const _PtsDone(<String>[], '');
    }
  }

  /// 从冻结清单里取某个 spec 的 `#EXTINF` 时长（毫秒）。
  static int _segDurationMs(List<String> lines, String spec) {
    final String url = spec.split('|').first;
    for (int i = 0; i < lines.length; i++) {
      if (lines[i].trim() == url && i > 0) {
        for (int j = i - 1; j >= 0 && i - j <= 4; j--) {
          final String t = lines[j].trim();
          if (t.startsWith('#EXTINF:')) {
            return ((double.tryParse(t.substring(8).split(',').first.trim()) ?? 0)
                    * 1000)
                .round();
          }
          if (t.isNotEmpty && !t.startsWith('#')) break;
        }
      }
    }
    return 0;
  }

  /// 【第四十九轮】按「URL + 本片 BYTERANGE」的 spec 口径，把干净清单
  /// 映射成**有序**的本地分片文件列表。本地化清单校验、降级 concat
  /// 清单、广告文件集合三者共用这一份真源，杜绝解析分叉。
  static List<String> _transcriptFiles(
      String cleanText, Map<String, String> segFiles) {
    final List<String> out = <String>[];
    String range = '';
    for (final String l in const LineSplitter().convert(cleanText)) {
      final String t = l.trim();
      if (t.isEmpty) continue;
      if (t.startsWith('#EXTINF:')) {
        range = '';
        continue;
      }
      if (t.startsWith('#EXT-X-BYTERANGE')) {
        range = t;
        continue;
      }
      if (t.startsWith('#')) continue;
      final String spec = range.isEmpty ? t : '$t|$range';
      final String? p = segFiles[spec];
      if (p == null) throw StateError('干净清单缺少本地文件：$spec');
      out.add(p);
      range = '';
    }
    return out;
  }

  /// 累加清单里 #EXTINF 的时长（毫秒），用于 ffmpeg 转译进度分母。
  static int _extinfTotalMs(String text) {
    int ms = 0;
    for (final String l in const LineSplitter().convert(text)) {
      final String t = l.trim();
      if (!t.startsWith('#EXTINF:')) continue;
      final double v = double.tryParse(t.substring(8).split(',').first.trim()) ?? 0;
      ms += (v * 1000).round();
    }
    return ms;
  }

  /// BYTERANGE 分片按 Range 请求单独落盘；普通分片走 _fetchBytes。
  Future<Uint8List> _fetchSegBytes(_SegItem it, CancelToken token) {
    if (it.rangeLen == null) return _fetchBytes(it.url, token);
    return _withRetry<Uint8List>(() async {
      final int off = it.rangeOff ?? 0;
      final int end = off + it.rangeLen! - 1;
      final Response<ResponseBody> r = await _dio.get<ResponseBody>(
        it.url,
        cancelToken: token,
        options: Options(
          responseType: ResponseType.stream,
          headers: <String, String>{
            'User-Agent': _ua,
            'Accept': '*/*',
            'Range': 'bytes=$off-$end',
          },
        ),
      );
      final BytesBuilder builder = BytesBuilder(copy: false);
      await for (final c in r.data!.stream) {
        builder.add(c);
      }
      return builder.takeBytes();
    }, token);
  }

  /// 失败自动重试三次（共 4 次尝试）：网络抖动 / 源站 5xx / 连接重置
  /// 都能自愈。取消（暂停、删除任务）不重试，立即抛出让状态机收敛。
  /// 退避 400 / 800 / 1200ms，避免瞬间把源站打爆。
  Future<T> _withRetry<T>(Future<T> Function() fn, CancelToken token) async {
    const int attempts = 4;
    Object? last;
    for (int i = 0; i < attempts; i++) {
      try {
        return await fn();
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel || token.isCancelled) rethrow;
        last = e;
      } catch (e) {
        if (token.isCancelled) rethrow;
        last = e;
      }
      if (i < attempts - 1) {
        await Future<void>.delayed(Duration(milliseconds: 400 * (i + 1)));
      }
    }
    throw last ?? StateError('请求失败');
  }

  Future<Uint8List> _fetchBytes(String url, CancelToken token) =>
      _withRetry<Uint8List>(() async {
        final r = await _dio.get<ResponseBody>(
          url,
          cancelToken: token,
          options: Options(
            responseType: ResponseType.stream,
            // 【第八十二轮】分片请求同样 15s 超时，连接重置由
            // _withRetry 的 3 次重试兜住，不再干等 60s。
            connectTimeout: _directTimeout,
            receiveTimeout: _directTimeout,
            headers: {'User-Agent': _ua, 'Accept': '*/*'},
          ),
        );
        final builder = BytesBuilder(copy: false);
        await for (final c in r.data!.stream) {
          builder.add(c);
        }
        return builder.takeBytes();
      }, token);

  /// 32 位 FNV-1a，输出定长 8 位 hex。跨进程稳定、无需额外依赖，
  /// 只用于给分片缓存文件名绑定 URL，不参与任何正确性判断。
  static String _segHash(String s) {
    int h = 0x811c9dc5;
    for (final int c in utf8.encode(s)) {
      h = ((h ^ c) * 0x01000193) & 0x7fffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  static String _resolve(String base, String ref) {
    if (ref.startsWith('http://') || ref.startsWith('https://')) return ref;
    return Uri.parse(base).resolve(ref).toString();
  }

  static Uint8List _hexToBytes(String hex) {
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static Uint8List _seqIv(int seq) {
    final iv = Uint8List(16);
    final bd = ByteData.sublistView(iv);
    bd.setUint64(8, seq);
    return iv;
  }

  static String _extOf(String url) {
    final path = Uri.parse(url).path.toLowerCase();
    if (path.endsWith('.mp4')) return '.mp4';
    if (path.endsWith('.mkv')) return '.mkv';
    if (path.endsWith('.flv')) return '.flv';
    if (path.endsWith('.ts')) return '.ts';
    return '.mp4';
  }
}

/// 网速 / 体积格式化
String formatSpeed(int bps) {
  if (bps <= 0) return '0 B/s';
  if (bps < 1024) return '$bps B/s';
  if (bps < 1024 * 1024) return '${(bps / 1024).toStringAsFixed(1)} KB/s';
  return '${(bps / 1024 / 1024).toStringAsFixed(1)} MB/s';
}

String formatBytes(int b) {
  if (b <= 0) return '0 B';
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
  if (b < 1024 * 1024 * 1024) {
    return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}
