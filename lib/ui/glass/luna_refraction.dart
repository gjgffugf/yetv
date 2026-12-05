// Luna 折射适配层（YETV PLUS 专用）。
//
// 目标：保留 Luna `liquid_glass.frag` 的 **真折射**（Snell + Cauchy 色散 +
// Fresnel 边缘光 + 凸透镜放大），但把「磨砂」降到接近 0，且**不改 Luna 核心
// 渲染文件**。
//
// 与第十二/十三轮的区别：
//   * 第十二轮直接改 Luna 的 RenderLiquidGlassBackdrop（换坐标来源 + 重建
//     ClipRectLayer）→ 破坏 Layer 复用，UI 全乱。本文件**完全不碰**它。
//   * 第十三轮换成官方 `ImageFilter.blur` → 稳定但只是磨砂，没有折射，
//     用户明确不要。
//   * 本轮：官方 `BackdropFilter` widget 承载 `ui.ImageFilter.shader`，
//     filter 由 Luna 的 FragmentProgram 生成。Layer 生命周期交给 engine。
//
// 【第二十轮修复：我的页玻璃「偏上」】
//   旧实现用 `localToGlobal` 取**全局屏幕坐标**塞进 shader 的 uBarRectPx。
//   但 widget 级 BackdropFilter 的 shader 是按「被过滤区域自身」求值的，
//   传全局坐标会让玻璃 SDF 整体偏移；卡片越靠下偏得越多，浅色尤其明显。
//   且 IndexedStack 切页不会触发依赖变化，非当前页的卡片可能一直停留在
//   首次布局测到的坐标 —— 这就是「我的页偏上、深色不太明显」的根因。
//   现改为只测**卡片自身尺寸**（局部 Rect 0,0,w,h），uniform 全部落在
//   卡片局部坐标系：玻璃形状永远严格贴合卡片，与页面位置、滚动、切页无关。
//   顺带去掉 ScrollPosition 监听（尺寸不随滚动变化），复杂度反而更低。
//
// shader 的 44 个 uniform 布局与 Luna `_resolveShaderFilter` 完全一致
// （uSize 由 engine 填充，index 0/1 占位）。菜单/液滴形变相关项置 0，
// 只保留单胶囊几何 + 按压涟漪，观感对齐 Luna 但更轻。
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../luna/liquid_glass_surface.dart';

/// 一次 Luna 折射表面。
///
/// [frost] 默认 0.008：shader 在 `frostStrength <= 0.01` 时走 1-tap 清晰
/// 采样（无 9-tap 微霜），但折射、色散、边缘光全部保留 —— 即「有液态玻璃
/// 效果、不磨砂」。想更清透可继续调小，不要调大。
class LunaRefraction extends StatefulWidget {
  const LunaRefraction({
    super.key,
    required this.child,
    this.radius = 22,
    this.frost = 0.008,
    this.rimIntensity = 0.9,
    this.dark = true,
    this.enabled = true,
    this.press = 0.0,
    this.lightAngle = 0.0,
    this.rimSpread = 0.0,
    this.focus = 0.05,
  });

  final Widget child;
  final double radius;
  final double frost;
  final double rimIntensity;
  final bool dark;
  final bool enabled;
  final double press;
  final double lightAngle;
  final double rimSpread;
  final double focus;

  @override
  State<LunaRefraction> createState() => _LunaRefractionState();
}

