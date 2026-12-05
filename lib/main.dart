import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'core/api.dart';
import 'core/prefs.dart';
import 'core/download_service.dart';
import 'core/update.dart';
import 'core/ffmpeg_bridge.dart';
import 'state/app_state.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/dock.dart';
import 'ui/splash.dart';
import 'ui/login.dart';
import 'ui/home.dart';
import 'ui/search.dart';
import 'ui/downloads.dart';
import 'ui/mine.dart';
import 'ui/admin.dart';
import 'ui/floating_progress.dart';
import 'ui/glass/glass_widgets.dart';
import 'luna/liquid_glass_surface.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const YETVApp());
}

class YETVApp extends StatelessWidget {
  const YETVApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AppState(Prefs())),
        ChangeNotifierProvider(create: (_) => DownloadService()),
      ],
      child: const _Root(),
    );
  }
}

class _Root extends StatefulWidget {
  const _Root();

  @override
  State<_Root> createState() => _RootState();
}

class _RootState extends State<_Root> with WidgetsBindingObserver {
  final Prefs prefs = Prefs();
  late final Api api = Api(prefs);
  bool _ready = false;
  bool _showSplash = true;
  bool _loggedIn = false;
  Timer? _sessionTimer;
  static const _channel = MethodChannel('com.yetvplus.nativeapp/system');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    // 预编译 Luna 液态玻璃 GPU program（主页面出来前完成）
    await LiquidGlassShaderCache.preloadAll();
    final st = context.read<AppState>();
    final dl = context.read<DownloadService>();
    await st.init();
    await dl.restore();

    // 每次启动随机内置背景（用户选过相册图则不动）
    if (st.bgPath.isEmpty || st.bgPath.startsWith('assets/')) {
      final picked = await pickBuiltInBg();
      await st.setBg(picked, st.bgDim);
    }

    _loggedIn = (await prefs.cookie).isNotEmpty;
    _showSplash = !(await prefs.splashValid);

    // 刷新率
    try {
      await _channel.invokeMethod('setRefreshRate', {'hz': st.refreshRate == 0 ? 60 : st.refreshRate});
    } catch (_) {}

    // 进入 app 时检查「写公共 Download 目录」权限，未授予则弹系统设置页
    Future.microtask(() {
      FFmpegBridge.ensureDownloadPermission();
    });

    // 每次启动检查更新（失败静默）
    // ignore: use_build_context_synchronously
    Future.microtask(() {
      if (mounted) checkUpdate(context, prefs);
    });

    // 401 令牌过期 → 强制退出登录
    _sessionTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted || !api.sessionExpired) return;
      // 未登录时（如登录接口自身 401）不应触发退出流程
      if (!_loggedIn) {
        api.sessionExpired = false;
        return;
      }
      api.sessionExpired = false;
      await api.logout();
      if (!mounted) return;
      context.read<AppState>().clearSession();
      setState(() => _loggedIn = false);
    });

    if (mounted) setState(() => _ready = true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) {
      // 重进应用时重新校准角色（singleTop 不重跑 init，管理页曾因此不显示）
      final st = context.read<AppState>();
      api.adminConfig().then((adm) {
        if (adm.role.isNotEmpty && mounted) st.setRole(adm.role);
      }).catchError((_) {});
    }
  }

  @override
  void dispose() {
    _sessionTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    return GlassScope(
      brand: st.brand,
      dark: st.darkMode,
      child: MaterialApp(
      title: 'YETV PLUS',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(brand: st.brand, dark: st.darkMode),
      home: AnimatedSwitcher(
        duration: const Duration(milliseconds: 480),
        transitionBuilder: (w, a) => FadeTransition(
          opacity: a,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.95, end: 1.0).animate(
              CurvedAnimation(parent: a, curve: Curves.easeOutBack),
            ),
            child: w,
          ),
        ),
        child: !_ready
            ? const Scaffold(
                key: ValueKey('boot'),
                backgroundColor: Color(0xFF0B0B12),
                body: Center(child: CircularProgressIndicator()),
              )
            : _showSplash
                ? SplashPage(
                    key: const ValueKey('splash'),
                    state: st,
                    prefs: prefs,
                    api: api,
                    onDone: () => setState(() => _showSplash = false),
                  )
                : !_loggedIn
                    ? LoginPage(
                        key: const ValueKey('login'),
                        state: st,
                        prefs: prefs,
                        api: api,
                        onSuccess: () => setState(() => _loggedIn = true),
                      )
                    : MainShell(
                        key: const ValueKey('main'),
                        api: api,
                        prefs: prefs,
                        onLogout: () => setState(() => _loggedIn = false),
                      ),
      ),
      ),
    );
  }
}

