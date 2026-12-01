import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/download_service.dart';
import '../state/app_state.dart';

/// 全局下载圆环：右下角常驻，跨页面不消失，只在全屏播放时隐藏。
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
    if (st.fullscreenActive) {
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
                  t.status == DownloadStatus.paused)
              .toList();
          double ratio = 0;
          if (active.isNotEmpty) {
            double sum = 0;
            for (final t in active) {
              sum += t.status == DownloadStatus.converting
                  ? (t.convertPercent > 0 ? t.convertPercent / 100 : 0)
                  : (t.percent > 0 ? t.percent / 100 : 0);
            }
            ratio = sum / active.length;
          } else if (dl.tasks.any((t) => t.status == DownloadStatus.completed)) {
            ratio = 1.0;
          }
          final pct = (ratio * 100).round();

          return Stack(
            children: [
              Positioned(
                left: x,
                top: y,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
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
                      border:
                          Border.all(color: st.brand.withOpacity(0.55), width: 1),
                      boxShadow: [
                        BoxShadow(
                            color: Colors.black.withOpacity(0.35),
                            blurRadius: 10),
                      ],
                    ),
                    child: CustomPaint(
                      painter: _RingPainter(ratio.clamp(0.0, 1.0), st.brand),
                      child: Center(
                        child: Text(
                          active.isEmpty && ratio == 0 ? '0%' : '$pct%',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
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