class _LunaRefractionState extends State<LunaRefraction>
    with WidgetsBindingObserver {
  static const int _uniformCount = 44;

  final GlobalKey _key = GlobalKey();
  final ValueNotifier<Rect?> _rect = ValueNotifier<Rect?>(null);
  ui.FragmentShader? _shader; // 复用：尺寸变化时才重建 ImageFilter
  double _dpr = 1.0;
  int _measureRetry = 0;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleMeasure();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dpr = MediaQuery.devicePixelRatioOf(context);
    _scheduleMeasure();
  }

  @override
  void didUpdateWidget(covariant LunaRefraction old) {
    super.didUpdateWidget(old);
    // child / 主题变化可能改变卡片尺寸，重新量一次
    _measureRetry = 0;
    _scheduleMeasure();
  }

  @override
  void didChangeMetrics() {
    // 横竖屏切换：尺寸会变，重新量
    _measureRetry = 0;
    _scheduleMeasure();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // 不主动 dispose：ImageFilter.shader 会持有该 shader，
    // 已提交到 scene 的旧 filter 可能仍在引用它，交给 GC 更安全。
    _shader = null;
    _rect.dispose();
    super.dispose();
  }

  void _scheduleMeasure() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) _measureNow();
    });
  }

  /// 只量卡片自身尺寸：局部 Rect，不含任何屏幕/滚动偏移。
  /// 这样 shader 的玻璃 SDF 永远正好贴在卡片上，切页/滚动都不会错位。
  void _measureNow() {
    if (!mounted) return;
    final RenderBox? box =
        _key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) {
      // 不可见页（IndexedStack 非当前 child）可能一直没布局；
      // 限次重试，避免每帧挂一个 postFrame 回调。没量到时 filter 为 null，
      // RefractionEdge 自绘描边仍然在正确位置，不会白屏也不会偏上。
      if (_measureRetry++ < 12) _scheduleMeasure();
      return;
    }
    _measureRetry = 0;
    final Rect r = Rect.fromLTWH(0, 0, box.size.width, box.size.height);
    final Rect? old = _rect.value;
    if (old == null ||
        (old.width - r.width).abs() > 0.5 ||
        (old.height - r.height).abs() > 0.5) {
      _rect.value = r;
    }
  }

  /// 组装 Luna shader 的 44 个 uniform。坐标单位 = 屏幕物理像素。
  Float64List _uniforms(Rect r) {
    final double dpr = math.max(_dpr, 1.0);
    final double invDpr = 1.0 / dpr;
    final Offset center = r.center * dpr;
    final double halfX = math.max(r.width * 0.5 * dpr - 0.5 * dpr, 1.0);
    final double halfY = math.max(r.height * 0.5 * dpr - 0.5 * dpr, 1.0);
    final double radiusPx = math.min(
      widget.radius * dpr,
      math.min(halfX, halfY),
    );

    final double rim = widget.rimIntensity.clamp(0.0, 1.0);
    final double frost = widget.frost.clamp(0.0, 1.0);
    final double focus = widget.focus.clamp(0.0, 1.0);
    final double press = widget.press.clamp(0.0, 1.0);

    // 磨砂项：frostMixPx 在 frost<=0.01 时 shader 走 1-tap，不起作用；
    // glassTintAlpha 手动压到 0.10，避免内部发灰（Luna 默认 0.18）。
    final double frostMixPx = (1.4 + (3.2 - 1.4) * frost) * dpr;
    final double glassTintAlpha =
        (0.10 + 0.05 * frost + 0.020 * focus * rim).clamp(0.0, 0.82);
    final double lightFrostTint = 0.20 + 0.15 * frost;

    final double bezelRefractBaseDp = 8.5 + 2.8 * rim;
    final double coreDomingDp = 2.0 + 0.7 * rim;
    final double rimScale = 0.52 + 0.48 * rim;
    final double baseRim = 0.015 + 0.022 * focus;
    final double rimBrightness = 0.88 + 0.14 * focus;

    final double a = widget.lightAngle;
    final double cosL = math.cos(a);
    final double sinL = math.sin(a);
    const double baseKx = -0.66;
    const double baseKy = -0.75;
    final double keyX = baseKx * cosL - baseKy * sinL;
    final double keyY = baseKx * sinL + baseKy * cosL;

    final double b = a * 0.72;
    final double cosB = math.cos(b);
    final double sinB = math.sin(b);
    const double baseBx = 0.66;
    const double baseBy = 0.75;
    final double bounceX = baseBx * cosB - baseBy * sinB;
    final double bounceY = baseBx * sinB + baseBy * cosB;

    final double spread = widget.rimSpread.clamp(-1.0, 1.0);
    final double keyPowBroad = (4.2 - spread * 0.9).clamp(2.8, 6.0);
    final double keyPowSharp = (14.0 - spread * 3.0).clamp(9.0, 20.0);
    final double bouncePowBroad = (4.8 - spread * 0.8).clamp(3.2, 6.8);
    final double glintPhaseBias = 1.05 - a * 0.85;

    final double pressGain = 5.2 * press;
    final double touchSpecGain =
        (0.55 * press + 0.06 * focus) * math.max(rim, 0.45);
    final double touchActive = (press > 0.001 || focus > 0.001) ? 1.0 : 0.0;

    final Float64List u = Float64List(_uniformCount);
    u[0] = 0.0; // uSize.x —— engine 填充
    u[1] = 0.0; // uSize.y —— engine 填充
    u[2] = dpr;
    u[3] = invDpr;
    u[4] = center.dx; // uTouchPx（无触摸时落在中心）
    u[5] = center.dy;
    u[6] = center.dx; // uBarRectPx: cx, cy, halfW, halfH
    u[7] = center.dy;
    u[8] = halfX;
    u[9] = halfY;
    u[10] = center.dx; // uMenuRectPx（无菜单，同 bar）
    u[11] = center.dy;
    u[12] = halfX;
    u[13] = halfY;
    u[14] = radiusPx;
    u[15] = radiusPx;
    u[16] = 0.0; // menuVisibility
    u[17] = 0.0; // smoothUnionK
    u[18] = 0.0; // neckNorm
    u[19] = 0.0; // hasNeck
    u[20] = pressGain;
    u[21] = 0.0; // rippleGain
    u[22] = touchSpecGain;
    u[23] = touchActive;
    u[24] = frost;
    u[25] = frostMixPx;
    u[26] = glassTintAlpha;
    u[27] = lightFrostTint;
    u[28] = bezelRefractBaseDp;
    u[29] = coreDomingDp;
    u[30] = rimScale;
    u[31] = baseRim;
    u[32] = keyX;
    u[33] = keyY;
    u[34] = bounceX;
    u[35] = bounceY;
    u[36] = keyPowBroad;
    u[37] = keyPowSharp;
    u[38] = bouncePowBroad;
    u[39] = glintPhaseBias;
    u[40] = rimBrightness;
    u[41] = 0.0; // wavePhase
    // ambient(0) / light(1) / darkOverLight(-1)：浅色壁纸上用 light 让
    // 玻璃有暖白折射，深色壁纸用 ambient。
    u[42] = widget.dark ? 0.0 : 1.0;
    u[43] = focus > 0.001 ? 1.0 : 0.0;
    return u;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Rect?>(
      valueListenable: _rect,
      // child 缓存：滚动时只重建 filter 层，不重排文字/图标
      child: Container(key: _key, child: widget.child),
      builder: (BuildContext context, Rect? r, Widget? cached) {
        final ui.ImageFilter? filter = _makeFilter(r);
        return ClipRRect(
          borderRadius: BorderRadius.circular(widget.radius),
          child: filter == null
              ? cached!
              : BackdropFilter(filter: filter, child: cached),
        );
      },
    );
  }

  ui.ImageFilter? _makeFilter(Rect? r) {
    if (!widget.enabled || r == null || r.isEmpty) return null;
    final program = LiquidGlassShaderCache.cached;
    if (program == null || !ui.ImageFilter.isShaderFilterSupported) {
      // 极端情况（shader 加载失败 / Skia 后端）：极轻模糊兜底，
      // 仍然透明、不产生黑块，也不会退化成上一轮那种磨砂板。
      return ui.ImageFilter.blur(sigmaX: 0.6, sigmaY: 0.6);
    }
    try {
      final ui.FragmentShader shader =
          _shader ??= program.fragmentShader();
      final Float64List u = _uniforms(r);
      for (int i = 0; i < _uniformCount; i++) {
        shader.setFloat(i, u[i]);
      }
      return ui.ImageFilter.shader(shader);
    } catch (_) {
      return ui.ImageFilter.blur(sigmaX: 0.6, sigmaY: 0.6);
    }
  }
}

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
