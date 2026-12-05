import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../state/app_state.dart';
import 'glass/glass_widgets.dart';

class DockTab {
  final String route;
  final String label;
  final IconData icon;
  const DockTab(this.route, this.label, this.icon);
}

/// 底部顺序：首页 → 搜索 → 下载 → 管理 → 我的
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

/// 液态玻璃 Dock（玻璃渲染完全由 Luna 的 LiquidGlassBackdrop 提供）。
///
/// - 内容超出屏幕时整条可左右滑动，不再被挤出屏幕
/// - 选中叠层是椭圆形胶囊，随横向滚动实时跟随
/// - 长按 350ms 放大并可拖动实时切页；短按即点击切页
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
  static const _minItemW = 72.0;

  final ScrollController _scrollCtrl = ScrollController();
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

  double get _offset => _scrollCtrl.hasClients ? _scrollCtrl.offset : 0.0;

  void _selectAt(double x, double itemW) {
    final n = widget.tabs.length;
    final local = x + _offset;
    final idx = (local / itemW).floor().clamp(0, n - 1);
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

  void _onDown(PointerDownEvent e) {
    if (_pressed) return;
    _pointer = e.pointer;
    _pressed = true;
    _dragging = false;
    _downX = e.localPosition.dx;
    _downY = e.localPosition.dy;
    _timer = Timer(_longPress, () {
      if (!mounted || !_pressed) return;
      setState(() => _dragging = true);
    });
  }

  void _onMove(PointerMoveEvent e, double itemW) {
    if (!_pressed || e.pointer != _pointer) return;
    final dx = (e.localPosition.dx - _downX).abs();
    final dy = (e.localPosition.dy - _downY).abs();
    if (!_dragging) {
      if (dx > 12 || dy > 12) {
        _timer?.cancel();
        _timer = null;
      }
      return;
    }
    _selectAt(e.localPosition.dx.clamp(0.0, double.infinity), itemW);
  }

  void _onUp(PointerUpEvent e, double itemW) {
    if (e.pointer != _pointer) return;
    final wasDragging = _dragging;
    final dx = (e.localPosition.dx - _downX).abs();
    final dy = (e.localPosition.dy - _downY).abs();
    _reset();
    if (!wasDragging && dx < 12 && dy < 12) {
      _selectAt(e.localPosition.dx, itemW);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.tabs.length;
    final idx = _index;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final itemW = math.max(_minItemW, w / n);
      final bottomPad = MediaQuery.paddingOf(context).bottom;
      final bool dark = GlassScope.of(context).dark;
      return Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, 12 + bottomPad),
        child: SizedBox(
          height: 64,
          // Dock 内部只做一层很轻的均匀模糊 + 描边。
          // 「由上而下递增模糊」已移到 Dock 背后（见 main.dart 的
          // DockTransitionFrost）：它作用于影视网格的隐藏/显示过渡，
          // 不再糊在 Dock 里部。
          child: ClipRRect(
            borderRadius: BorderRadius.circular(22),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 5.0, sigmaY: 5.0),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: dark ? 0.22 : 0.65),
                    width: 1.0,
                  ),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Colors.transparent,
                      Colors.black.withValues(alpha: dark ? 0.06 : 0.03),
                    ],
                  ),
                ),
                child: AnimatedBuilder(
                animation: _scrollCtrl,
                builder: (context, _) {
                  final off = _offset;
                  return Stack(
                    children: [
                      // 选中叠层：椭圆胶囊，跟着横向滚动走
                      AnimatedPositioned(
                        duration: const Duration(milliseconds: 420),
                        curve: Curves.easeOutBack,
                        left: itemW * idx + 6 - off,
                        top: 6,
                        width: itemW - 12,
                        height: 52,
                        child: AnimatedScale(
                          scale: _dragging ? 1.08 : 1.0,
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutBack,
                          // 选中层只保留纯椭圆高亮：此前这里嵌了一个
                          // GlassSurface（自带折射/按钮观感），看起来像
                          // 硬编码的圆形按钮。图标统一由下面的内容层画。
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(26),
                              color: widget.brand.withValues(alpha: 0.10),
                              border: Border.all(
                                color: widget.brand.withValues(alpha: 0.34),
                                width: 1.0,
                              ),
                            ),
                          ),
                        ),
                      ),

                      // 可左右滑动的内容层
                      Positioned.fill(
                        child: SingleChildScrollView(
                          controller: _scrollCtrl,
                          scrollDirection: Axis.horizontal,
                          physics: const ClampingScrollPhysics(),
                          child: SizedBox(
                            width: itemW * n,
                            child: Listener(
                              behavior: HitTestBehavior.translucent,
                              onPointerDown: _onDown,
                              onPointerMove: (e) => _onMove(e, itemW),
                              onPointerUp: (e) => _onUp(e, itemW),
                              onPointerCancel: (_) => _reset(),
                              child: Row(
                                children: List.generate(n, (i) {
                                  final t = widget.tabs[i];
                                  final active = i == idx;
                                  return SizedBox(
                                    width: itemW,
                                    height: 64,
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        AnimatedScale(
                                          scale: active ? 1.12 : 1.0,
                                          duration:
                                              const Duration(milliseconds: 320),
                                          curve: Curves.easeOutBack,
                                          child: Icon(
                                            t.icon,
                                            size: 21,
                                            color: active
                                                ? widget.brand
                                                : Colors.white70,
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          t.label,
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: active
                                                ? Colors.white
                                                : Colors.white60,
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                }),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  });
  }
}
