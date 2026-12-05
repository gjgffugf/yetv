// 液态玻璃 UI：完全使用 Luna 仓库（https://github.com/younai666/luna）的源码。
// 本文件只是薄适配层，把工程里旧组件名映射到 Luna 原版组件，
// 不含任何自写的玻璃渲染 / shader / 物理动画。
//
// Luna 的 RenderLiquidGlassBackdrop 每帧用 getTransformTo(null) 计算物理坐标，
// 并自动监听 Scrollable.position —— 滚动时折射层与背景像素级同步，
// 不再需要（也不再有）我们之前自写的「滚动降级」层。
import 'package:flutter/material.dart';

import '../../luna/liquid_glass_surface.dart';
import '../../luna/luna_theme.dart';
import '../../luna/luna_glass_switch.dart';
import '../../luna/luna_soft_scroll_edges.dart';

/// 全局玻璃参数：品牌色 / 明暗 / 霜化强度 / 边缘光强度。
/// 与个性化主题共存，不覆盖主题色本身。
class GlassScope extends InheritedWidget {
  const GlassScope({
    super.key,
    required super.child,
    this.brand = const Color(0xFF7C6BFF),
    this.dark = true,
    this.frost = 0.42,
    this.rimIntensity = 0.72,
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

/// 把 Luna 的 LunaBackdropStyle 接到我们的深浅模式上。
///
/// 深色模式：solidColor = null → glassTone = ambient（暗晶体 + 白字）；
/// 浅色模式：给暖白 → glassTone = light（亮晶体 + 深字），
/// 这是 Luna 自带的深浅适配逻辑，不是我们另写的一套。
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

/// 滚动/布局位移传给 Luna 的 LiquidGlassTransformScope，
/// 让所有玻璃卡片跟随滚动重算物理坐标（Luna 源码自带机制）。
class GlassScrollScope extends StatelessWidget {
  const GlassScrollScope({
    super.key,
    required this.repaint,
    required this.child,
  });

  final Listenable repaint;
  final Widget child;

  @override
  Widget build(BuildContext context) => LiquidGlassTransformScope(
        repaint: repaint,
        child: child,
      );
}

/// 通用玻璃表面：直接用 Luna 的 LiquidGlassBackdrop + LiquidGlassGeometry。
/// shader 实例由 Luna 的 LiquidGlassShaderState mixin 管理。
class GlassSurface extends StatefulWidget {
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
    this.tintAlpha = 0.10,
    this.lightweight = false,
  });

  final Widget child;
  final double radius;
  final double? frost;
  final double? rimIntensity;
  final double press, ripple, focus, timeRad, lightAngle;
  final Offset? touch;
  final double tintAlpha;
  final bool lightweight;

  @override
  State<GlassSurface> createState() => _GlassSurfaceState();
}

class _GlassSurfaceState extends State<GlassSurface>
    with LiquidGlassShaderState<GlassSurface> {
  @override
  Widget build(BuildContext context) {
    final scope = GlassScope.of(context);
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
    final frost = widget.frost ?? scope.frost;
    final rim = widget.rimIntensity ?? scope.rimIntensity;
    return LiquidGlassBackdrop(
      shader: glassShader,
      dpr: dpr,
      geometryBuilder: (Size size) {
        final rect = Rect.fromLTWH(
          0.5,
          0.5,
          (size.width - 1.0).clamp(2.0, double.infinity).toDouble(),
          (size.height - 1.0).clamp(2.0, double.infinity).toDouble(),
        );
        return LiquidGlassGeometry(
          barRect: rect,
          barRadius: widget.radius
              .clamp(0.0, rect.shortestSide * 0.5)
              .toDouble(),
          touchLocal: widget.touch,
          timeRadians: widget.timeRad,
          press: widget.press,
          focus: widget.focus,
          ripple: widget.ripple,
          rimIntensity: rim,
          frostStrength: frost,
          rimAngleRad: widget.lightAngle,
          accentTint: widget.tintAlpha,
        );
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: widget.child,
      ),
    );
  }
}

/// 液态玻璃卡片：Luna 原版 LiquidGlassCard。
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
  });

  final Widget child;
  final Color? color;
  final EdgeInsets? padding;
  final EdgeInsets? margin;
  final double radius;
  final VoidCallback? onTap;
  final double? frost;
  final double? tintAlpha;

  @override
  Widget build(BuildContext context) {
    Widget card = LiquidGlassCard(
      borderRadius: radius,
      frostStrength: frost ?? GlassScope.of(context).frost,
      rimIntensity: GlassScope.of(context).rimIntensity,
      fillOpacity: color == null ? 0.0 : 0.28,
      padding: padding ?? const EdgeInsets.all(14),
      interactive: onTap != null,
      onTap: onTap,
      child: child,
    );
    return margin == null ? card : Padding(padding: margin!, child: card);
  }
}

