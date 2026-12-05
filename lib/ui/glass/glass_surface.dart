import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../core/rust_glass.dart';
import 'glass_shader.dart';

/// 复刻 Luna `LiquidGlassBackdrop` 的核心路径：
/// 在 `RenderProxyBox.paint` 里把 widget 的全局物理坐标算出来，
/// 填好 44 个 uniform，再用 `BackdropFilterLayer(ImageFilter.shader)`
/// 对背后的画面做 Snell 折射 + Cauchy 色散 + Fresnel 边缘光。
///
/// 与 Luna 一样带双保险：`ImageFilter.shader` 不可用时退回矢量玻璃卡片，
/// 不会白屏、不会崩。
class LiquidGlassSurface extends SingleChildRenderObjectWidget {
  const LiquidGlassSurface({
    super.key,
    super.child,
    required this.shader,
    required this.dpr,
    this.radius = 24,
    this.frost = 0.42,
    this.rimIntensity = 0.72,
    this.press = 0,
    this.ripple = 0,
    this.focus = 0,
    this.timeRad = 0,
    this.lightAngle = 0,
    this.tone = GlassTone.dark,
    this.touch,
    this.tintAlpha = 0.10,
  });

  final ui.FragmentShader? shader;
  final double dpr;
  final double radius;
  final double frost;
  final double rimIntensity;
  final double press;
  final double ripple;
  final double focus;
  final double timeRad;
  final double lightAngle;
  final double tone;
  final Offset? touch;
  final double tintAlpha;

  @override
  RenderLiquidGlass createRenderObject(BuildContext context) =>
      RenderLiquidGlass(
        shader: shader,
        dpr: dpr,
        radius: radius,
        frost: frost,
        rimIntensity: rimIntensity,
        press: press,
        ripple: ripple,
        focus: focus,
        timeRad: timeRad,
        lightAngle: lightAngle,
        tone: tone,
        touch: touch,
        tintAlpha: tintAlpha,
      );

  @override
  void updateRenderObject(BuildContext context, RenderLiquidGlass renderObject) {
    renderObject
      ..shader = shader
      ..dpr = dpr
      ..radius = radius
      ..frost = frost
      ..rimIntensity = rimIntensity
      ..press = press
      ..ripple = ripple
      ..focus = focus
      ..timeRad = timeRad
      ..lightAngle = lightAngle
      ..tone = tone
      ..touch = touch
      ..tintAlpha = tintAlpha;
  }
}

class RenderLiquidGlass extends RenderProxyBoxWithHitTestBehavior {
  RenderLiquidGlass({
    required ui.FragmentShader? shader,
    required double dpr,
    required double radius,
    required double frost,
    required double rimIntensity,
    required double press,
    required double ripple,
    required double focus,
    required double timeRad,
    required double lightAngle,
    required double tone,
    required Offset? touch,
    required double tintAlpha,
  })  : _shader = shader,
        _dpr = dpr,
        _radius = radius,
        _frost = frost,
        _rimIntensity = rimIntensity,
        _press = press,
        _ripple = ripple,
        _focus = focus,
        _timeRad = timeRad,
        _lightAngle = lightAngle,
        _tone = tone,
        _touch = touch,
        _tintAlpha = tintAlpha;

  ui.FragmentShader? _shader;
  double _dpr, _radius, _frost, _rimIntensity, _press, _ripple, _focus;
  double _timeRad, _lightAngle, _tone, _tintAlpha;
  Offset? _touch;

  set shader(ui.FragmentShader? v) {
    if (_shader != v) {
      _shader = v;
      markNeedsPaint();
    }
  }

  set dpr(double v) {
    if (_dpr != v) {
      _dpr = v;
      markNeedsPaint();
    }
  }

  set radius(double v) {
    if (_radius != v) {
      _radius = v;
      markNeedsPaint();
    }
  }

  set frost(double v) {
    if (_frost != v) {
      _frost = v;
      markNeedsPaint();
    }
  }

  set rimIntensity(double v) {
    if (_rimIntensity != v) {
      _rimIntensity = v;
      markNeedsPaint();
    }
  }

  set press(double v) {
    if (_press != v) {
      _press = v;
      markNeedsPaint();
    }
  }

  set ripple(double v) {
    if (_ripple != v) {
      _ripple = v;
      markNeedsPaint();
    }
  }

