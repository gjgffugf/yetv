// 液态玻璃「适配层」（YETV PLUS 专用）。
//
// 【第二十二轮关键修复：折射层固定在屏幕、不跟随卡片】
//   上一轮自写的 `LunaRefraction` 把**卡片局部 Rect(0,0,w,h)** 直接填进
//   shader 的 uBarRectPx。但 widget 级 BackdropFilter 的输入是**整屏 backdrop
//   纹理**，shader 的 fragCoord 是全局/纹理坐标 —— 局部 Rect 等于把玻璃 SDF
//   画在屏幕左上角一个固定矩形里。结果：卡片滚动走了玻璃留在原地，表现为
//   图一~三的横向分界线、图五右侧缺一块、图六「固定在屏幕层面」。
//
//   现在**直接复用 Luna 核心 `LiquidGlassCard`**（仓库原版，一行不改）：
//   它的 RenderLiquidGlassBackdrop 在 paint 里每帧 `getTransformTo(null)`
//   把局部几何变换成全局物理像素，并显式新建 BackdropFilterLayer 把 uniform
//   推入 scene；同时通过 `_ancestorRepaintsOf` 监听 ScrollPosition，滚动时
//   relayout 更新 paintOffset → 坐标零延迟同步。frost 设 0.008 走 1-tap
//   清晰采样，保留 Snell 折射 / Cauchy 色散 / Fresnel 边缘光、去掉磨砂。
//
//   * 大卡片 / Dock 胶囊：Luna 真折射 + 极淡描边（不填充，不挡折射）。
//   * 小按钮 blur=0：纯装饰玻璃（自绘边缘光，零 GPU 层、不会被裁切）。
//   * 按压用 spring 驱动高光强度，不 push 任何 TransformLayer / OpacityLayer。
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../luna/luna_glass_switch.dart';
import '../../luna/luna_theme.dart';
import '../../luna/liquid_glass_surface.dart';
import 'luna_refraction.dart';

/// 全局玻璃参数：品牌色 / 明暗 / 模糊强度 / 边缘光强度。
class GlassScope extends InheritedWidget {
  const GlassScope({
    super.key,
    required super.child,
    this.brand = const Color(0xFF7C6BFF),
    this.dark = true,
    this.frost = 0.50,
    this.rimIntensity = 0.88,
  });

  final Color brand;
  final bool dark;
  final double frost;
  final double rimIntensity;

  static GlassScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassScope>();

  static GlassScope of(BuildContext context) =>
      maybeOf(context) ?? const GlassScope(child: SizedBox.shrink());

  @override
  bool updateShouldNotify(GlassScope oldWidget) =>
      brand != oldWidget.brand ||
      dark != oldWidget.dark ||
      frost != oldWidget.frost ||
      rimIntensity != oldWidget.rimIntensity;
}

/// 深浅模式适配：仍走 Luna 的 LunaBackdropStyle（LunaGlassSwitch 会读取它），
/// 但本适配层的颜色以 GlassScope 为准，不依赖 shader tone。
class GlassThemeHost extends StatelessWidget {
  const GlassThemeHost({super.key, required this.dark, required this.child});

  final bool dark;
  final Widget child;

  @override
  Widget build(BuildContext context) => LunaBackdropStyle(
        solidColor: dark ? null : const Color(0xFFF4EBDD),
        adaptiveGlass: true,
        child: child,
      );
}

class _GlassPalette {
  const _GlassPalette({
    required this.top,
    required this.bottom,
    required this.border,
    required this.rim,
    required this.text,
  });

  final Color top;
  final Color bottom;
  final Color border;
  final Color rim;
  final Color text;

  static _GlassPalette of(bool dark, bool highlighted, Color? tint) {
    // 调用点常传 brand.withOpacity(0.26) 表示「选中」，这里要还原成
    // 不透明色，否则边缘光再乘一次 alpha 会淡到看不见。
    final Color t = (tint ?? const Color(0xFF7C6BFF)).withOpacity(1.0);
    if (dark) {
      return _GlassPalette(
        top: Colors.white.withOpacity(highlighted ? 0.17 : 0.115),
        bottom: Colors.white.withOpacity(highlighted ? 0.075 : 0.045),
        border: highlighted
            ? t.withOpacity(0.72)
            : Colors.white.withOpacity(0.26),
        rim: highlighted ? t : Colors.white,
        text: Colors.white,
      );
    }
    return _GlassPalette(
      top: Colors.white.withOpacity(0.74),
      bottom: Colors.white.withOpacity(0.44),
      border: highlighted
          ? t.withOpacity(0.72)
          : Colors.white.withOpacity(0.88),
      rim: highlighted ? t : Colors.white,
      text: const Color(0xFF171922),
    );
  }
}

