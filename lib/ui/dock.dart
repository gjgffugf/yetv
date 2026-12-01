import 'dart:async';
import 'package:flutter/material.dart';
import '../state/app_state.dart';

class DockTab {
  final String route;
  final String label;
  final IconData icon;
  const DockTab(this.route, this.label, this.icon);
}

/// 底部顺序：首页 → 搜索 → 下载 → 我的（管理员额外在「我的」前显示「管理」）
const List<DockTab> kAllTabs = [
  DockTab('home', '首页', Icons.home_rounded),
  DockTab('search', '搜索', Icons.search_rounded),
  DockTab('download', '下载', Icons.download_rounded),
  DockTab('admin', '管理', Icons.admin_panel_settings_rounded),
  DockTab('mine', '我的', Icons.person_rounded),
];

List<DockTab> visibleTabs(AppState state) => state.isManager
    ? kAllTabs
    : kAllTabs.where((t) => t.route != 'admin').toList();

/// 液态玻璃 Dock。
///
/// 手势完全自己管（不用 GestureDetector 的长按，避免系统 500ms 阈值 +
/// 与点击抢事件导致「放大不出现 / 拖动不跟随」）：
///  - 按下 → 起 350ms 计时
///  - 350ms 到 → 滑块放大 1.16，进入拖动态
///  - 拖动态每次 Move 都按手指 x 实时切页（胶囊弹性跟随）
///  - 350ms 内抬起且没大位移 → 当作点击切页
///  - 抬起 / 取消 → 收起放大
class GlassDock extends StatefulWidget {
  final List<DockTab> tabs;
  final String current;
  final ValueChanged<String> onSelect;
  final Color brand;

  const GlassDock({
    super.key,
    required this.tabs,
    required this.current,
    required this.onSelect,
    required this.brand,
  });

  @override
  State<GlassDock> createState() => _GlassDockState();
}

class _GlassDockState extends State<GlassDock> {
  static const _longPress = Duration(milliseconds: 350);
  bool _dragging = false;
  bool _pressed = false;
  Timer? _timer;
  double _downX = 0;
  double _downY = 0;
  int? _pointer;

  int get _index {
    final i = widget.tabs.indexWhere((t) => t.route == widget.current);
    return i < 0 ? 0 : i;
  }

  void _selectAt(double x, double width) {
    final n = widget.tabs.length;
    final idx = (x / (width / n)).floor().clamp(0, n - 1);
    if (widget.tabs[idx].route != widget.current) {
      widget.onSelect(widget.tabs[idx].route);
    }
  }

  void _reset() {
    _timer?.cancel();
    _timer = null;
    _pointer = null;
    _pressed = false;
    if (_dragging && mounted) setState(() => _dragging = false);
  }

  void _onDown(PointerDownEvent e, double width) {
    if (_pressed) return;
    _pointer = e.pointer;
    _pressed = true;
    _dragging = false;
    _downX = e.localPosition.dx;
    _downY = e.localPosition.dy;
    _timer = Timer(_longPress, () {
      if (!mounted || !_pressed) return;
      // 长按成立：放大提示「已选中，可拖动」
      setState(() => _dragging = true);
    });
  }

  void _onMove(PointerMoveEvent e, double width) {
    if (!_pressed || e.pointer != _pointer) return;
    final dx = (e.localPosition.dx - _downX).abs();
    final dy = (e.localPosition.dy - _downY).abs();
    if (!_dragging) {
      // 350ms 内明显移动：取消长按判定（不误触放大）
      if (dx > 12 || dy > 12) {
        _timer?.cancel();
        _timer = null;
      }
      return;
    }
    // 拖动态：手指到哪，页就切到哪
    if (e.localPosition.dx >= 0 && e.localPosition.dx <= width) {
      _selectAt(e.localPosition.dx, width);
    }
  }

  void _onUp(PointerUpEvent e, double width) {
    if (e.pointer != _pointer) return;
    final wasDragging = _dragging;
    final dx = (e.localPosition.dx - _downX).abs();
    final dy = (e.localPosition.dy - _downY).abs();
    _reset();
    // 短按（未进入拖动态、原地抬起）＝点击切页
    if (!wasDragging && dx < 12 && dy < 12) {
      _selectAt(e.localPosition.dx, width);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.tabs.length;
    final idx = _index;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final itemW = w / n;
      return Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        height: 64,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Colors.white.withOpacity(0.16),
              Colors.white.withOpacity(0.06),
            ],
          ),
          border: Border.all(color: Colors.white.withOpacity(0.22), width: 1),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.32),
              blurRadius: 22,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: Stack(
            children: [
              // 选中胶囊：弹性平移 + 长按放大
              AnimatedPositioned(
                duration: const Duration(milliseconds: 420),
                curve: Curves.easeOutBack,
                left: itemW * idx + 6,
                top: 6,
                width: itemW - 12,
                height: 52,
                child: AnimatedScale(
                  scale: _dragging ? 1.16 : 1.0,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutBack,
                  child: Container(
                    decoration: BoxDecoration(
                      color: widget.brand.withOpacity(_dragging ? 0.48 : 0.30),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: widget.brand.withOpacity(_dragging ? 0.95 : 0.65),
                        width: _dragging ? 2 : 1,
                      ),
                      boxShadow: _dragging
                          ? [
                              BoxShadow(
                                color: widget.brand.withOpacity(0.45),
                                blurRadius: 16,
                                spreadRadius: 2,
                              )
                            ]
                          : null,
                    ),
                  ),
                ),
              ),

              // 原始指针层：自己判定 350ms 长按 / 点击 / 实时拖动
              Positioned.fill(
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (e) => _onDown(e, w),
                  onPointerMove: (e) => _onMove(e, w),
                  onPointerUp: (e) => _onUp(e, w),
                  onPointerCancel: (_) => _reset(),
                  child: Row(
                    children: List.generate(n, (i) {
                      final t = widget.tabs[i];
                      final active = i == idx;
                      return SizedBox(
                        width: itemW,
                        height: 64,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            AnimatedScale(
                              scale: active ? 1.12 : 1.0,
                              duration: const Duration(milliseconds: 320),
                              curve: Curves.easeOutBack,
                              child: Icon(
                                t.icon,
                                size: 21,
                                color: active ? widget.brand : Colors.white70,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              t.label,
                              style: TextStyle(
                                fontSize: 10,
                                color: active ? Colors.white : Colors.white60,
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    });
  }
}
