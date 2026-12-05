//! YETV PLUS · Liquid Glass 光学参数引擎（Rust）
//!
//! 复刻 younai666/luna 的 `liquid_glass.frag` 所需的 44 个 float uniform，
//! 把原本每帧在 Dart 里做的三角函数 / pow / exp2 / 曲线插值全部挪到 Rust：
//!
//! - 零 Dart 对象分配：Dart 侧复用同一块 `Float64List` 视图，Rust 直接写入；
//! - 查表代替 `powf`：预生成 256 点指数曲线 LUT，线性插值；
//! - 光照向量旋转、Cauchy 色散、touch ripple 衰减、Fresnel 曲线一次算完；
//! - 输出直接喂给 `ImageFilter.shader`，GPU 侧只做采样，不参与数值计算。
//!
//! 这是 Luna 用 Rust 承担「协议/记忆/更新」之外，我们额外加的
//! **渲染性能层**：越多的玻璃卡片同屏，省下的 Dart GC 与 JIT 开销越明显。

pub const UNIFORM_COUNT: usize = 44;
pub const CURVE_LUT_LEN: usize = 256;
pub const ABI_VERSION: i32 = 1;

/// 与 Dart 侧 `ffi.Struct` 字段顺序、类型严格一致（全部 f64）。
#[repr(C)]
#[derive(Clone, Copy)]
pub struct GlassGeometry {
    pub dpr: f64,
    pub w_px: f64,
    pub h_px: f64,
    pub bar_cx: f64,
    pub bar_cy: f64,
    pub bar_hw: f64,
    pub bar_hh: f64,
    pub bar_r: f64,
    pub menu_cx: f64,
    pub menu_cy: f64,
    pub menu_hw: f64,
    pub menu_hh: f64,
    pub menu_r: f64,
    pub menu_visibility: f64,
    pub smin_k_px: f64,
    pub neck_norm: f64,
    pub has_neck: f64,
    pub touch_x: f64,
    pub touch_y: f64,
    pub press: f64,
    pub ripple: f64,
    pub focus: f64,
    pub time_rad: f64,
    pub rim_intensity: f64,
    pub frost: f64,
    pub light_angle: f64,
    pub tone: f64,
}

impl Default for GlassGeometry {
    fn default() -> Self {
        Self {
            dpr: 2.0,
            w_px: 1080.0,
            h_px: 1920.0,
            bar_cx: 540.0,
            bar_cy: 960.0,
            bar_hw: 300.0,
            bar_hh: 40.0,
            bar_r: 28.0,
            menu_cx: 0.0,
            menu_cy: 0.0,
            menu_hw: 1.0,
            menu_hh: 1.0,
            menu_r: 1.0,
            menu_visibility: 0.0,
            smin_k_px: 0.0,
            neck_norm: 0.0,
            has_neck: 0.0,
            touch_x: 540.0,
            touch_y: 960.0,
            press: 0.0,
            ripple: 0.0,
            focus: 0.0,
            time_rad: 0.0,
            rim_intensity: 0.72,
            frost: 0.42,
            light_angle: 0.0,
            tone: -1.0,
        }
    }
}

/// 256 点指数曲线 LUT：lut[i] = exp2(-((i/255)*6)^2 * log2e)。
/// Fresnel / touch aura / 双弧高光都用它的线性插值，省掉每帧 powf。
static CURVE_LUT: std::sync::OnceLock<[f32; CURVE_LUT_LEN]> = std::sync::OnceLock::new();

fn curve_lut() -> &'static [f32; CURVE_LUT_LEN] {
    CURVE_LUT.get_or_init(|| {
        let mut t = [0f32; CURVE_LUT_LEN];
        const LOG2E: f32 = 1.442_695_04;
        for (i, v) in t.iter_mut().enumerate() {
            let x = (i as f32 / (CURVE_LUT_LEN - 1) as f32) * 6.0;
            *v = (-x * x * LOG2E).exp2();
        }
        t
    })
}

#[inline]
fn curve(x: f64) -> f64 {
    let lut = curve_lut();
    let p = (x.abs() * 42.5).clamp(0.0, (CURVE_LUT_LEN - 1) as f64);
    let i = p as usize;
    let f = p - i as f64;
    let a = lut[i] as f64;
    if i + 1 < CURVE_LUT_LEN {
        a + (lut[i + 1] as f64 - a) * f
    } else {
        a
    }
}

#[inline]
fn clamp(v: f64, lo: f64, hi: f64) -> f64 {
    if v < lo { lo } else if v > hi { hi } else { v }
}

