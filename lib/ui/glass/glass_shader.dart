import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../core/rust_glass.dart';

/// Luna `liquid_glass.frag` 的编译程序缓存。
/// 全 app 只编译一次 GPU program，每张玻璃卡片持有自己的 FragmentShader 实例。
class LiquidGlassShaderCache {
  const LiquidGlassShaderCache._();

  static Future<ui.FragmentProgram>? _future;
  static ui.FragmentProgram? _cached;
  static ui.FragmentProgram? _softEdgeCached;
  static Future<ui.FragmentProgram>? _softEdgeFuture;

  static ui.FragmentProgram? get cached => _cached;

  static Future<ui.FragmentProgram?> load() {
    if (_cached != null) return SynchronousFuture<ui.FragmentProgram?>(_cached);
    return _load();
  }

  static Future<ui.FragmentProgram?> _load() async {
    try {
      _future ??= ui.FragmentProgram.fromAsset('shaders/liquid_glass.frag');
      _cached = await _future!;
      return _cached;
    } catch (_) {
      _future = null;
      return null;
    }
  }

  static Future<ui.FragmentProgram?> loadSoftEdge() {
    if (_softEdgeCached != null) {
      return SynchronousFuture<ui.FragmentProgram?>(_softEdgeCached);
    }
    return _loadSoftEdge();
  }

  static Future<ui.FragmentProgram?> _loadSoftEdge() async {
    try {
      _softEdgeFuture ??=
          ui.FragmentProgram.fromAsset('shaders/soft_scroll_edge.frag');
      _softEdgeCached = await _softEdgeFuture!;
      return _softEdgeCached;
    } catch (_) {
      _softEdgeFuture = null;
      return null;
    }
  }

  static Future<void> preloadAll() async {
    await Future.wait<ui.FragmentProgram?>([load(), loadSoftEdge()]);
  }
}

/// 玻璃色调：-1 深色晶体 / +1 浅色晶体 / -2 深蓝晶体（与 shader 内一致）。
class GlassTone {
  const GlassTone._();
  static const double dark = -1.0;
  static const double light = 1.0;
  static const double midnight = -2.0;
}

const int kGlassUniformCount = 44;

/// 纯 Dart fallback：与 rust/src/glass.rs 的公式逐项一致。
/// 只有没打进 libyetv_glass.so 时才会走到这里。
Float64List buildGlassUniformsFallback(GlassFrame g) {
  final out = Float64List(kGlassUniformCount);
  final dpr = math.max(g.dpr, 1.0);
  final invDpr = 1.0 / dpr;
  double cl(double v, double lo, double hi) =>
      v < lo ? lo : (v > hi ? hi : v);

  final rim = cl(g.rimIntensity, 0, 1);
  final frost = cl(g.frost, 0, 1);
  final focus = cl(g.focus, 0, 1);
  final press = cl(g.press, 0, 1);
  final ripple = cl(g.ripple, 0, 1);

  final frostMixPx = (1.4 + (3.2 - 1.4) * frost) * dpr;
  final glassTintAlpha = cl(
      (0.18 + (0.28 - 0.18) * frost) + 0.020 * focus * rim, 0, 0.82);
  final lightFrostTint = 0.20 + 0.15 * frost;

  final bezelRefractBaseDp = 8.5 + 2.8 * rim;
  final coreDomingDp = 2.0 + 0.7 * rim;
  final rimScale = 0.52 + 0.48 * rim;
  final baseRim = 0.015 + 0.022 * focus;
  final rimBrightness = 0.88 + 0.14 * focus;

  final la = g.lightAngle;
  final cosL = math.cos(la);
  final sinL = math.sin(la);
  final keyX = -0.66 * cosL + 0.75 * sinL;
  final keyY = -0.66 * sinL - 0.75 * cosL;
  final ba = la * 0.72;
  final cosB = math.cos(ba);
  final sinB = math.sin(ba);
  final bounceX = 0.66 * cosB - 0.75 * sinB;
  final bounceY = 0.66 * sinB + 0.75 * cosB;

  final spread = cl(la * 0.15, -1, 1);
  final keyPowBroad = cl(4.2 - spread * 0.9, 2.8, 6.0);
  final keyPowSharp = cl(14.0 - spread * 3.0, 9.0, 20.0);
  final bouncePowBroad = cl(4.8 - spread * 0.8, 3.2, 6.8);
  final glintPhaseBias = 1.05 - la * 0.85 - g.timeRad;

  final pressGain = 5.2 * press;
  final rippleGain = 2.6 * ripple;
  final touchSpecGain = (0.55 * press + 0.06 * focus) * math.max(rim, 0.45);
  final touchActive =
      (press > 0.001 || ripple > 0.001 || focus > 0.001) ? 1.0 : 0.0;
  final focusActive = focus > 0.001 ? 1.0 : 0.0;

  out[0] = 0;
  out[1] = 0;
  out[2] = dpr;
  out[3] = invDpr;
  out[4] = g.touchX;
  out[5] = g.touchY;
  out[6] = g.barCx;
  out[7] = g.barCy;
  out[8] = g.barHw;
  out[9] = g.barHh;
  out[10] = g.menuCx;
  out[11] = g.menuCy;
  out[12] = g.menuHw;
  out[13] = g.menuHh;
  out[14] = g.barR;
  out[15] = g.menuR;
  out[16] = g.menuVisibility;
  out[17] = g.sminKPx;
  out[18] = g.neckNorm;
  out[19] = g.hasNeck;
  out[20] = pressGain;
  out[21] = rippleGain;
  out[22] = touchSpecGain;
  out[23] = touchActive;
  out[24] = frost;
  out[25] = frostMixPx;
  out[26] = glassTintAlpha;
  out[27] = lightFrostTint;
  out[28] = bezelRefractBaseDp;
  out[29] = coreDomingDp;
  out[30] = rimScale;
  out[31] = baseRim;
  out[32] = keyX;
  out[33] = keyY;
  out[34] = bounceX;
  out[35] = bounceY;
  out[36] = keyPowBroad;
  out[37] = keyPowSharp;
  out[38] = bouncePowBroad;
  out[39] = glintPhaseBias;
  out[40] = rimBrightness;
  out[41] = g.timeRad * 5.2;
  out[42] = g.tone;
  out[43] = focusActive;
  return out;
}

/// 统一入口：Rust 引擎优先，缺失时回退纯 Dart。
Float64List resolveGlassUniforms(GlassFrame frame) =>
    RustGlass.instance.uniforms(frame) ?? buildGlassUniformsFallback(frame);
