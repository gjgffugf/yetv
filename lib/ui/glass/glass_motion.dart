// 液态玻璃的物理动画完全使用 Luna 仓库源码，这里只做旧类名兼容导出。
export '../../luna/luna_glass_motion.dart' show LunaElasticPress, LunaGlassReveal,
    LunaGlassMotion, LunaSpringValue, LunaFluidMenuAction, showLunaFluidContextMenu;

import 'package:flutter/material.dart';
import '../../luna/luna_glass_motion.dart';

/// 旧调用点兼容：Luna 的 LunaElasticPress 外加点击手势。
class GlassElasticPress extends StatelessWidget {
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
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: onTap,
        onLongPress: onLongPress,
        child: LunaElasticPress(pressedScale: scaleDown, child: child),
      );
}