/// 自绘折射高光：边缘光 + 顶部弧光 + 斜向折射带 + 底部暗边。
/// 这是「适配」而非 Luna shader 的复制，纯 Canvas 绘制，不产生额外 Layer。
class _GlassHighlightPainter extends CustomPainter {
  const _GlassHighlightPainter({
    required this.radius,
    required this.dark,
    required this.rim,
    required this.strength,
    required this.press,
  });

  final double radius;
  final bool dark;
  final Color rim;
  final double strength;
  final double press;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Rect rect = Offset.zero & size;
    final RRect rr = RRect.fromRectAndRadius(
      rect.deflate(0.7),
      Radius.circular(radius.clamp(0.0, size.shortestSide * 0.5).toDouble()),
    );
    final double k =
        (strength * (0.82 + 0.35 * press)).clamp(0.0, 1.4).toDouble();

    // 1) Fresnel 风格边缘光：左上亮、右下淡、左下再回一点
    final Paint rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.05 + 0.55 * press
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          rim.withOpacity(0.92 * k),
          rim.withOpacity(0.10 * k),
          rim.withOpacity(0.46 * k),
        ],
        stops: const <double>[0.0, 0.56, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rr, rimPaint);

    canvas.save();
    canvas.clipRRect(rr);

    // 2) 顶部弧光（玻璃厚度感）
    // 【第二十六轮】原来按 height*0.46 铺满上半张卡片，在「检查更新 /
    // 应用设置 / 退出登录」这种 46~62px 的矮卡片上就变成一条浮在内容
    // 上方的粗白横条，与下方描边视觉分离，看起来像折射层错位。
    // 改成固定上限 14px 的薄高光：大卡片仍是自然渐隐，矮卡片不再分层。
    final double glowH = math.min(size.height * 0.24, 14.0);
    final Rect glowRect = Rect.fromLTWH(0, 0, size.width, glowH);
    final Paint topGlow = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[
          rim.withOpacity((0.13 + 0.09 * press) * k),
          rim.withOpacity(0.0),
        ],
      ).createShader(glowRect);
    canvas.drawRect(glowRect, topGlow);

    // 3) 斜向折射带（两道，模拟 Snell 折射的亮带）
    final double bandA = (0.052 + 0.05 * press) * k;
    final Paint band = Paint()..color = rim.withOpacity(bandA);
    final Path p1 = Path()
      ..moveTo(size.width * 0.04, size.height)
      ..lineTo(size.width * 0.30, 0)
      ..lineTo(size.width * 0.43, 0)
      ..lineTo(size.width * 0.17, size.height)
      ..close();
    canvas.drawPath(p1, band);
    final Paint band2 = Paint()..color = rim.withOpacity(bandA * 0.55);
    final Path p2 = Path()
      ..moveTo(size.width * 0.55, size.height)
      ..lineTo(size.width * 0.80, 0)
      ..lineTo(size.width * 0.86, 0)
      ..lineTo(size.width * 0.61, size.height)
      ..close();
    canvas.drawPath(p2, band2);

    // 4) 底部暗边，让卡片「坐」在壁纸上
    canvas.drawRect(
      Rect.fromLTWH(0, size.height - 2.0, size.width, 2.0),
      Paint()..color = Colors.black.withOpacity(dark ? 0.12 : 0.055),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlassHighlightPainter old) =>
      old.radius != radius ||
      old.dark != dark ||
      old.rim != rim ||
      old.strength != strength ||
      old.press != press;
}

