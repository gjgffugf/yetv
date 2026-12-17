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
import 'download_foreground.dart';
import 'zip_writer.dart';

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
  final String url;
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
    this.durationMs = 0,
    this.isBundle = false,
    List<BundleChild>? bundleChildren,
    this.zipPath = '',
    this.zipPercent = 0,
    this.zipMessage = '',
    int? createdAt,
    this.adRemoved = 0,
  })  : createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch,
        bundleChildren = bundleChildren ?? <BundleChild>[];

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
        'url': url,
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
        'durationMs': durationMs,
        'isBundle': isBundle,
        'bundleChildren': bundleChildren.map((e) => e.toJson()).toList(),
        'zipPath': zipPath,
        'zipPercent': zipPercent,
        'zipMessage': zipMessage,
        'createdAt': createdAt,
        'adRemoved': adRemoved,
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

/// 下载引擎：应用私有目录、串行队列、断点续传、m3u8 分片 + AES-128 解密、
/// 实时进度与网速、暂停 / 继续 / 取消，列表持久化。
class DownloadService extends ChangeNotifier {
  static const _storeKey = 'yetvplus_dl';
  final List<DownloadTask> tasks = [];
  final Map<String, CancelToken> _tokens = {};
  bool _pumping = false;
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

  /// 【第三十一轮】普通下载固定 1 线程（设置页已移除线程开关）。
  /// 多集并发只用于「整合下载」，由 bundleConcurrency 单独控制。
  Future<int> _threads() async => 1;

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
          t.status = DownloadStatus.completed;
          t.convertMessage = '转译中断，可重新下载';
          t.concatPath = '';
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
            await _run(child, announce: false);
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

