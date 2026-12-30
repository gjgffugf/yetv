import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'core/api.dart';
import 'core/prefs.dart';
import 'core/download_service.dart';
import 'core/update.dart';
import 'core/remote_config.dart';
import 'core/ffmpeg_bridge.dart';
import 'core/turso_cloud.dart';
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
// ignore: unused_import
import 'ui/tip_toast.dart';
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
  /// 【第三十八轮】开屏 bootstrap 可能早于 MaterialApp 的 Navigator 挂载，
  /// 更新弹窗不能直接拿 Root 的 context（不含 Navigator）。用 key 等到
  /// 加载页结束、Navigator 就绪后再弹，避免崩溃。
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  UpdateInfo? _pendingUpdate;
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
    // 【第七十九轮】历史已完成的 mp4 直链成片补发到公共 Download 目录。
    unawaited(dl.publishExisting());
    // 【第八十六轮】Turso 云端同步：只搬偏好/搜索历史/头像，失败静默不阻塞启动。
    unawaited(TursoCloud.autoSync(prefs).then((_) => st.refreshProfile()));
    // 【第四十轮】旧 videoKey（退化成采集源名）会把别的片的已看集串过来。
    // 先做一次性迁移，且必须 await：详情页一进来就会读进度。
    await prefs.migrateLegacyProgress();

    // 【第三十八轮】不再每次启动随机换内置背景：背景由更新仓库 json
    // 里的远程直链下载后永久保存（见 _bootstrapConfig）。
    // 用户从相册选过图就不动；已有远程图则沿用。
    final String savedRemoteBg = await prefs.remoteBgPath;
    if (savedRemoteBg.isNotEmpty &&
        (st.bgPath.isEmpty || st.bgPath.startsWith('assets/'))) {
      await st.setBg(savedRemoteBg, st.bgDim);
    }

    _loggedIn = (await prefs.cookie).isNotEmpty;
    // 【第三十八轮】加载页每 24 小时只显示一次。首次进入（时间戳为 0）
    // 必然显示，并在显示期间拉取配置 / 公告 / 背景图 / 检查更新。
    _showSplash = await prefs.shouldShowSplash();
    if (_showSplash) {
      await prefs.setLastSplashShownAt(
          DateTime.now().millisecondsSinceEpoch);
    }

    // 刷新率
    try {
      await _channel.invokeMethod('setRefreshRate', {'hz': st.refreshRate == 0 ? 60 : st.refreshRate});
    } catch (_) {}

    // 进入 app 时检查「写公共 Download 目录」权限，未授予则弹系统设置页
    Future.microtask(() {
      FFmpegBridge.ensureDownloadPermission();
    });
    // 【第八十九轮】后台硬保护活：常驻前台服务 + 忽略电池优化。
    try {
      await _channel.invokeMethod('enableHardKeepAlive');
    } catch (_) {}

    // 【第三十八轮】加载页显示期间就并行启动：公告预取 + 云端配置
    // （检查更新 / 下载背景图）。这两件事不再等 MainShell 挂载，
    // 法阵 1.4s 内抵达 → 进首页第一帧就能弹公告，无延迟。
    Future.microtask(() => _bootstrap(st));

    // 【第三十一轮】开屏在前台显示法阵时，后台静默加载站点配置 /
    // 角色。失败全部静默，用上次缓存兜底，绝不阻塞进入首页。
    Future.microtask(() => _backgroundLoad(st));

    // 【第三十七/三十八轮】周期续期改为 7 天：账号 token 不再
    // 每 24 小时被主动重置；请求级静默重登仍随时兜底服务端过期。：覆盖「不重启、不切后台、连续用超过 24h」。
    // 旧版只有冷启动和回前台才续，长时间亮屏使用到点必过期。
    _sessionTimer = Timer.periodic(const Duration(days: 7), (_) {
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
    final Map<String, String> names = <String, String>{};
    try {
      final cfg = await api.serverConfig();
      serverAnn = cfg.announcement.trim();
      await prefs.setRegisterEnabled(cfg.enableRegister);
      // 【第五十三轮】先用缓存，详情页第一帧就是中文源名
      final cachedNames = await prefs.sourceNamesCache;
      if (cachedNames.isNotEmpty && mounted) st.setSourceNames(cachedNames);
      await prefs.setRegisterNeedInvite(cfg.requireInvite);
      if (mounted) {
        await st.setSite(cfg.siteName, st.announcement);
        await st.setRegister(cfg.enableRegister);
      }
    } catch (_) {}
    try {
      final adm = await api.adminConfig();
      if (adm.role.isNotEmpty && mounted) await st.setRole(adm.role);
      for (final s in adm.sources) {
        if (s.key.isNotEmpty && s.name.isNotEmpty) names[s.key] = s.name;
      }
    } catch (_) {}
    // 公开的源配置接口（普通用户也可用），优先级最高
    try {
      final remote = await api.sourceNames();
      names.addAll(remote);
    } catch (_) {}
    if (names.isNotEmpty) {
      await prefs.setSourceNamesCache(names);
      if (mounted) st.setSourceNames(names);
    }
    // 【第三十八轮】公告完全交给 _bootstrap（加载页期间预取 + 72h
    // 静默判断），这里不再重复拉取、不再重复排队弹窗。
    // 72h 静默期内连公告落盘都不做（角色/注册配置仍照常加载）。
    if (serverAnn.isNotEmpty && mounted &&
        !(await prefs.announcementMuted)) {
      await st.setSite(st.siteName, serverAnn);
    }
  }

  /// 【第三十八轮】开屏 bootstrap：一次并行做完
  ///   1. 拉更新仓库 json → 检查更新 + 下载/覆盖远程背景图
  ///   2. 预取公告（勾选「72 小时不再提示」后静默期内完全不发请求）
  /// 结果先落到 AppState.pendingAnnouncement，MainShell 一挂载就弹，
  /// 不再出现「进首页过一会儿公告才冒出来」的延迟。
  Future<void> _bootstrap(AppState st) async {
    // --- 公告：静默期内不拉取任何公告数据 ---
    final bool muted = await prefs.announcementMuted;
    if (!muted) {
      // 先用上次缓存立刻排队（哪怕网络慢也能第一时间弹）
      final cached = await prefs.announcementCache;
      if (cached.isNotEmpty && mounted) st.showAnnouncement(cached);
      try {
        final ann = await api.fetchAnnouncement();
        if (ann.isNotEmpty) {
          final cached = await prefs.announcementCache;
          await prefs.setAnnouncementCache(ann);
          // 缓存已先排队时，内容相同就不再重复 show
          if (ann != cached && mounted) st.showAnnouncement(ann);
        }
      } catch (_) {}
    }

    // --- 云端配置：检查更新 + 背景图 ---
    try {
      final cfg = await fetchRemoteConfig();
      if (cfg == null) return;
      if (cfg.announcement.isNotEmpty && !muted) {
        await prefs.setAnnouncementCache(cfg.announcement);
        if (mounted) st.showAnnouncement(cfg.announcement);
      }
      await syncRemoteBackground(cfg, prefs, st);
      // 检查更新（复用同一份 json，不再二次请求）：不在这里直接弹，
      // 交给 _flushPendingUpdate 等 Navigator 就绪后再弹。
      final info = cfg.toUpdateInfo();
      if (info.versionCode > kCurrentVersionCode) {
        _pendingUpdate = info;
      }
    } catch (_) {}
  }

  void _flushPendingUpdate() {
    final UpdateInfo? info = _pendingUpdate;
    if (info == null || !mounted) return;
    if (_showSplash || !_ready) return; // 等加载页结束
    final BuildContext? ctx = _navKey.currentContext;
    if (ctx == null) return; // 等下一次 build
    _pendingUpdate = null;
    checkUpdate(ctx, prefs, preloaded: info);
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
        final m = <String, String>{};
        for (final s in adm.sources) {
          if (s.key.isNotEmpty && s.name.isNotEmpty) m[s.key] = s.name;
        }
        if (m.isNotEmpty && mounted) st.setSourceNames(m);
      }).catchError((_) {});
      api.sourceNames().then((m) {
        if (m.isNotEmpty && mounted) st.setSourceNames(m);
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
    // 每次 build 后尝试消费挂起的更新弹窗；_showSplash 变 false 的那次
    // build 会真正满足条件，此时 Navigator 也已就绪。
    WidgetsBinding.instance.addPostFrameCallback((_) => _flushPendingUpdate());
    return GlassScope(
      brand: st.brand,
      dark: st.darkMode,
      child: MaterialApp(
      navigatorKey: _navKey,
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

class _MainShellState extends State<MainShell>
    with SingleTickerProviderStateMixin {
  String _current = 'home';
  /// 【第四十三轮】切换底部栏目时的过渡动画。
  /// 刻意用「自绘扫光层」而不是 AnimatedSwitcher / FadeTransition /
  /// ScaleTransition：那些会 push OpacityLayer + TransformLayer，把玻璃卡片
  /// 与 AppBackground 隔开，Luna 的 BackdropFilter 采不到背景，整屏会退回
  /// 纯色块（第十二 / 十七轮的教训）。CustomPaint 只在自己 canvas 上画，
  /// 渲染树里不会多出任何 layer。
  late final AnimationController _switchAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  /// 【第四十四轮】待切换的栏目：先播过渡动画，等遮罩到峰值再换页，
  /// 让 IndexedStack 的硬切被遮住（旧版同步 setState 换页，硬切先发生、
  /// 扫光只是事后装饰，看起来仍是直接跳变）。
  String? _pendingRoute;
  /// 【第九十二轮】整段过渡里形变起止栏目固定，不随换页 setState 改变。
  /// 旧版 to 直接读 _pendingRoute ?? _current，190ms 换页后 _pendingRoute
  /// 被清空、_current 变成新页，后半段骨架突然塌成单一页 → 布局对不上。
  String _morphFrom = 'home';
  String _morphTo = 'home';
  Timer? _switchTimer;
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
        // 【第三十八轮】下载并转译完成 → 应用在前台时弹一条完成消息
        context.read<DownloadService>().completionNotice
            .addListener(_onDownloadCompleted);
        _onAnnouncement(); // 后台加载可能早于本页创建就已完成
      }
    });
  }

  void _onDownloadCompleted() {
    if (!mounted) return;
    final String raw = context.read<DownloadService>().completionNotice.value;
    if (raw.isEmpty) return;
    final parts = raw.split('|');
    if (parts.length < 2) return;
    final String name = parts[1];
    final String ad = parts.length > 2 ? parts[2] : '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          backgroundColor: const Color(0xFFF7F8FA),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18)),
          title: Row(
            children: const [
              Icon(Icons.check_circle_outline,
                  color: Color(0xFF1E9E62), size: 22),
              SizedBox(width: 8),
              Text('下载完成',
                  style: TextStyle(color: Color(0xFF1B1D24), fontSize: 16)),
            ],
          ),
          content: Text('$name 已下载并转译完成$ad，可在下载页离线播放。',
              style: const TextStyle(
                  color: Color(0xFF1B1D24), fontSize: 13, height: 1.5)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('知道了',
                  style: TextStyle(color: Color(0xFF2F6BFF))),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                setState(() => _current = 'download');
              },
              child: const Text('查看下载',
                  style: TextStyle(color: Color(0xFF2F6BFF))),
            ),
          ],
        ),
      );
    });
  }

  /// 后台读到公告 → 本次冷启动弹一次。clear/hash 都放到弹窗真正
  /// 展示之后，避免在 listener 回调里 notifyListeners 触发重入，
  /// 也避免「写了 hash 但没弹成」导致以后再也不弹。
  void _onAnnouncement() {
    if (!mounted) return;
    final st = context.read<AppState>();
    if (_announcementDialogShown) {
      // 【第三十八轮】缓存先弹、网络后到时不要再留着 pending，
      // 否则 AppState 里一直挂着一份不会被消费的公告。
      if (st.pendingAnnouncement.isNotEmpty) st.clearAnnouncement();
      return;
    }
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
        builder: (_) => _AnnouncementDialog(text: ann, prefs: widget.prefs),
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
    context.read<DownloadService>().completionNotice
        .removeListener(_onDownloadCompleted);
    _switchTimer?.cancel();
    _switchAnim.dispose();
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
          // 【第四十四轮】栏目切换过渡只作用于「上方页面区域」，
          // 不覆盖 Dock（Dock 的水滴 spring 动画独立进行），也不包住
          // IndexedStack：纯 CustomPaint 自绘，渲染树里不新增 layer，
          // 否则 Luna 的 BackdropFilter 采不到壁纸、整屏退回纯色块。
          // 遮罩先升后降，峰值恰好是 _switchTimer 换页的时刻，硬切被盖住。
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            bottom: 76.0 + MediaQuery.paddingOf(context).bottom,
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _switchAnim,
                builder: (_, __) => CustomPaint(
                  painter: _PageSwitchPainter(
                    _switchAnim.value,
                    from: _morphFrom,
                    to: _morphTo,
                    brand: st.brand,
                    dark: st.darkMode,
                  ),
                ),
              ),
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
              onSelect: (r) {
                if (r == _current) return;
                // 先启动「上方页面区域」的淡出→淡入过渡，约 190ms 后
                // （遮罩峰值、420ms 动画的 45%）才真正换 IndexedStack。
                // Dock 自己的水滴 spring 吸附照常，不受影响。
                _switchTimer?.cancel();
                _pendingRoute = r;
                _morphFrom = _current;
                _morphTo = r;
                _switchAnim.forward(from: 0);
                _switchTimer = Timer(const Duration(milliseconds: 190), () {
                  if (!mounted) return;
                  final String? p = _pendingRoute;
                  if (p == null) return;
                  _pendingRoute = null;
                  setState(() => _current = p);
                });
              },
            ),
          ),
        ],
      ),
      ),
    );
  }
}


