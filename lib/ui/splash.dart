import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import '../core/api.dart';
import '../core/prefs.dart';
import '../state/app_state.dart';
import 'magic_loading.dart';

/// 启动加载页：【第三十八轮】法阵 + 云端配置/公告/背景图并行加载。
///
/// 旧版在这里请求 /api/server-config 与 /api/admin/config，后者对普通用户
/// 返回 401 会被 `_checkCode` 记成登录态过期 → 每 24 小时开屏一次就把
/// cookie 清掉（用户反馈「不到一天就要重新登录」的真正原因）。
/// 现在所有网络配置改由主壳起来后后台静默加载，本页只做 1.4s 法阵动画。
class SplashPage extends StatefulWidget {
  final AppState state;
  final Prefs prefs;
  final Api api;
  final VoidCallback onDone;

  const SplashPage({
    super.key,
    required this.state,
    required this.prefs,
    required this.api,
    required this.onDone,
  });

  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage> {
  static const _showFor = Duration(milliseconds: 2200);
  Timer? _timer;
  Timer? _stepTimer;
  double _progress = 0.12;
  int _step = 0;
  String _bgPath = '';
  static const List<String> _steps = <String>[
    '正在拉取云端配置…',
    '正在检查更新与背景图…',
    '正在加载站点公告…',
    'YETVPLUS正在加载中',
  ];

  @override
  void initState() {
    super.initState();
    // 【第三十八轮】背景图不用内置：沿用云端 json 下载并永久保存的图。
    // 首次安装还没下到图时才回退内置默认图（仅作兜底）。
    widget.prefs.remoteBgPath.then((p) {
      if (mounted && p.isNotEmpty) setState(() => _bgPath = p);
    });
    // 【第三十八轮】加载页期间 Root 的 _bootstrap 并行拉配置/公告/背景，
    // 这里把步骤文案轮播出来，让用户知道不是「卡住」；24h 才显示一次。
    _stepTimer = Timer.periodic(const Duration(milliseconds: 520), (_) {
      if (!mounted) return;
      setState(() {
        _step = (_step + 1) % _steps.length;
        _progress = (0.12 + (_step + 1) * 0.22).clamp(0.0, 1.0);
      });
    });
    _timer = Timer(_showFor, () {
      if (mounted) widget.onDone();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _progress = 0.42);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _stepTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0B0B12),
      body: Stack(
        children: [
          Positioned.fill(child: AppBackgroundMinimal(bgPath: _bgPath)),
          SafeArea(
            child: Column(
              children: [
                const Spacer(),
                MagicTalismanLoader(
                  size: 190,
                  accent: widget.state.brand,
                  dark: true,
                  activeStepIdx: 1,
                  stepCount: 2,
                  icon: TalismanIcon.spinner,
                  message: kLoadingCaption,
                ),
                const SizedBox(height: 16),
                const Text(
                  'YETV PLUS',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.2,
                  ),
                ),
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 44),
                  child: Column(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: _progress,
                          minHeight: 4,
                          backgroundColor: Colors.white.withOpacity(0.18),
                          color: widget.state.brand,
                        ),
                      ),
                      const SizedBox(height: 12),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 260),
                        child: Text(
                          _steps[_step],
                          key: ValueKey<int>(_step),
                          style: const TextStyle(
                              color: Colors.white60, fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 56),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 启动页用极简背景，避免依赖尚未初始化的 AppState
class AppBackgroundMinimal extends StatelessWidget {
  /// 云端 json 下载后永久保存的远程背景；为空才回退内置默认图。
  final String bgPath;
  const AppBackgroundMinimal({super.key, this.bgPath = ''});

  @override
  Widget build(BuildContext context) => Stack(
        children: [
          Positioned.fill(
            child: bgPath.isNotEmpty
                ? Image.file(
                    File(bgPath),
                    fit: BoxFit.cover,
                    width: double.infinity,
                    height: double.infinity,
                    errorBuilder: (_, __, ___) => Image.asset(
                      'assets/bg_default.jpg',
                      fit: BoxFit.cover,
                      width: double.infinity,
                      height: double.infinity,
                    ),
                  )
                : Image.asset(
                    'assets/bg_default.jpg',
                    fit: BoxFit.cover,
                    width: double.infinity,
                    height: double.infinity,
                    errorBuilder: (_, __, ___) =>
                        const ColoredBox(color: Color(0xFF0B0B12)),
                  ),
          ),
          // 首次进入的测试链接页：必须压暗，否则进度条和文字看不清
          const Positioned.fill(
            child: ColoredBox(color: Color(0xB3000000)), // 70% 黑
          ),
        ],
      );
}
