import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

/// 液滴按压：按下用 spring 缩到 0.94，松手回弹到 1.0（带轻微过冲）。
/// Luna 的 `LunaElasticPress` 同款手感，去掉了菜单联动以适配 YETV 的按钮体系。
class GlassElasticPress extends StatefulWidget {
  const GlassElasticPress({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scaleDown = 0.94,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scaleDown;

  @override
  State<GlassElasticPress> createState() => _GlassElasticPressState();
}

class _GlassElasticPressState extends State<GlassElasticPress>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    value: 1,
    lowerBound: 0,
    upperBound: 2,
  );

  void _to(double target) {
    final simulation = SpringSimulation(
      const SpringDescription(mass: 1, stiffness: 520, damping: 22),
      _ctrl.value,
      target,
      0,
    );
    _ctrl.animateWith(simulation);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapDown: (_) => _to(widget.scaleDown),
      onTapUp: (_) => _to(1),
      onTapCancel: () => _to(1),
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: ScaleTransition(scale: _ctrl, child: widget.child),
    );
  }
}

/// 弹性入场：缩放 0.92→1（easeOutBack 过冲）+ 淡入。
class GlassReveal extends StatelessWidget {
  const GlassReveal({
    super.key,
    required this.child,
    this.duration = const Duration(milliseconds: 420),
    this.delay = Duration.zero,
  });

  final Widget child;
  final Duration duration, delay;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: duration + delay,
      curve: Curves.easeOutBack,
      builder: (context, t, _) {
        final p = ((t * (duration.inMilliseconds + delay.inMilliseconds) -
                    delay.inMilliseconds) /
                duration.inMilliseconds)
            .clamp(0.0, 1.0).toDouble();
        return Opacity(
          opacity: p.clamp(0.0, 1.0).toDouble(),
          child: Transform.scale(
            scale: 0.92 + 0.08 * p,
            child: child,
          ),
        );
      },
    );
  }
}

/// 弹性页面路由：淡入 + 回弹缩放，替换 MaterialPageRoute 用。
class GlassPageRoute<T> extends PageRouteBuilder<T> {
  GlassPageRoute({required Widget child, Duration duration = const Duration(milliseconds: 420)})
      : super(
          transitionDuration: duration,
          reverseTransitionDuration: duration,
          pageBuilder: (_, __, ___) => child,
          transitionsBuilder: (_, animation, secondaryAnimation, child) {
            final curved = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutBack,
              reverseCurve: Curves.easeIn,
            );
            return FadeTransition(
              opacity: animation,
              child: ScaleTransition(scale: curved, child: child),
            );
          },
        );
}