/// 【第八十九轮】栏目切换：从「前一个页面的布局抽象」形变成
/// 「下一个页面的布局抽象」，不再是白光从上往下扫过。
///
/// 每个栏目用一组归一化圆角矩形描述它的版面骨架（轮换图 / 网格 / 列表 /
/// 单块 / 资料卡）；过渡时逐个 lerp 位置与尺寸，峰值时刻（190ms 换页）
/// 两组骨架重叠度最高，形成「旧版骨架长成新版骨架」的观感。
/// 依旧是纯 CustomPaint 自绘：不包 Opacity/Transform layer，
/// Luna 的 BackdropFilter 仍能采到壁纸，玻璃不会退回纯色块。
class _PageSwitchPainter extends CustomPainter {
  final double t;
  final String from;
  final String to;
  final Color brand;
  final bool dark;
  const _PageSwitchPainter(this.t,
      {required this.from, required this.to,
       required this.brand, required this.dark});

  /// 归一化 [left, top, width, height]，按栏目给出「抽象布局骨架」。
  /// 【第九十二轮】每个栏目固定 8 块，比例按真机截图量过：
  ///  * 下载页 = 顶部警示条 + 空态大卡 + 第二张空白卡 + 下方留白细条；
  ///  * 直链播放页 = 顶部标题条 + 表单大卡 + 并排两按钮 + 两行说明；
  ///  * 首页 = 轮换大图 + 筛选行 + 3×2 海报网格；
  ///  * 搜索页 / 我的页同样按各自真实版面描述。
  /// 块数一致、逐块 lerp，过渡终点才和下一页的真实布局对得上。
  static List<List<double>> _layout(String route) {
    // 底部「留白细条」：统一用来占位，不画成大块，避免凭空多出卡片。
    const List<double> thin = <double>[0.06, 0.94, 0.88, 0.008];
    switch (route) {
      case 'download':
        return <List<double>>[
          [0.04, 0.02, 0.92, 0.045], // 「下载的视频可能有广告」警示条
          [0.05, 0.085, 0.90, 0.30], // 还没有下载任务 · 空态大卡
          [0.05, 0.42, 0.90, 0.26], // 第二张空白卡
          [0.06, 0.73, 0.88, 0.008],
          [0.06, 0.78, 0.88, 0.008],
          [0.06, 0.83, 0.88, 0.008],
          [0.06, 0.88, 0.88, 0.008],
          thin,
        ];
      case 'direct':
        return <List<double>>[
          [0.04, 0.02, 0.92, 0.045], // 「直链播放」标题条
          [0.04, 0.08, 0.92, 0.25], // 视频地址 + 视频名称表单卡
          [0.04, 0.345, 0.44, 0.055], // 选择本地视频
          [0.52, 0.345, 0.44, 0.055], // 立即播放
          [0.06, 0.42, 0.86, 0.018], // 不经过站点后端…
          [0.06, 0.45, 0.86, 0.018], // 在线 m3u8 会自动去除广告…
          [0.06, 0.88, 0.88, 0.008],
          thin,
        ];
      case 'search':
        return <List<double>>[
          [0.04, 0.02, 0.92, 0.065], // 搜索框
          [0.04, 0.10, 0.92, 0.05], // 搜索历史自适应 Wrap
          [0.04, 0.18, 0.28, 0.20],
          [0.36, 0.18, 0.60, 0.20],
          [0.04, 0.41, 0.28, 0.20],
          [0.36, 0.41, 0.60, 0.20],
          [0.04, 0.64, 0.28, 0.20],
          [0.36, 0.64, 0.60, 0.20],
        ];
      case 'mine':
        return <List<double>>[
          [0.05, 0.03, 0.90, 0.14], // 顶部资料卡（头像 + 名字）
          [0.05, 0.21, 0.90, 0.22], // 第一张功能卡
          [0.05, 0.47, 0.90, 0.10],
          [0.05, 0.61, 0.90, 0.10],
          [0.05, 0.75, 0.90, 0.10],
          [0.06, 0.88, 0.88, 0.008],
          [0.06, 0.91, 0.88, 0.008],
          thin,
        ];
      case 'home':
      default:
        return <List<double>>[
          [0.04, 0.02, 0.92, 0.30], // 轮换大图
          [0.04, 0.335, 0.92, 0.035], // 「热门推荐 / 筛选」行
          [0.04, 0.385, 0.28, 0.22],
          [0.36, 0.385, 0.28, 0.22],
          [0.68, 0.385, 0.28, 0.22],
          [0.04, 0.625, 0.28, 0.22],
          [0.36, 0.625, 0.28, 0.22],
          [0.68, 0.625, 0.28, 0.22],
        ];
    }
  }