/// 统一的玻璃外壳。所有卡片 / 按钮都走它，保证行为一致、不会错位或裁切。
class _GlassShell extends StatefulWidget {
  const _GlassShell({
    required this.child,
    required this.radius,
    required this.padding,
    required this.blur,
    required this.dark,
    required this.highlighted,
    required this.tint,
    required this.strength,
    required this.textColor,
    required this.boldText,
    required this.centerContent,
    required this.expand,
    required this.margin,
    required this.constraints,
    this.onTap,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final double blur;
  final bool dark;
  final bool highlighted;
  final Color? tint;
  final double strength;
  final Color? textColor;
  final bool boldText;
  final bool centerContent;
  final bool expand;
  final EdgeInsetsGeometry? margin;
  final BoxConstraints? constraints;
  final VoidCallback? onTap;

  @override
  State<_GlassShell> createState() => _GlassShellState();
}

class _GlassShellState extends State<_GlassShell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _press = AnimationController(
    vsync: this,
    lowerBound: -0.22,
    upperBound: 1.30,
    value: 0.0,
    duration: const Duration(milliseconds: 460),
  );

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  void _down() {
    if (widget.onTap == null) return;
    _press.value = 1.0;
    HapticFeedback.selectionClick();
  }

  void _release() {
    if (widget.onTap == null) return;
    _press.animateTo(0.0, curve: Curves.elasticOut);
  }

  @override
  Widget build(BuildContext context) {
    final _GlassPalette pal = _GlassPalette.of(
        widget.dark, widget.highlighted, widget.tint);
    final BorderRadius r = BorderRadius.circular(widget.radius);

    Widget inner = Padding(padding: widget.padding, child: widget.child);
    if (widget.textColor != null) {
      inner = DefaultTextStyle.merge(
        textAlign: widget.centerContent ? TextAlign.center : null,
        style: TextStyle(
          color: widget.textColor,
          fontWeight: widget.boldText ? FontWeight.w700 : FontWeight.w600,
          // 【第三十一轮】按钮文字整体放大一档，玻璃卡片上更易读。
          fontSize: 15,
        ),
        child: inner,
      );
    }
    if (widget.centerContent) inner = Center(child: inner);

    // 按压只重建装饰与高光，child 被缓存，不重排、不重播动画
    // 大表面：Luna shader 真折射主导，只加一圈极淡描边（不填充）。
    // 小按钮（blur==0）：无折射，用自绘高光勾出形状，零 GPU 层。
    Widget body = AnimatedBuilder(
      animation: _press,
      builder: (BuildContext context, Widget? cached) {
        final double p = _press.value.clamp(0.0, 1.0).toDouble();
        // AnimatedBuilder 的 builder 第二参数静态类型是 Widget?，
        // 即使构造时传了 child: inner 也仍可空；RefractionEdge.child
        // 要求非空 Widget，故用空 Widget 兜底（实际永远走 inner）。
        final Widget content = cached ?? const SizedBox.shrink();
        return widget.blur > 0
            ? RefractionEdge(
                radius: widget.radius,
                dark: widget.dark,
                strength: widget.strength * (0.9 + 0.2 * p),
                highlighted: widget.highlighted,
                tint: pal.rim,
                child: content,
              )
            : CustomPaint(
                foregroundPainter: _GlassHighlightPainter(
                  radius: widget.radius,
                  dark: widget.dark,
                  rim: pal.rim,
                  strength: widget.strength * 0.72,
                  press: p,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: r,
                    // 小按钮保留极轻薄霜，避免完全「透明看不见」；
                    // 这是唯一残留的填充，不含 blur。
                    // 【第三十五轮】浅色模式按钮背景要真的变白：旧代码把
                    // pal.top（浅色是 0.74 白）强行覆盖成 0.055 alpha，导致
                    // 「检查更新 / 设置」这类 blur:0 卡片在浅色下几乎透明。
                    color: pal.top.withValues(
                        alpha: widget.dark ? 0.055 : 0.62),
                    border: Border.all(
                        color: pal.border.withValues(
                            alpha: widget.dark ? 0.55 : 0.85),
                        width: 0.9),
                  ),
                  child: content,
                ),
              );
      },
      child: inner,
    );

    // blur>0 ⇒ 直接交给 Luna 核心渲染层（全局坐标 / 滚动同步 / Layer 复用
    // 全由仓库原版处理）。自写 LunaRefraction 因坐标空间错误已废弃。
    // 0.008 ⇒ shader 走 1-tap 清晰路径，有折射无磨砂。
    Widget visual = widget.blur > 0
        ? LiquidGlassCard(
            borderRadius: widget.radius,
            frostStrength: 0.008,
            rimIntensity: widget.strength.clamp(0.0, 1.0).toDouble(),
            focus: widget.highlighted ? 0.22 : 0.05,
            padding: EdgeInsets.zero,
            child: body,
          )
        : ClipRRect(borderRadius: r, child: body);

    if (widget.constraints != null) {
      visual = ConstrainedBox(constraints: widget.constraints!, child: visual);
    }
    if (widget.expand) {
      visual = SizedBox(width: double.infinity, child: visual);
    }
    if (widget.onTap != null) {
      visual = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _down(),
        onTapUp: (_) => _release(),
        onTapCancel: _release,
        onTap: widget.onTap,
        child: visual,
      );
    }
    if (widget.margin != null) {
      visual = Padding(padding: widget.margin!, child: visual);
    }
    return visual;
  }
}