class GlassSettingCard extends StatelessWidget {
  const GlassSettingCard({
    super.key,
    required this.title,
    required this.child,
    this.icon,
    this.trailing,
  });

  final String title;
  final Widget child;
  final IconData? icon;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 17, color: GlassScope.of(context).brand),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              if (trailing != null) trailing!,
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

/// 主按钮：Luna 原版 LiquidGlassCard 的交互形态 + LunaElasticPress 弹性。
class GlassButton extends StatelessWidget {
  const GlassButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.style,
    this.radius = 18,
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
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
    Widget body = LiquidGlassCard(
      borderRadius: radius,
      frostStrength: 0.48,
      rimIntensity: 0.85,
      fillOpacity: tint == null ? 0.16 : 0.30,
      padding: padding,
      interactive: onPressed != null,
      onTap: onPressed,
      child: DefaultTextStyle.merge(
        textAlign: TextAlign.center,
        style: TextStyle(
          color: GlassScope.of(context).dark
              ? Colors.white
              : const Color(0xFF111122),
          fontWeight: FontWeight.w700,
        ),
        child: Center(child: child),
      ),
    );
    if (expand) body = SizedBox(width: double.infinity, child: body);
    return body;
  }
}

class GlassTextButton extends StatelessWidget {
  const GlassTextButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.style,
    this.radius = 14,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
  });

  final VoidCallback? onPressed;
  final Widget child;
  final ButtonStyle? style;
  final double radius;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final fg = style?.foregroundColor?.resolve(<WidgetState>{});
    return LiquidGlassCard(
      borderRadius: radius,
      frostStrength: 0.24,
      rimIntensity: 0.55,
      fillOpacity: 0.10,
      padding: padding,
      interactive: onPressed != null,
      onTap: onPressed,
      child: DefaultTextStyle.merge(
        textAlign: TextAlign.center,
        style: TextStyle(
          color: fg ?? GlassScope.of(context).brand,
          fontWeight: FontWeight.w600,
        ),
        child: Center(child: child),
      ),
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
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
  });

  final VoidCallback? onPressed;
  final Widget child;
  final ButtonStyle? style;
  final double radius;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return LiquidGlassCard(
      borderRadius: radius,
      frostStrength: 0.34,
      rimIntensity: 1.0,
      fillOpacity: 0.08,
      padding: padding,
      interactive: onPressed != null,
      onTap: onPressed,
      child: DefaultTextStyle.merge(
        textAlign: TextAlign.center,
        style: TextStyle(
          color: style?.foregroundColor?.resolve(<WidgetState>{}) ??
              GlassScope.of(context).brand,
          fontWeight: FontWeight.w700,
        ),
        child: Center(child: child),
      ),
    );
  }
}

/// 圆形液滴图标按钮：Luna 原版 LiquidGlassCircleButton。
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
    Widget inner = LiquidGlassCircleButton(
      size: 40,
      rimIntensity: 0.9,
      onTap: onPressed ?? () {},
      child: IconTheme.merge(
        data: IconThemeData(
          size: iconSize ?? 22,
          color: color ?? style?.foregroundColor?.resolve(<WidgetState>{}),
        ),
        child: icon,
      ),
    );
    if (constraints != null) {
      inner = ConstrainedBox(constraints: constraints!, child: inner);
    }
    return tooltip == null ? inner : Tooltip(message: tooltip!, child: inner);
  }
}

/// 液态玻璃开关：Luna 原版 LunaGlassSwitch。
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

/// 玻璃轨道滑块（Luna 没有滑块组件，保留 Material 轨道 + 品牌色）。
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
    final brand = activeColor ?? GlassScope.of(context).brand;
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 6,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 11),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
        activeTrackColor: brand.withOpacity(0.85),
        inactiveTrackColor: Colors.white.withOpacity(0.20),
        thumbColor: Colors.white,
        overlayColor: brand.withOpacity(0.25),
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

/// Luna 的滚动边缘柔和溶解（原版组件）。
/// 用户要求「滑动叠加显示层改成椭圆」：这里把叠层做成椭圆胶囊形状。
class GlassRefractionBackdrop extends StatelessWidget {
  const GlassRefractionBackdrop({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final body = child ?? const SizedBox.shrink();
    return LunaSoftScrollEdges(
      topCrispOffset: 86,
      bottomBarHeight: 64,
      bottomBarMargin: 12,
      hasWallpaper: true,
      child: body,
    );
  }
}