  static double _lerp(double a, double b, double v) => a + (b - a) * v;

  @override
  void paint(Canvas canvas, Size size) {
    if (t >= 1 || size.isEmpty) return;
    // 钟形包络：0→1（t=0.45，恰是 190ms 换页时刻）→0
    const double peak = 0.45;
    final double bell = t < peak
        ? Curves.easeOut.transform(t / peak)
        : 1 - Curves.easeIn.transform(((t - peak) / (1 - peak)).clamp(0.0, 1.0));
    if (bell <= 0.001) return;

    final a = _layout(from);
    final b = _layout(to);
    final int n = a.length > b.length ? a.length : b.length;
    // 形变进度：换页前（t<peak）骨架从旧版往中间态收，换页后长成新版。
    final double morph = Curves.easeInOut.transform(t);
    final Paint fill = Paint()
      ..color = brand.withOpacity((dark ? 0.24 : 0.18) * bell)
      ..style = PaintingStyle.fill;
    final Paint edge = Paint()
      ..color = brand.withOpacity(0.55 * bell)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    for (int i = 0; i < n; i++) {
      // 缺块的骨架塌缩到屏幕中心一个点，视觉上像被吸收/长出来。
      final List<double> x = i < a.length
          ? a[i]
          : <double>[0.48, 0.48, 0.04, 0.04];
      final List<double> y = i < b.length
          ? b[i]
          : <double>[0.48, 0.48, 0.04, 0.04];
      final double l = _lerp(x[0], y[0], morph) * size.width;
      final double tp = _lerp(x[1], y[1], morph) * size.height;
      final double w = _lerp(x[2], y[2], morph) * size.width;
      final double h = _lerp(x[3], y[3], morph) * size.height;
      if (w <= 0.5 || h <= 0.5) continue;
      final RRect rr = RRect.fromRectAndRadius(
          Rect.fromLTWH(l, tp, w, h), const Radius.circular(14));
      canvas.drawRRect(rr, fill);
      canvas.drawRRect(rr, edge);
    }
  }

