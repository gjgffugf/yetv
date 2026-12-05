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
import 'ui/glass/gradient_frost.dart';
import 'ui/glass/glass_widgets.dart';
import 'luna/liquid_glass_surface.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const YETVApp());
}

/// 全局滚动行为：到边界即停，不产生 overscroll glow / stretch。
///
/// 旧版在 Android 上滑到顶/底会拉伸列表并把内容推离屏幕，露出一帧
/// Scaffold 下方的深色 canvas；同时 backdrop 采样区被移出屏幕，玻璃
/// 短暂输出黑块 —— 两者叠加就是「滑到底变回原来的黑色主题一小段时间」。
/// 这里只用官方 API：统一 Clamping（禁止拉伸）+ 去掉边界发光指示器。
///
/// 注意签名：Flutter 3.50.x 把 `ScrollBehavior.buildOverscrollIndicator`
/// 的第三个参数由 `AxisDirection` 改成了 `ScrollableDetails`。写成旧签名
/// 会触发 `invalid_override`（analyzer error），CI 直接失败。
class _NoOverscrollBehavior extends ScrollBehavior {
  const _NoOverscrollBehavior();

  @override
  Widget buildOverscrollIndicator(
          BuildContext context, Widget child, ScrollableDetails details) =>
      child;

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const ClampingScrollPhysics();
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
    // 预编译 Luna 折射 shader：本轮恢复 shader filter（不是磨砂），
    // 适配层从 LiquidGlassShaderCache.cached 取 program。加载失败时
    // LunaRefraction 自动降级为透明极轻模糊，不会白屏/黑块。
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
      // 到边界完全停住：禁止 overscroll 拉伸 / Android glow。
      // 之前滑到顶/底时列表被拉出屏幕，露出一帧底层深色 canvas，
      // 观感上就是「界面短暂变回黑色主题」。
      scrollBehavior: const _NoOverscrollBehavior(),
      // 旧版启动/登录切换的 AnimatedSwitcher 会把整个 app 放进
      // OpacityLayer + TransformLayer，玻璃从此采不到壁纸。直接条件渲染。
      home: !_ready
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
    super.dispose();
  }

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

    // 滚动时 Luna 的 RenderLiquidGlassBackdrop 会自己监听
    // Scrollable.position 逐帧重算物理坐标；不再有自写的降级/叠加层，
    // 也不调用 LiquidGlassFastMotion（它会在滚动期间把 frost 强制归零，
    // 玻璃就退化成纯色块，正是截图里滑到顶部闪出的旧样式）。
    return GlassThemeHost(
      dark: st.darkMode,
      child: Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          Positioned.fill(child: AppBackground(state: st)),
          SafeArea(
            bottom: false,
            // Dock 现在叠在 body 上（不再用 bottomNavigationBar），
            // 这里给内容留出它的高度，避免最后一行被盖住。
            child: Padding(
              padding: EdgeInsets.only(
                  bottom: 76 + MediaQuery.paddingOf(context).bottom),
              // 旧版整页 AnimatedSwitcher 的 FadeTransition/ScaleTransition 会
              // push OpacityLayer + TransformLayer，把玻璃卡片与 AppBackground
              // 隔开。直接用 IndexedStack，渲染树里只有 Luna 自己的层。
              child: IndexedStack(
                key: ValueKey(_current),
                index: _indexOf(_current),
                children: _pages,
              ),
            ),
          ),
          // Dock 背后的过渡渐变模糊：由上而下越糊，让影视网格平滑淡出，
          // 不再被 Dock 上沿一条硬直线切断。它位于 body 内容之上、Dock 之下，
          // 所以采到的是壁纸 + 海报，而不是 Dock 里部。
          Positioned(
            bottom: 64 + 12 + MediaQuery.paddingOf(context).bottom,
            left: 0,
            right: 0,
            height: 96,
            child: DockTransitionFrost(dark: st.darkMode),
          ),
          // 全局下载圆环：跨页面常驻，全屏播放时自动隐藏
          const FloatingProgress(),
          // Dock 直接叠在 body 上：AppBackground 与影视网格都在它背后，
          // 渐变模糊能采到壁纸，而不是露出一截黑色 bottomNavigationBar。
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: GlassDock(
              tabs: tabs,
              current: _current,
              brand: st.brand,
              onSelect: (r) => setState(() => _current = r),
            ),
          ),
        ],
      ),
      ),
    );
  }
}
