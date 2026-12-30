import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../core/acgbibi_source.dart';
import '../core/acg_web_session.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/prefs.dart';
import '../state/app_state.dart';
import 'widgets.dart';
import 'theme.dart';
import 'player.dart';
import 'glass/glass_widgets.dart';

/// 详情页：海报/标题/简介立刻渲染，集数区异步加载；切源海报保持不变。
class DetailPage extends StatefulWidget {
  final Api api;
  final Prefs prefs;
  const DetailPage({super.key, required this.api, required this.prefs});

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  List<VideoItem> _variants = [];
  /// 【第七十一轮】源切换条显式持有滚动位置：旧版 ListView 无 key /
  /// controller，切源 setState 重建后横向 offset 丢失，自动弹回最左。
  final ScrollController _sourceScroll = ScrollController();
  int _variant = 0;
  DetailInfo _info = const DetailInfo();
  bool _loading = true;
  bool _switching = false;
  /// 【第八十轮】精品线路集数后台解析中：按钮显示「解析中…」而非
  /// 误导性的「0集」，与选集区加载动画同一个生命周期。
  bool _acgLoading = false;
  /// 【第八十五轮】选中 ACG 精品线路且 JS 验证 cookie 未保存时，
  /// 在「选集窗口」原位内嵌验证网页，首次使用的用户不用去设置页找入口。
  bool _acgNeedVerify = false;
  WebViewController? _verifyController;
  String _verifyStatus = '';
  bool _verifyWorking = false;
  String _error = '';
  String _lockedPoster = ''; // 切源不换海报
  int _segStart = 0;
  bool _asc = true;

  // 选集进度一次性批量读取（每格一个 FutureBuilder 是上一版卡顿的主因之一）
  String _progressKey = '';
  Future<Map<int, double>>? _progressFuture;

  Future<Map<int, double>> _progressFor(String key, int n,
      {String title = ''}) {
    // 【第四十六轮】缓存键带上 progressVersion：Prefs 每次写进度都自增，
    // 所以播放页写盘后回到本页（甚至本页在后台被刷新）会自动拿到新
    // Future，不再只靠 Navigator.pop 的 .then 手动清缓存这一条路径。
    final k = '$key:$n:${widget.prefs.progressVersion.value}';
    if (_progressKey == k && _progressFuture != null) return _progressFuture!;
    _progressKey = k;
    _progressFuture = widget.prefs.allProgress(key, title: title);
    return _progressFuture!;
  }

  VideoItem get _base => _variants.isEmpty
      ? (context.read<AppState>().navVideo ?? const VideoItem())
      : _variants[_variant];

  List<String> get _episodes =>
      _info.episodes.isNotEmpty ? _info.episodes : _base.episodes;

  String get _title {
    final st = context.read<AppState>();
    return _info.item.title.isNotEmpty
        ? _info.item.title
        : (st.navDouban?.title ?? _base.title);
  }

  String get _poster {
    final st = context.read<AppState>();
    final computed = _info.item.poster.isNotEmpty
        ? _info.item.poster
        : (_base.poster.isNotEmpty ? _base.poster : (st.navDouban?.poster ?? ''));
    return _lockedPoster.isNotEmpty ? _lockedPoster : computed;
  }

  /// 【第八十一轮】详情页会在切源 / 拉详情时用当前变体重建 _info.item，
  /// 而置顶的 ACG 精品变体本身不带简介。这里固定从整组变体里挑元数据
  /// 最全的一份，保证简介/评分/年份不会因切源或详情回填而消失。
  VideoItem get _metaItem {
    VideoItem bestMeta = const VideoItem();
    for (final VideoItem v in _variants) {
      if (v.desc.isEmpty) continue;
      if (bestMeta.desc.isEmpty || (v.rate.isNotEmpty && bestMeta.rate.isEmpty)) {
        bestMeta = v;
      }
    }
    if (bestMeta.desc.isNotEmpty) return bestMeta;
    return _info.item.desc.isNotEmpty ? _info.item : const VideoItem();
  }

  String get _descText {
    final String a = _info.item.desc;
    return a.isNotEmpty ? a : (_metaItem.desc.isEmpty ? '暂无简介' : _metaItem.desc);
  }

