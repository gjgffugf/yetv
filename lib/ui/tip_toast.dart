import 'package:flutter/material.dart';

/// 【第八十九轮】底部提示信息：从右下角弹出，底部一条按主题色的
/// 向左倒计时读条，倒计时结束后整体向右滑出屏幕。
///
/// 用 OverlayEntry 直接挂在 Navigator 的 Overlay 上，不新增页面路由、
/// 不包住玻璃页面，渲染树里不会多出会挡住折射的 Opacity/Transform 层。
void showTipToast(BuildContext context, String message,
    {Color? brand, VoidCallback? onTap}) {
  if (message.trim().isEmpty) return;
  OverlayEntry? entry;
  bool removed = false;
  entry = OverlayEntry(
    builder: (_) => TipToast(
      message: message,
      brand: brand ?? const Color(0xFF7C6BFF),
      onTap: onTap,
      onDone: () {
        if (removed) return;
        removed = true;
        try {
          entry?.remove();
        } catch (_) {}
      },
    ),
  );
  try {
    Overlay.of(context).insert(entry);
  } catch (_) {}
}

class TipToast extends StatefulWidget {
  final String message;
  final Color brand;
  final VoidCallback? onTap;
  final VoidCallback onDone;

  const TipToast({
    super.key,
    required this.message,
    required this.brand,
    required this.onDone,
    this.onTap,
  });

  @override
  State<TipToast> createState() => _TipToastState();
}

class _TipToastState extends State<TipToast>
    with SingleTickerProviderStateMixin {
  /// 0.00~0.08 从右滑入，0.08~0.90 倒计时读条，0.90~1.00 向右滑出。
  static const double _inEnd = 0.08;
  static const double _countEnd = 0.90;
  static const Duration _total = Duration(milliseconds: 3600);
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: _total,
  );

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) widget.onDone();
    });
    _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double w = MediaQuery.sizeOf(context).width;
    final double bottom = MediaQuery.paddingOf(context).bottom;
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) {
        final double t = _c.value.clamp(0.0, 1.0);
        final double slideIn = (t / _inEnd).clamp(0.0, 1.0);
        final double slideOut = ((t - _countEnd) / (1 - _countEnd)).clamp(0.0, 1.0);
        final double dx = (1 - Curves.easeOut.transform(slideIn)) * (w + 24) +
            Curves.easeIn.transform(slideOut) * (w + 24);
        final double alpha = (1 - slideOut) * (0.25 + 0.75 * slideIn);
        // 读条从右向左收回：宽度线性递减，左端固定。
        final double count =
            ((_countEnd - t) / (_countEnd - _inEnd)).clamp(0.0, 1.0);
        return Positioned(
          right: 14,
          bottom: bottom + 76 + 12,
          child: Transform.translate(
            offset: Offset(dx, 0),
            child: Opacity(
              opacity: alpha,
              child: GestureDetector(
                onTap: widget.onTap,
                child: Container(
                  constraints: BoxConstraints(maxWidth: w - 56),
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                  decoration: BoxDecoration(
                    color: const Color(0xE6161622),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                        color: widget.brand.withOpacity(0.55), width: 1),
                    boxShadow: const [
                      BoxShadow(
                          color: Color(0x33000000),
                          blurRadius: 16,
                          offset: Offset(0, 5)),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.message,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 12, height: 1.4),
                      ),
                      const SizedBox(height: 10),
                      // 向左倒计时读条：主题色，宽度随时间递减，左端固定。
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: Container(
                          width: (w - 84) * count,
                          height: 3,
                          color: widget.brand,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
