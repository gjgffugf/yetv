import 'dart:io';
import 'package:flutter/material.dart';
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

    // 【第三十五轮】下载页字体统一放大 1.5 倍（MediaQuery textScaler
    // 只作用于本页子树，不影响 Dock / 播放器 / 设置）。
    Widget buildInner(Widget inner) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(1.5),
          ),
          child: inner,
        );

    if (dl.tasks.isEmpty) {
      return buildInner(Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.download_outlined, size: 48, color: c.textSecondary),
            const SizedBox(height: 12),
            Text('还没有下载任务',
                style: TextStyle(color: c.textSecondary, fontSize: 13)),
            const SizedBox(height: 6),
            Text('在播放页点「下载视频」即可添加',
                style: TextStyle(color: c.textSecondary, fontSize: 11)),
          ],
        ),
      ));
    }

    return buildInner(ListView.separated(
      padding: EdgeInsets.fromLTRB(14, 10, 14, 20 + dockBottomInset(context)),
      itemCount: dl.tasks.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, i) {
        final t = dl.tasks[i];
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
                              _label(t.status),
                              style: TextStyle(
                                  color: _color(t.status, st.brand), fontSize: 10),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(t.episodeName,
                          style: TextStyle(
                              color: c.textSecondary, fontSize: 11)),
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
                                              color: c.textSecondary,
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
                                              color: c.textSecondary,
                                              fontSize: 10),
                                        ),
                                      ),
                                    ],
                                  ),
                                )).toList(),
                          ),
                        ),

                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        // 【第三十五轮】下载/转译/压缩进度全部平滑过渡，
                        // 不再一格一格跳；Tween 只驱动 value，不重建整卡。
                        child: _SmoothProgress(
                          value: (t.status == DownloadStatus.converting
                                      ? t.convertPercent
                                      : (t.status == DownloadStatus.zipping
                                          ? t.zipPercent
                                          : t.percent))
                                  .clamp(0, 100) /
                              100,
                          minHeight: (t.status == DownloadStatus.converting ||
                                  t.status == DownloadStatus.zipping)
                              ? 6
                              : 4,
                          color: t.status == DownloadStatus.converting
                              ? Colors.lightBlueAccent
                              : (t.status == DownloadStatus.zipping
                                  ? Colors.amberAccent
                                  : st.brand),
                        ),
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
                      Row(
                        children: [
                          Text(
                            (t.status == DownloadStatus.converting
                                        ? t.convertPercent
                                        : t.percent) >
                                    0
                                ? '${t.status == DownloadStatus.converting ? t.convertPercent : t.percent}%'
                                : '—',
                            style: TextStyle(
                                color: c.textPrimary, fontSize: 11),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              t.speedBps > 0
                                  ? '${formatSpeed(t.speedBps)} · ${t.message}'
                                  : (t.message.isNotEmpty ? t.message : ''),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: c.textSecondary, fontSize: 11),
                            ),
                          ),
                          if (t.totalBytes > 0)
                            Text(
                              '${formatBytes(t.downloadedBytes)} / ${formatBytes(t.totalBytes)}',
                              style: TextStyle(
                                  color: c.textSecondary, fontSize: 10),
                            ),
                        ],
                      ),
                      if (t.segTotal > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            '分片 ${t.segDone} / ${t.segTotal}',
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 10),
                          ),
                        ),
                      const SizedBox(height: 6),

                      // 操作按钮
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (t.status == DownloadStatus.running ||
                              t.status == DownloadStatus.converting ||
                              t.status == DownloadStatus.zipping)
                            _miniBtn(Icons.pause, '暂停', () => dl.pause(t.id)),
                          if (t.status == DownloadStatus.paused ||
                              t.status == DownloadStatus.failed ||
                              t.status == DownloadStatus.queued)
                            _miniBtn(Icons.play_arrow, '继续', () => dl.resume(t.id)),
                          if (t.isBundle && t.status == DownloadStatus.completed)
                            Padding(
                              padding: const EdgeInsets.only(left: 6),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.folder_zip_outlined,
                                      size: 14, color: Colors.greenAccent),
                                  const SizedBox(width: 4),
                                  Text('已打包到 Download',
                                      style: TextStyle(
                                          color: c.textSecondary,
                                          fontSize: 11)),
                                ],
                              ),
                            ),
                          if (t.status == DownloadStatus.completed) ...[
                            if (!t.isBundle)
                              Builder(builder: (ctx) => _miniBtn(
                                    Icons.play_circle_outline,
                                    '离线播放',
                                    () => _playOffline(ctx, t, _playablePath(t)),
                                  )),
                            _miniBtn(Icons.delete_outline, '移除',
                                () => dl.removeCompleted(t.id)),
                          ],
                          if (t.status == DownloadStatus.converting ||
                              t.status == DownloadStatus.zipping)
                            Padding(
                              padding: const EdgeInsets.only(left: 6),
                              child: Text(
                                t.status == DownloadStatus.zipping
                                    ? '压缩中… ${t.zipPercent}%'
                                    : '转译中…',
                                  style: TextStyle(
                                      color: t.status == DownloadStatus.zipping
                                          ? Colors.amberAccent
                                          : Colors.lightBlueAccent,
                                      fontSize: 11)),
                            ),
                          _miniBtn(Icons.close, '取消', () => dl.cancel(t.id)),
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
    ));
  }

  Widget _miniBtn(IconData icon, String label, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(left: 6),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: Colors.white70),
                const SizedBox(width: 3),
                Text(label,
                    style: const TextStyle(color: Colors.white70, fontSize: 13)),
              ],
            ),
          ),
        ),
      );
}


/// 【第三十五轮】平滑进度条：value 变化用 360ms 缓动过渡，下载/转译/
/// 压缩/整合子进度共用，避免百分比一格一格硬跳。
class _SmoothProgress extends StatelessWidget {
  const _SmoothProgress({
    required this.value,
    required this.color,
    this.minHeight = 4,
  });

  final double value;
  final Color color;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    // TweenAnimationBuilder 在 end 变化时会从「当前动画值」过渡到新 end，
    // begin 只在首次初始化生效；固定 0 保证百分比变化时连续平滑。
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0.0, end: value.clamp(0.0, 1.0)),
      duration: const Duration(milliseconds: 360),
      curve: Curves.easeOutCubic,
      builder: (_, double v, __) => LinearProgressIndicator(
        value: v,
        minHeight: minHeight,
        backgroundColor: Colors.white.withOpacity(0.18),
        color: color,
      ),
    );
  }
}
