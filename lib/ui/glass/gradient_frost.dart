// Dock 专用「渐变霜化」：透出壁纸与影视网格，越往下越模糊。
//
// 为什么不用单个 BackdropFilter：Flutter 的 ImageFilter.blur 是均匀半径，
// 做不到「从上到下逐渐变糊」。这里把 Dock 区域切成若干条**互不重叠**的
// 水平带，每带一个独立的 BackdropFilter，sigma 按位置递增。带之间不重叠，
// 后画的带不会采到前面带已模糊的像素，因此不会出现叠加过糊或黑块。
//
// 与卡片不同，Dock 不需要 Luna 的强折射（用户明确要「渐变模糊」），
// 只留极淡描边与一层很轻的暗化，保证图标文字可读但不发黑。
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

class GradientFrost extends StatelessWidget {
  const GradientFrost({
    super.key,
    required this.child,
    this.radius = 22,
    this.dark = true,
    this.bands = 8,
    this.maxSigma = 18.0,
  });

  final Widget child;
  final double radius;
  final bool dark;
  final int bands;
  final double maxSigma;

  @override
  Widget build(BuildContext context) {
    final BorderRadius r = BorderRadius.circular(radius);
    return ClipRRect(
      borderRadius: r,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 逐带递增模糊，透出下层壁纸 / 海报（真实分层见 _FrostBands）
          Positioned.fill(child: _FrostBands(bands: bands, maxSigma: maxSigma)),
          // 极轻的垂直暗化（不是黑底），让白色图标在亮壁纸上也看得清
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: r,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    Colors.transparent,
                    Colors.black.withValues(alpha: dark ? 0.10 : 0.045),
                  ],
                ),
                border: Border.all(
                  color: Colors.white.withValues(alpha: dark ? 0.22 : 0.75),
                  width: 1.0,
                ),
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

class _FrostBands extends StatelessWidget {
  const _FrostBands({required this.bands, required this.maxSigma});

  final int bands;
  final double maxSigma;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final double h = box.maxHeight;
        final double bandH = h / bands;
        return Stack(
          children: List<Widget>.generate(bands, (int i) {
            final double t = bands <= 1 ? 1.0 : i / (bands - 1);
            final double sigma =
                0.35 + maxSigma * math.pow(t, 1.35).toDouble();
            return Positioned(
              top: i * bandH,
              left: 0,
              right: 0,
              // +1 消除亚像素缝隙；带之间用 clip 保证不互相采样
              height: bandH + 1,
              child: ClipRect(
                child: BackdropFilter(
                  filter: ui.ImageFilter.blur(
                      sigmaX: sigma, sigmaY: sigma),
                  child: const SizedBox.expand(),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}


/// Dock **背后**的过渡渐变模糊（不在 Dock 里部）。
///
/// 覆盖 Dock 上方一段区域，sigma 从上到下递增：影视网格向下滚动进入这块
/// 区域时被逐带模糊、再淡出，而不是在 Dock 边缘被一条硬直线切断。
/// 顶层透明、底层只叠极淡暗化，壁纸/海报始终透得出来。
class DockTransitionFrost extends StatelessWidget {
  const DockTransitionFrost({
    super.key,
    this.dark = true,
    this.bands = 10,
    this.maxSigma = 14.0,
  });

  final bool dark;
  final int bands;
  final double maxSigma;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // 由上而下递增模糊：顶带几乎不糊，底带最糊
            Positioned.fill(
              child: _FrostBands(bands: bands, maxSigma: maxSigma),
            ),
            // 极淡的垂直渐隐，让内容自然「融进」Dock 区域（不是黑底）
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Colors.transparent,
                      (dark ? Colors.black : Colors.white)
                          .withValues(alpha: dark ? 0.10 : 0.06),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