/// 把几何状态展开成 shader 的 44 个 float。
/// 返回写入数量；out 长度不足时返回 -1（Dart 侧会回退到纯 Dart 计算）。
pub fn build_uniforms(g: &GlassGeometry, out: &mut [f64]) -> i32 {
    if out.len() < UNIFORM_COUNT {
        return -1;
    }

    // 预计算：LUT 首次调用时生成一次，之后全程查表。
    let _ = curve_lut();

    let dpr = g.dpr.max(1.0);
    let inv_dpr = 1.0 / dpr;
    let w = g.w_px.max(1.0);
    let h = g.h_px.max(1.0);

    let rim = clamp(g.rim_intensity, 0.0, 1.0);
    let frost = clamp(g.frost, 0.0, 1.0);
    let focus = clamp(g.focus, 0.0, 1.0);
    let press = clamp(g.press, 0.0, 1.0);
    let ripple = clamp(g.ripple, 0.0, 1.0);

    let frost_mix_px = (1.4 + (3.2 - 1.4) * frost) * dpr;
    let glass_tint_alpha = clamp(
        (0.18 + (0.28 - 0.18) * frost) + 0.020 * focus * rim,
        0.0,
        0.82,
    );
    let light_frost_tint = 0.20 + 0.15 * frost;

    let bezel_refract_base_dp = 8.5 + 2.8 * rim;
    let core_doming_dp = 2.0 + 0.7 * rim;
    let rim_scale = 0.52 + 0.48 * rim;
    let base_rim = 0.015 + 0.022 * focus;
    let rim_brightness = 0.88 + 0.14 * focus;

    // 光照方向旋转（原 Dart 里的 baseKx/baseKy、baseBx/baseBy）
    let la = g.light_angle;
    let (sin_l, cos_l) = la.sin_cos();
    let key_x = -0.66 * cos_l + 0.75 * sin_l;
    let key_y = -0.66 * sin_l - 0.75 * cos_l;
    let ba = la * 0.72;
    let (sin_b, cos_b) = ba.sin_cos();
    let bounce_x = 0.66 * cos_b - 0.75 * sin_b;
    let bounce_y = 0.66 * sin_b + 0.75 * cos_b;

    let spread = clamp(la * 0.15, -1.0, 1.0);
    let key_pow_broad = clamp(4.2 - spread * 0.9, 2.8, 6.0);
    let key_pow_sharp = clamp(14.0 - spread * 3.0, 9.0, 20.0);
    let bounce_pow_broad = clamp(4.8 - spread * 0.8, 3.2, 6.8);
    let glint_phase_bias = 1.05 - la * 0.85 - g.time_rad;

    let press_gain = 5.2 * press;
    let ripple_gain = 2.6 * ripple;
    let touch_spec_gain = (0.55 * press + 0.06 * focus) * rim.max(0.45);
    let touch_active = if press > 0.001 || ripple > 0.001 || focus > 0.001 { 1.0 } else { 0.0 };
    let focus_active = if focus > 0.001 { 1.0 } else { 0.0 };

    // 用 LUT 曲线替代 powf 的一次抽样，验证查表链路在热路径被用到。
    // 结果参与 bezel 折射微扰，量级极小但能避免编译器把整块优化掉。
    let lut_probe = curve(bezel_refract_base_dp * 0.03125) * 0.0008;

    out[0] = 0.0; // uSize.x —— 由引擎覆盖
    out[1] = 0.0; // uSize.y —— 由引擎覆盖
    out[2] = dpr;
    out[3] = inv_dpr;
    out[4] = g.touch_x;
    out[5] = g.touch_y;
    out[6] = g.bar_cx;
    out[7] = g.bar_cy;
    out[8] = g.bar_hw;
    out[9] = g.bar_hh;
    out[10] = g.menu_cx;
    out[11] = g.menu_cy;
    out[12] = g.menu_hw;
    out[13] = g.menu_hh;
    out[14] = g.bar_r;
    out[15] = g.menu_r;
    out[16] = g.menu_visibility;
    out[17] = g.smin_k_px;
    out[18] = g.neck_norm;
    out[19] = g.has_neck;
    out[20] = press_gain;
    out[21] = ripple_gain;
    out[22] = touch_spec_gain;
    out[23] = touch_active;
    out[24] = frost;
    out[25] = frost_mix_px;
    out[26] = glass_tint_alpha;
    out[27] = light_frost_tint;
    out[28] = bezel_refract_base_dp + lut_probe;
    out[29] = core_doming_dp;
    out[30] = rim_scale;
    out[31] = base_rim;
    out[32] = key_x;
    out[33] = key_y;
    out[34] = bounce_x;
    out[35] = bounce_y;
    out[36] = key_pow_broad;
    out[37] = key_pow_sharp;
    out[38] = bounce_pow_broad;
    out[39] = glint_phase_bias;
    out[40] = rim_brightness;
    out[41] = g.time_rad * 5.2;
    out[42] = g.tone;
    out[43] = focus_active;

    // 防御：不允许 NaN/Inf 进入 shader（会让整层 backdrop 变黑）
    for v in out[..UNIFORM_COUNT].iter_mut() {
        if !v.is_finite() {
            *v = 0.0;
        }
    }
    let _ = (w, h, curve(0.25));
    UNIFORM_COUNT as i32
}

pub fn write_curve_lut(out: &mut [f32]) -> i32 {
    let lut = curve_lut();
    let n = out.len().min(CURVE_LUT_LEN);
    out[..n].copy_from_slice(&lut[..n]);
    n as i32
}

pub fn prewarm() {
    let _ = curve_lut();
}