  /// 一次任务只抓一次清单、只剥离一次广告，并把结果冻结到磁盘。
  /// 断点续传直接复用它：很多源每次请求 m3u8 会返回滑动窗口 / 不同
  /// CDN 节点，重新抓再重新剥离会与已缓存的分片对不上，甚至把正片
  /// 段判成广告段删掉（「断点续传后正片被删了」的根因）。
  Future<CleanPlaylist?> _readFrozen(DownloadTask t) async {
    try {
      final f = _frozenFile(await _segDirOf(t));
      if (!await f.exists()) return null;
      final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final String text = (m['text'] ?? '') as String;
      final List<String> segs = ((m['segments'] ?? const <dynamic>[]) as List)
          .map((dynamic e) => e.toString())
          .toList();
      if (text.isEmpty || segs.isEmpty) return null;
      // 清单文本与分片列表必须自洽，损坏就重新抓
      final List<String> parsed = CleanPlaylist.segmentsOf(text);
      if (parsed.length != segs.length) return null;
      for (int i = 0; i < segs.length; i++) {
        if (parsed[i] != segs[i]) return null;
      }
      return CleanPlaylist(
        text: text,
        baseUrl: (m['baseUrl'] ?? t.url) as String,
        removed: (m['removed'] ?? 0) as int,
        segments: segs,
        reason: (m['reason'] ?? '') as String,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _freeze(DownloadTask t, CleanPlaylist cp) async {
    final Directory segDir = await _segDirOf(t);
    await segDir.create(recursive: true);
    final File f = _frozenFile(segDir);
    final File tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(<String, dynamic>{
      'text': cp.text,
      'baseUrl': cp.baseUrl,
      'removed': cp.removed,
      'segments': cp.segments,
      'reason': cp.reason,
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
      // 队列清空：通知改成「下载完成」，不再常驻 ongoing
      await DownloadForeground.update(
        title: '全部任务已完成',
        percent: 100,
        speed: '',
        active: false,
      );
      await _maybeStopForeground();
    }
  }

  /// 【第四十三轮】没有活跃任务时停掉前台服务，让 Service.onDestroy
  /// 释放 CPU/WiFi 唤醒锁，避免下载完仍持续耗电。
  Future<void> _maybeStopForeground() async {
    if (_activeBundles.isNotEmpty) return;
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

  Future<void> _run(DownloadTask t, {bool announce = true}) async {
    t.status = DownloadStatus.running;
    t.speedBps = 0;
    t.message = '正在连接…';
    _persist();
    _notify();

    final token = CancelToken();
    _tokens[t.id] = token;
    bool isPlaylist = false;
    try {
      isPlaylist = await _detectM3u8(t, token);
      if (isPlaylist) {
        await _downloadM3u8(t, token);
      } else {
        await _downloadDirect(t, token);
      }
      if (t.status == DownloadStatus.running) {
        t.percent = 100;
        t.speedBps = 0;
        // m3u8 合并出来的是 .ts：自动启动内置 ffmpeg 转封装成 mp4
        final needConvert = t.filePath.toLowerCase().endsWith('.ts') ||
            t.url.contains('.m3u8') || isPlaylist;
        if (needConvert && t.filePath.isNotEmpty) {
          t.status = DownloadStatus.converting;
          t.convertPercent = 0;
          t.convertMessage = '正在转译…';
          t.message = '正在转译…';
          _persist();
          _notify();
          await _convert(t);
        } else {
          t.status = DownloadStatus.completed;
          t.message = '已完成';
        }
      }
      // 【第三十八轮】下载 +（按需）转译全部完成后，发前台消息弹窗。
      // 只有真正 completed 才发，暂停 / 失败 / 取消都不打扰用户。
      if (announce && t.status == DownloadStatus.completed) {
        _announceCompleted(t);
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

  /// 完成通知 + 应用内弹窗事件（MainShell 订阅 completionNotice）。
  final ValueNotifier<String> completionNotice = ValueNotifier<String>('');
  final Set<String> _announced = <String>{};
  void _announceCompleted(DownloadTask t) {
    if (_announced.contains(t.id)) return;
    _announced.add(t.id);
    final String name = t.episodeName.isEmpty
        ? t.title
        : '${t.title} · ${t.episodeName}';
    final String ad = t.adRemoved > 0 ? ' · 已去除 ${t.adRemoved} 个广告分片' : '';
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
        if (t.concatPath.isNotEmpty) {
          try {
            await Directory(File(t.concatPath).parent.path)
                .delete(recursive: true);
          } catch (_) {}
          t.concatPath = '';
        }
        t.outputPath = out;
        t.filePath = out;
        t.convertPercent = 100;
        t.convertMessage = '转译完成';
        t.message = '转译完成 · 已保存到 Download';
        t.status = DownloadStatus.completed;
      } else if (t.status == DownloadStatus.converting) {
        // 转译失败但下载文件仍在，不把整条任务判为失败
        t.message = '下载完成，转译未完成：${t.convertMessage}';
        t.status = DownloadStatus.completed;
      }
    } catch (e) {
      if (t.status == DownloadStatus.converting) {
        t.convertMessage = '转译失败：$e';
        t.message = '下载完成，转译失败';
        t.status = DownloadStatus.completed;
      }
    }
  }

  /// 直链（mp4 等）：服务器支持 Range 且设置了多线程时，按线程数分段并行下载；
  /// 不支持则回退单线程断点续传。
  Future<void> _downloadDirect(DownloadTask t, CancelToken token) async {
    final threads = await _threads();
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
        ),
      );
      total = int.tryParse(head.headers['content-length']?.first ?? '') ?? 0;
      final ar = head.headers['accept-ranges']?.first ?? '';
      rangeOk = total > 1024 * 1024 && ar.toLowerCase() == 'bytes';
    } catch (_) {}

    if (rangeOk && threads > 1) {
      await _downloadDirectParallel(t, token, part, total, threads);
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

  Future<void> _downloadDirectSingle(
      DownloadTask t, CancelToken token, File part, int existing) async {
    final resp = await _dio.get<ResponseBody>(
      t.url,
      cancelToken: token,
      options: Options(
        responseType: ResponseType.stream,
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

  Future<void> _downloadDirectParallel(DownloadTask t, CancelToken token,
      File part, int total, int threads) async {
    final chunk = (total / threads).ceil();
    final parts = <File>[];
    t.totalBytes = total;
    t.downloadedBytes = 0;
    t.message = '正在下载… $threads 线程';
    _notify();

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

    // 分批并发，避免一次开 32 条连接把内存打满
    const wave = 8;
    for (var base = 0; base < ranges.length; base += wave) {
      final end = (base + wave).clamp(0, ranges.length);
      await Future.wait(List.generate(end - base, (k) async {
        final i = base + k;
        final r = ranges[i];
        final resp = await _withRetry<Response<ResponseBody>>(() async {
          return _dio.get<ResponseBody>(
            t.url,
            cancelToken: token,
            options: Options(
              responseType: ResponseType.stream,
              headers: {
                'User-Agent': _ua,
                'Accept': '*/*',
                'Range': 'bytes=${r[0]}-${r[1]}',
              },
            ),
          );
        }, token);
        if (resp.statusCode != 206 && resp.statusCode != 200) {
          throw DioException(
              requestOptions: resp.requestOptions,
              response: resp,
              message: '分段 ${i + 1} HTTP ${resp.statusCode}');
        }
        final f = parts[i];
        final sink = f.openWrite();
        await for (final c in resp.data!.stream) {
          sink.add(c);
        }
        await sink.flush();
        await sink.close();
        t.downloadedBytes += await f.length();
        t.percent = (t.downloadedBytes * 100 ~/ total).clamp(0, 100);
        t.message = '正在下载… $threads 线程';
        _notify();
      }));
    }

    // 按 Range 顺序合并
    final sink = part.openWrite();
    for (final f in parts) {
      sink.add(await f.readAsBytes());
    }
    await sink.flush();
    await sink.close();
    for (final f in parts) {
      try {
        await f.delete();
      } catch (_) {}
    }
    t.percent = 99;
    _notify();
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

  /// m3u8：兼容主清单嵌套一层；分片逐个下载并跳过已存在的（断点续传）；
  /// #EXT-X:KEY METHOD=AES-128 时自动取密钥并解密。
  ///
  /// 【第四十一轮】完全复用 App 播放页的去广告链路：
  /// `M3u8AdFilter.fetchCleanForDownload()` 内部与 `prepare()` 共用同一个
  /// `_cleanOne()`（同一 _fetch 请求头、同一 `filter(..., dropAdSegments:false)`
  /// 网页端逐行语义、master 抓第一份子清单同样过滤、URL 绝对化）。
  /// 旧版下载侧自己走 `filter(text)` 默认 `dropAdSegments:true`，规则与播放页
  /// 分叉，还会把夹在 EXTINF 与 URL 之间的 KEY 标签整块删掉；现在下载的就是
  /// 「播放页正在播的那份清单」，广告分片在解析 segs 之前已经被剥离。
  Future<void> _downloadM3u8(DownloadTask t, CancelToken token) async {
    // 【第四十二轮】下载前就把广告分片剥离完毕，拿到明确的分片列表后
    // 才进入 _downloadPlaylist 发起第一个分片请求。
    t.message = '正在剥离广告分片…';
    _notify();
    // 【第四十七轮】断点续传复用冻结清单，不重新抓、不重新剥离。
    final CleanPlaylist? frozen = await _readFrozen(t);
    final CleanPlaylist cp;
    if (frozen != null) {
      cp = frozen;
      t.message = '断点续传 · 复用已冻结清单（${cp.segments.length} 个分片）';
    } else {
      // 确实要重抓：先清掉旧分片缓存，避免新旧清单的 $i-hash 互相
      // 复用（同一索引可能对应完全不同的分片）。
      final Directory segDir = await _segDirOf(t);
      if (await segDir.exists()) await segDir.delete(recursive: true);
      cp = await M3u8AdFilter.fetchCleanForDownload(t.url);
      await _freeze(t, cp);
      t.message = cp.removed > 0
          ? '已剥离 ${cp.removed} 个广告分片 · 待下载 ${cp.segments.length} 个'
          : '清单检查完成 · 待下载 ${cp.segments.length} 个分片';
    }
    t.adRemoved = cp.removed;
    _notify();
    await _downloadPlaylist(
        t, cp.baseUrl, cp.text, cp.removed, cp.segments, token);
  }

  Future<void> _downloadPlaylist(DownloadTask t, String playlistUrl,
      String text, int removed, List<String> expected, CancelToken token) async {
    // text 已是播放页同款「下载前剥离」后的清单；此处只负责解析，
    // 不再二次过滤，避免出现「统计说删了 N 个、实际清单口径却不同」的分叉。
    final lines = const LineSplitter()
        .convert(text)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (removed > 0) {
      t.adRemoved = removed;
      _notify();
    }

    // 每个分片记录其加密信息（key 可能在清单中途变化）
    final segs = <String>[];
    final segKeyUrls = <String?>[];
    final segIvOverrides = <Uint8List?>[];
    int mediaSeq = 0;
    int totalDurationMs = 0;
    String? keyUrl;
    Uint8List? ivBytes;
    final keyCache = <String, Uint8List>{};

    for (final l in lines) {
      if (l.startsWith('#EXT-X-MEDIA-SEQUENCE')) {
        mediaSeq = int.tryParse(l.split(':').last.trim()) ?? 0;
      } else if (l.startsWith('#EXT-X-KEY')) {
        final method = RegExp(r'METHOD=([^,]+)').firstMatch(l)?.group(1);
        if (method == 'AES-128') {
          final uri = RegExp(r'URI="([^"]+)"').firstMatch(l)?.group(1);
          keyUrl = uri != null ? _resolve(playlistUrl, uri) : null;
          final ivStr = RegExp(r'IV=0x([0-9A-Fa-f]+)').firstMatch(l)?.group(1);
          ivBytes = ivStr != null ? _hexToBytes(ivStr) : null;
        } else {
          keyUrl = null;
          ivBytes = null;
        }
      } else if (l.startsWith('#EXTINF:')) {
        // 【第三十一轮】广告已过滤，累加保留下来的分片时长，作为
        // ffmpeg 转译进度的分母（不再苦等日志里的 Duration: 行）。
        final v = double.tryParse(l.substring(8).split(',').first.trim()) ?? 0;
        totalDurationMs += (v * 1000).round();
      } else if (!l.startsWith('#')) {
        segs.add(l);
        segKeyUrls.add(keyUrl);
        segIvOverrides.add(ivBytes);
      }
    }

    // 【第四十二轮】下载队列与「下载前剥离」得到的分片清单必须逐项一致。
    // 解析若出现分叉（相对 URL、master 未展开等），宁可明确报错，也不
    // 悄悄把广告分片重新带回队列。
    if (expected.isNotEmpty) {
      bool same = segs.length == expected.length;
      if (same) {
        for (int i = 0; i < segs.length; i++) {
          if (segs[i] != expected[i]) {
            same = false;
            break;
          }
        }
      }
      if (!same) {
        throw StateError('剥离后的分片清单与下载队列不一致（已阻止下载）');
      }
    }

    // 预取所有密钥（同一地址只取一次）
    for (final ku in segKeyUrls) {
      if (ku != null && !keyCache.containsKey(ku)) {
        keyCache[ku] = await _fetchBytes(ku, token);
      }
    }

    if (segs.isEmpty) throw StateError('m3u8 中没有分片');
    t.durationMs = totalDurationMs;
    t.segTotal = segs.length;
    t.message = '共 ${segs.length} 个分片';

    final segDir = Directory('${(await dir).path}/seg_${t.id}');
    await segDir.create(recursive: true);
    final part = File(await _partPath(t));
    // 修复「片尾出现片头画面」根因之一：旧实现用 FileMode.append 续写，
    // 中断恢复后 part 里已有前 N 个分片，循环又把它们重新写一遍 → .ts
    // 里出现重复片段，播放到末尾会跳回片头。这里每次从头重建。
    if (await part.exists()) await part.delete();
    final sink = part.openWrite(mode: FileMode.write);

    int done = 0;
    int lastTick = DateTime.now().millisecondsSinceEpoch;
    int bytesSinceTick = 0;
    int writtenBefore = 0;

    final threads = await _threads();
    t.message = '共 ${segs.length} 个分片 · $threads 线程';
    _notify();

    // 【第四十二轮】分片缓存按「索引 + URL 哈希」内容寻址。
    // 旧版只按 `$i.seg` 命名：同一任务重新下载时，若清单已剥离广告，
    // 索引 0 会直接复用上次留下的**广告分片**，于是「逻辑去广告了、
    // 成品里广告还在」。现在 URL 一变文件名就变，旧文件不会被复用。
    final segNames = List<String>.generate(
        segs.length, (i) => '$i-${_segHash(segs[i])}.seg');

    // 每批 threads 个分片并发拉取，批内仍按 i 顺序写入，保证时间戳不乱
    for (var base = 0; base < segs.length; base += threads) {
      final end = (base + threads).clamp(0, segs.length);
      await Future.wait(List.generate(end - base, (k) async {
        final i = base + k;
        final segFile = File('${segDir.path}/${segNames[i]}');
        if (await segFile.exists() && await segFile.length() > 0) return;
        final u = _resolve(playlistUrl, segs[i]);
        var data = await _fetchBytes(u, token);
        final ku = segKeyUrls[i];
        if (ku != null && keyCache.containsKey(ku)) {
          final kb = keyCache[ku]!;
          final iv = segIvOverrides[i] ?? _seqIv(mediaSeq + i);
          final crypter = enc.Encrypter(
            enc.AES(enc.Key(kb), mode: enc.AESMode.cbc, padding: 'PKCS7'),
          );
          data = Uint8List.fromList(
            crypter.decryptBytes(enc.Encrypted(data), iv: enc.IV(iv)),
          );
        }
        // 【第四十七轮】原子落盘：先写 .tmp 再 rename。
        // 旧版直接 writeAsBytes 到 .seg，进程在写一半时被杀会留下截断
        // 文件；断点续传按「exists && length>0」跳过它，concat 就拼进
        // 一个不完整分片，表现为正片少一段 / 后半段花屏。
        final File tmp = File('${segDir.path}/${segNames[i]}.tmp');
        await tmp.writeAsBytes(data, flush: true);
        if (await segFile.exists()) await segFile.delete();
        await tmp.rename(segFile.path);
      }));

      for (var i = base; i < end; i++) {
        final data = await File('${segDir.path}/${segNames[i]}').readAsBytes();
        sink.add(data);
        done++;
        writtenBefore += data.length;
        t.segDone = done;
        t.downloadedBytes = writtenBefore;
        bytesSinceTick += data.length;
        t.percent = (done * 100 ~/ segs.length).clamp(0, 100);
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastTick >= 400) {
        t.speedBps = (bytesSinceTick * 1000 / (now - lastTick)).round();
        bytesSinceTick = 0;
        lastTick = now;
        t.message = '分片 $done / ${segs.length} · $threads 线程';
        _notify();
      }
    }
    await sink.flush();
    await sink.close();

    // 生成 ffmpeg concat demuxer 清单。
    // 修复「片尾出现片头画面」根因之二：直接把多个 TS 分片按字节拼成
    // 一个 .ts 时，每个分片自带从 0/1.4s 重新开始的 PCR/PTS，`-c copy`
    // 会遇到时间戳回绕，ffmpeg 把片头帧排到片尾。concat demuxer 会按
    // 每个分片的 duration 累加时间戳，输出 mp4 顺序才正确。
    final concat = File('${segDir.path}/concat.txt');
    final list = StringBuffer();
    for (var i = 0; i < segs.length; i++) {
      list.writeln("file '${segNames[i]}'");
    }
    await concat.writeAsString(list.toString(), flush: true);
    t.concatPath = concat.path;

    final finalFile = File(await _finalPath(t, '.ts'));
    if (await finalFile.exists()) await finalFile.delete();
    await part.rename(finalFile.path);
    t.filePath = finalFile.path;
    t.totalBytes = await finalFile.length();
    // 分片目录要留到转译完成，concat 清单还指着它（取消任务时由 cancel 删）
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
