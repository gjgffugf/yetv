import 'package:flutter/material.dart';
import '../core/api.dart';
import '../core/prefs.dart';
import '../state/app_state.dart';
import 'glass/glass_widgets.dart';
import 'magic_loading.dart';

/// 启动加载页：依次完成「正在连接服务器」「加载注册配置」，
/// 24 小时内不再显示；失败显示真实原因（Connection Reset / 超时…）+ 重试 / 跳过。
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
  static const _steps = ['正在连接服务器', '加载注册配置'];
  int _step = 0;
  double _progress = 0.15;
  String _fail = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _describe(Object e) {
    final m = e.toString().toLowerCase();
    if (m.contains('connection reset') || m.contains('connectionreset')) {
      return '连接被重置（Connection Reset）：服务器主动断开了连接';
    }
    if (m.contains('timeout') || m.contains('timed out')) {
      return '连接超时：服务器在规定时间内没有响应';
    }
    if (m.contains('failed to connect') || m.contains('unknownhost') ||
        m.contains('unable to resolve') || m.contains('enamenotfound')) {
      return '无法连接：域名解析失败或服务器不可达';
    }
    if (m.contains('403')) return '访问被拒绝（403）：可能被网关策略拦截';
    if (m.contains('401')) return '未授权（401）：登录态可能已失效';
    if (m.contains('404')) return '接口不存在（404）：站点地址可能填错了';
    if (m.contains('ssl') || m.contains('certificate')) {
      return '证书错误：HTTPS 校验未通过';
    }
    return '连接失败：${e.runtimeType} — $e';
  }

  Future<void> _load() async {
    setState(() {
      _fail = '';
      _step = 0;
      _progress = 0.15;
    });
    try {
      final cfg = await widget.api.serverConfig();
      setState(() {
        _progress = 0.55;
        _step = 1;
      });
      await widget.prefs.setRegisterEnabled(cfg.enableRegister);
      await widget.prefs.setRegisterNeedInvite(cfg.requireInvite);
      await widget.state.setSite(cfg.siteName, widget.state.announcement);
      await widget.state.setRegister(cfg.enableRegister);
      try {
        final adm = await widget.api.adminConfig();
        if (adm.announcement.isNotEmpty) {
          await widget.state.setSite(cfg.siteName, adm.announcement);
        }
      } catch (_) {}
      await widget.prefs.setSplashLoadedAt(DateTime.now().millisecondsSinceEpoch);
      setState(() => _progress = 1.0);
      await Future.delayed(const Duration(milliseconds: 280));
      if (mounted) widget.onDone();
    } catch (e) {
      setState(() {
        _fail = _describe(e);
        _progress = 0.15;
      });
    }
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
                // 中间：符阵加载动效（MoonTVPlus LoadingStyle 复刻）
                // 两步「连接服务器 → 注册配置」对应卦位逐格点亮；
                // 失败切换坏死阵（深紫 + 余烬绿 + 停止动画）。
                MagicTalismanLoader(
                  size: 190,
                  accent: widget.state.brand,
                  dark: true,
                  dead: _fail.isNotEmpty,
                  activeStepIdx: _step,
                  stepCount: _steps.length,
                  icon: _fail.isNotEmpty
                      ? TalismanIcon.alert
                      : (_step == 0
                          ? TalismanIcon.spinner
                          : TalismanIcon.play),
                  // 失败态下方已有具体原因 + 重试按钮，不再显示「正在加载」
                  message: _fail.isEmpty ? kLoadingCaption : '',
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
                      if (_fail.isEmpty)
                        Text(
                          _steps[_step],
                          style: const TextStyle(color: Colors.white60, fontSize: 12),
                        )
                      else ...[
                        Text(
                          _fail,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Color(0xFFFF8A80), fontSize: 12),
                        ),
                        const SizedBox(height: 10),
                        GlassOutlinedButton(
                          onPressed: _load,
                          child: const Text('重试'),
                        ),
                        GlassTextButton(
                          onPressed: widget.onDone,
                          child: const Text('跳过', style: TextStyle(color: Colors.white60)),
                        ),
                      ],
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