/// 主壳：液态玻璃 Dock + 弹性页面过渡；IndexedStack 保留各页状态（搜索结果不丢）。
class MainShell extends StatefulWidget {
  final Api api;
  final Prefs prefs;
  final VoidCallback onLogout;
  const MainShell({
    super.key,
    required this.api,
    required this.prefs,
    required this.onLogout,
  });

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  String _current = 'home';
  late final List<Widget> _pages;

  @override
  void initState() {
    super.initState();
    _pages = [
      HomePage(api: widget.api, prefs: widget.prefs),
      SearchPage(api: widget.api, prefs: widget.prefs),
      DownloadsPage(api: widget.api, prefs: widget.prefs),
      AdminPage(api: widget.api, prefs: widget.prefs),
      MinePage(
        api: widget.api,
        prefs: widget.prefs,
        onLogout: widget.onLogout,
      ),
    ];
    // 刷新率设置改变时应用到窗口
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.read<AppState>().addListener(_applyRefresh);
      }
    });
  }

  void _applyRefresh() async {
    final hz = context.read<AppState>().refreshRate;
    try {
      await const MethodChannel('com.yetvplus.nativeapp/system')
          .invokeMethod('setRefreshRate', {'hz': hz == 0 ? 60 : hz});
    } catch (_) {}
  }

  @override
  void dispose() {
    context.read<AppState>().removeListener(_applyRefresh);
    _scrollStopTimer?.cancel();
    if (_fastEntered) LiquidGlassFastMotion.exit();
    _scrolling.dispose();
    super.dispose();
  }

  /// 滚动状态：交给 Luna 的 LiquidGlassFastMotion（滚动时降到 1-tap 采样，
  /// 停下自动恢复完整霜化），不做任何自写的降级/错位补偿。
  final ValueNotifier<bool> _scrolling = ValueNotifier<bool>(false);
  Timer? _scrollStopTimer;
  bool _fastEntered = false;

  int _indexOf(String route) =>
      kAllTabs.indexWhere((t) => t.route == route).clamp(0, kAllTabs.length - 1);

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    final tabs = visibleTabs(st);
    // 普通用户若停在管理页，自动退回首页
    if (!tabs.any((t) => t.route == _current)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _current = 'home');
      });
    }

    return GlassThemeHost(
      dark: st.darkMode,
      child: GlassScrollScope(
        repaint: _scrolling,
        child: NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n is ScrollStartNotification || n is ScrollUpdateNotification) {
          _scrollStopTimer?.cancel();
          if (!_scrolling.value) {
            _scrolling.value = true;
            if (!_fastEntered) {
              LiquidGlassFastMotion.enter();
              _fastEntered = true;
            }
          }
        } else if (n is ScrollEndNotification) {
          _scrollStopTimer?.cancel();
          _scrollStopTimer = Timer(const Duration(milliseconds: 180), () {
            _scrolling.value = false;
            if (_fastEntered) {
              LiquidGlassFastMotion.exit();
              _fastEntered = false;
            }
          });
        }
        return false; // 不拦截，列表照常滚动
      },
      child: Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          Positioned.fill(child: AppBackground(state: st)),
          SafeArea(
            bottom: false,
            child: SizedBox.expand(
              child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 340),
              transitionBuilder: (w, a) => FadeTransition(
                opacity: a,
                child: ScaleTransition(
                  scale: Tween<double>(begin: 0.97, end: 1.0).animate(
                    CurvedAnimation(parent: a, curve: Curves.easeOutBack),
                  ),
                  child: w,
                ),
              ),
              child: IndexedStack(
                key: ValueKey(_current),
                index: _indexOf(_current),
                children: _pages,
              ),
            ),
            ),
          ),
          // 全局下载圆环：跨页面常驻，全屏播放时自动隐藏
          const FloatingProgress(),
        ],
      ),
      bottomNavigationBar: GlassDock(
        tabs: tabs,
        current: _current,
        brand: st.brand,
        onSelect: (r) => setState(() => _current = r),
      ),
        ),
      ),
    ),
  );
  }
}