  String get _rateText {
    final String a = _info.item.rate;
    return a.isNotEmpty ? a : _metaItem.rate;
  }

  @override
  void initState() {
    super.initState();
    _init();
  }

  /// 当前选中的变体是否是 ACG 精品线路。
  bool get _isAcgVariant => _variant < _variants.length &&
      (_variants[_variant].key == AcgbibiSource.key ||
          _variants[_variant].source == AcgbibiSource.key);

  @override
  void dispose() {
    // 内嵌 WebView 随详情页销毁，挂着的 fetch 必须清掉回退 Dio，
    // 否则设置页/下一个详情页会拿到失效的 controller。
    final s = AcgWebSession.instance;
    if (s.controller == _verifyController) {
      AcgbibiSource.webFetch = null;
      s.controller = null;
      s.onEvent = null;
    }
    _sourceScroll.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final st = context.read<AppState>();
    final g = st.navGroup;
    if (g != null && g.variants.isNotEmpty) {
      // 复制一份：预解析回填集数时不要改到 AppState.navGroup 的变体列表。
      _variants = List<VideoItem>.from(g.variants);
      _variant = st.navVariantIndex.clamp(0, g.variants.length - 1);
      _info = DetailInfo(item: g.best, episodes: g.best.episodes);
      _lockPoster();
      // 【第八十轮】首次进入保留「正在解析剧集…」加载动画直到集数就绪。
      // 旧版在 await _fetchDetail() 之前就把 _loading 关掉，详情页第一眼
      // 直接给出 0集按钮 + 空选集区，看起来像坏了。海报/标题/简介由
      // _info 立即渲染，不阻塞首屏，也不增加任何渲染层。
      if (_episodes.isNotEmpty) {
        if (mounted) setState(() => _loading = false);
      } else {
        try {
          await _fetchDetail().timeout(const Duration(seconds: 8),
              onTimeout: () {});
        } catch (_) {}
        if (mounted) setState(() => _loading = false);
      }
      // 【第七十七轮】进详情页就解析精品线路集数，不用等用户切到该源。
      unawaited(_prefetchAcgEpisodes());
      // 【第八十五轮】当前就是 ACG 精品线路时，先验证 JS 验证 cookie
      // 是否已保存；没保存直接在选集窗口内嵌验证网页。
      unawaited(_checkAcgVerify());
      return;
    }
    // 首页海报直达：用标题异步解析各源，不阻塞框架
    final q = st.navDouban?.title ?? st.navVideo?.title ?? '';
    if (q.isEmpty) {
      setState(() {
        _loading = false;
        _error = '缺少标题，无法解析播放源';
      });
      return;
    }
    setState(() => _loading = true);
    try {
      final groups = await widget.api.searchGrouped(q, merge: st.mergeSearch);
      if (groups.isNotEmpty) {
        _variants = groups.first.variants;
        _info = DetailInfo(
          item: groups.first.best.copyWith(
            poster: groups.first.best.poster.isEmpty
                ? (st.navDouban?.poster ?? '')
                : null,
          ),
          episodes: groups.first.best.episodes,
        );
        _lockPoster();
      } else {
        _error = '未解析到播放源';
      }
    } catch (e) {
      _error = '解析失败：$e';
    }
    if (mounted) setState(() => _loading = false);
    unawaited(_prefetchAcgEpisodes());
    unawaited(_checkAcgVerify());
  }

  /// 【第七十七轮】进入详情页即后台解析 ACG 精品线路集数并回填按钮，
  /// 不阻塞首屏；切源时 `episodes` 已非空，无需再等一次网络往返。
  Future<void> _prefetchAcgEpisodes() async {
    final bool hasPending = _variants.any((v) =>
        (v.key == AcgbibiSource.key || v.source == AcgbibiSource.key) &&
        v.episodes.isEmpty);
    if (!hasPending) return;
    if (mounted) setState(() => _acgLoading = true);
    try {
      for (int i = 0; i < _variants.length; i++) {
        final VideoItem v = _variants[i];
        if (v.key != AcgbibiSource.key && v.source != AcgbibiSource.key) continue;
        if (v.episodes.isNotEmpty) continue;
        try {
          final DetailInfo d = await widget.api
              .detail(v)
              .timeout(const Duration(seconds: 8),
                  onTimeout: () => const DetailInfo());
          if (!mounted || d.episodes.isEmpty || i >= _variants.length) continue;
          setState(() {
            _variants[i] = _variants[i].copyWith(episodes: d.episodes);
            if (i == _variant) {
              _info = DetailInfo(item: _info.item, episodes: d.episodes);
            }
          });
        } catch (_) {}
      }
    } finally {
      if (mounted) setState(() => _acgLoading = false);
    }
  }

