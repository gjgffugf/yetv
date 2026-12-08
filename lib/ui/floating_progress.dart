import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/download_service.dart';
import '../state/app_state.dart';

/// 全局下载圆环：仅存在下载任务时显示（没有任务不常驻），跨页面不消失，
/// 全屏播放时隐藏；全部完成显示绿色「已完成」，不再只写 100%。
/// 圆弧 = 当前总进度，圆心 = 百分比，颜色跟随主题色，可任意拖动。
class FloatingProgress extends StatefulWidget {
  const FloatingProgress({super.key});

  @override
  State<FloatingProgress> createState() => _FloatingProgressState();
}

class _FloatingProgressState extends State<FloatingProgress> {
  static const _size = 52.0;
  Offset? _pos;

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    final dl = context.watch<DownloadService>();
    // 全屏播放、或完全没有下载任务 → 不常驻
    if (st.fullscreenActive || dl.tasks.isEmpty) {
      return const Positioned.fill(child: SizedBox.shrink());
    }

    // Positioned 必须是 Stack 的直接子级：外层占满，内部再开一个 Stack 放可拖动的环
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, box) {
          final maxX = (box.maxWidth - _size - 12).clamp(0.0, double.infinity);
          final maxY = (box.maxHeight - _size - 86).clamp(0.0, double.infinity);
          _pos ??= Offset(maxX, maxY);
          final x = _pos!.dx.clamp(0.0, maxX);
          final y = _pos!.dy.clamp(0.0, maxY);

          // 聚合：所有活跃下载 + 正在转译的任务，取平均进度
          final active = dl.tasks
              .where((t) =>
                  t.status == DownloadStatus.running ||
                  t.status == DownloadStatus.queued ||
                  t.status == DownloadStatus.converting ||
                  t.status == DownloadStatus.zipping ||
                  t.status == DownloadStatus.paused)
              .toList();
          // 没有任何活跃任务、且列表里全是已完成 → 绿色「已完成」态
          final allDone = active.isEmpty &&
              dl.tasks.every((t) => t.status == DownloadStatus.completed);
          double ratio = 0;
          if (allDone) {
            ratio = 1.0;
          } else if (active.isNotEmpty) {
            double sum = 0;
            for (final t in active) {
              sum += (t.status == DownloadStatus.converting ||
                      t.status == DownloadStatus.zipping)
                  ? ((t.status == DownloadStatus.zipping
                              ? t.zipPercent
                              : t.convertPercent) >
                          0
                      ? (t.status == DownloadStatus.zipping
                              ? t.zipPercent
                              : t.convertPercent) /
                          100
                      : 0)
                  : (t.percent > 0 ? t.percent / 100 : 0);
            }
            ratio = sum / active.length;
          }
          final pct = (ratio * 100).round();
          final ringColor = allDone ? Colors.greenAccent : st.brand;

          return Stack(
            children: [
              Positioned(
                left: x,
                top: y,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  // 「已完成」点一下清掉完成记录 → 圆环自动消失
                  onTap: allDone ? () => dl.clearCompleted() : null,
                  onPanUpdate: (d) {
                    setState(() {
                      _pos = Offset(
                        (x + d.delta.dx).clamp(0.0, maxX),
                        (y + d.delta.dy).clamp(0.0, maxY),
                      );
                    });
                  },
                  child: Container(
                    width: _size,
                    height: _size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0xE61A1A26),
                      border: Border.all(
                          color: ringColor.withOpacity(0.65), width: 1),
                      boxShadow: [
                        BoxShadow(
                            color: Colors.black.withOpacity(0.35),
                            blurRadius: 10),
                      ],
                    ),
                    child: CustomPaint(
                      painter: _RingPainter(ratio.clamp(0.0, 1.0), ringColor),
                      child: Center(
                        child: Text(
                          allDone ? '已完成' : '$pct%',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: allDone ? Colors.greenAccent : Colors.white,
                            fontSize: allDone ? 9 : 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double ratio;
  final Color color;
  const _RingPainter(this.ratio, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = (size.shortestSide - 8) / 2;
    final track = Paint()
      ..color = Colors.white.withOpacity(0.16)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(c, r, track);
    if (ratio > 0) {
      final arc = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: r),
        -1.5707963, // 从 12 点方向开始
        6.2831853 * ratio,
        false,
        arc,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) =>
      old.ratio != ratio || old.color != color;
}
