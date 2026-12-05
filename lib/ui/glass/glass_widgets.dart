import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'glass_shader.dart';
import 'glass_surface.dart';
import 'glass_motion.dart';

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

  double get tone => dark ? GlassTone.dark : GlassTone.light;

  @override
  bool updateShouldNotify(GlassScope oldWidget) =>
      brand != oldWidget.brand ||
      dark != oldWidget.dark ||
      frost != oldWidget.frost ||
      rimIntensity != oldWidget.rimIntensity;
}

/// 管着每张玻璃卡片自己的 FragmentShader 实例。
/// 程序只编译一次（LiquidGlassShaderCache），实例随 widget 生命周期释放。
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
  });

  final Widget child;
  final double radius;
  final double? frost;
  final double? rimIntensity;
  final double press, ripple, focus, timeRad, lightAngle;
  final Offset? touch;
  final double tintAlpha;

  @override
  State<GlassSurface> createState() => _GlassSurfaceState();
}

class _GlassSurfaceState extends State<GlassSurface> {
  ui.FragmentShader? _shader;

  @override
  void initState() {
    super.initState();
    final cached = LiquidGlassShaderCache.cached;
    if (cached != null) {
      _shader = cached.fragmentShader();
    } else {
      LiquidGlassShaderCache.load().then((program) {
        if (!mounted || program == null) return;
        setState(() => _shader = program.fragmentShader());
      });
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = GlassScope.of(context);
    final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 2.0;
    return LiquidGlassSurface(
      shader: _shader,
      dpr: dpr,
      radius: widget.radius,
      frost: widget.frost ?? scope.frost,
      rimIntensity: widget.rimIntensity ?? scope.rimIntensity,
      press: widget.press,
      ripple: widget.ripple,
      focus: widget.focus,
      timeRad: widget.timeRad,
      lightAngle: widget.lightAngle,
      tone: scope.tone,
      touch: widget.touch,
      tintAlpha: widget.tintAlpha,
      child: widget.child,
    );
  }
}

/// 液态玻璃卡片（兼容原 `glassCard()` 的 color/padding 语义）。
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
    final c = color;
    Widget card = GlassSurface(
      radius: radius,
      frost: frost,
      tintAlpha: tintAlpha ?? (c != null ? c.a * 0.16 : 0.10),
      child: Padding(
        padding: padding ?? const EdgeInsets.all(14),
        child: child,
      ),
    );
    if (onTap != null) {
      card = GlassElasticPress(onTap: onTap!, child: card);
    }
    return margin == null ? card : Padding(padding: margin!, child: card);
  }
}

/// 带分组标题的设置卡片（Luna 风格的 section island）。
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

/// 主按钮：一整块液滴玻璃 + 弹性按压。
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
    final Color? bg = style?.backgroundColor?.resolve(<WidgetState>{}) ?? tint;
    Widget body = GlassSurface(
      radius: radius,
      frost: 0.48,
      rimIntensity: 0.85,
      tintAlpha: bg == null ? 0.16 : bg.a * 0.30,
      child: Padding(
        padding: padding,
        child: DefaultTextStyle.merge(
          textAlign: TextAlign.center,
          style: TextStyle(
            color: GlassScope.of(context).dark
                ? Colors.white
                : const Color(0xFF111122),
            fontWeight: FontWeight.w700,
          ),
          child: child,
        ),
      ),
    );
    if (expand) body = SizedBox(width: double.infinity, child: body);
    return GlassElasticPress(onTap: onPressed, child: body);
  }
}

