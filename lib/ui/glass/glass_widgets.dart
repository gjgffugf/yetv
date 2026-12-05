// 液态玻璃 UI：完全使用 Luna 仓库（https://github.com/younai666/luna）的源码。
// 本文件只是薄适配层，把工程里旧组件名映射到 Luna 原版组件。
// 不含任何自写的玻璃渲染 / shader / 物理动画，也**不再叠加任何实色底**：
// 之前把 color 映射成 LiquidGlassCard.fillOpacity 会在滚动时露出纯色块
// （深色=黑、浅色=灰白），现在一律用 Luna 的原生折射，选中态只靠边缘光区分。
import 'package:flutter/material.dart';

import '../../luna/liquid_glass_surface.dart';
import '../../luna/luna_theme.dart';
import '../../luna/luna_glass_switch.dart';

/// 全局玻璃参数：品牌色 / 明暗 / 霜化强度 / 边缘光强度。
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

/// 把 Luna 的 LunaBackdropStyle 接到深浅模式（Luna 自带的明暗适配逻辑）。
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

/// 通用玻璃表面：直接用 Luna 的 LiquidGlassBackdrop + LiquidGlassGeometry。
/// 滚动时 Luna 会自己监听 Scrollable.position 重算物理坐标，无需任何额外层。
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
    this.tintAlpha = 0,
  });

  final Widget child;
  final double radius;
  final double? frost;
  final double? rimIntensity;
  final double press, ripple, focus, timeRad, lightAngle;
  final Offset? touch;

  /// 兼容旧调用点；不再注入实色染色，避免玻璃变暗/变纯色。
  final double tintAlpha;

  @override
  State<GlassSurface> createState() => _GlassSurfaceState();
}

class _GlassSurfaceState extends State<GlassSurface>
    with LiquidGlassShaderState<GlassSurface> {
  @override
  Widget build(BuildContext context) {
    final scope = GlassScope.of(context);
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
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
          rimIntensity: widget.rimIntensity ?? scope.rimIntensity,
          frostStrength: widget.frost ?? scope.frost,
          rimAngleRad: widget.lightAngle,
        );
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: widget.child,
      ),
    );
  }
}

/// 液态玻璃卡片：Luna 原版 LiquidGlassCard，fillOpacity 恒为 0（纯折射）。
/// color 参数只用于把选中态的边缘光调亮，不再盖实色。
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
    final highlighted = color != null;
    Widget card = LiquidGlassCard(
      borderRadius: radius,
      frostStrength: frost ?? GlassScope.of(context).frost,
      rimIntensity: highlighted ? 1.0 : GlassScope.of(context).rimIntensity,
      focus: highlighted ? 0.42 : 0.16,
      // 关键：绝不再用 fillOpacity 叠实色，否则滚动时会露出纯色块
      fillOpacity: 0.0,
      padding: padding ?? const EdgeInsets.all(14),
      interactive: onTap != null,
      onTap: onTap,
      child: child,
    );
    return margin == null ? card : Padding(padding: margin!, child: card);
  }
}

/// 主按钮：Luna 原版 LiquidGlassCard 交互形态（无实色填充）。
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
      rimIntensity: 0.92,
      focus: tint == null ? 0.12 : 0.38,
      fillOpacity: 0.0,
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
      rimIntensity: 0.90,
      fillOpacity: 0.0,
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
      focus: 0.16,
      fillOpacity: 0.0,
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

/// 玻璃轨道滑块：轨道是半透明玻璃槽，thumb 为白色晶体，不新增 GPU 滤镜层。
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
        trackHeight: 5,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
        activeTrackColor: brand.withOpacity(0.85),
        inactiveTrackColor: Colors.white.withOpacity(0.22),
        thumbColor: Colors.white,
        overlayColor: brand.withOpacity(0.25),
        valueIndicatorColor: brand.withOpacity(0.9),
        valueIndicatorTextStyle: const TextStyle(color: Colors.white, fontSize: 11),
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