/// 液态玻璃卡片（大表面，带真实背景折射模糊）。
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.color,
    this.padding,
    this.margin,
    this.radius = 22,
    this.onTap,
    this.frost,
    this.tintAlpha,
    this.blur = 7.0,
    this.constraints,
    this.centerContent = false,
  });

  final Widget child;
  final Color? color;
  /// 按钮型卡片：把 child 垂直居中，避免固定高度下文字贴顶（偏上）。
  final bool centerContent;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double radius;
  final VoidCallback? onTap;
  final double? frost;
  final double? tintAlpha;
  final double blur;
  final BoxConstraints? constraints;

  @override
  Widget build(BuildContext context) {
    final GlassScope s = GlassScope.of(context);
    return _GlassShell(
      child: child,
      radius: radius,
      padding: padding ?? const EdgeInsets.all(14),
      blur: (blur *
              (frost == null
                  ? 1.0
                  : (frost! / 0.50).clamp(0.5, 1.6)))
          .toDouble(),
      dark: s.dark,
      highlighted: color != null,
      tint: color,
      strength: color != null ? 1.0 : s.rimIntensity,
      textColor: null,
      boldText: false,
      centerContent: centerContent,
      expand: false,
      margin: margin,
      constraints: constraints,
      onTap: onTap,
    );
  }
}

/// 通用玻璃表面（Dock 用）。参数与旧版保持兼容，但走稳定实现。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.radius = 24,
    this.frost,
    this.rimIntensity,
    this.press = 0,
    this.ripple = 0,
    this.focus = 0,
    this.timeRad = 0,
    this.lightAngle = 0,
    this.touch,
    this.tintAlpha = 0,
  });

  final Widget child;
  final double radius;
  final double? frost;
  final double? rimIntensity;
  final double press, ripple, focus, timeRad, lightAngle;
  final Offset? touch;
  final double tintAlpha;

  @override
  Widget build(BuildContext context) {
    final GlassScope s = GlassScope.of(context);
    return _GlassShell(
      child: child,
      radius: radius,
      padding: EdgeInsets.zero,
      blur:
          (9.0 * ((frost ?? s.frost) / 0.50).clamp(0.5, 1.6)).toDouble(),
      dark: s.dark,
      highlighted: false,
      tint: null,
      strength: rimIntensity ?? s.rimIntensity,
      textColor: null,
      boldText: false,
      centerContent: false,
      expand: false,
      margin: null,
      constraints: null,
      onTap: null,
    );
  }
}

/// 主按钮：装饰玻璃（blur=0，零 GPU 层、绝不会被裁切）。
class GlassButton extends StatelessWidget {
  const GlassButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.style,
    this.radius = 18,
    this.padding =
        const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
    this.tint,
    this.expand = true,
  });

  final VoidCallback? onPressed;
  final Widget child;
  final ButtonStyle? style;
  final double radius;
  final EdgeInsets padding;
  final Color? tint;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final GlassScope s = GlassScope.of(context);
    return _GlassShell(
      child: child,
      radius: radius,
      padding: padding,
      blur: 0,
      dark: s.dark,
      highlighted: tint != null,
      tint: tint,
      strength: 0.95,
      textColor: s.dark ? Colors.white : const Color(0xFF111122),
      boldText: true,
      centerContent: true,
      expand: expand,
      margin: null,
      constraints: null,
      onTap: onPressed,
    );
  }
}

class GlassTextButton extends StatelessWidget {
  const GlassTextButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.style,
    this.radius = 14,
    this.padding =
        const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
  });

  final VoidCallback? onPressed;
  final Widget child;
  final ButtonStyle? style;
  final double radius;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final GlassScope s = GlassScope.of(context);
    return _GlassShell(
      child: child,
      radius: radius,
      padding: padding,
      blur: 0,
      dark: s.dark,
      highlighted: false,
      tint: null,
      strength: 0.78,
      textColor: style?.foregroundColor?.resolve(<WidgetState>{}) ?? s.brand,
      boldText: true,
      centerContent: true,
      expand: false,
      margin: null,
      constraints: null,
      onTap: onPressed,
    );
  }
}

