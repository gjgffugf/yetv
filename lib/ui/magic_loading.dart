import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

/// 符阵加载动效 —— 按 MoonTVPlus 仓库 `src/components/LoadingStyle.tsx`
/// 与 `src/app/globals.css` 的 `.mtv-tal-*` 视觉参数用 Dart 重写。
///
/// 参数对照（原 CSS 以 150 为比例单位、默认阵盘 300px）：
///   - 细密刻度环 0.7deg/15deg，环带 62%~70%
///   - 粗刻度环 7deg/18deg，环带 79%~86%，反向自转
///   - 细线圆 inset 25/150，opacity .5
///   - 六芒星 inset 23/150，34s 自转，stroke 1.4 / opacity .7
///   - 十六卦位字，44s 自转，字号 12/150*s，未点亮 opacity .26
///   - 14 颗上升光点，bottom 16%，2.6~5s
///   - 阵心图标 40/150*s，0.55s 弹性 pop，白色 + 主题色辉光
///   - 换阶段 0.7s 炸开闪环
///   - 失败态：深紫 + 余烬绿，动画全停
///
/// 未复制任何 TS/CSS 源码文本，只对齐几何与配色。
/// 【第二十六轮】法阵盘面上转圈的中文文字统一改为应用加载文案。
/// 逐字符拆成 16 格（8 个字母 + 1 个分隔空格 + 7 个汉字），保持
/// 原版「十六卦位」的对称分布；空格只占位不绘制，正好把品牌名和
/// 中文提示分开。启动页与播放页共用同一个组件，一处改两页生效。
const String kLoadingCaption = 'YETVPLUS正在为您加载中';
const List<String> kTalismanRunes = <String>[
  'Y', 'E', 'T', 'V', 'P', 'L', 'U', 'S',
  ' ', '正', '在', '为', '您', '加', '载', '中',
];

/// 旋转加速倍率（用户要求 1.3×）。
/// 把主循环周期从 44s 缩到 44/1.3 ≈ 33.85s，aRunes = t·2π 即随之
/// 提速 1.3 倍；其余非旋转动画一律用 kCycleSec 换算成「真实秒数」，
/// 因此呼吸/光点/流光仍保持原速，不会被连带加速。
const double kSpinSpeed = 1.3;
const double kBaseCycleSec = 44.0;
const double kCycleSec = kBaseCycleSec / kSpinSpeed;

/// 阵心图标：转圈 / 播放三角 / 警告（失败态）。
enum TalismanIcon { spinner, play, alert }

class MagicTalismanLoader extends StatefulWidget {
  const MagicTalismanLoader({
    super.key,
    this.message = kLoadingCaption,
    this.size = 240,
    this.accent = const Color(0xFF3B82F6),
    this.dark = true,
    this.dead = false,
    this.showBar = false,
    this.progress = 0.0,
    this.activeStepIdx = 0,
    this.stepCount = 2,
    this.icon = TalismanIcon.spinner,
    this.subLabel = '',
  });

  final String message;
  final double size;
  final Color accent;
  final bool dark;
  final bool dead;
  final bool showBar;
  final double progress;
  final int activeStepIdx;
  final int stepCount;
  final TalismanIcon icon;
  final String subLabel;

  @override
  State<MagicTalismanLoader> createState() => _MagicTalismanLoaderState();
}

