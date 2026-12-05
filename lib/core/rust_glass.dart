import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// 与 rust/src/glass.rs 的 `#[repr(C)] GlassGeometry` 严格逐字段对应。
/// 顺序或类型改一个，ABI 就错位 —— 改 Rust 时务必同步改这里。
final class _GlassGeometry extends ffi.Struct {
  @ffi.Double()
  external double dpr;
  @ffi.Double()
  external double wPx;
  @ffi.Double()
  external double hPx;
  @ffi.Double()
  external double barCx;
  @ffi.Double()
  external double barCy;
  @ffi.Double()
  external double barHw;
  @ffi.Double()
  external double barHh;
  @ffi.Double()
  external double barR;
  @ffi.Double()
  external double menuCx;
  @ffi.Double()
  external double menuCy;
  @ffi.Double()
  external double menuHw;
  @ffi.Double()
  external double menuHh;
  @ffi.Double()
  external double menuR;
  @ffi.Double()
  external double menuVisibility;
  @ffi.Double()
  external double sminKPx;
  @ffi.Double()
  external double neckNorm;
  @ffi.Double()
  external double hasNeck;
  @ffi.Double()
  external double touchX;
  @ffi.Double()
  external double touchY;
  @ffi.Double()
  external double press;
  @ffi.Double()
  external double ripple;
  @ffi.Double()
  external double focus;
  @ffi.Double()
  external double timeRad;
  @ffi.Double()
  external double rimIntensity;
  @ffi.Double()
  external double frost;
  @ffi.Double()
  external double lightAngle;
  @ffi.Double()
  external double tone;
}

/// 纯 Dart 侧的几何描述（不依赖 ffi，方便 fallback 与测试）。
class GlassFrame {
  const GlassFrame({
    required this.dpr,
    required this.widthPx,
    required this.heightPx,
    required this.barCx,
    required this.barCy,
    required this.barHw,
    required this.barHh,
    required this.barR,
    this.menuCx = 0,
    this.menuCy = 0,
    this.menuHw = 1,
    this.menuHh = 1,
    this.menuR = 1,
    this.menuVisibility = 0,
    this.sminKPx = 0,
    this.neckNorm = 0,
    this.hasNeck = 0,
    this.touchX = 0,
    this.touchY = 0,
    this.press = 0,
    this.ripple = 0,
    this.focus = 0,
    this.timeRad = 0,
    this.rimIntensity = 0.72,
    this.frost = 0.42,
    this.lightAngle = 0,
    this.tone = -1,
  });

  final double dpr, widthPx, heightPx;
  final double barCx, barCy, barHw, barHh, barR;
  final double menuCx, menuCy, menuHw, menuHh, menuR;
  final double menuVisibility, sminKPx, neckNorm, hasNeck;
  final double touchX, touchY;
  final double press, ripple, focus, timeRad;
  final double rimIntensity, frost, lightAngle, tone;
}

/// Rust 液态玻璃引擎桥。
///
/// 设计目标：每帧**零 Dart 分配**。
/// - `calloc` 只在初始化时申请一次结构体 + 44 个 double；
/// - `asTypedList(44)` 是同一块原生内存的视图，Rust 直接写入；
/// - Dart 拿到 `Float64List` 后只做 `shader.setFloat(i, v)`。
/// 没有 .so（本地未跑 cargo-ndk、桌面端、单元测试）时自动回退纯 Dart 计算。
class RustGlass {
  RustGlass._() {
    _tryOpen();
  }
  static final RustGlass instance = RustGlass._();

  static const int uniformCount = 44;

  bool available = false;
  int abiVersion = 0;
  ffi.DynamicLibrary? _lib;
  ffi.Pointer<_GlassGeometry>? _geo;
  ffi.Pointer<ffi.Double>? _out;
  Float64List? _view;

  int Function(ffi.Pointer<_GlassGeometry>, ffi.Pointer<ffi.Double>, int)?
      _uniforms;
  int Function()? _prewarm;

  void _tryOpen() {
    try {
      _lib = ffi.DynamicLibrary.open('libyetv_glass.so');
      final l = _lib!;
      _uniforms = l.lookupFunction<
          ffi.Int32 Function(ffi.Pointer<_GlassGeometry>,
              ffi.Pointer<ffi.Double>, ffi.Int32),
          int Function(ffi.Pointer<_GlassGeometry>, ffi.Pointer<ffi.Double>,
              int)>('yetv_glass_uniforms');
      _prewarm = l.lookupFunction<ffi.Int32 Function(), int Function()>(
          'yetv_glass_prewarm');
      abiVersion = l.lookupFunction<ffi.Int32 Function(), int Function()>(
          'yetv_glass_version')();
      _geo = calloc<_GlassGeometry>();
      _out = calloc<ffi.Double>(uniformCount);
      _view = _out!.asTypedList(uniformCount);
      _prewarm!();
      available = true;
    } catch (_) {
      // 没有原生库时保持 available=false，glass_shader.dart 会走 Dart fallback
      _lib = null;
      available = false;
    }
  }

  /// 返回 44 个 uniform；失败返回 null（调用方改用 Dart 计算）。
  Float64List? uniforms(GlassFrame f) {
    if (!available || _geo == null || _out == null || _uniforms == null) {
      return null;
    }
    final g = _geo!;
    g.ref.dpr = f.dpr;
    g.ref.wPx = f.widthPx;
    g.ref.hPx = f.heightPx;
    g.ref.barCx = f.barCx;
    g.ref.barCy = f.barCy;
    g.ref.barHw = f.barHw;
    g.ref.barHh = f.barHh;
    g.ref.barR = f.barR;
    g.ref.menuCx = f.menuCx;
    g.ref.menuCy = f.menuCy;
    g.ref.menuHw = f.menuHw;
    g.ref.menuHh = f.menuHh;
    g.ref.menuR = f.menuR;
    g.ref.menuVisibility = f.menuVisibility;
    g.ref.sminKPx = f.sminKPx;
    g.ref.neckNorm = f.neckNorm;
    g.ref.hasNeck = f.hasNeck;
    g.ref.touchX = f.touchX;
    g.ref.touchY = f.touchY;
    g.ref.press = f.press;
    g.ref.ripple = f.ripple;
    g.ref.focus = f.focus;
    g.ref.timeRad = f.timeRad;
    g.ref.rimIntensity = f.rimIntensity;
    g.ref.frost = f.frost;
    g.ref.lightAngle = f.lightAngle;
    g.ref.tone = f.tone;
    final written = _uniforms!(g, _out!, uniformCount);
    return written == uniformCount ? _view : null;
  }
}
