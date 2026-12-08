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

/// 【第三十一轮】底部顺序：首页 → 搜索 → 下载 → 直链播放 → 我的。
/// 原「管理」整体迁到「我的 → 设置 → 网页设置」，Dock 腾出的位置给
/// 所有人可用的「直链播放」（本地直连，不依赖站点后端解析）。
const List<DockTab> kAllTabs = [
  DockTab('home', '首页', Icons.home_rounded),
  DockTab('search', '搜索', Icons.search_rounded),
  DockTab('download', '下载', Icons.download_rounded),
  DockTab('direct', '直链播放', Icons.link_rounded),
  DockTab('mine', '我的', Icons.person_rounded),
];

/// 直链播放对所有角色可见；网页设置的站长判显逻辑在 SettingsPage 里。
List<DockTab> visibleTabs(AppState state) => kAllTabs;

/// 液态玻璃 Dock。
///
/// 【第二十五轮】长按拖动改为「跟手」而非自动吸附：
///   * 长按 350ms 进入拖动态，选中胶囊**直接跟随手指 x**，位置零延迟，
///     期间不切页、不吸附到任何按钮标准位
///   * 松手才计算距离最近的分类，用 easeOutBack 弹性吸附过去并切页
///   * 拖动速度（px/ms，EMA 平滑）驱动 `_DropletPainter`：越快前缘越凸、
///     后缘拖尾越长、整体越扁，静止时自动收敛回标准椭圆胶囊
///   * 拖动态禁用横向滚动，避免手势竞技把拖动手势吃掉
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

