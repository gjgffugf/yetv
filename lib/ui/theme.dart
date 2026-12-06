import 'package:flutter/material.dart';

/// 非彩色部分的深/浅色（主色由 AppState.brand 独立控制，两者共存不冲突）
class AppColors {
  final bool dark;
  const AppColors(this.dark);

  Color get bg => dark ? const Color(0xFF0B0B12) : const Color(0xFFF5F5FA);
  Color get surface => dark ? const Color(0xFF171722) : const Color(0xFFFFFFFF);
  Color get surfaceLight => dark ? const Color(0xFF22222F) : const Color(0xFFECECF3);
  Color get textPrimary => dark ? const Color(0xFFF2F2F7) : const Color(0xFF1A1A22);
  Color get textSecondary => dark ? const Color(0xFF9A9AAE) : const Color(0xFF6B6B7B);
  Color get hint => const Color(0xFFFFC46B);
}

ThemeData buildTheme({required Color brand, required bool dark}) {
  final c = AppColors(dark);
  return ThemeData(
    useMaterial3: true,
    brightness: dark ? Brightness.dark : Brightness.light,
    colorScheme: ColorScheme.fromSeed(
      seedColor: brand,
      brightness: dark ? Brightness.dark : Brightness.light,
      surface: c.surface,
    ),
    // 任何 Material 容器都不许自带不透明底色，否则滚动到边界时
    // 会露出黑色 canvas（用户看到「变回黑色主题」）。
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: Colors.transparent,
    cardColor: Colors.transparent,
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.surfaceLight,
      contentTextStyle: TextStyle(color: c.textPrimary),
      behavior: SnackBarBehavior.floating,
    ),
    // 输入框同样是薄霜玻璃底 + 一圈液态边缘光；深浅模式各自配色，
    // 避免浅色模式下变成一块不透明白板（管理页公告框发白的根因）。
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark
          ? Colors.white.withOpacity(0.10)
          : Colors.white.withOpacity(0.30),
      labelStyle: TextStyle(color: c.textSecondary),
      hintStyle: TextStyle(color: c.textSecondary),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(
            color: Colors.white.withOpacity(dark ? 0.26 : 0.72)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(
            color: Colors.white.withOpacity(dark ? 0.26 : 0.72)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: brand.withOpacity(0.85), width: 1.4),
      ),
    ),
  );
}

/// 弹性 + 淡入 + 轻微缩放的页面转场（比原生版多了回弹手感）
PageRouteBuilder<T> elasticRoute<T>(Widget page, {Duration duration = const Duration(milliseconds: 420)}) {
  return PageRouteBuilder<T>(
    transitionDuration: duration,
    reverseTransitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (_, __, ___) => page,
    // 旧版 FadeTransition + ScaleTransition 会 push OpacityLayer /
    // TransformLayer，把整页玻璃卡片与 AppBackground 隔开，详情页的
    // BackdropFilterLayer 采不到壁纸 → 黑块 / 纯色方块，且按钮背景错位。
    // 现在直接返回 child，路由树里不引入任何非 Luna 图层。
    transitionsBuilder: (_, __, ___, child) => child,
  );
}

/// 旧版入场动画已完全移除。
///
/// 原因：ElasticIn 内部的 Opacity + Transform.scale/translate 会给整棵子树
/// push OpacityLayer 与 TransformLayer。Luna 的 BackdropFilterLayer 因此
/// 采不到 AppBackground，玻璃卡片退化成纯色/黑块；且 TweenAnimationBuilder
/// 每次 rebuild 都会重播动画，滚动时持续插在渲染树里，玻璃背景还会固定在
/// 旧坐标（只有文字跟着滚）。现在直接返回 child，渲染树里只剩 Luna 自己的层。
class ElasticIn extends StatelessWidget {
  final Widget child;
  final int delayMs;
  final double beginScale;
  const ElasticIn({
    super.key,
    required this.child,
    this.delayMs = 0,
    this.beginScale = 0.86,
  });

  @override
  Widget build(BuildContext context) => child;
}

/// 内容延伸到屏幕底部后，列表末尾要留给悬浮 Dock 的滚动余量。
/// Dock 实际占 64(本体) + 12(下边距) + 系统底部安全区，再加 12 富余。
double dockBottomInset(BuildContext context) =>
    88.0 + MediaQuery.paddingOf(context).bottom;

/// 统一的圆角与间距
const double kCardRadius = 14.0;
const double kGap = 10.0;