class GlassOutlinedButton extends StatelessWidget {
  const GlassOutlinedButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.style,
    this.radius = 18,
    this.padding =
        const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
  });

  final VoidCallback? onPressed;
  final Widget child;
  final ButtonStyle? style;
  final double radius;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final GlassScope s = GlassScope.of(context);
    return _GlassShell(
      child: child,
      radius: radius,
      padding: padding,
      blur: 0,
      dark: s.dark,
      highlighted: false,
      tint: null,
      strength: 1.0,
      textColor: style?.foregroundColor?.resolve(<WidgetState>{}) ?? s.brand,
      boldText: true,
      centerContent: true,
      expand: true,
      margin: null,
      constraints: null,
      onTap: onPressed,
    );
  }
}

/// 圆形液滴图标按钮：装饰玻璃 + 圆形裁切，无 shader。
class GlassIconButton extends StatelessWidget {
  const GlassIconButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.color,
    this.iconSize,
    this.tooltip,
    this.padding = const EdgeInsets.all(9),
    this.constraints,
    this.style,
    this.radius = 18,
  });

  final Widget icon;
  final VoidCallback? onPressed;
  final Color? color;
  final double? iconSize;
  final String? tooltip;
  final EdgeInsets padding;
  final BoxConstraints? constraints;
  final ButtonStyle? style;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final GlassScope s = GlassScope.of(context);
    Widget inner = _GlassShell(
      child: IconTheme.merge(
        data: IconThemeData(
          size: iconSize ?? 22,
          color: color ??
              style?.foregroundColor?.resolve(<WidgetState>{}) ??
              (s.dark ? Colors.white : const Color(0xFF171922)),
        ),
        child: Center(child: icon),
      ),
      radius: 20,
      padding: const EdgeInsets.all(8),
      blur: 0,
      dark: s.dark,
      highlighted: false,
      tint: null,
      strength: 0.95,
      textColor: null,
      boldText: false,
      centerContent: false,
      expand: false,
      margin: null,
      constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
      onTap: onPressed,
    );
    // 关键：InputDecorator 给 suffixIcon 的是「尽可能宽」的松弛约束，
    // 若不锁死宽高，这颗按钮会被撑成整个搜索框（截图里那个大白块）。
    inner = SizedBox(
      width: constraints?.maxWidth.isFinite == true
          ? constraints!.maxWidth
          : 40,
      height: constraints?.maxHeight.isFinite == true
          ? constraints!.maxHeight
          : 40,
      child: inner,
    );
    return tooltip == null ? inner : Tooltip(message: tooltip!, child: inner);
  }
}

/// 开关：复用 Luna 的弹簧物理开关（不依赖 shader backdrop）。
class GlassSwitch extends StatelessWidget {
  const GlassSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.activeColor,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color? activeColor;

  @override
  Widget build(BuildContext context) => LunaGlassSwitch(
        value: value,
        onChanged: onChanged,
        enabled: onChanged != null,
      );
}

/// 玻璃轨道滑块：仅轨道与 thumb 着色，不新增滤镜层。
class GlassSlider extends StatelessWidget {
  const GlassSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.label,
    this.activeColor,
    this.inactiveColor,
    this.onChangeEnd,
  });

  final double value;
  final ValueChanged<double>? onChanged;
  final double min, max;
  final int? divisions;
  final String? label;
  final Color? activeColor, inactiveColor;
  final ValueChanged<double>? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final Color brand = activeColor ?? GlassScope.of(context).brand;
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 5,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
        activeTrackColor: brand.withOpacity(0.85),
        inactiveTrackColor: Colors.white.withOpacity(0.28),
        thumbColor: Colors.white,
        overlayColor: brand.withOpacity(0.25),
        valueIndicatorColor: brand.withOpacity(0.9),
        valueIndicatorTextStyle:
            const TextStyle(color: Colors.white, fontSize: 11),
      ),
      child: Slider(
        value: value.clamp(min, max).toDouble(),
        onChanged: onChanged,
        onChangeEnd: onChangeEnd,
        min: min,
        max: max,
        divisions: divisions,
        label: label,
      ),
    );
  }
}