  /// 【第八十五轮】验证用的搜索页：和设置页验证入口完全一致，
  /// 这个页面才会触发站点的「点击继续访问」混淆 JS 挑战。
  String get _verifyUrl =>
      '${AcgbibiSource.base}/search/${Uri.encodeComponent('仙逆')}'
      '-------------.html';

  /// 当前源是 ACG 精品时，检查 JS 验证是否真正通过。
  /// 【第九十二轮】判定从「cookie 字符串非空」改成「acgVerified 标记」：
  /// 验证页点了「保存会话」但「继续访问」没生效时，会落盘站点自设的
  /// 无效 cookie，旧版据此跳过引导 → 选了精品线路却只显示 0 集。
  /// 已验证 → 直接列出剧集（把 cookie 灌回适配器）；未验证 → 在选集
  /// 窗口原位起一个可见 WebView，让用户点网页里的「继续访问」。
  Future<void> _checkAcgVerify() async {
    final bool verified = await widget.prefs.acgVerified;
    final String cookie = await widget.prefs.acgCookie;
    if (!mounted) return;
    if (verified && cookie.isNotEmpty) {
      AcgbibiSource.setCookie(cookie);
      if (_acgNeedVerify) setState(() => _acgNeedVerify = false);
      return;
    }
    if (!_isAcgVariant) {
      if (_acgNeedVerify) setState(() => _acgNeedVerify = false);
      return;
    }
    // 无效 cookie 会污染后续所有 Dio 请求头，先清掉再起验证会话。
    if (cookie.isNotEmpty) {
      AcgbibiSource.setCookie('');
      await widget.prefs.setAcgCookie('');
    }
    await _initVerifyWebView();
  }

