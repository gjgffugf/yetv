import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../core/api.dart';
import '../core/prefs.dart';
import '../core/download_service.dart';
import '../core/models.dart';
import '../state/app_state.dart';
import 'widgets.dart';
import 'glass/glass_widgets.dart';
import 'theme.dart';
import 'player.dart';

/// 下载页（Dock：搜索 与 我的 之间）：任务列表、实时进度/网速、暂停/继续/取消、
/// 已完成任务的「离线播放」。
class DownloadsPage extends StatelessWidget {
  const DownloadsPage({super.key, this.api, this.prefs});

  final Api? api;
  final Prefs? prefs;

  /// 可离线播放的路径：优先转译输出的公共 Download mp4，其次私有目录成品。
  /// 返回 null 时按钮仍显示（给用户明确反馈），不再因为路径缺失而整个隐藏。
  String? _playablePath(DownloadTask t) {
    for (final p in [t.outputPath, t.filePath]) {
      if (p.isEmpty) continue;
      final low = p.toLowerCase();
      if (!low.endsWith('.mp4') && !low.endsWith('.ts') &&
          !low.endsWith('.mkv')) continue;
      try {
        if (File(p).existsSync()) return p;
      } catch (_) {}
    }
    return null;
  }

  void _playOffline(BuildContext context, DownloadTask t, String? path) {
    if (api == null || prefs == null) return;
    if (path == null || !File(path).existsSync()) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('本地文件不存在或尚未转译完成，无法离线播放'),
      ));
      return;
    }
    Navigator.of(context).push(elasticRoute(PlayerPage(
      api: api!,
      prefs: prefs!,
      title: t.title,
      poster: t.poster,
      videoKey: t.videoKey,
      source: t.source,
      episodes: const <String>[],
      index: t.episodeIndex,
      variants: const <VideoItem>[],
      variantIndex: 0,
      offline: true,
      localPath: path,
    )));
  }

  /// 统一取「当前阶段」进度：下载 / 转译 / 压缩各自有独立百分比。
  double _progressOf(DownloadTask t) {
    // 【第五十一轮】待重新转译时下载阶段的 100% 不是成片进度，
    // 显示转译阶段起点，避免「100% 但没有 MP4」的误导。
    if (t.reconvertReady) return 0;
    final int v = t.status == DownloadStatus.converting
        ? t.convertPercent
        : (t.status == DownloadStatus.zipping ? t.zipPercent : t.percent);
    if (v < 0) return 0;
    return (v / 100).clamp(0.0, 1.0);
  }

  bool _progressUnknown(DownloadTask t) {
    if (t.status == DownloadStatus.completed) return false;
    final int v = t.status == DownloadStatus.converting
        ? t.convertPercent
        : (t.status == DownloadStatus.zipping ? t.zipPercent : t.percent);
    // 直链无 content-length 时 t.percent 一直为 0：用不确定态动画，
    // 而不是一根永远空着的进度条。
    return t.status == DownloadStatus.running &&
        v <= 0 &&
        t.totalBytes <= 0 &&
        t.segTotal <= 0;
  }

  /// 任务添加时间：今天只显示时刻，跨天显示日期。
  String _taskTimeText(DownloadTask t) {
    final int ts = t.createdAt;
    if (ts <= 0) return '添加时间未知';
    final DateTime d = DateTime.fromMillisecondsSinceEpoch(ts);
    final DateTime now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final String hm = '${two(d.hour)}:${two(d.minute)}';
    if (d.year == now.year && d.month == now.month && d.day == now.day) {
      return '添加于 $hm';
    }
    return '添加于 ${d.month}/${d.day} $hm';
  }

  /// 预计剩余时间：优先按实时网速 / 剩余字节估算；总大小未知时按
  /// 「已完成比例 vs 已耗时」外推；都没有就给「计算中」。
  String _etaText(DownloadTask t) {
    if (t.reconvertReady) return '待重新转译';
    if (t.status == DownloadStatus.completed) return '已完成';
    if (t.status == DownloadStatus.paused ||
        t.status == DownloadStatus.failed ||
        t.status == DownloadStatus.queued) {
      return '预计剩余 —';
    }
    int seconds = -1;
    if (t.speedBps > 0 && t.totalBytes > t.downloadedBytes &&
        t.status == DownloadStatus.running) {
      seconds = ((t.totalBytes - t.downloadedBytes) / t.speedBps).round();
    } else {
      final double p = _progressOf(t);
      final int elapsed = t.createdAt > 0
          ? ((DateTime.now().millisecondsSinceEpoch - t.createdAt) / 1000)
              .round()
          : 0;
      if (p > 0.02 && p < 1 && elapsed > 0) {
        seconds = (elapsed * (1 - p) / p).round();
      }
    }
    if (seconds < 0) return '预计剩余 计算中…';
    if (seconds > 7 * 24 * 3600) return '预计剩余 较久';
    return '预计剩余 ${_durationText(seconds)}';
  }

  String _durationText(int s) {
    if (s < 60) return '$s 秒';
    if (s < 3600) {
      final m = s ~/ 60;
      final r = s % 60;
      return r > 0 ? '$m 分 $r 秒' : '$m 分钟';
    }
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    return m > 0 ? '$h 小时 $m 分' : '$h 小时';
  }

  String _label(DownloadStatus s) => switch (s) {
        DownloadStatus.queued => '等待中',
        DownloadStatus.running => '下载中',
        DownloadStatus.paused => '已暂停',
        DownloadStatus.converting => '正在转译',
        DownloadStatus.zipping => '正在压缩',
        DownloadStatus.completed => '已完成',
        DownloadStatus.failed => '失败',
      };

  Color _color(DownloadStatus s, Color brand) => switch (s) {
        DownloadStatus.converting => Colors.lightBlueAccent,
        DownloadStatus.zipping => Colors.amberAccent,
        DownloadStatus.completed => Colors.greenAccent,
        DownloadStatus.failed => Colors.redAccent,
        DownloadStatus.paused => Colors.orangeAccent,
        DownloadStatus.running => brand,
        DownloadStatus.queued => Colors.white54,
      };

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    final dl = context.watch<DownloadService>();
    final c = AppColors(st.darkMode);

    // 【第三十六轮】改回 1 倍字体，撤销 1.5 倍缩放包裹。
    // 【第五十八轮】下载页常驻广告风险提示：无论有无任务都显示在最上方，
    // 用户进入「下载」页第一眼就能看到，不必等到点下载按钮。
    final Widget notice = Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GlassCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.warning_amber_rounded,
                size: 16, color: Colors.amberAccent),
            const SizedBox(width: 8),
            Expanded(
              child: Text('下载的视频可能有广告，请勿相信视频中的广告',
                  style: const TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      height: 1.35)),
            ),
          ],
        ),
      ),
    );

    if (dl.tasks.isEmpty) {
      return ListView(
        padding: EdgeInsets.fromLTRB(14, 10, 14, 20 + dockBottomInset(context)),
        children: [
          notice,
          const SizedBox(height: 40),
          Icon(Icons.download_outlined, size: 48, color: st.brand),
          const SizedBox(height: 12),
          Text('还没有下载任务',
              textAlign: TextAlign.center,
              style: TextStyle(color: st.brand, fontSize: 13, fontWeight: FontWeight.w500)),
          const SizedBox(height: 6),
          Text('在播放页点「下载视频」即可添加',
              textAlign: TextAlign.center,
              style: TextStyle(color: st.brand, fontSize: 11, fontWeight: FontWeight.w500)),
        ],
      );
    }

    return ListView.separated(
      padding: EdgeInsets.fromLTRB(14, 10, 14, 20 + dockBottomInset(context)),
      itemCount: dl.tasks.length + 1,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, i) {
        if (i == 0) return notice;
        final t = dl.tasks[i - 1];
        return ElasticIn(
          delayMs: (i % 6) * 45,
          child: GlassCard(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    width: 46,
                    height: 64,
                    child: PosterImage(
                      url: t.poster,
                      baseUrl: st.baseUrl,
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              t.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: c.textPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: _color(t.status, st.brand).withOpacity(0.18),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              t.reconvertReady ? '待转译' : _label(t.status),
                              style: TextStyle(
                                  color: _color(t.status, st.brand), fontSize: 10),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(t.episodeName,
                          style: TextStyle(
                              color: st.brand, fontSize: 11, fontWeight: FontWeight.w500)),
                      const SizedBox(height: 8),

                      // 进度条：下载 / 转译两个阶段都显示实时百分比。
                      // 转译未拿到总时长时 convertPercent=0 → 用 null
                      // 走不确定态；一旦 ffmpeg 回报 time= 立刻变确定值。
                      // 整合下载：一个任务里显示「多集进度条」，每集一条。
                      if (t.isBundle && t.bundleChildren.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Column(
                            children: t.bundleChildren.map((bc) => Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Row(
                                    children: [
                                      SizedBox(
                                        width: 62,
                                        child: Text(
                                          bc.episodeName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              color: st.brand,
                                              fontSize: 10),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: ClipRRect(
                                          borderRadius:
                                              BorderRadius.circular(2),
                                          child: _SmoothProgress(
                                            value: (bc.percent.clamp(0, 100)) /
                                                100,
                                            minHeight: 3,
                                            color: bc.failed
                                                ? Colors.redAccent
                                                : (bc.done
                                                    ? Colors.greenAccent
                                                    : st.brand),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      SizedBox(
                                        width: 32,
                                        child: Text(
                                          '${bc.percent}%',
                                          textAlign: TextAlign.right,
                                          style: TextStyle(
                                              color: st.brand,
                                              fontSize: 10),
                                        ),
                                      ),
                                    ],
                                  ),
                                )).toList(),
                          ),
                        ),

                      // 【第三十八轮】进度条修好：
                      // 旧版 TweenAnimationBuilder 每次 rebuild 都新建 Tween，
                      // 动画被反复重启 → 卡片看起来「没有进度」。现在换成
                      // 自带 AnimationController 的 StatefulWidget，只有目标
                      // 值变化才 animateTo，rebuild 不会重置。
                      Row(
                        children: [
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: _SmoothProgress(
                                value: _progressOf(t),
                                unknown: _progressUnknown(t),
                                minHeight: (t.status ==
                                            DownloadStatus.converting ||
                                        t.status == DownloadStatus.zipping)
                                    ? 6
                                    : 5,
                                color: t.status == DownloadStatus.converting
                                    ? Colors.lightBlueAccent
                                    : (t.status == DownloadStatus.zipping
                                        ? Colors.amberAccent
                                        : st.brand),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 38,
                            child: Text(
                              _progressUnknown(t)
                                  ? '…'
                                  : '${(_progressOf(t) * 100).round()}%',
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                  color: c.textPrimary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                      // 【第二十八轮】转译 100% 后不再播放无限转圈加载动画。
                      // 旧版只要 convertMessage 非空就恒显示
                      // CircularProgressIndicator，完成态文案仍是「转译完成」，
                      // 于是永远在转。现在只有 converting 且 <100 才转，
                      // 完成态换成静态绿色对勾。
                      if (t.zipMessage.isNotEmpty && t.isBundle)
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Text(t.zipMessage,
                              style: const TextStyle(
                                  color: Colors.amberAccent, fontSize: 11)),
                        ),
                      if (t.convertMessage.isNotEmpty && !t.isBundle)
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Row(
                            children: [
                              if (t.status == DownloadStatus.converting &&
                                  t.convertPercent >= 0 &&
                                  t.convertPercent < 100)
                                const SizedBox(
                                  width: 10,
                                  height: 10,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 1.5,
                                      color: Colors.lightBlueAccent),
                                )
                              else
                                Icon(
                                  t.convertPercent >= 100
                                      ? Icons.check_circle
                                      : Icons.info_outline,
                                  size: 11,
                                  color: t.convertPercent >= 100
                                      ? Colors.greenAccent
                                      : Colors.white54,
                                ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '${t.convertMessage}${t.convertPercent > 0 && !t.convertMessage.contains('%') ? ' ${t.convertPercent}%' : ''}',
                                  style: TextStyle(
                                      color: t.convertPercent >= 100
                                          ? Colors.greenAccent
                                          : Colors.lightBlueAccent,
                                      fontSize: 11),
                                ),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 6),
                      // 实时网速 / 已下载 / 分片
                      Row(
                        children: [
                          if (t.speedBps > 0)
                            Text(
                              formatSpeed(t.speedBps),
                              style: TextStyle(
                                  color: st.brand,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600),
                            ),
                          if (t.speedBps > 0) const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              t.message,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: st.brand, fontSize: 11, fontWeight: FontWeight.w500),
                            ),
                          ),
                          if (t.totalBytes > 0)
                            Text(
                              '${formatBytes(t.downloadedBytes)} / ${formatBytes(t.totalBytes)}',
                              style: TextStyle(
                                  color: st.brand, fontSize: 10, fontWeight: FontWeight.w500),
                            )
                          else if (t.downloadedBytes > 0)
                            Text(
                              '已下载 ${formatBytes(t.downloadedBytes)}',
                              style: TextStyle(
                                  color: st.brand, fontSize: 10, fontWeight: FontWeight.w500),
                            ),
                        ],
                      ),
                      if (t.segTotal > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            '分片 ${t.segDone} / ${t.segTotal}',
                            style: TextStyle(
                                color: st.brand, fontSize: 10, fontWeight: FontWeight.w500),
                          ),
                        ),
                      // 【第三十八轮】任务添加时间 + 预计剩余时间
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Row(
                          children: [
                            Icon(Icons.schedule_outlined,
                                size: 11, color: st.brand),
                            const SizedBox(width: 3),
                            Text(_taskTimeText(t),
                                style: TextStyle(
                                    color: st.brand, fontSize: 10, fontWeight: FontWeight.w500)),
                            const Spacer(),
                            Icon(Icons.hourglass_bottom_outlined,
                                size: 11, color: st.brand),
                            const SizedBox(width: 3),
                            Text(_etaText(t),
                                style: TextStyle(
                                    color: st.brand,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w500)),
                          ],
                        ),
                      ),
                      if (t.adRemoved > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            children: [
                              const Icon(Icons.block_flipped,
                                  size: 11, color: Colors.greenAccent),
                              const SizedBox(width: 4),
                              Text('已去除 ${t.adRemoved} 个广告分片',
                                  style: const TextStyle(
                                      color: Colors.greenAccent, fontSize: 10)),
                            ],
                          ),
                        )
                      else if (t.adReason.isNotEmpty)
                        // 【第五十六轮】未去广告时把内容级检测结论直接展示，
                        // 不再让「有时灵有时不灵」变成黑盒。
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            children: [
                              Icon(Icons.info_outline,
                                  size: 11, color: st.brand),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text('去广告：${t.adReason}',
                                    style: TextStyle(
                                        color: st.brand, fontSize: 10)),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 6),

                      // 操作按钮：【第五十一轮】Row -> Wrap。
                      // 卡片内容区只有约 250 逻辑像素宽，「离线播放/移除/
                      // 复制链接/取消」四个按钮必然溢出，超出的部分被父级
                      // 裁掉且 hitTest 不到 —— 就是「取消按钮看不见、点不了」。
                      // Wrap 自动换行，每个按钮始终在可视区且可点击。
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          if (t.status == DownloadStatus.running ||
                              t.status == DownloadStatus.converting ||
                              t.status == DownloadStatus.zipping)
                            _miniBtn(st.brand, Icons.pause, '暂停', () => dl.pause(t.id)),
                          if (t.status == DownloadStatus.paused ||
                              t.status == DownloadStatus.failed ||
                              t.status == DownloadStatus.queued)
                            _miniBtn(st.brand, Icons.play_arrow, '继续', () => dl.resume(t.id)),
                          if (t.reconvertReady)
                            _miniBtn(st.brand, Icons.refresh, '重新转译',
                                () => dl.reconvert(t.id)),
                          if (t.isBundle && t.status == DownloadStatus.completed)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.folder_zip_outlined,
                                    size: 14, color: Colors.greenAccent),
                                const SizedBox(width: 4),
                                Text('已打包到 Download',
                                    style: TextStyle(
                                        color: st.brand,
                                        fontSize: 11)),
                              ],
                            ),
                          if (t.status == DownloadStatus.completed &&
                              !t.reconvertReady) ...[
                            if (!t.isBundle)
                              Builder(builder: (ctx) => _miniBtn(st.brand, 
                                    Icons.play_circle_outline,
                                    '离线播放',
                                    () => _playOffline(ctx, t, _playablePath(t)),
                                  )),
                            _miniBtn(st.brand, Icons.delete_outline, '移除',
                                () => dl.removeCompleted(t.id)),
                          ],
                          Builder(builder: (ctx) => _miniBtn(st.brand, 
                                Icons.link,
                                '复制链接',
                                () => _copyUrl(ctx, t),
                              )),
                          if (t.status == DownloadStatus.converting ||
                              t.status == DownloadStatus.zipping)
                            Text(
                              t.status == DownloadStatus.zipping
                                  ? '压缩中… ${t.zipPercent}%'
                                  : '转译中…',
                              style: TextStyle(
                                  color: t.status == DownloadStatus.zipping
                                      ? Colors.amberAccent
                                      : Colors.lightBlueAccent,
                                  fontSize: 11),
                            ),
                          _miniBtn(st.brand, Icons.close, '取消', () => dl.cancel(t.id)),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _miniBtn(Color brand, IconData icon, String label, VoidCallback onTap) {
    return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 34),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          splashColor: brand.withOpacity(0.18),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: brand),
                const SizedBox(width: 3),
                Text(label,
                    style: TextStyle(
                        color: brand, fontSize: 13, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      );
  }

  /// 【第五十二轮】复制该任务的原始播放地址（m3u8 / 直链）。
  /// 粘到浏览器打开即可看到清单纯文本，用来对准去广告规则。
  void _copyUrl(BuildContext ctx, DownloadTask t) {
    if (t.url.isEmpty) {
      ScaffoldMessenger.of(ctx).showSnackBar(
          const SnackBar(content: Text('该任务没有原始链接')));
      return;
    }
    Clipboard.setData(ClipboardData(text: t.url));
    ScaffoldMessenger.of(ctx).showSnackBar(
        const SnackBar(content: Text('已复制播放链接，粘贴到浏览器打开即可看到清单文本')));
  }
}