  set focus(double v) {
    if (_focus != v) {
      _focus = v;
      markNeedsPaint();
    }
  }

  set timeRad(double v) {
    if (_timeRad != v) {
      _timeRad = v;
      markNeedsPaint();
    }
  }

  set lightAngle(double v) {
    if (_lightAngle != v) {
      _lightAngle = v;
      markNeedsPaint();
    }
  }

  set tone(double v) {
    if (_tone != v) {
      _tone = v;
      markNeedsPaint();
    }
  }

  set tintAlpha(double v) {
    if (_tintAlpha != v) {
      _tintAlpha = v;
      markNeedsPaint();
    }
  }

  set touch(Offset? v) {
    if (_touch != v) {
      _touch = v;
      markNeedsPaint();
    }
  }

  RRect _rrect(Size s) => RRect.fromRectAndRadius(
        Offset.zero & s,
        Radius.circular(_radius.clamp(0.0, s.shortestSide / 2).toDouble()),
      );

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) {
      super.paint(context, offset);
      return;
    }
    final shader = _shader;
    if (shader == null) {
      _paintFallback(context, offset);
      super.paint(context, offset);
      return;
    }
    try {
      final dpr = _dpr.clamp(1.0, 4.0).toDouble();
      // localToGlobal 含所有祖先变换；再乘 dpr 得到物理像素坐标，
      // 与 shader 里 FlutterFragCoord() 的坐标系一致。
      final origin = localToGlobal(Offset.zero);
      final w = size.width * dpr;
      final h = size.height * dpr;
      final cx = (origin.dx + size.width / 2) * dpr;
      final cy = (origin.dy + size.height / 2) * dpr;
      final hw = w / 2;
      final hh = h / 2;
      final t = _touch ?? Offset(size.width / 2, size.height / 2);

      final frame = GlassFrame(
        dpr: dpr,
        widthPx: w,
        heightPx: h,
        barCx: cx,
        barCy: cy,
        barHw: hw,
        barHh: hh,
        barR: _radius * dpr,
        menuCx: cx,
        menuCy: cy,
        menuHw: hw,
        menuHh: hh,
        menuR: _radius * dpr,
        touchX: (origin.dx + t.dx) * dpr,
        touchY: (origin.dy + t.dy) * dpr,
        press: _press,
        ripple: _ripple,
        focus: _focus,
        timeRad: _timeRad,
        rimIntensity: _rimIntensity,
        frost: _frost,
        lightAngle: _lightAngle,
        tone: _tone,
      );

      final uniforms = resolveGlassUniforms(frame);
      for (int i = 0; i < kGlassUniformCount; i++) {
        shader.setFloat(i, uniforms[i]);
      }

      final ui.ImageFilter filter = ui.ImageFilter.shader(shader);
      final rrect = _rrect(size);
      context.pushClipRRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        rrect,
        (PaintingContext inner, Offset innerOffset) {
          // BackdropFilterLayer 定义在 package:flutter/rendering.dart（framework
          // 层），**不在 dart:ui**；给它加 ui. 前缀会直接编译失败。
          // 另外它的构造参数在 Flutter 3.50 从 {filter:, blendMode:} 改成了
          // {this._filter, this._blendMode}（参数名带下划线，外部不可用），
          // 所以统一用「无参构造 + 公开 setter 级联」——3.47 / 3.50.1 /
          // 3.50.2 三个版本都能编译，也是框架自身 RenderBackdropFilter 的写法。
          inner.pushLayer(
            BackdropFilterLayer()
              ..filter = filter
              ..blendMode = ui.BlendMode.srcOver,
            super.paint,
            innerOffset,
          );
        },
        clipBehavior: Clip.antiAlias,
      );
    } catch (_) {
      // shader 程序或 ImageFilter.shader 在该引擎上不可用时优雅降级
      _paintFallback(context, offset);
      super.paint(context, offset);
    }
  }

  void _paintFallback(PaintingContext context, Offset offset) {
    final canvas = context.canvas;
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    final rrect = _rrect(size);
    final light = _tone > 0.5;
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = light
            ? const Color(0x66FFFFFF)
            : Color.fromRGBO(255, 255, 255, _tintAlpha),
    );
    // 一道极细的上缘高光，模拟 Fresnel rim（无 shader 时的视觉兜底）
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = light
            ? const Color(0x99FFFFFF)
            : const Color(0x44FFFFFF),
    );
    canvas.restore();
  }
}
