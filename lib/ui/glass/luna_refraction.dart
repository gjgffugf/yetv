// 液态玻璃辅助：仅保留「极淡描边 / Fresnel 高光」自绘层。
//
// 真折射已交给 Luna 核心 `LiquidGlassCard` / `LiquidGlassBackdrop`
// （见 glass_widgets.dart 头部说明）。此前自写的 `LunaRefraction` 因把
// 卡片局部 Rect 直接填进整屏 backdrop shader 的 uniform，导致玻璃被固定
// 在屏幕坐标、滚动不跟随、覆盖不全 —— 已整体删除，不再引用。
import 'package:flutter/material.dart';

/// 极淡的玻璃描边 + Fresnel 高光（叠在折射之上，不填充、不挡折射）。
/// 这是自绘「适配」，不是 Luna shader 的复制；用于 shader 不可用时仍有形状。
class RefractionEdge extends StatelessWidget {
  const RefractionEdge({
    super.key,
    required this.child,
    this.radius = 22,
    this.dark = true,
    this.strength = 0.9,
    this.highlighted = false,
    this.tint,
  });

  final Widget child;
  final double radius;
  final bool dark;
  final double strength;
  final bool highlighted;
  final Color? tint;

  @override
  Widget build(BuildContext context) => CustomPaint(
        foregroundPainter: _EdgePainter(
          radius: radius,
          dark: dark,
          strength: strength,
          highlighted: highlighted,
          tint: tint,
        ),
        child: child,
      );
}

class _EdgePainter extends CustomPainter {
  const _EdgePainter({
    required this.radius,
    required this.dark,
    required this.strength,
    required this.highlighted,
    this.tint,
  });

  final double radius;
  final bool dark;
  final double strength;
  final bool highlighted;
  final Color? tint;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Rect rect = Offset.zero & size;
    final RRect rr = RRect.fromRectAndRadius(
      rect.deflate(0.6),
      Radius.circular(radius.clamp(0.0, size.shortestSide * 0.5).toDouble()),
    );
    final Color rim = (tint ?? (dark ? Colors.white : const Color(0xFF4A4A60)))
        .withValues(alpha: 1.0);
    final double k = (strength * (highlighted ? 1.25 : 1.0)).clamp(0.0, 1.3);

    canvas.drawRRect(
      rr,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.05
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            rim.withValues(alpha: 0.72 * k),
            rim.withValues(alpha: 0.08 * k),
            rim.withValues(alpha: 0.40 * k),
          ],
          stops: const <double>[0.0, 0.56, 1.0],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_EdgePainter old) =>
      old.radius != radius ||
      old.dark != dark ||
      old.strength != strength ||
      old.highlighted != highlighted ||
      old.tint != tint;
}