/// 【第三十五轮】平滑进度条：value 变化用 360ms 缓动过渡，下载/转译/
/// 压缩/整合子进度共用，避免百分比一格一格硬跳。
class _SmoothProgress extends StatefulWidget {
  const _SmoothProgress({
    required this.value,
    required this.color,
    this.minHeight = 4,
    this.unknown = false,
  });

  final double value;
  final Color color;
  final double minHeight;
  /// 总大小未知：显示系统自带的循环动画，而不是一根空条。
  final bool unknown;

  @override
  State<_SmoothProgress> createState() => _SmoothProgressState();
}

class _SmoothProgressState extends State<_SmoothProgress>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
    value: 1.0,
  );
  // 初始是恒值动画：_ctrl 只作为 0→1 的驱动器，真实进度由 Tween 给出。
  late Animation<double> _anim = Tween<double>(
    begin: widget.value.clamp(0.0, 1.0),
    end: widget.value.clamp(0.0, 1.0),
  ).animate(_ctrl);
  double _target = 0;

  @override
  void initState() {
    super.initState();
    _target = widget.value.clamp(0.0, 1.0);
  }

  @override
  void didUpdateWidget(covariant _SmoothProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    final double next = widget.value.clamp(0.0, 1.0);
    // 只有目标值真的变了才启动动画：下载页每 200ms rebuild 一次，
    // 旧版每帧都新建 Tween 导致动画反复从头跑，看起来就是「没有进度」。
    if ((next - _target).abs() > 0.0001) {
      // 必须从「上一帧显示出来的进度」起步。用 _ctrl.value 会拿到
      // 1.0（上一轮 forward 已跑完），导致进度条先跳满再回落。
      _anim = Tween<double>(
        begin: _anim.value.clamp(0.0, 1.0),
        end: next,
      ).animate(CurvedAnimation(
        parent: _ctrl,
        curve: Curves.easeOutCubic,
      ));
      _target = next;
      _ctrl.forward(from: 0);
    }
    if (widget.color != oldWidget.color ||
        widget.minHeight != oldWidget.minHeight ||
        widget.unknown != oldWidget.unknown) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.unknown) {
      return LinearProgressIndicator(
        minHeight: widget.minHeight,
        backgroundColor: Colors.white.withOpacity(0.18),
        color: widget.color,
      );
    }
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, __) => LinearProgressIndicator(
        value: _anim.value.clamp(0.0, 1.0),
        minHeight: widget.minHeight,
        backgroundColor: Colors.white.withOpacity(0.18),
        color: widget.color,
      ),
    );
  }
}
