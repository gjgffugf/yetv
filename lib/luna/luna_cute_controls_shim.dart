// 从 Luna 仓库 lib/widgets/luna_cute_controls.dart 原样摘出。
// luna_glass_motion.dart / luna_liquid_droplet_button.dart 只依赖这一个符号，
// 不引入其聊天业务依赖链（rust_bridge / models / photo_picker ...）。
import 'package:flutter/material.dart';
import 'luna_theme.dart';

class LunaGlassCardDivider extends StatelessWidget {
  const LunaGlassCardDivider({super.key, this.indent = 18.0});

  /// Kept optional for call-site compatibility; dividers always stay centered.
  final double indent;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18.0),
      child: Divider(
        height: 1.0,
        thickness: 0.7,
        color: LunaBackdropStyle.glassForegroundOf(context).withAlpha(0x30),
      ),
    );
  }
}