class _MagicTalismanLoaderState extends State<MagicTalismanLoader>
    with SingleTickerProviderStateMixin {
  // 原版卦位环 44s / 六芒星 34s；本轮整体提速 1.3×（周期 33.85s）。
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: (kCycleSec * 1000).round()),
  )..repeat();

  DateTime _stepAt = DateTime.now();

  @override
  void didUpdateWidget(covariant MagicTalismanLoader old) {
    super.didUpdateWidget(old);
    // 换阶段重放闪环 + 阵心 pop（对应源码里 key={idx} 重挂载）
    if (old.activeStepIdx != widget.activeStepIdx ||
        old.icon != widget.icon) {
      _stepAt = DateTime.now();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double s = widget.size;
    final Color acc =
        widget.dead ? const Color(0xFF8B5CF6) : widget.accent;
    final Color ink = widget.dark
        ? const Color(0xFFECECF4)
        : const Color(0xFF1C1C22);
    final double litRaw = widget.stepCount <= 0
        ? kTalismanRunes.length.toDouble()
        : (widget.activeStepIdx + 1) /
            widget.stepCount *
            kTalismanRunes.length;
    final int lit = litRaw.round().clamp(0, kTalismanRunes.length).toInt();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(
          width: s,
          height: s,
          child: AnimatedBuilder(
            animation: _ctrl,
            builder: (BuildContext _, Widget? __) {
              final double elapsed =
                  DateTime.now().difference(_stepAt).inMilliseconds / 1000.0;
              return CustomPaint(
                painter: _TalismanPainter(
                  t: _ctrl.value,
                  size: s,
                  accent: acc,
                  dead: widget.dead,
                  lit: lit,
                  icon: widget.icon,
                  stepElapsed: elapsed,
                ),
              );
            },
          ),
        ),
        if (widget.message.isNotEmpty) ...<Widget>[
          SizedBox(height: s * 0.09),
          Text(
            widget.message,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: widget.dead ? const Color(0xFF84CC16) : ink,
              fontSize: (s * 0.067).clamp(12.0, 20.0).toDouble(),
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
        if (widget.subLabel.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              widget.subLabel,
              style: TextStyle(
                  color: ink.withValues(alpha: 0.55), fontSize: 11),
            ),
          ),
        if (widget.showBar) ...<Widget>[
          SizedBox(height: s * 0.07),
          SizedBox(
            width: (s * 1.333).clamp(120.0, 400.0).toDouble(),
            height: (s * 0.02).clamp(4.0, 6.0).toDouble(),
            child: AnimatedBuilder(
              animation: _ctrl,
              builder: (BuildContext _, Widget? __) => CustomPaint(
                painter: _FlowBarPainter(
                  t: _ctrl.value,
                  accent: acc,
                  progress: widget.progress.clamp(0.0, 1.0).toDouble(),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _TalismanPainter extends CustomPainter {
  const _TalismanPainter({
    required this.t,
    required this.size,
    required this.accent,
    required this.dead,
    required this.lit,
    required this.icon,
    required this.stepElapsed,
  });

  final double t;
  final double size;
  final Color accent;
  final bool dead;
  final int lit;
  final TalismanIcon icon;
  final double stepElapsed;

  @override
  void paint(Canvas canvas, Size size) {
    final double s = this.size;
    final Offset c = Offset(s / 2, s / 2);
    final double r = s / 2;
    final Color acc = accent;
    final bool alive = !dead;
    // 原版：卦位环 44s、六芒星 34s（反向略慢）
    final double aRunes = t * 2 * math.pi;
    // 44/34 是「同一周期内六芒星比卦位环多转的比例」，属相对速率，
    // 不乘 kSpinSpeed —— t 本身已因周期缩短而快了 1.3 倍。
    final double aStar = t * (kBaseCycleSec / 34.0) * 2 * math.pi;
    final double breathe =
        alive ? 0.94 + 0.12 * (0.5 + 0.5 * math.sin(t * kCycleSec * 2 * math.pi / 3.0)) : 1.0;

    // ① 阵心柔光底（radial-gradient 70% 70% at 50% 40%，acc 13%）
    final Paint glow = Paint()
      ..shader = ui.Gradient.radial(
        Offset(c.dx, c.dy - r * 0.1),
        r * 0.72,
        <Color>[
          dead
              ? const Color(0x8F2E1065)
              : acc.withValues(alpha: 0.13),
          Colors.transparent,
        ],
        <double>[0.0, 1.0],
      );
    canvas.drawCircle(c, r * 0.72, glow);

    // ② 呼吸光晕环（inset 14/150，3s breathe，acc 45% → 透明 66%）
    final double glowR = r - s * 14 / 150;
    final Paint halo = Paint()
      ..shader = ui.Gradient.radial(
        c,
        glowR * breathe,
        <Color>[
          acc.withValues(alpha: dead ? 0.10 : 0.42),
          Colors.transparent,
        ],
        <double>[0.0, 0.66],
      );
    canvas.drawCircle(c, glowR * breathe, halo);

    // ③ 细密刻度环：0.7deg 刻度 / 15deg 周期，环带 62%~70%
    final Paint tick = Paint()
      ..color = acc.withValues(alpha: dead ? 0.22 : 0.60)
      ..strokeWidth = math.max(1.0, s * 0.004)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i < 24; i++) {
      final double a = i * 15 * math.pi / 180 + aRunes;
      final double r0 = r * 0.62;
      final double r1 = r * 0.70;
      canvas.drawLine(
        Offset(c.dx + math.cos(a) * r0, c.dy + math.sin(a) * r0),
        Offset(c.dx + math.cos(a) * r1, c.dy + math.sin(a) * r1),
        tick,
      );
    }

    // ④ 粗刻度环（反向）：7deg 亮段 / 18deg 周期，环带 79%~86%
    final double dashR = r - s * 13 / 150;
    final Paint dash = Paint()
      ..color = acc.withValues(alpha: dead ? 0.18 : 0.55)
      ..strokeWidth = dashR * 0.075
      ..style = PaintingStyle.stroke;
    for (int i = 0; i < 20; i++) {
      final double a = i * 18 * math.pi / 180 - aRunes * 0.7;
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: dashR * 0.825),
        a,
        7 * math.pi / 180,
        false,
        dash,
      );
    }

    // ⑤ 细线圆（inset 25/150，opacity .5）
    final Paint line = Paint()
      ..color = acc.withValues(alpha: dead ? 0.22 : 0.50)
      ..strokeWidth = math.max(1.0, s * 1.5 / 150)
      ..style = PaintingStyle.stroke;
    canvas.drawCircle(c, r - s * 25 / 150, line);

    // ⑥ 六芒星：两个正三角形（viewBox 100 的 50,7 / 88,72 / 12,72 等）
    final double starHalf = (s - 2 * s * 23 / 150) / 2;
    final double starR = starHalf / 50.0;
    final Path star = Path();
    void tri(double x1, double y1, double x2, double y2, double x3, double y3) {
      star.moveTo((x1 - 50) * starR, (y1 - 50) * starR);
      star.lineTo((x2 - 50) * starR, (y2 - 50) * starR);
      star.lineTo((x3 - 50) * starR, (y3 - 50) * starR);
      star.close();
    }

    tri(50, 7, 88, 72, 12, 72);
    tri(50, 93, 12, 28, 88, 28);
    final Paint starPaint = Paint()
      ..color = acc.withValues(alpha: dead ? 0.25 : 0.70)
      ..strokeWidth = math.max(1.1, s * 1.4 / 150)
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(aStar);
    canvas.drawPath(star, starPaint);
    canvas.restore();

    // ⑦ 十六卦位字（44s 自转，斜排），点亮数随阶段递增
    final double fs = (s * 12 / 150).clamp(9.0, 24.0).toDouble();
    for (int i = 0; i < kTalismanRunes.length; i++) {
      final double a = i / kTalismanRunes.length * 2 * math.pi + aRunes;
      if (kTalismanRunes[i].trim().isEmpty) continue; // 分隔空格不绘制
      final bool on = i < lit;
      final Color col = dead
          ? (on ? const Color(0xFF84CC16) : acc)
          : (on ? acc : acc.withValues(alpha: 0.26));
      final TextPainter tp = TextPainter(
        text: TextSpan(
          text: kTalismanRunes[i],
          style: TextStyle(
            color: col,
            fontSize: fs,
            fontWeight: FontWeight.w600,
            fontFamily: 'serif',
            shadows: on
                ? <ui.Shadow>[
                    ui.Shadow(
                        color: dead
                            ? const Color(0xFF84CC16)
                            : acc.withValues(alpha: 0.85),
                        blurRadius: s * 9 / 150),
                  ]
                : null,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(a);
      canvas.translate(0, -r * 0.86);
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
      canvas.restore();
    }

    // ⑧ 14 颗上升光点（确定性哈希代替 Math.random，与源码一致）
    if (alive) {
      for (int i = 0; i < 14; i++) {
        double hash(int n) =>
            (math.sin(i * 12.9898 + n * 78.233) * 43758.5453).abs() % 1;
        final double left = 0.12 + hash(1) * 0.76;
        final double dur = 2.6 + hash(2) * 2.4;
        final double delay = hash(3) * 3.0;
        final double dot = (5 + hash(4) * 5) * s / 300;
        final double phase = ((t * kCycleSec / dur + delay) % 1.0);
        final double rise = s * 140 / 150 * phase;
        final double y = s * 0.84 - rise;
        final double x = s * left;
        final double op = phase < 0.2
            ? phase / 0.2
            : (1.0 - (phase - 0.2) / 0.8).clamp(0.0, 1.0).toDouble();
        if (op <= 0) continue;
        final Paint haloDot = Paint()
          ..color = acc.withValues(alpha: 0.35 * op)
          ..maskFilter =
              ui.MaskFilter.blur(ui.BlurStyle.normal, math.max(3.0, dot * 1.6));
        canvas.drawCircle(Offset(x, y), dot * 1.8, haloDot);
        canvas.drawCircle(
            Offset(x, y),
            dot / 2,
            Paint()..color = acc.withValues(alpha: 0.95 * op));
      }
    }

    // ⑨ 换阶段炸开的闪环（0.7s，scale .5→1.5，opacity .9→0）
    if (alive && stepElapsed < 0.7) {
      final double k = stepElapsed / 0.7;
      final double rr = r * (0.5 + k);
      canvas.drawCircle(
        c,
        rr,
        Paint()
          ..color = acc.withValues(alpha: 0.9 * (1 - k))
          ..strokeWidth = math.max(1.5, s * 2 / 150)
          ..style = PaintingStyle.stroke,
      );
    }

    // ⑩ 阵心图标（40/150*s，白色 + 辉光，0.55s 弹性 pop）
    final double iconS = s * 40 / 150;
    double pop = 1.0;
    if (stepElapsed < 0.55) {
      final double k = stepElapsed / 0.55;
      // cubic-bezier(0.34,1.56,0.64,1) 的近似：先冲到 1.25 再回落
      pop = k < 0.6 ? 0.3 + (1.25 - 0.3) * (k / 0.6) : 1.25 - 0.25 * ((k - 0.6) / 0.4);
    }
    final Color core = dead ? const Color(0xFF84CC16) : Colors.white;
    final Paint corePaint = Paint()
      ..color = core
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(2.0, iconS * 0.09)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.scale(pop);
    if (icon == TalismanIcon.play) {
      final Path p = Path();
      final double q = iconS * 0.42;
      p.moveTo(-q * 0.62, -q);
      p.lineTo(q, 0);
      p.lineTo(-q * 0.62, q);
      p.close();
      canvas.drawPath(
          p,
          Paint()
            ..color = core
            ..style = PaintingStyle.fill);
      canvas.drawPath(
          p,
          Paint()
            ..color = core.withValues(alpha: 0.35)
            ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, iconS * 0.35)
            ..style = PaintingStyle.fill);
    } else if (icon == TalismanIcon.alert) {
      canvas.drawCircle(Offset.zero, iconS * 0.42, corePaint);
      canvas.drawLine(Offset(0, -iconS * 0.20), Offset(0, iconS * 0.08), corePaint);
      canvas.drawCircle(Offset(0, iconS * 0.22), math.max(1.4, iconS * 0.035),
          Paint()..color = core);
    } else {
      // C 形旋转弧：起始角随 44s 主循环转动
      final double sweep = math.pi * 1.55;
      final double start = -math.pi / 2 + aRunes * 1.6;
      final Rect rect = Rect.fromCircle(center: Offset.zero, radius: iconS * 0.40);
      canvas.drawArc(
          rect,
          start,
          sweep,
          false,
          Paint()
            ..color = core.withValues(alpha: 0.28)
            ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, iconS * 0.28)
            ..style = PaintingStyle.stroke
            ..strokeWidth = corePaint.strokeWidth);
      canvas.drawArc(rect, start, sweep, false, corePaint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TalismanPainter old) =>
      old.t != t ||
      old.stepElapsed != stepElapsed ||
      old.lit != lit ||
      old.icon != icon ||
      old.dead != dead ||
      old.accent != accent ||
      old.size != size;
}

/// 底部细进度条：轨道 acc 22%，填充渐变 + 1.2s 流光 + 头部亮块。
class _FlowBarPainter extends CustomPainter {
  const _FlowBarPainter({
    required this.t,
    required this.accent,
    required this.progress,
  });

  final double t;
  final Color accent;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final RRect track = RRect.fromRectAndRadius(
        Offset.zero & size, Radius.circular(size.height / 2));
    canvas.drawRRect(
        track, Paint()..color = accent.withValues(alpha: 0.22));
    final double w = size.width * progress;
    if (w <= 0) return;
    final Rect fill = Rect.fromLTWH(0, 0, w, size.height);
    final RRect fillR = RRect.fromRectAndRadius(
        fill, Radius.circular(size.height / 2));
    canvas.save();
    canvas.clipRRect(fillR);
    canvas.drawRect(
      fill,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, 0),
          Offset(w, 0),
          <Color>[
            accent.withValues(alpha: 0.55),
            accent,
            accent.withValues(alpha: 0.85),
          ],
        ),
    );
    // 流光：1.2s 周期、只在填充段内游走
    final double k = (t * kCycleSec / 1.2) % 1.0;
    final double lightW = w * 0.55;
    final double lx = -lightW + (w + lightW) * k;
    canvas.drawRect(
      Rect.fromLTWH(lx, 0, lightW, size.height),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(lx, 0),
          Offset(lx + lightW, 0),
          <Color>[
            Colors.white.withValues(alpha: 0.0),
            Colors.white.withValues(alpha: 0.55),
            Colors.white.withValues(alpha: 0.0),
          ],
        ),
    );
    canvas.restore();
    // 头部亮块（对应 CSS 里填充前沿那一点）
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(math.max(0, w - size.height * 1.2), 0,
              size.height * 1.2, size.height),
          Radius.circular(size.height / 2)),
      Paint()..color = Colors.white.withValues(alpha: 0.85),
    );
  }

  @override
  bool shouldRepaint(covariant _FlowBarPainter old) =>
      old.t != t || old.progress != progress || old.accent != accent;
}
