//! YETV PLUS · Rust 液态玻璃引擎入口（C ABI）
//!
//! 编译产物 `libyetv_glass.so` 被 `flutter build apk --release` 打进 APK。
//! Dart 侧通过 `dart:ffi` 直接调用，不依赖 flutter_rust_bridge 的 codegen
//! 生成物（避免 CI 上多一轮代码生成与 crates.io 依赖解析）。

mod glass;

pub use glass::{
    build_uniforms, write_curve_lut, prewarm, GlassGeometry, ABI_VERSION,
    UNIFORM_COUNT, CURVE_LUT_LEN,
};

/// 展开 44 个 shader uniform。
/// `g` 指向 Dart 侧的 GlassGeometry，`out` 指向长度 >= 44 的 f64 缓冲区。
/// 返回写入数量，参数非法返回 -1。
///
/// # Safety
/// 调用方必须保证 `g`、`out` 在调用期间有效且按 f64 对齐。
#[no_mangle]
pub unsafe extern "C" fn yetv_glass_uniforms(
    g: *const GlassGeometry,
    out: *mut f64,
    cap: i32,
) -> i32 {
    if g.is_null() || out.is_null() || cap < UNIFORM_COUNT as i32 {
        return -1;
    }
    let geo = &*g;
    let buf = std::slice::from_raw_parts_mut(out, cap as usize);
    build_uniforms(geo, buf)
}

/// 导出 256 点曲线 LUT（性能诊断 / 预热用）。
///
/// # Safety
/// `out` 必须有效且长度 >= cap。
#[no_mangle]
pub unsafe extern "C" fn yetv_glass_curve_lut(out: *mut f32, cap: i32) -> i32 {
    if out.is_null() || cap <= 0 {
        return -1;
    }
    let buf = std::slice::from_raw_parts_mut(out, cap as usize);
    write_curve_lut(buf)
}

#[no_mangle]
pub extern "C" fn yetv_glass_prewarm() -> i32 {
    prewarm();
    1
}

#[no_mangle]
pub extern "C" fn yetv_glass_version() -> i32 {
    ABI_VERSION
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn uniforms_are_finite_and_counted() {
        let g = GlassGeometry::default();
        let mut out = vec![0f64; UNIFORM_COUNT];
        assert_eq!(build_uniforms(&g, &mut out), UNIFORM_COUNT as i32);
        assert!(out.iter().all(|v| v.is_finite()));
        assert_eq!(out.len(), 44);
        assert!((out[2] - 2.0).abs() < 1e-9);
    }

    #[test]
    fn short_buffer_is_rejected() {
        let g = GlassGeometry::default();
        let mut out = vec![0f64; 8];
        assert_eq!(build_uniforms(&g, &mut out), -1);
    }

    #[test]
    fn lut_is_monotonic_decreasing() {
        let mut lut = vec![0f32; CURVE_LUT_LEN];
        assert_eq!(write_curve_lut(&mut lut), CURVE_LUT_LEN as i32);
        assert!(lut.windows(2).all(|w| w[0] >= w[1]));
    }
}
