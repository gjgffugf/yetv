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
import 'state/home_tabs_store.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/dock.dart';
import 'ui/splash.dart';
import 'ui/login.dart';
import 'ui/home.dart';
import 'ui/search.dart';
import 'ui/downloads.dart';
import 'ui/mine.dart';
import 'ui/direct_play.dart';
import 'ui/floating_progress.dart';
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
  /// 【第三十七轮】App 连续运行超过 24h 时也不会撞上 token 过期：
  /// 每 6 小时主动换一次 cookie（远小于服务端 24h TTL）。
  Timer? _sessionTimer;
  static const _channel = MethodChannel('com.yetvplus.nativeapp/system');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    // 【第三十七轮】不再挂「会话过期就切登录页」的回调。
    // 登录态只由用户主动退出决定；token 过期由请求级静默重登 +
    // 6h 定时续期处理，绝不把用户踢回登录页（24h 后反复重新登录的根因）。
    api.onSessionExpired = null;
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
    // 【第三十一轮 · 方案 C】每次冷启动都展示纯法阵开屏；
    // 不再依赖 24h 缓存、也不在开屏里发任何网络请求。
    _showSplash = true;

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

    // 【第三十一轮】开屏在前台显示法阵时，后台静默加载站点配置 /
    // 公告 / 角色。失败全部静默，用上次缓存兜底，绝不阻塞进入首页。
    Future.microtask(() => _backgroundLoad(st));

    // 【第三十七轮】周期续期：覆盖「不重启、不切后台、连续用超过 24h」。
    // 旧版只有冷启动和回前台才续，长时间亮屏使用到点必过期。
    _sessionTimer = Timer.periodic(const Duration(hours: 6), (_) {
      api.refreshSession().catchError((_) => false);
    });

    // 旧版这里有个每秒轮询：任何接口 401 都会 api.logout() 清空 cookie。
    // 开屏里的 /api/admin/config 对普通用户必然 401，于是每 24 小时
    // 开屏一次就被踢一次登录。已整体移除；401 不再影响登录态。
    if (mounted) setState(() => _ready = true);
  }

  /// 后台静默加载（方案 C）：不阻塞 UI，结果增量刷新。
  /// 公告内容 hash 变化时才通过 AppState 通知 MainShell 弹一次。
  Future<void> _backgroundLoad(AppState st) async {
    // 【第三十六轮】服务端 access token 约 24 小时过期：每次冷启动在
    // 法阵开屏期间用「记住密码」的凭据静默换一张新 cookie，TTL 重新
    // 计时。这样 24h 后第一次搜索不会再撞到
    //   HTTP 200 + 纯文本 "Access token expired"
    // 旧版 get() 对它 jsonDecode → FormatException → 界面显示
    // "搜索失败：FormatException: Unexpected character (at character 1)"。
    // 失败完全静默：请求级还有一层自动重登 + 重发兜底。
    try {
      await api.refreshSession();
    } catch (_) {}
    String serverAnn = '';
    try {
      final cfg = await api.serverConfig();
      serverAnn = cfg.announcement.trim();
      await prefs.setRegisterEnabled(cfg.enableRegister);
      await prefs.setRegisterNeedInvite(cfg.requireInvite);
      if (mounted) {
        await st.setSite(cfg.siteName, st.announcement);
        await st.setRegister(cfg.enableRegister);
      }
    } catch (_) {}
    try {
      final adm = await api.adminConfig();
      if (adm.role.isNotEmpty && mounted) await st.setRole(adm.role);
      // 【第三十五轮】两个来源合并，且不再用「持久化 hash 相等就不弹」。
      // 旧版一旦某次启动写了 hash 但弹窗因时序没出现，之后内容不变就
      // 永远不弹 —— 这正是「公告弹窗不显示」的主因。改成每次冷启动
      // 只要公告非空就排队弹一次；hash 只在弹窗真正展示后才写。
      final ann = adm.announcement.trim().isNotEmpty
          ? adm.announcement.trim()
          : serverAnn;
      if (ann.isNotEmpty) {
        if (mounted) await st.setSite(st.siteName, ann);
        if (mounted) st.showAnnouncement(ann);
      }
    } catch (_) {
      // admin/config 整个挂掉时，server-config 拿到的公告也要能弹
      if (serverAnn.isNotEmpty && mounted) {
        await st.setSite(st.siteName, serverAnn);
        st.showAnnouncement(serverAnn);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) {
      // 重进应用时重新校准角色（singleTop 不重跑 init，管理页曾因此不显示）
      final st = context.read<AppState>();
      // 【第三十六轮】回前台顺手续期，覆盖「App 连续运行超过 24h」。
      api.refreshSession().catchError((_) => false);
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
      // 【第三十一轮】下载圆环提到 Navigator 之上：详情 / 播放页也是
      // push 出来的新路由，挂在 MainShell 的 body 里会被新页面盖住。
      // FloatingProgress 内部仍按 fullscreenActive 在横屏播放时隐藏。
      builder: (BuildContext context, Widget? child) => Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (child != null) child,
          const FloatingProgress(),
        ],
      ),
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
  /// 【第三十五轮】一次冷启动只弹一次公告；后台加载可能早于 MainShell
  /// 创建（法阵开屏 1.4s），pendingAnnouncement 会一直留到本页挂载。
  bool _announcementDialogShown = false;

  @override
  void initState() {
    super.initState();
    _pages = [
      HomePage(api: widget.api, prefs: widget.prefs),
      SearchPage(api: widget.api, prefs: widget.prefs),
      DownloadsPage(api: widget.api, prefs: widget.prefs),
      DirectPlayPage(api: widget.api, prefs: widget.prefs),
      MinePage(
        api: widget.api,
        prefs: widget.prefs,
        onLogout: () {
          HomeTabsStore.clear();
          widget.onLogout();
        },
      ),
    ];
    // 刷新率设置改变时应用到窗口
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.read<AppState>().addListener(_applyRefresh);
        context.read<AppState>().addListener(_onAnnouncement);
        _onAnnouncement(); // 后台加载可能早于本页创建就已完成
      }
    });
  }

  /// 后台读到公告 → 本次冷启动弹一次。clear/hash 都放到弹窗真正
  /// 展示之后，避免在 listener 回调里 notifyListeners 触发重入，
  /// 也避免「写了 hash 但没弹成」导致以后再也不弹。
  void _onAnnouncement() {
    if (!mounted || _announcementDialogShown) return;
    final st = context.read<AppState>();
    final ann = st.pendingAnnouncement;
    if (ann.isEmpty) return;
    _announcementDialogShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      st.clearAnnouncement();
      await widget.prefs.setAnnouncementHash(ann.hashCode.toString());
      if (!mounted) return;
      showDialog<void>(
        context: context,
        builder: (_) => _AnnouncementDialog(text: ann),
      );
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
    context.read<AppState>().removeListener(_onAnnouncement);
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
          // 内容铺满整屏、一直延伸到手机底部：Dock 悬浮在海报之上，
          // 不再用 Padding 把列表 viewport 截在 Dock 上沿。各页面自己在
          // 列表尾部加 dockBottomInset(context) 作为滚动余量，滚到底时
          // 最后一行仍能完整露出。
          SafeArea(
            bottom: false,
            // 旧版整页 AnimatedSwitcher 的 FadeTransition/ScaleTransition 会
            // push OpacityLayer + TransformLayer，把玻璃卡片与 AppBackground
            // 隔开。直接用 IndexedStack，渲染树里只有 Luna 自己的层。
            // 【第二十八轮】不要给 IndexedStack 加随 _current 变化的 key：
            // key 一变 Flutter 就销毁整棵子树，所有子页 State 重建，
            // 首页已加载的第 2 页会被清空重新拉。index 本身就能切页。
            child: IndexedStack(
              index: _indexOf(_current),
              children: _pages,
            ),
          ),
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


/// 公告弹窗（【第三十一轮】）：内容直接取服务端
/// `/api/admin/config` 的 `Config.Announcement`，与网页端同源。
class _AnnouncementDialog extends StatelessWidget {
  final String text;
  const _AnnouncementDialog({required this.text});

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    return Dialog(
      backgroundColor: Colors.transparent,
      child: GlassCard(
        radius: 20,
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.campaign_outlined, color: st.brand, size: 20),
                const SizedBox(width: 8),
                Text('站点公告',
                    style: TextStyle(
                        color: AppColors(st.darkMode).textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 340),
              child: SingleChildScrollView(
                child: Text(text,
                    style: TextStyle(
                        color: AppColors(st.darkMode).textPrimary,
                        fontSize: 13,
                        height: 1.5)),
              ),
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerRight,
              child: GlassOutlinedButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('知道了'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