  @override
  bool shouldRepaint(covariant _PageSwitchPainter old) =>
      old.t != t || old.from != from || old.to != to ||
      old.brand != brand || old.dark != dark;
}

/// 公告弹窗（【第三十八轮】）：
/// * 固定浅白背景 + 深色文字，**不读 AppState / GlassScope / 主题色**，
///   用户改主题、切深色、换品牌色都不影响公告；
/// * 「72 小时不再提示」勾选后写入静默期，期间连公告数据都不拉取。
class _AnnouncementDialog extends StatefulWidget {
  final String text;
  final Prefs prefs;
  const _AnnouncementDialog({required this.text, required this.prefs});

  @override
  State<_AnnouncementDialog> createState() => _AnnouncementDialogState();
}

class _AnnouncementDialogState extends State<_AnnouncementDialog> {
  bool _mute72h = false;

  static const Color _bg = Color(0xFFF7F8FA);
  static const Color _ink = Color(0xFF1B1D24);
  static const Color _inkSoft = Color(0xFF5C6270);
  static const Color _accent = Color(0xFF2F6BFF);

  Future<void> _close() async {
    if (_mute72h) await widget.prefs.muteAnnouncementFor72h();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: _bg,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: const [
                Icon(Icons.campaign_outlined, color: _accent, size: 20),
                SizedBox(width: 8),
                Text('站点公告',
                    style: TextStyle(
                        color: _ink,
                        fontSize: 16,
                        fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 14),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: SingleChildScrollView(
                child: Text(widget.text,
                    style: const TextStyle(
                        color: _ink, fontSize: 13.5, height: 1.6)),
              ),
            ),
            const SizedBox(height: 12),
            // 72 小时不再提示：勾选后静默期内不再拉取公告数据
            GestureDetector(
              onTap: () => setState(() => _mute72h = !_mute72h),
              behavior: HitTestBehavior.opaque,
              child: Row(
                children: [
                  SizedBox(
                    width: 22,
                    height: 22,
                    child: Checkbox(
                      value: _mute72h,
                      activeColor: _accent,
                      checkColor: Colors.white,
                      side: const BorderSide(color: _inkSoft, width: 1.4),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onChanged: (v) => setState(() => _mute72h = v ?? false),
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text('72 小时内不再提示（期间不再拉取公告）',
                        style: TextStyle(color: _inkSoft, fontSize: 11.5)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white,
                  backgroundColor: _accent,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 20, vertical: 9),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: _close,
                child: const Text('知道了', style: TextStyle(fontSize: 13)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
