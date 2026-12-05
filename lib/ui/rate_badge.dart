import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

/// 海报右上角装饰 —— 按 MoonTVPlus `src/components/VideoCard.tsx`
/// （`rateBadgeStyle` = flag / medal / default）与 `src/app/globals.css`
/// 的 `.mtv-rate*` 色板用 Dart 重写。
///
/// 分档：>=8 暖金 / >=6.5 主题色 / <6.5 冷灰，与网页端 rateTier 一致。
/// 未复制任何 TS/CSS 源码文本。
enum RateBadgeStyle { flag, medal, dot }

/// 设置页存的 int → 枚举。顶层函数而非静态扩展方法：
/// 上一轮误写成 `RateBadgeStyle.fromIndex(...)`（方法其实在 RateBadge 类上），
/// 导致 home.dart / search.dart 报 undefined_method。
RateBadgeStyle rateBadgeStyleFromIndex(int i) => RateBadgeStyle.values[
    i.clamp(0, RateBadgeStyle.values.length - 1).toInt()];

class _Palette {
  const _Palette(this.a, this.b, this.ink, this.glow);
  final Color a;
  final Color b;
  final Color ink;
  final bool glow;
}

_Palette _paletteOf(String rate, Color accent) {
  final double n = double.tryParse(rate) ?? 0;
  if (n >= 8) {
    return const _Palette(
        Color(0xFFFFD54A), Color(0xFFFF8A3D), Color(0xFF4A2600), true);
  }
  if (n >= 6.5) {
    return _Palette(accent, Color.lerp(accent, Colors.black, 0.28)!,
        Colors.white, false);
  }
  return const _Palette(
      Color(0xFF9FB0CC), Color(0xFF6B7D9E), Color(0xFF20283A), false);
}

Path _starPath(Offset c, double r) {
  final Path p = Path();
  for (int i = 0; i < 10; i++) {
    final double rr = i.isEven ? r : r * 0.45;
    final double a = -math.pi / 2 + i * math.pi / 5;
    final Offset pt =
        Offset(c.dx + math.cos(a) * rr, c.dy + math.sin(a) * rr);
    if (i == 0) {
      p.moveTo(pt.dx, pt.dy);
    } else {
      p.lineTo(pt.dx, pt.dy);
    }
  }
  p.close();
  return p;
}

void _paintText(Canvas canvas, String text, Offset center, TextStyle style) {
  final TextPainter tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
}

/// 评分角标：锦旗 / 勋章 / 圆点三款。
class RateBadge extends StatelessWidget {
  const RateBadge({
    super.key,
    required this.rate,
    this.style = RateBadgeStyle.flag,
    this.accent = const Color(0xFFEC4899),
    this.scale = 1.0,
    this.allowEmpty = false,
  });

  final String rate;
  final RateBadgeStyle style;
  final Color accent;
  final double scale;
  /// 无评分数据时仍绘制角标（只画星，不编造数字）——搜索结果用。
  final bool allowEmpty;

  @override
  Widget build(BuildContext context) {
    if (rate.isEmpty && !allowEmpty) return const SizedBox.shrink();
    final _Palette pal = _paletteOf(rate, accent);
    // 空评分时圆点款退化成锦旗（纯圆点没有星，不好看）
    final RateBadgeStyle effective = (rate.isEmpty &&
            style == RateBadgeStyle.dot)
        ? RateBadgeStyle.flag
        : style;
    // 每支显式 return：不依赖 Dart 3「case 可省略 break」的语言版本语义，
    // 也避免任何分析器把此处判成 fallthrough。
    if (effective == RateBadgeStyle.flag) {
      return SizedBox(
        width: 34 * scale,
        height: 52 * scale,
        child: CustomPaint(
            painter: _FlagPainter(rate: rate, pal: pal, scale: scale)),
      );
    }
    if (effective == RateBadgeStyle.medal) {
      return SizedBox(
        width: 34 * scale,
        // CSS：垂带 20、margin-bottom -9、圆牌 34 ⇒ 总高 45，留 3
        height: 48 * scale,
        child: CustomPaint(
            painter: _MedalPainter(rate: rate, pal: pal, scale: scale)),
      );
    }
    return Container(
      width: 28 * scale,
      height: 28 * scale,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        color: Color(0xFFEC4899),
        shape: BoxShape.circle,
        boxShadow: <BoxShadow>[
          BoxShadow(color: Color(0x55000000), blurRadius: 5)
        ],
      ),
      child: Text(
        rate,
        style: TextStyle(
            color: Colors.white,
            fontSize: 11 * scale,
            fontWeight: FontWeight.w800),
      ),
    );
  }
}

/// 锦旗：从顶边垂下的燕尾旗 + 三颗星 + 分数。
class _FlagPainter extends CustomPainter {
  const _FlagPainter({
    required this.rate,
    required this.pal,
    required this.scale,
  });

  final String rate;
  final _Palette pal;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Path flag = Path()
      ..moveTo(0, 0)
      ..lineTo(w, 0)
      ..lineTo(w, h)
      ..lineTo(w / 2, h * 0.72)
      ..lineTo(0, h)
      ..close();

