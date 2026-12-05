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
    scaffoldBackgroundColor: Colors.transparent,
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.surfaceLight,
      contentTextStyle: TextStyle(color: c.textPrimary),
      behavior: SnackBarBehavior.floating,
    ),
    // 输入框同样是薄霜玻璃底 + 一圈液态边缘光
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.surfaceLight.withOpacity(0.34),
      labelStyle: TextStyle(color: c.textSecondary),
      hintStyle: TextStyle(color: c.textSecondary),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: Colors.white.withOpacity(0.22)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: Colors.white.withOpacity(0.22)),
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
    transitionsBuilder: (_, anim, __, child) {
      final curved = CurvedAnimation(
        parent: anim,
        curve: Curves.easeOutBack, // 轻微过冲 = 弹性
        reverseCurve: Curves.easeIn,
      );
      return FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
          alignment: Alignment.center,
          child: child,
        ),
      );
    },
  );
}

/// 弹性出现的小组件包装：列表项、弹窗、按钮都可用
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
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 520 + delayMs),
      curve: Curves.elasticOut,
      builder: (_, v, child) => Opacity(
        opacity: v.clamp(0.0, 1.0),
        child: Transform.scale(
          scale: beginScale + (1 - beginScale) * v.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, (1 - v.clamp(0.0, 1.0)) * 18),
            child: child,
          ),
        ),
      ),
      child: child,
    );
  }
}

/// 统一的圆角与间距
const double kCardRadius = 14.0;
const double kGap = 10.0;