  Future<void> _initVerifyWebView() async {
    // 无论 WebView 初始化是否出错，都保证把验证引导显示出来，
    // 不能再出现「没验证却不弹框、只显示 0 集」。
    try {
      if (_verifyController != null) {
        if (!_acgNeedVerify && mounted) setState(() => _acgNeedVerify = true);
        return;
      }
      final WebViewController c = WebViewController();
      _verifyController = c;
      final AcgWebSession s = AcgWebSession.instance;
      await s.attach(c);
      s.onEvent = _onVerifyWebEvent;
      await c.setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (_) => NavigationDecision.navigate,
        onPageFinished: (_) => unawaited(_trySaveVerify()),
        onWebResourceError: (e) {
          if (mounted) {
            setState(() => _verifyStatus = '网页加载异常：${e.description}');
          }
        },
      ));
      await c.loadRequest(Uri.parse(_verifyUrl));
      if (mounted) {
        setState(() {
          _acgNeedVerify = true;
          _verifyStatus = '正在加载验证页，若出现「继续访问」请点一下';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _acgNeedVerify = true;
          _verifyStatus = '验证页初始化异常：$e；可到设置页「通过 JS 验证」';
        });
      }
    }
  }

  /// 网页内点了「继续访问」→ 等脚本写完 cookie 后 App 主动复检；
  /// 脚本报错直接写进状态，避免「点了没反应」没有任何线索。
  void _onVerifyWebEvent(String ev) {
    if (!mounted) return;
    if (ev.startsWith('error:')) {
      setState(() => _verifyStatus = '网页脚本报错：${ev.substring(6)}');
      return;
    }
    if (ev == 'continue') {
      setState(() => _verifyStatus = '已收到「继续访问」点击，正在保存会话…');
      Future<void>.delayed(const Duration(milliseconds: 1800), () {
        if (mounted) unawaited(_trySaveVerify());
      });
    }
  }

  /// 用真实 WebView 会话复检一次搜索页：不再出现验证挑战才算通过。
  /// 通过后保存 cookie + 已验证标记、把 webFetch 指向同一会话，并立刻重新解析剧集。
  Future<void> _trySaveVerify() async {
    if (_verifyWorking) return;
    _verifyWorking = true;
    final AcgWebSession s = AcgWebSession.instance;
    try {
      await s.injectClickWatch();
      bool ok = await s.check(_verifyUrl);
      if (!ok) {
        // 用户点网页按钮没反应时，App 侧兜底触发一次（不覆盖原页面逻辑）。
        final tapped = await s.tapContinue();
        if (tapped == 'clicked') {
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          ok = await s.check(_verifyUrl);
        }
      }
      if (!mounted) return;
      if (!ok) {
        setState(() => _verifyStatus =
            '${s.status}；请在下方网页里点「继续访问」，再点网页下面的按钮');
        return;
      }
      final String cookie = await s.readCookie();
      if (cookie.isNotEmpty) {
        AcgbibiSource.setCookie(cookie);
        await widget.prefs.setAcgCookie(cookie);
      }
      await widget.prefs.setAcgVerified(true);
      AcgbibiSource.webFetch = s.fetch;
      setState(() {
        _acgNeedVerify = false;
        _verifyStatus = '已保存 JS 验证 cookie';
      });
      if (_episodes.isEmpty) await _fetchDetail();
      unawaited(_prefetchAcgEpisodes());
    } catch (e) {
      if (mounted) setState(() => _verifyStatus = '验证失败：$e');
    } finally {
      _verifyWorking = false;
    }
  }

  /// 选集窗口内的验证卡片：网页直接在选集区打开，不跳设置页。
  /// 【第八十五轮】验证卡片用普通半透明容器，不叠 backdrop 玻璃层：
  /// 选集区整块玻璃背板仍是唯一一个 GPU 滤镜，流畅度不受影响。
  Widget _buildVerifyBox(AppState st, AppColors c) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.07),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: st.brand.withOpacity(0.28)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('还没有保存 JS 验证码 cookie',
                style: TextStyle(
                    color: c.textPrimary, fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text('在下面网页里点「继续访问」通过验证，再点网页下面的按钮；'
                '验证过后会直接列出剧集。',
                style: TextStyle(color: c.textSecondary, fontSize: 11, height: 1.5)),
            const SizedBox(height: 8),
            SizedBox(
              height: 240,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: _verifyController == null
                    ? const Center(child: CircularProgressIndicator())
                    : WebViewWidget(controller: _verifyController!),
              ),
            ),
            if (_verifyStatus.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(_verifyStatus,
                  style: TextStyle(color: st.brand, fontSize: 11)),
            ],
            const SizedBox(height: 8),
            GlassOutlinedButton(
              onPressed: _verifyWorking
                  ? null
                  : () => unawaited(_trySaveVerify()),
              child: Text(
                  _verifyWorking ? '正在处理…' : '点击通过 · 保存 cookie 并列出剧集',
                  style: const TextStyle(fontSize: 12)),
            ),
          ],
        ),
      );

  void _lockPoster() {
    final st = context.read<AppState>();
    final p = _info.item.poster.isNotEmpty
        ? _info.item.poster
        : (_base.poster.isNotEmpty ? _base.poster : (st.navDouban?.poster ?? ''));
    if (p.isNotEmpty && _lockedPoster.isEmpty) _lockedPoster = p;
  }

  Future<void> _fetchDetail() async {
    final d = await widget.api.detail(_base);
    if (!mounted) return;
    setState(() {
      _info = d;
      // 【第六十七轮补丁】选源按钮读的是 _variants[i].episodes.length，
      // 旧版 detail 结果只进 _info，按钮永远显示「0集」——即使剧集已加载。
      // 这里把真实集数回填进变体，切源按钮与选集网格口径统一。
      if (d.episodes.isNotEmpty && _variant < _variants.length) {
        _variants[_variant] =
            _variants[_variant].copyWith(episodes: d.episodes);
      }
    });
    _lockPoster();
  }

  Future<void> _switchSource(int i) async {
    if (i == _variant || i >= _variants.length) return;
    setState(() {
      _variant = i;
      _switching = true;
      _info = DetailInfo(
          item: _variants[i].copyWith(poster: _lockedPoster),
          episodes: _variants[i].episodes);
      _segStart = 0;
    });
    await Future.delayed(const Duration(milliseconds: 180));
    if (_variants[i].episodes.isEmpty) await _fetchDetail();
    if (mounted) setState(() => _switching = false);
    // 切到 ACG 精品线路时才需要验证引导；切回其他源立刻收起网页。
    unawaited(_checkAcgVerify());
  }

  /// 单个集数格：轻量绘制，不再各自挂一个 LiquidGlassCard / GPU 滤镜层。
  /// 折射由整块选集背板统一提供，169 集也只消耗 1 个 backdrop layer。
  Widget _episodeCell(
      int i, double w, double p, AppState st, AppColors c) {
    // 【第四十轮】小于 1% 只是刚打开看了几秒，不算「有记录」，
    // 与播放页续播阈值 2% 保持同一量级，避免误报已看集。
    final seen = p > 0.01;
    return SizedBox(
      width: w,
      height: 40,
      child: GestureDetector(
        onTap: () => _play(i),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(seen ? 0.13 : 0.09),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: seen
                  ? st.brand.withOpacity(0.85)
                  : Colors.white.withOpacity(0.14),
              width: seen ? 1.4 : 1,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(children: [
              // 已看比例：从左侧填满按钮高度
              if (seen && p < 1)
                Positioned.fill(
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: p.clamp(0.0, 1.0),
                    child: ColoredBox(color: st.brand.withOpacity(0.30)),
                  ),
                ),
              // 顶部横向进度轨：宽度填满整个按钮，已看部分按比例着色
              if (seen)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: 3,
                  child: Stack(children: [
                    Positioned.fill(
                        child: ColoredBox(
                            color: Colors.white.withOpacity(0.18))),
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: p.clamp(0.0, 1.0),
                      child: ColoredBox(color: st.brand),
                    ),
                  ]),
                ),
              Center(
                child: Text('${i + 1}',
                    style:
                        TextStyle(color: c.textPrimary, fontSize: 12)),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  /// 补齐最后一排的占位格：极淡、几乎融进背景，只起「撑住网格」的作用，
  /// 不会像真按钮那样被误读成多出来的集数。
  Widget _placeholderCell(double w) => SizedBox(
        width: w,
        height: 40,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.022),
            borderRadius: BorderRadius.circular(12),
            border:
                Border.all(color: Colors.white.withOpacity(0.04)),
          ),
        ),
      );

  void _play(int index) {
    final st = context.read<AppState>();
    st.navVariantIndex = _variant;
    st.openDetail(
      group: SearchGroup(title: _title, poster: _poster, variants: _variants),
    );
    Navigator.of(context).push(elasticRoute(PlayerPage(
      api: widget.api,
      prefs: widget.prefs,
      title: _title,
      poster: _poster,
      videoKey: _base.videoKey,
      source: _base.source,
      episodes: _episodes,
      index: index,
      variants: _variants,
      variantIndex: _variant,
    ))).then((_) {
      // 从播放器回来刷新观看进度
      if (mounted) setState(() => _progressKey = '');
    });
  }

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    final c = AppColors(st.darkMode);
    final eps = _episodes;
    final segSize = 100;
    final segCount = (eps.length / segSize).ceil().clamp(1, 100);
    final seg = (_segStart ~/ segSize).clamp(0, segCount - 1);
    final from = seg * segSize;
    final to = (from + segSize).clamp(0, eps.length);
    final List<int> indices = List.generate(to - from, (i) => from + i);
    if (!_asc) indices.sort((a, b) => b.compareTo(a));

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          Positioned.fill(child: AppBackground(state: st)),
          SafeArea(
            child: Column(
              children: [
                // 顶栏
                Row(
                  children: [
                    GlassIconButton(
                      icon: const Icon(Icons.arrow_back, color: Colors.white),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    Expanded(
                      child: Text(
                        _title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 海报 + 简介：不加淡入图层，避免切断玻璃采样
                        Row(
                            key: ValueKey('poster:$_variant'),
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: SizedBox(
                                  width: 108,
                                  height: 150,
                                  child: PosterImage(
                                    url: _poster,
                                    baseUrl: st.baseUrl,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(_title,
                                        style: TextStyle(
                                            color: c.textPrimary,
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold)),
                                    const SizedBox(height: 8),
                                    if (_rateText.isNotEmpty)
                                      Text('评分 $_rateText',
                                          style: TextStyle(
                                              color: c.hint, fontSize: 12)),
                                    const SizedBox(height: 6),
                                    Text(
                                      _descText,
                                      maxLines: 6,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          color: c.textSecondary, fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        const SizedBox(height: 14),

                        // 源切换条
                        if (_variants.length > 1)
                          SizedBox(
                            height: 46,
                            child: ListView.separated(
                              key: const PageStorageKey<String>('detail_source_row'),
                              controller: _sourceScroll,
                              scrollDirection: Axis.horizontal,
                              clipBehavior: Clip.none,
                              itemCount: _variants.length,
                              separatorBuilder: (_, __) => const SizedBox(width: 6),
                              itemBuilder: (_, i) {
                                final v = _variants[i];
                                final active = i == _variant;
                                // 【第七十七轮】精品线路是准蓝光，按钮右上角
                                // 常驻「蓝光 beta」小角标，不参与点击判定。
                                final bool acg = v.key == AcgbibiSource.key ||
                                    v.source == AcgbibiSource.key;
                                // 【第八十轮】后台解析期间不显示误导性的「0集」。
                                final String count =
                                    (acg && _acgLoading && v.episodes.isEmpty)
                                        ? '解析中…'
                                        : '${v.episodes.length}集';
                                return GlassCard(
                                  radius: 16,
                                  blur: 0,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 7),
                                  color: active
                                      ? st.brand.withOpacity(0.26)
                                      : null,
                                  onTap: () => _switchSource(i),
                                  child: Stack(
                                    clipBehavior: Clip.none,
                                    children: [
                                      Padding(
                                        padding: EdgeInsets.only(top: acg ? 9 : 0),
                                        child: IntrinsicWidth(
                                          child: Text(
                                            '${sourceDisplayName(v.key, v.source, st.sourceNames)} · $count',
                                            style: TextStyle(
                                              color: active
                                                  ? Colors.white
                                                  : c.textSecondary,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (acg)
                                        Positioned(
                                          right: 0,
                                          top: -1,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 4, vertical: 1),
                                            decoration: BoxDecoration(
                                              color: st.brand.withOpacity(0.22),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              '蓝光 beta',
                                              style: TextStyle(
                                                color: st.brand,
                                                fontSize: 8,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                        const SizedBox(height: 10),

                        // 分段 + 正序/倒序（按钮宽度严格贴合文字，整行随页面滚动）
                        Row(
                          children: [
                            Expanded(
                              child: segCount > 1
                                  ? SizedBox(
                                      height: 36,
                                      child: SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: List.generate(segCount, (s) {
                                            final label =
                                                '${s * segSize + 1}-${((s + 1) * segSize).clamp(0, eps.length)}集';
                                            return Padding(
                                              padding: const EdgeInsets.only(
                                                  right: 6),
                                              child: GlassCard(
                                                radius: 16,
                                                blur: 0,
                                                padding: const EdgeInsets
                                                    .symmetric(
                                                        horizontal: 12,
                                                        vertical: 7),
                                                color: s == seg
                                                    ? st.brand
                                                        .withOpacity(0.26)
                                                    : null,
                                                onTap: () => setState(() =>
                                                    _segStart = s * segSize),
                                                child: IntrinsicWidth(
                                                  child: Text(label,
                                                      style: const TextStyle(
                                                          fontSize: 11)),
                                                ),
                                              ),
                                            );
                                          }),
                                        ),
                                      ),
                                    )
                                  : const SizedBox.shrink(),
                            ),
                            GlassTextButton(
                              onPressed: () => setState(() => _asc = !_asc),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 6),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _asc
                                        ? Icons.arrow_downward
                                        : Icons.arrow_upward,
                                    size: 14,
                                    color: st.brand,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(_asc ? '正序' : '倒序',
                                      style: TextStyle(
                                          color: st.brand, fontSize: 12)),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),

                        // 选集网格：整块只用一个 Luna 玻璃背板（1 个 GPU 滤镜层），
                        // 格子是轻量绘制；进度一次性批量读取，不再每格一个
                        // FutureBuilder。集数再多也不会堆上百个液态玻璃效果。
                        _loading || _switching
                              ? SizedBox(
                                  height: 180,
                                  child: Center(
                                      child: CircleLoading(
                                          text: '正在解析剧集…',
                                          color: st.brand)),
                                )
                              : _acgNeedVerify
                                  ? _buildVerifyBox(st, c)
                                  : _error.isNotEmpty
                                  ? Padding(
                                      padding: const EdgeInsets.all(20),
                                      child: Text(_error,
                                          style: TextStyle(
                                              color: c.hint, fontSize: 13)),
                                    )
                                  : ValueListenableBuilder<int>(
                                      valueListenable:
                                          widget.prefs.progressVersion,
                                      builder: (_, __, ___) =>
                                      FutureBuilder<Map<int, double>>(
                                      key: ValueKey(
                                          '$_variant:$seg:$_asc:${widget.prefs.progressVersion.value}'),
                                      future: _progressFor(
                                          _base.videoKey, eps.length,
                                          title: _title),
                                      builder: (_, psnap) {
                                        final progress = psnap.data ??
                                            const <int, double>{};
                                        return LayoutBuilder(
                                            builder: (ctx, box) {
                                          // 用 GridView 严格均分 cross axis：
                                          // Wrap 按估算的 itemW 摆放，卡片
                                          // 内边距/边框会吃掉几像素，最后一列
                                          // 右侧总留一小段空白（图3）。
                                          // SliverGridDelegate 把「可用宽度」
                                          // 精确等分给每格，右侧零空隙。
                                          const spacing = 8.0;
                                          const cardInset = 16.0;
                                          const cellH = 40.0;
                                          final usable = (box.maxWidth -
                                                  cardInset)
                                              .clamp(1.0, double.infinity)
                                              .toDouble();
                                          final cols = ((usable + spacing) /
                                                  (52 + spacing))
                                              .floor()
                                              .clamp(1, 12);
                                          final itemW = (usable -
                                                  (cols - 1) * spacing) /
                                              cols;
                                          // 【第二十七轮】补齐只在「确实有多排」
                                          // 且最后一排只差 1~2 个时做。
                                          // 反例：只有 1 集、cols=5 时缺口=4，
                                          // 旧逻辑会补 4 个空壳，看起来像凭空
                                          // 多出 4 集（截图实测）。现在直接不补，
                                          // 只有 1 个真实按钮。
                                          // 169 集 / cols=5 → 缺口=1 → 补 1，
                                          // 保持之前「最后一排不留缺口」的要求。
                                          int pad = (cols -
                                                  indices.length % cols) %
                                              cols;
                                          if (indices.length <= cols ||
                                              pad > 2) {
                                            pad = 0;
                                          }
                                          final total =
                                              indices.length + pad;
                                          final rows =
                                              (total / cols).ceil();
                                          return GlassCard(
                                            radius: 18,
                                            padding: const EdgeInsets.all(8),
                                            child: RepaintBoundary(
                                              child: SizedBox(
                                                height: rows * cellH +
                                                    (rows - 1) * spacing,
                                                child: GridView.builder(
                                                  shrinkWrap: true,
                                                  physics:
                                                      const NeverScrollableScrollPhysics(),
                                                  padding: EdgeInsets.zero,
                                                  gridDelegate:
                                                      SliverGridDelegateWithFixedCrossAxisCount(
                                                    crossAxisCount: cols,
                                                    crossAxisSpacing: spacing,
                                                    mainAxisSpacing: spacing,
                                                    childAspectRatio:
                                                        itemW / cellH,
                                                  ),
                                                  itemCount: total,
                                                  itemBuilder: (_, k) {
                                                    if (k >=
                                                        indices.length) {
                                                      return _placeholderCell(
                                                          itemW);
                                                    }
                                                    final i = indices[k];
                                                    return _episodeCell(
                                                        i,
                                                        itemW,
                                                        progress[i] ?? 0.0,
                                                        st,
                                                        c);
                                                  },
                                                ),
                                              ),
                                            ),
                                          );
                                        });
                                      },
                                    ),
                                      ),
                        const SizedBox(height: 30),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
