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

/// 滚动感知：滑动期间把玻璃卡片临时降级成矢量材质。
///
/// 原因：`BackdropFilterLayer(ImageFilter.shader)` 的 uniform 里存的是**全局
/// 物理坐标**，而滚动时 Flutter 只平移 layer、不重新 paint，uniform 还是旧的，
/// 折射形状就跟背景错位（用户看到的「一滑动就错位，停下手又正常」）。
/// 滚动中改走矢量玻璃，停下后再恢复完整 shader，此时会重新 paint 取到新坐标。
/// 顺带砍掉滚动帧里几十次 GPU shader pass，这也是「卡」的主因之一。
class GlassPerfScope extends InheritedNotifier<ValueNotifier<bool>> {
  const GlassPerfScope({
    super.key,
    // 参数名与父类 InheritedNotifier 一致，调用点写 notifier: xxx。
    // 注意：不能同时用 `required super.child` 又写显式 `: super(...)`，
    // Dart 不允许 super-parameters 与显式 super 构造调用混用。
    required ValueNotifier<bool> notifier,
    required Widget child,
  }) : super(notifier: notifier, child: child);

  static bool scrollingOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassPerfScope>()
          ?.notifier
          ?.value ??
      false;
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
    this.lightweight = false,
  });

  final Widget child;
  final double radius;
  final double? frost;
  final double? rimIntensity;
  final double press, ripple, focus, timeRad, lightAngle;
  final Offset? touch;
  final double tintAlpha;
  /// 小控件（图标按钮 / 开关液滴等）用矢量玻璃，不占 GPU shader pass。
  final bool lightweight;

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
    // 滚动中 / 轻量控件 / shader 未就绪 → 走矢量玻璃，避免错位与掉帧
    final useShader = !widget.lightweight &&
        !GlassPerfScope.scrollingOf(context) &&
        _shader != null;
    return LiquidGlassSurface(
      shader: useShader ? _shader : null,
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
        lightweight: true,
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
        lightweight: true,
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
      lightweight: true,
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
              lightweight: true,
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

/// 背景折射层（已按实机反馈精简为**不绘制**）。
///
/// 旧实现是「整屏薄晶体 shader + 3 颗持续漂移的液滴 + 14s 无限动画」：
/// - 每帧都要重绘一次全屏 `BackdropFilterLayer(ImageFilter.shader)`，
///   再叠 3 个 shader 方块 → 首页/我的页明显掉帧（Luna 不这么做）；
/// - 全屏 frost 相当于给背景蒙了一层灰「遮罩」；
/// - 那几颗液滴就是截图里看到的两个圆形暗斑；
/// - 滚动时与卡片 shader 的全局坐标一起错位。
///
/// Luna 的观感来自**控件本身**的折射（卡片 / Dock / 按钮），背景保持干净。
/// 所以这里保留类名兼容调用点，但只透传 child，不产生任何 GPU pass。
/// 卡片仍是完整的 Snell 折射 + Cauchy 色散 + Fresnel 边缘光（静止时）。
class GlassRefractionBackdrop extends StatelessWidget {
  const GlassRefractionBackdrop({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) => child ?? const SizedBox.shrink();
}