    if (pal.glow) {
      canvas.drawPath(
        flag,
        Paint()
          ..color = const Color(0xFFFFAA3C).withValues(alpha: 0.7)
          ..maskFilter =
              ui.MaskFilter.blur(ui.BlurStyle.normal, 6 * scale),
      );
    }
    canvas.drawPath(
      flag,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, 0),
          Offset(0, h),
          <Color>[pal.a, pal.b],
        ),
    );

    // 三颗 8px 星
    final double sr = 4 * scale;
    for (int i = 0; i < 3; i++) {
      final double x = w / 2 + (i - 1) * 9 * scale;
      canvas.drawPath(
        _starPath(Offset(x, 7 * scale + sr), sr),
        Paint()..color = pal.ink,
      );
    }
    _paintText(
      canvas,
      rate,
      Offset(w / 2, h * 0.55),
      TextStyle(
        color: pal.ink,
        fontSize: 14 * scale,
        fontWeight: FontWeight.w800,
        height: 1,
      ),
    );
  }

  @override
  bool shouldRepaint(covariant _FlagPainter old) =>
      old.rate != rate || old.pal.a != pal.a || old.scale != scale;
}

/// 勋章：双燕尾垂带 + 圆牌 + 三星金字塔 + 分数。
class _MedalPainter extends CustomPainter {
  const _MedalPainter({
    required this.rate,
    required this.pal,
    required this.scale,
  });

  final String rate;
  final _Palette pal;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final double cx = size.width / 2;
    // 圆牌中心 = 垂带 20 - 重叠 9 + 半径 17 = 28（按 CSS 比例）。
    // 旧写法用 size.height - 17，容器 56 时中心落到 39，比应有多 11px，
    // 看起来「圆形偏下、和垂带脱节」。
    final double cy = 28 * scale;
    final double discR = 17 * scale;

    // 两条燕尾带（左 -6° / 右 +6°）
    for (final bool left in <bool>[true, false]) {
      canvas.save();
      canvas.translate(cx + (left ? -7 : 7) * scale, 0);
      canvas.rotate((left ? -6 : 6) * math.pi / 180);
      final double rw = 11 * scale;
      final double rh = 20 * scale;
      final Path ribbon = Path()
        ..moveTo(0, 0)
        ..lineTo(rw, 0)
        ..lineTo(rw, rh)
        ..lineTo(rw / 2, rh * 0.72)
        ..lineTo(0, rh)
        ..close();
      canvas.drawPath(ribbon, Paint()..color = pal.b);
      canvas.restore();
    }

    if (pal.glow) {
      canvas.drawCircle(
        Offset(cx, cy),
        discR + 8 * scale,
        Paint()
          ..color = const Color(0xFFFFAA3C).withValues(alpha: 0.55)
          ..maskFilter =
              ui.MaskFilter.blur(ui.BlurStyle.normal, 8 * scale),
      );
    }
    canvas.drawCircle(
      Offset(cx, cy),
      discR,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(cx - discR, cy - discR),
          Offset(cx + discR, cy + discR),
          <Color>[pal.a, pal.b],
        ),
    );
    canvas.drawCircle(
      Offset(cx, cy),
      discR,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.9)
        ..strokeWidth = 2 * scale
        ..style = PaintingStyle.stroke,
    );

    final double sr = 3 * scale;
    canvas.drawPath(
        _starPath(Offset(cx, cy - 8 * scale), sr), Paint()..color = pal.ink);
    canvas.drawPath(
        _starPath(Offset(cx - 3.5 * scale, cy - 3 * scale), sr),
        Paint()..color = pal.ink);
    canvas.drawPath(
        _starPath(Offset(cx + 3.5 * scale, cy - 3 * scale), sr),
        Paint()..color = pal.ink);
    _paintText(
      canvas,
      rate,
      Offset(cx, cy + 7 * scale),
      TextStyle(
          color: pal.ink,
          fontSize: 11 * scale,
          fontWeight: FontWeight.w800,
          height: 1),
    );
  }

  @override
  bool shouldRepaint(covariant _MedalPainter old) =>
      old.rate != rate || old.pal.a != pal.a || old.scale != scale;
}

/// 来源数量徽标（左上，如「10源」）。
class SourceCountBadge extends StatelessWidget {
  const SourceCountBadge(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.62),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(
              color: Colors.white.withValues(alpha: 0.22), width: 0.6),
        ),
        child: Text(
          text,
          style: const TextStyle(
              color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600),
        ),
      );
}

/// 季数徽章（左上，如「S2」）。
class SeasonBadge extends StatelessWidget {
  const SeasonBadge(this.season, {super.key});
  final int season;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: const Color(0xFF3B82F6).withValues(alpha: 0.80),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          'S$season',
          style: const TextStyle(
              color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600),
        ),
      );
}

/// 来源名标签（右下，如「极速资源」「dytt」）。
class SourceNameTag extends StatelessWidget {
  const SourceNameTag(this.name, {super.key});
  final String name;

  @override
  Widget build(BuildContext context) {
    if (name.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.52),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
            color: Colors.white.withValues(alpha: 0.28), width: 0.7),
      ),
      child: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white, fontSize: 10),
      ),
    );
  }
}