class _GlassDockState extends State<GlassDock>
    with SingleTickerProviderStateMixin {
  static const _longPress = Duration(milliseconds: 350);
  static const _minItemW = 72.0;
  static const _pad = 24.0; // 水滴形变溢出空间（左右各 24px）

  final ScrollController _scrollCtrl = ScrollController();
  late final AnimationController _settle = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  late final Listenable _tick =
      Listenable.merge(<Listenable>[_scrollCtrl, _settle]);

  bool _pressed = false;
  bool _dragging = false;
  Timer? _timer;
  int? _pointer;
  double _downX = 0;
  double _downY = 0;

  /// 手指当前位置（Dock 内容坐标，含横向滚动 offset）
  double _dragX = 0;
  double _lastDragX = 0;
  int _lastT = 0;

  /// 平滑后的水平速度，单位 px/ms，带符号（决定水滴前缘方向）
  double _vel = 0;
  /// 当前形变强度 0..1
  double _stretch = 0;
  /// 松手瞬间的形变与方向，供回弹动画衰减
  double _releaseStretch = 0;
  double _releaseDir = 1.0;

  double _settleFrom = 0;
  double _settleTo = 0;
  double _itemW = _minItemW;

  int get _index {
    final i = widget.tabs.indexWhere((t) => t.route == widget.current);
    return i < 0 ? 0 : i;
  }

  double get _off => _scrollCtrl.hasClients ? _scrollCtrl.offset : 0.0;
  double get _capsuleW => math.max(24.0, _itemW - 12);
  double _standardLeft(int i) => _itemW * i + 6 - _off;

  /// 拖动时最近的分类（只用于图标预高亮，不切页）
  int get _nearestDragIdx => widget.tabs.isEmpty
      ? 0
      : ((_dragX - _itemW / 2) / _itemW)
          .round()
          .clamp(0, widget.tabs.length - 1)
          .toInt();

  /// 胶囊当前左边缘（Dock 可视坐标）
  double get _capsuleLeft {
    if (_dragging) return _dragX - _capsuleW / 2 - _off;
    if (_settle.isAnimating) {
      final t = Curves.easeOutBack.transform(_settle.value);
      return _settleFrom + (_settleTo - _settleFrom) * t;
    }
    return _standardLeft(_index);
  }

  double get _stretchNow {
    if (_dragging) return _stretch;
    if (_settle.isAnimating) {
      return (_releaseStretch * (1 - _settle.value))
          .clamp(0.0, 1.0)
          .toDouble();
    }
    return 0.0;
  }

  double get _dirNow => _dragging ? (_vel >= 0 ? 1.0 : -1.0) : _releaseDir;

  int _idxFromX(double x) => widget.tabs.isEmpty
      ? 0
      : (x / _itemW).floor().clamp(0, widget.tabs.length - 1).toInt();

  void _finishPointer() {
    _timer?.cancel();
    _timer = null;
    _pointer = null;
    _pressed = false;
  }

  /// 统一提交：从当前胶囊位置弹性吸附到 target，并切页。
  void _commit(int target, double fromLeft) {
    if (!mounted || widget.tabs.isEmpty) return;
    final i = target.clamp(0, widget.tabs.length - 1).toInt();
    _settleFrom = fromLeft;
    _settleTo = _standardLeft(i);
    _releaseStretch = _stretch;
    _releaseDir = _vel >= 0 ? 1.0 : -1.0;
    _settle.forward(from: 0.0);
    if (widget.tabs[i].route != widget.current) {
      widget.onSelect(widget.tabs[i].route);
    }
  }

  void _onDown(PointerDownEvent e) {
    if (_pressed) return;
    _pointer = e.pointer;
    _pressed = true;
    _dragging = false;
    _downX = e.localPosition.dx;
    _downY = e.localPosition.dy;
    _dragX = _downX;
    _lastDragX = _downX;
    _lastT = DateTime.now().millisecondsSinceEpoch;
    _vel = 0;
    _stretch = 0;
    setState(() {});
    _timer = Timer(_longPress, () {
      if (!mounted || !_pressed) return;
      _dragX = _downX;
      _lastDragX = _downX;
      _lastT = DateTime.now().millisecondsSinceEpoch;
      setState(() => _dragging = true);
    });
  }

  void _onMove(PointerMoveEvent e) {
    if (!_pressed || e.pointer != _pointer) return;
    final dx = (e.localPosition.dx - _downX).abs();
    final dy = (e.localPosition.dy - _downY).abs();
    if (!_dragging) {
      // 长按前的移动 = 横向滚动 / 取消长按，不进入拖动态
      if (dx > 12 || dy > 12) {
        _timer?.cancel();
        _timer = null;
      }
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final dt = (now - _lastT).clamp(1, 64).toInt();
    final inst = (e.localPosition.dx - _lastDragX) / dt;
    _vel = _vel * 0.62 + inst * 0.38;
    _lastDragX = e.localPosition.dx;
    _lastT = now;

    final maxX = _itemW * widget.tabs.length - _capsuleW / 2;
    _dragX = e.localPosition.dx
        .clamp(_capsuleW / 2, math.max(_capsuleW / 2, maxX))
        .toDouble();
    // px/ms → 形变：慢移几乎不变形，快速甩动拉到最大
    _stretch = (_vel.abs() * 0.62).clamp(0.0, 1.0).toDouble();
    setState(() {});
  }

  void _onUp(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    final wasDragging = _dragging;
    final dx = (e.localPosition.dx - _downX).abs();
    final dy = (e.localPosition.dy - _downY).abs();
    // 先捕获拖动终点，再改状态（_capsuleLeft 依赖 _dragging）
    final fromLeft = _capsuleLeft;
    _finishPointer();
    if (wasDragging) {
      // 松手才吸附到最近分类
      _dragging = false;
      if (mounted) setState(() {});
      _commit(_nearestDragIdx, fromLeft);
    } else {
      _dragging = false;
      if (dx < 12 && dy < 12) {
        _commit(_idxFromX(e.localPosition.dx), fromLeft);
      } else if (mounted) {
        setState(() {});
      }
    }
  }

  void _onCancel() {
    if (_pointer == null) return;
    final fromLeft = _capsuleLeft;
    final wasDragging = _dragging;
    _finishPointer();
    _dragging = false;
    if (mounted) setState(() {});
    if (wasDragging) _commit(_nearestDragIdx, fromLeft);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _settle.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.tabs.length;
    final idx = _index;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      _itemW = math.max(_minItemW, w / math.max(1, n));
      final bottomPad = MediaQuery.paddingOf(context).bottom;
      final bool dark = GlassScope.of(context).dark;
      return Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, 12 + bottomPad),
        child: SizedBox(
          height: 64,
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
                // 滚动 offset 与回弹动画都会改变胶囊位置，合并监听，
                // 只重建 Stack 内部，不整块重建 BackdropFilter。
                child: AnimatedBuilder(
                  animation: _tick,
                  builder: (context, _) {
                    final left = _capsuleLeft;
                    final activeIdx = _dragging ? _nearestDragIdx : idx;
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        // 选中叠层：拖动时跟手（Positioned 直给，无动画），
                        // 松手才由 _settle 弹性吸附到标准位。
                        Positioned(
                          left: left - _pad,
                          top: 6,
                          width: _capsuleW + _pad * 2,
                          height: 52,
                          child: CustomPaint(
                            size: Size(_capsuleW + _pad * 2, 52),
                            painter: _DropletPainter(
                              brand: widget.brand,
                              stretch: _stretchNow,
                              dir: _dirNow,
                              pad: _pad,
                            ),
                          ),
                        ),

                        // 可左右滑动的内容层；拖动中禁用滚动避免手势竞技
                        Positioned.fill(
                          child: SingleChildScrollView(
                            controller: _scrollCtrl,
                            scrollDirection: Axis.horizontal,
                            physics: _dragging
                                ? const NeverScrollableScrollPhysics()
                                : const ClampingScrollPhysics(),
                            child: SizedBox(
                              width: _itemW * n,
                              child: Listener(
                                behavior: HitTestBehavior.translucent,
                                onPointerDown: _onDown,
                                onPointerMove: _onMove,
                                onPointerUp: _onUp,
                                onPointerCancel: (_) => _onCancel(),
                                child: Row(
                                  children: List.generate(n, (i) {
                                    final t = widget.tabs[i];
                                    final active = i == activeIdx;
                                    return SizedBox(
                                      width: _itemW,
                                      height: 64,
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          AnimatedScale(
                                            scale: active ? 1.12 : 1.0,
                                            duration:
                                                const Duration(milliseconds: 200),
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

/// 速度驱动的液态水滴胶囊。
///
/// 静止（stretch≈0）就是标准椭圆胶囊；移动时前缘凸出、后缘拖尾、
/// 垂直收窄，速度越大幅度越大。dir<0 时整体水平镜像，保证左右甩动对称。
class _DropletPainter extends CustomPainter {
  const _DropletPainter({
    required this.brand,
    required this.stretch,
    required this.dir,
    required this.pad,
  });

  final Color brand;
  final double stretch;
  final double dir;
  final double pad;

  @override
  void paint(Canvas canvas, Size size) {
    final s = stretch.clamp(0.0, 1.0);
    final h = size.height;
    final x0 = pad;
    final x1 = size.width - pad;
    final cw = x1 - x0;
    final cy = h / 2;
    final r = h / 2;

    final fill = Paint()
      ..color = brand.withValues(alpha: 0.10 + 0.07 * s)
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = brand.withValues(alpha: 0.34 + 0.24 * s)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    if (s < 0.015) {
      // 静止时就是标准椭圆胶囊（52 高 → 半径 26）
      final rect = RRect.fromLTRBR(x0, 0, x1, h, const Radius.circular(26.0));
      canvas.drawRRect(rect, fill);
      canvas.drawRRect(rect, stroke);
      return;
    }

    canvas.save();
    if (dir < 0) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }

    final nose = cw * (0.02 + 0.16 * s); // 前缘凸出
    final tail = cw * (0.02 + 0.20 * s); // 后缘拖尾
    final hh = h / 2 * (1 - 0.20 * s); // 越快越扁
    final L = x0 - tail;
    final R = x1 + nose;

    final p = Path();
    p.moveTo(L, cy);
    p.cubicTo(L + tail * 0.15, cy - hh * 0.52,
        L + tail * 0.86, cy - hh, x0 + r, cy - hh);
    p.cubicTo(x0 + cw * 0.46, cy - hh,
        R - nose * 0.42, cy - hh * 0.80, R, cy);
    p.cubicTo(R - nose * 0.42, cy + hh * 0.80,
        x0 + cw * 0.46, cy + hh, x0 + r, cy + hh);
    p.cubicTo(L + tail * 0.86, cy + hh,
        L + tail * 0.15, cy + hh * 0.52, L, cy);
    p.close();

    canvas.drawPath(p, fill);
    canvas.drawPath(p, stroke);

    // 顶部流动高光：速度越大越亮，强化「液体被甩动」的观感
    final hi = Paint()
      ..color = Colors.white.withValues(alpha: 0.10 + 0.18 * s)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    final hp = Path();
    hp.moveTo(x0 + r, cy - hh * 0.60);
    hp.cubicTo(x0 + cw * 0.42, cy - hh * 0.90,
        x0 + cw * 0.78, cy - hh * 0.72, R - nose * 0.26, cy - hh * 0.14);
    canvas.drawPath(hp, hi);

    canvas.restore();
  }

  @override
  bool shouldRepaint(_DropletPainter old) =>
      old.brand != brand ||
      old.stretch != stretch ||
      old.dir != dir ||
      old.pad != pad;
}