/// 轻量文字按钮：薄霜玻璃，不抢主按钮的光。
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
    return GlassElasticPress(
      onTap: onPressed,
      child: GlassSurface(
        radius: radius,
        frost: 0.24,
        rimIntensity: 0.55,
        tintAlpha: 0.06,
        child: Padding(
          padding: padding,
          child: DefaultTextStyle.merge(
            textAlign: TextAlign.center,
            style: TextStyle(
              color: fg ?? GlassScope.of(context).brand,
              fontWeight: FontWeight.w600,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 描边按钮：玻璃本体 + 一圈更亮的液态边缘。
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
    return GlassElasticPress(
      onTap: onPressed,
      child: GlassSurface(
        radius: radius,
        frost: 0.34,
        rimIntensity: 1.0,
        tintAlpha: 0.08,
        child: Padding(
          padding: padding,
          child: DefaultTextStyle.merge(
            textAlign: TextAlign.center,
            style: TextStyle(
              color: style?.foregroundColor?.resolve(<WidgetState>{}) ??
                  GlassScope.of(context).brand,
              fontWeight: FontWeight.w700,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 圆形液滴图标按钮。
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
    Widget inner = GlassSurface(
      radius: radius,
      frost: 0.40,
      rimIntensity: 0.9,
      tintAlpha: 0.12,
      child: Padding(
        padding: padding,
        child: IconTheme.merge(
          data: IconThemeData(
            size: iconSize ?? 22,
            color: color ?? style?.foregroundColor?.resolve(<WidgetState>{}),
          ),
          child: icon,
        ),
      ),
    );
    inner = GlassElasticPress(onTap: onPressed, child: inner);
    if (constraints != null) {
      inner = ConstrainedBox(constraints: constraints!, child: inner);
    }
    return tooltip == null ? inner : Tooltip(message: tooltip!, child: inner);
  }
}

/// 液态玻璃开关：轨道 + 液滴滑块都折射背景。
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
  Widget build(BuildContext context) {
    final brand = activeColor ?? GlassScope.of(context).brand;
    return GestureDetector(
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutBack,
        width: 52,
        height: 30,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: value ? brand.withOpacity(0.42) : Colors.white.withOpacity(0.14),
          border: Border.all(color: Colors.white.withOpacity(0.28), width: 1),
        ),
        child: AnimatedAlign(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutBack,
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: GlassSurface(
              radius: 12,
              frost: 0.55,
              rimIntensity: 1.0,
              tintAlpha: 0.20,
              child: const SizedBox(width: 24, height: 24),
            ),
          ),
        ),
      ),
    );
  }
}

/// 玻璃轨道滑块：轨道是玻璃，滑块是液滴。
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

/// 全屏折射背景：整屏一层薄晶体 + 三颗缓慢漂移的液态玻璃滴。
/// 复刻 Luna 的「背景也参与折射」观感，而不是只在控件上贴玻璃。
class GlassRefractionBackdrop extends StatefulWidget {
  const GlassRefractionBackdrop({super.key, this.child});

  final Widget? child;

  @override
  State<GlassRefractionBackdrop> createState() =>
      _GlassRefractionBackdropState();
}

class _GlassRefractionBackdropState extends State<GlassRefractionBackdrop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 14),
  )..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final t = _ctrl.value * math.pi * 2;
        return Stack(
          children: [
            // 整屏薄晶体：边缘产生一圈极淡的 Fresnel 光
            Positioned.fill(
              child: IgnorePointer(
                child: GlassSurface(
                  radius: 64,
                  frost: 0.12,
                  rimIntensity: 0.42,
                  tintAlpha: 0.025,
                  lightAngle: t * 0.12,
                  timeRad: t,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
            // 漂浮液滴：位置随时间做简谐漂移，折射出流动的背景
            for (int i = 0; i < 3; i++)
              Positioned(
                left: (0.10 + 0.30 * i + 0.055 * math.sin(t + i * 1.7)) *
                    MediaQuery.sizeOf(context).width,
                top: (0.16 + 0.24 * i + 0.062 * math.cos(t * 0.8 + i)) *
                    MediaQuery.sizeOf(context).height,
                child: IgnorePointer(
                  child: GlassSurface(
                    radius: 84,
                    frost: 0.20,
                    rimIntensity: 0.78,
                    tintAlpha: 0.04,
                    lightAngle: t * 0.22 + i,
                    timeRad: t,
                    child: SizedBox(
                      width: 120 + 34.0 * i,
                      height: 120 + 34.0 * i,
                    ),
                  ),
                ),
              ),
            if (widget.child != null) Positioned.fill(child: widget.child!),
          ],
        );
      },
    );
  }
}
