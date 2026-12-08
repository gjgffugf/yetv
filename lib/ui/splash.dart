import 'dart:async';
import 'package:flutter/material.dart';
import '../core/api.dart';
import '../core/prefs.dart';
import '../state/app_state.dart';
import 'magic_loading.dart';

/// 启动加载页：【第三十一轮 · 方案 C】纯品牌法阵，不再连接服务器。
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
  static const _showFor = Duration(milliseconds: 1400);
  Timer? _timer;
  double _progress = 0.12;

  @override
  void initState() {
    super.initState();
    // 前台只跑品牌动画；网络配置由 _RootState._backgroundLoad() 在后台做。
    _timer = Timer(_showFor, () {
      if (mounted) widget.onDone();
    });
    // 让底部流光条在 1.4s 内平滑走满，不依赖任何网络耗时。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _progress = 1.0);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0B0B12),
      body: Stack(
        children: [
          const Positioned.fill(child: AppBackgroundMinimal()),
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
                      const Text(
                        'YETVPLUS正在加载中',
                        style: TextStyle(color: Colors.white60, fontSize: 12),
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
  const AppBackgroundMinimal({super.key});

  @override
  Widget build(BuildContext context) => Stack(
        children: [
          Positioned.fill(
            child: Image.asset(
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
