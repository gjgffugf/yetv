import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/prefs.dart';
import '../state/app_state.dart';
import '../state/home_tabs_store.dart';
import 'widgets.dart';
import 'rate_badge.dart';
import 'theme.dart';
import 'detail.dart';
import 'glass/glass_widgets.dart';

/// 首页：大栏目 + 子栏目 + 3 列海报网格，上拉加载下一页，24h 缓存。
class HomePage extends StatefulWidget {
  final Api api;
  final Prefs prefs;
  const HomePage({super.key, required this.api, required this.prefs});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _section = 0;
  int _tag = 0;

  // 【第二十七轮】每个 (大栏目, 子栏目) 一套独立状态。
  // 旧版只有一份 _items/_page：切分类就 clear() + loading=true，即使命中
  // 24h 缓存也要异步解码并闪一下加载动画；而且第 2 页数据从未被保存，
  // 切回来必须重新拉。现在切走时原样留着，切回来直接拿内存里的 items
  // 和滚动位置渲染 —— 无网络、无解码、无转圈、无跳回顶部。
  // 【第二十八轮】状态不再放在 State 里：IndexedStack 换 key 会销毁
  // 整棵子树，进程级单例才能保证「切回来零加载」。
  String _tabKey() {
    final MainSection sec = _sec;
    final String name = sec.tags.isEmpty
        ? '热门'
        : sec.tags[_tag.clamp(0, sec.tags.length - 1)];
    return '${sec.type}:$name';
  }

  HomeTabState get _s => HomeTabsStore.of(_tabKey());

  // 纯内存恢复后，必须等用户真正上手滑动才允许续拉。
  // 否则 jumpTo 自己发出的 ScrollUpdateNotification 会在恢复瞬间
  // 又拉一页 —— 这正是「切回来还是重新加载第 2 页」的最后一层观感。
  bool _needsUserScroll = false;

  // 以下 getter/setter 让原有加载逻辑一行不改地写进「当前栏目」的槽位。
  List<DoubanItem> get _items => _s.items;
  int get _page => _s.page;
  set _page(int v) => _s.page = v;
  bool get _loading => _s.loading;
  set _loading(bool v) => _s.loading = v;
  bool get _loadingMore => _s.loadingMore;
  set _loadingMore(bool v) => _s.loadingMore = v;
  int get _emptyPages => _s.emptyPages;
  set _emptyPages(int v) => _s.emptyPages = v;
  bool get _noMore => _s.noMore;
  set _noMore(bool v) => _s.noMore = v;
  String get _error => _s.error;
  set _error(String v) => _s.error = v;
  int get _dupPages => _s.dupPages;
  set _dupPages(int v) => _s.dupPages = v;
  bool get _pagingUnsupported => _s.pagingUnsupported;
  set _pagingUnsupported(bool v) => _s.pagingUnsupported = v;
  bool get _bigPageTried => _s.bigPageTried;
  set _bigPageTried(bool v) => _s.bigPageTried = v;
  int get _supplementCursor => _s.supplementCursor;
  set _supplementCursor(int v) => _s.supplementCursor = v;
  bool get _supplementing => _s.supplementing;
  set _supplementing(bool v) => _s.supplementing = v;
  int get _supplementSources => _s.supplementSources;
  set _supplementSources(int v) => _s.supplementSources = v;
  List<_SourceItem>? get _pool => _s.pool;
  set _pool(List<_SourceItem>? v) => _s.pool = v;

  DateTime _lastLoadMoreAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _generation = 0; // 全局竞态保护：切栏目时丢弃旧请求的结果
  final _scroll = ScrollController();

  // 与网页端抓包一致（limit=25），start 按 25 步进，避免边界重复
  static const _pageSize = 25;

  MainSection get _sec => kMainSections[_section];
  String get _tagName =>
      _sec.tags.isEmpty ? '热门' : _sec.tags[_tag.clamp(0, _sec.tags.length - 1)];

  /// 【第三十八轮】筛选气泡当前选中的大分类（默认「热门」）。
  /// 0=热门（综合），其余对应 kMainSections 的下标。
  String _filterMajor = '热门';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 200) {
        _loadMore();
      }
    });
    _load(reset: true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 池：所有大栏目的全部子标签（跳过当前这一项），每次换栏目重建。
  /// 四个大栏目 × 若干子标签 ≈ 数十个来源，即使服务端是写死快照，
  /// 上拉也能持续拿到不同榜单的真实内容，而不是假分页。
  List<_SourceItem> get _poolItems {
    final List<_SourceItem>? cached = _pool;
    if (cached != null) return cached;
    final List<_SourceItem> p = <_SourceItem>[];
    for (final MainSection sec in kMainSections) {
      // 【第八十六轮】动漫 tag 属于 Bangumi 日历，不是豆瓣榜单，不进补量池。
      if (sec.name == '动漫') continue;
      for (final String t in sec.tags) {
        if (sec.type == _sec.type && t == _tagName) continue;
        p.add(_SourceItem(sec.type, t));
      }
    }
    _pool = p;
    return p;
  }

  String _cacheKey() => '${_sec.type}:$_tagName:$_page';

  Future<void> _retry() async {
    setState(() {
      _error = '';
      _dupPages = 0;
      _pagingUnsupported = false;
      _bigPageTried = false;
      _supplementCursor = 0;
      _pool = null;
      _noMore = false;
    });
    await _load(reset: false);
  }

  Future<void> _load({bool reset = true, String? fallbackTag}) async {
    final gen = ++_generation;
    final tag = fallbackTag ?? _tagName;
    final type = _sec.type;
    if (reset) {
      _s.initialized = true;

      setState(() {
        _page = 0;
        _items.clear();
        _loading = true;
        _loadingMore = false;
        _noMore = false;
        _emptyPages = 0;
        _dupPages = 0;
        _pagingUnsupported = false;
        _bigPageTried = false;
        _supplementCursor = 0;
        _supplementSources = 0;
        _pool = null;
        _error = '';
      });
    } else {
      if (_loadingMore) return;
      setState(() => _loadingMore = true);
    }

    // 24h 缓存（仅首屏）
    if (reset) {
      final cached = await widget.prefs.getCache(_cacheKey());
      if (cached != null) {
        try {
          final arr = (jsonDecode(cached) as List)
              .whereType<Map<String, dynamic>>()
              .map((m) => DoubanItem(
                    id: m['id'] ?? '',
                    title: m['title'] ?? '',
                    poster: m['poster'] ?? '',
                    rate: m['rate'] ?? '',
                    year: m['year'] ?? '',
                  ))
              .toList();
          if (gen != _generation) return;
          setState(() {
            _items.addAll(arr);
            _loading = false;
          });
          _maybeAutoFill();
          return;
        } catch (_) {}
      }
    }

    try {
      // 【第八十六轮】动漫栏目由 Bangumi 拿分类数据；点卡片后详情页
      // 再用标题去请求视频数据源（searchGrouped），即「Bangumi 发现 → 源播放」。
      final list = _section == 2
          ? await widget.api.bangumiCalendar(tag,
              limit: _pageSize, start: _page * _pageSize)
          : await widget.api.douban(type, tag,
              limit: _pageSize, start: _page * _pageSize);
      if (gen != _generation) return; // 旧结果作废
      final known = _items.map((e) => e.id).toSet();
      final added = list.where((e) => !known.contains(e.id)).toList();
      // 关键：只有接口真的返回「空列表」才算到底。
      // 返回了数据但全是重复（代理偶发回旧页）时必须继续翻页，
      // 否则会像上一版一样「只有第 1 页就显示已加载全部」。
      final apiEmpty = list.isEmpty;
      // 返回了数据但全是重复 ⇒ 多半是代理把 start/page 忽略、一直回第 1 页。
      // 累计到 3 页就给出明确提示，而不是静默停在「只有第一版」。
      if (!apiEmpty && added.isEmpty) {
        _dupPages++;
        // 实测结论：改 start / page 都回同一批 → 服务端忽略分页参数。
        // 第一次重复就标记，不再白等 3 次请求，直接切到补量策略。
        if (_dupPages == 1) _pagingUnsupported = true;
      } else {
        _dupPages = 0;
      }
      setState(() {
        _items.addAll(added);
        _loading = false;
        _loadingMore = false;
        _emptyPages = apiEmpty ? _emptyPages + 1 : 0;
        // 重复页不判死：交给 _supplement() 从其他子栏目补内容。
        // 只有「接口真的返回空」且没有补量来源时才算到底。
        if (_emptyPages >= 2 && !_pagingUnsupported) _noMore = true;
      });
      _maybeAutoFill();
      // 首屏主动试探 page_size=100：很多代理认 page_size 但不认分页，
      // 一次请求就能把内容从「只有第 1 版」变成几十上百条。
      // 若它也被忽略，会自动标记 _pagingUnsupported，上拉改走分类补量。
      if (reset && _error.isEmpty && !_bigPageTried) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _supplement();
        });
      }
      if (reset) {
        await widget.prefs.putCache(
          _cacheKey(),
          jsonEncode(_items
              .map((e) => {
                    'id': e.id,
                    'title': e.title,
                    'poster': e.poster,
                    'rate': e.rate,
                    'year': e.year,
                  })
              .toList()),
        );
      }
      // 空结果自动回退第一个标签
      if (_items.isEmpty && fallbackTag == null && tag != _sec.tags.first) {
        await _load(reset: true, fallbackTag: _sec.tags.first);
        return;
      }
      if (_items.isEmpty) {
        setState(() => _error = '暂无数据，可点下方按钮重试或换个子栏目');
      }
    } catch (e) {
      if (gen != _generation) return;
      // 关键：分页失败后回退页码，否则下一次重试会跳过这一页；
      // 且不再让 _error 永久阻塞 _loadMore（由 _retry 显式清）。
      if (!reset && _page > 0) _page--;
      setState(() {
        _loading = false;
        _loadingMore = false;
        final msg = e.toString();
        // 【第三十七轮】token 过期 / 非 JSON 响应一律给中文可读提示，
        // 不再把 "FormatException: Unexpected character …" 铺到界面上。
        _error = msg.toLowerCase().contains('timeout')
            ? '加载超时，可点下方「重试」'
            : (msg.contains('FormatException') ||
                    msg.contains('Access token expired') ||
                    msg.contains('登录已过期') ||
                    msg.startsWith('服务器返回异常内容'))
                ? '数据源暂时不可用，可点下方「重试」'
                : '加载失败：$msg';
      });
    }
  }

  Future<void> _loadMore() async {
    // 恢复后没有用户主动滑动前，任何滚动通知都不允许触发续拉。
    if (_needsUserScroll) return;
    if (_loading || _loadingMore || _error.isNotEmpty || _noMore) return;
    final now = DateTime.now();
    if (now.difference(_lastLoadMoreAt) < const Duration(milliseconds: 350)) {
      return;
    }
    _lastLoadMoreAt = now;
    // 服务端已实测忽略 start/page ⇒ 不再翻页，改走补量兜底
    if (_pagingUnsupported) {
      await _supplement();
      return;
    }
    if (_dupPages >= 3 || _page >= 20) return;
    _page++;
    await _load(reset: false);
  }

  /// 服务端不支持分页时的兜底：让「上拉加载更多」仍能出内容。
  ///
  /// 阶段 1：试一次 `page_size=100`。有些代理认 page_size 但不认分页，
  /// 一次就能拿到全量，成本只有 1 个请求。
  /// 阶段 2：轮转同栏目其余 tag，各自 start=0 拉一份不同榜单，合并去重。
  /// 不同 tag 返回不同片单，所以即使服务端是写死的快照，用户也能持续
  /// 看到新内容。全部轮完才判「已加载全部」。
  Future<void> _supplement() async {
    final int gen = _generation;
    // 【第八十六轮】Bangumi 日历本身可分页，别再拿豆瓣榜单补进来串味。
    if (_section == 2) return;
    if (_supplementing || _noMore) return;
    _supplementing = true;
    try {
      if (!_bigPageTried) {
        _bigPageTried = true;
        _supplementSources++;
        await _fetchSupplement(
            type: _sec.type,
            tag: _tagName,
            limit: 100,
            label: 'page_size=100');
        _supplementing = false;
        return;
      }
      if (gen != _generation) return; // 期间切过栏目，这次补量作废
      final List<_SourceItem> pool = _poolItems;
      if (_supplementCursor >= pool.length) {
        setState(() => _noMore = true);
        _supplementing = false;
        return;
      }
      final _SourceItem it = pool[_supplementCursor++];
      _supplementSources++;
      await _fetchSupplement(
          type: it.type,
          tag: it.tag,
          limit: _pageSize,
          label: '「${it.tag}」(${it.type})');
    } finally {
      if (gen == _generation) _supplementing = false;
    }
  }

  Future<void> _fetchSupplement({
    required String type,
    required String tag,
    required int limit,
    required String label,
  }) async {
    if (!mounted) return;
    final int gen = _generation;
    setState(() => _loadingMore = true);
    try {
      final list = await widget.api.douban(type, tag,
          limit: limit, start: 0);
      if (!mounted || gen != _generation) return;
      final known = _items.map((e) => e.id).toSet();
      final added = list.where((e) => !known.contains(e.id)).toList();
      // page_size=100 也只回同一批 ⇒ 服务端连 page_size 都忽略，
      // 等于一份写死的快照。直接判定「不支持分页」，省掉之后必然
      // 重复的一次翻页请求（Cloudflare 链路慢，少一个请求很值）。
      if (label.startsWith('page_size=100') && added.isEmpty) {
        _pagingUnsupported = true;
      }
      setState(() {
        _items.addAll(added);
        _loadingMore = false;
      });
    } catch (e) {
      if (mounted && gen == _generation) {
        setState(() => _loadingMore = false);
      }
    }
    // 补完若仍不满一屏，继续自动补；满屏则等用户上拉
    _maybeAutoFill();
  }

  /// 数据不足以撑满一屏时（截图里只有 7 条、下面一大片空白），
  /// 列表根本滚不动 → scroll listener 永远不触发 → 看起来「没有续加载」。
  /// 这里在布局完成后主动补页，直到能滚动或接口返回空。
  void _maybeAutoFill() {
    if (_needsUserScroll) return;
    if (_noMore || _loading || _loadingMore || _error.isNotEmpty) {
      return;
    }
    if (!_pagingUnsupported && _page >= 20) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final pos = _scroll.position;
      if (pos.maxScrollExtent <= 8 && pos.extentBefore <= 8) {
        _loadMore();
      }
    });
  }

  /// 切换栏目：已看过的组合走「纯内存恢复」，从未加载过的才真正请求。
  void _switchTo({int? section, int? tag}) {
    // 1) 先把当前栏目的滚动位置存起来
    if (_scroll.hasClients) _s.scrollOffset = _scroll.offset;
    // 2) 作废旧栏目尚未返回的请求，避免结果写进新的槽位
    ++_generation;
    setState(() {
      if (section != null) {
        _section = section;
        _tag = 0;
      } else if (tag != null) {
        _tag = tag;
      }
    });
    final HomeTabState t = _s;
    t.loading = false;
    t.loadingMore = false;
    t.supplementing = false;
    if (t.initialized && t.items.isNotEmpty) {
      // 3) 命中：不读缓存、不解码、不显示转圈、不发请求。
      // 仅在本分支抬高门槛，首次加载分支的自动补页不受影响。
      _needsUserScroll = true;
      setState(() {});
      _restoreScroll(t.scrollOffset);
    } else {
      // 4) 首次进入（或上次失败且为空）才正常加载
      _needsUserScroll = false;
      _load(reset: true);
    }
  }

  /// 网格 key 随栏目变化会重建，controller 复用但 offset 会被 clamp，
  /// 所以恢复必须手动 jumpTo。两帧兜底是因为海报图片会让 content 高度
  /// 在首帧后再稳定一次。
  void _restoreScroll(double off) {
    void jump() {
      if (!mounted || !_scroll.hasClients) return;
      final double max = _scroll.position.maxScrollExtent;
      final double target = off.clamp(0.0, max).toDouble();
      if ((_scroll.offset - target).abs() > 1.0) {
        _scroll.jumpTo(target);
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      jump();
      WidgetsBinding.instance.addPostFrameCallback((_) => jump());
    });
  }

  void _changeSection(int i) {
    if (_section == i) return;
    _switchTo(section: i);
  }

  void _changeTag(int i) {
    if (_tag == i) return;
    _switchTo(tag: i);
  }

  /// 大分类筛选：默认「热门」；只有「电影」有子分类（恐怖 / 动画 等），
  /// 其他大分类直接切换、不展开二级。tips 气泡锚定在筛选按钮下方。
  void _showFilterBubble(BuildContext btnCtx, AppState state) {
    final box = btnCtx.findRenderObject();
    if (box is! RenderBox) return;
    final Offset pos = box.localToGlobal(Offset.zero);
    final double maxW = MediaQuery.of(context).size.width - 28;
    // 【第八十二轮】选「向上移」：气泡展开电影子分类时不再压到 Dock 栏。
    // 以 Dock 上沿为下界反推锚点，必要时整体向上挪；再给气泡一个
    // 不超过剩余空间的最大高度，内容超高就在气泡内部滚动。
    final double dockTop = MediaQuery.of(context).size.height -
        (76.0 + MediaQuery.of(context).padding.bottom);
    final double anchorTop = pos.dy + box.size.height + 8;
    const double bubbleFullH = 330;
    double upper = dockTop - bubbleFullH - 12;
    if (upper < 0) upper = 0;
    final double top = anchorTop.clamp(0.0, upper);
    double maxH = dockTop - top - 12;
    if (maxH < 160) maxH = 160;
    if (maxH > 420) maxH = 420;
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '筛选',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (ctx, _, __) => Stack(
        children: [
          Positioned(
            top: top,
            right: 14,
            child: Material(
              color: Colors.transparent,
              child: _FilterBubble(
                width: maxW.clamp(240.0, 340.0),
                maxHeight: maxH,
                brand: state.brand,
                initial: _filterMajor,
                movieSubs: kMainSections[0].tags,
                onApply: (String major, int section, int tag) {
                  setState(() => _filterMajor = major);
                  if (section == _section && tag == _tag) {
                    // 同栏目也强制刷新一次，保证「点热门」能回到推荐位
                    _load(reset: true);
                  } else if (section != _section) {
                    _changeSection(section);
                    if (tag > 0 && tag < kMainSections[section].tags.length) {
                      _changeTag(tag);
                    }
                  } else {
                    _changeTag(tag);
                  }
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _open(DoubanItem d, AppState state) {
    // 直达详情：框架立刻渲染，源在详情内异步解析，不等网络
    state.openDetail(douban: d);
    Navigator.of(context).push(elasticRoute(DetailPage(api: widget.api, prefs: widget.prefs)));
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final c = AppColors(state.darkMode);
    final base = state.baseUrl;
    // 换服务器地址时旧榜单自动失效
    HomeTabsStore.bind(base);
    // 【第三十六轮】按用户要求改回原来的 1 倍字体：撤销第三十五轮的
    // 字体缩放包裹，恢复系统默认缩放。
    return Column(
      children: [
        // 【第三十八轮】上半部：影视海报封面轮换图（对齐网页端首页
        // banner），自动轮播 + 指示点 + 点击直达详情。
        _HomeCarousel(
          items: _items.take(6).toList(),
          baseUrl: base,
          brand: state.brand,
          dark: state.darkMode,
          onTap: (d) => _open(d, state),
        ),
        // 轮换图与下半部影视之间的一行间隙：左边当前筛选结果，
        // 右边「筛选」按钮（原蓝色图标改成筛选），点击弹 tips 气泡。
        SizedBox(
          height: 42,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Icon(Icons.auto_awesome_rounded,
                    size: 14, color: state.brand),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _filterMajor == '热门'
                        ? '热门推荐'
                        : (_filterMajor == '电影' && _tag > 0
                            ? '电影 · ${_sec.tags[_tag.clamp(0, _sec.tags.length - 1)]}'
                            : _filterMajor),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: c.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600),
                  ),
                ),
                Builder(
                  builder: (btnCtx) => GestureDetector(
                    onTap: () => _showFilterBubble(btnCtx, state),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: state.brand.withOpacity(0.16),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                            color: state.brand.withOpacity(0.45), width: 1),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.filter_list_rounded,
                              size: 15, color: state.brand),
                          const SizedBox(width: 4),
                          Text('筛选',
                              style: TextStyle(
                                  color: state.brand,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600)),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        // 网格：旧版 AnimatedSwitcher 的 OpacityLayer 会切断玻璃采样，
        // 直接条件渲染，渲染树里只留 Luna 的层。
        Expanded(
          child: _loading
                ? Center(child: CircleLoading(text: '正在加载…', color: state.brand))
                : _error.isNotEmpty && _items.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error, style: TextStyle(color: c.hint, fontSize: 13)),
                            const SizedBox(height: 10),
                            GlassButton(
                              onPressed: () => _load(reset: true),
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      )
                    : Stack(
                        children: [
                          Positioned.fill(
                            child: NotificationListener<ScrollNotification>(
                            onNotification: (n) {
                              // 只有用户手指真正开始拖动，才解除恢复期保护
                              if (n is UserScrollNotification ||
                                  (n is ScrollUpdateNotification &&
                                      n.dragDetails != null)) {
                                _needsUserScroll = false;
                              }
                              if (n is ScrollUpdateNotification ||
                                  n is ScrollEndNotification) {
                                final m = n.metrics;
                                // 必须真的滚得动、且距底部 <=120 才续拉；
                                // extentAfter 比 pixels 比较更准，maxScrollExtent>0
                                // 避免首帧/内容不足一屏时无限误触发。
                                if (m.maxScrollExtent > 0 &&
                                    m.extentAfter <= 120) {
                                  _loadMore();
                                }
                              }
                              return false;
                            },
                            child: GridView.builder(
                        key: ValueKey('$_section:$_tag'),
                        controller: _scroll,
                        padding: EdgeInsets.fromLTRB(12, 6, 12, 34 + dockBottomInset(context)),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          childAspectRatio: 0.62,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 10,
                        ),
                        itemCount: _items.length,
                        itemBuilder: (_, i) {
                          final d = _items[i];
                          return ElasticIn(
                            delayMs: (i % 9) * 35,
                            child: GestureDetector(
                              onTap: () => _open(d, state),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(10),
                                      child: PosterImage(
                                        url: d.poster,
                                        baseUrl: base,
                                        fit: BoxFit.cover,
                                        badge: d.rate.isEmpty ? null : d.rate,
                                        badgeStyle: rateBadgeStyleFromIndex(state.rateBadgeStyle),
                                        badgeAccent: state.brand,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    d.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        color: c.textPrimary, fontSize: 12),
                                  ),
                                  if (d.year.isNotEmpty)
                                    Text(d.year,
                                        style: TextStyle(
                                            color: c.textSecondary, fontSize: 10)),
                                ],
                              ),
                            ),
                          );
                        },
                            ),
                          ),
                          ),
                          // 底部状态：加载更多 / 加载中 / 已加载全部 / 失败重试
                          Positioned(
                            bottom: 6,
                            left: 0,
                            right: 0,
                            child: Center(
                              child: GestureDetector(
                                onTap: _error.isNotEmpty
                                    ? _retry
                                    : (_noMore ? null : _loadMore),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (_loadingMore)
                                          const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child:
                                                CircularProgressIndicator(
                                                    strokeWidth: 2),
                                          ),
                                        if (_loadingMore)
                                          const SizedBox(width: 8),
                                        Text(
                                          _loadingMore
                                              ? (_pagingUnsupported
                                                  ? '正在从其他分类补充影视…'
                                                  : '正在拉取更多影视…')
                                              : (_error.isNotEmpty
                                                  ? '加载失败，点此重试'
                                                  : (_noMore
                                                      ? (_pagingUnsupported
                                                          ? '已加载全部（该接口不支持分页，已合并 $_supplementSources 个分类）'
                                                          : '已加载全部')
                                                      : (_pagingUnsupported
                                                          ? '服务端不支持分页 · 上拉继续补充其他分类'
                                                          : '上拉或点击加载更多 (第 ${_page + 1} 页)'))),
                                          style: TextStyle(
                                              color: _error.isNotEmpty
                                                  ? c.hint
                                                  : c.textSecondary,
                                              fontSize: 11),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
        ),
      ],
    );
  }
}


/// 补量池项：复用进程级 store 的公开类型，避免 State 重建后类型失效。
typedef _SourceItem = HomePoolItem;

/// 【第三十八轮】首页上半部：影视海报封面轮换图。
/// 对齐网页端首页 banner：大幅海报 + 底部渐变遮罩 + 片名/评分，
/// 4.5 秒自动轮播，可手动滑动，小圆点指示，点击直达详情。
/// 数据直接复用当前栏目已加载的榜单，不额外发请求（避免拖慢首屏）。
class _HomeCarousel extends StatefulWidget {
  final List<DoubanItem> items;
  final String baseUrl;
  final Color brand;
  final bool dark;
  final ValueChanged<DoubanItem> onTap;

  const _HomeCarousel({
    required this.items,
    required this.baseUrl,
    required this.brand,
    required this.dark,
    required this.onTap,
  });

  @override
  State<_HomeCarousel> createState() => _HomeCarouselState();
}

class _HomeCarouselState extends State<_HomeCarousel> {
  PageController? _ctrl;
  Timer? _timer;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _ctrl = PageController(viewportFraction: 0.94);
    _timer = Timer.periodic(const Duration(milliseconds: 4500), (_) {
      if (!mounted || widget.items.length < 2 || _ctrl == null) return;
      if (!_ctrl!.hasClients) return;
      final next = (_page + 1) % widget.items.length;
      _ctrl!.animateToPage(
        next,
        duration: const Duration(milliseconds: 520),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  @override
  void didUpdateWidget(covariant _HomeCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length && _page > 0) {
      _page = 0;
      if (_ctrl?.hasClients ?? false) _ctrl!.jumpToPage(0);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double h = (MediaQuery.of(context).size.height * 0.28)
        .clamp(170.0, 250.0);
    if (widget.items.isEmpty) {
      return SizedBox(
        height: h,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    widget.brand.withOpacity(0.36),
                    widget.brand.withOpacity(0.08),
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              alignment: Alignment.center,
              child: const Text('正在加载推荐…',
                  style: TextStyle(color: Colors.white70, fontSize: 13)),
            ),
          ),
        ),
      );
    }
    return SizedBox(
      height: h,
      child: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _ctrl,
              itemCount: widget.items.length,
              onPageChanged: (i) => setState(() => _page = i),
              itemBuilder: (_, i) {
                final d = widget.items[i];
                return GestureDetector(
                  onTap: () => widget.onTap(d),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          PosterImage(
                            url: d.poster,
                            baseUrl: widget.baseUrl,
                            fit: BoxFit.cover,
                          ),
                          const Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    Color(0x00000000),
                                    Color(0xB3000000),
                                  ],
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  stops: [0.42, 1.0],
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            left: 14,
                            right: 14,
                            bottom: 12,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        d.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 18,
                                            fontWeight: FontWeight.bold),
                                      ),
                                      if (d.year.isNotEmpty ||
                                          d.rate.isNotEmpty)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(top: 4),
                                          child: Text(
                                            [
                                              if (d.year.isNotEmpty) d.year,
                                              if (d.rate.isNotEmpty)
                                                '★ ${d.rate}',
                                            ].join('  ·  '),
                                            style: const TextStyle(
                                                color: Colors.white70,
                                                fontSize: 11),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: widget.brand.withOpacity(0.88),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: const Text('查看详情',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 11)),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 8,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(widget.items.length, (i) {
                final on = i == _page;
                return AnimatedContainer(
                  duration: const Duration(milliseconds: 260),
                  margin: const EdgeInsets.symmetric(horizontal: 2.5),
                  width: on ? 14 : 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: on
                        ? widget.brand
                        : Colors.white.withOpacity(0.34),
                    borderRadius: BorderRadius.circular(4),
                  ),
                );
              }),
            ),
          ),
        ],
      ),
    );
  }
}

/// 筛选 tips 气泡：默认「热门」；只有电影展开子分类，其他大分类
/// 直接切换。顶部小三角指向筛选按钮，浅白底 + 深色字，不受主题影响。
class _FilterBubble extends StatefulWidget {
  final double width;
  /// 【第八十二轮】气泡最大高度：不超过 Dock 上沿，超高内部滚动。
  final double maxHeight;
  final Color brand;
  final String initial;
  final List<String> movieSubs;
  final void Function(String major, int section, int tag) onApply;

  const _FilterBubble({
    required this.width,
    required this.maxHeight,
    required this.brand,
    required this.initial,
    required this.movieSubs,
    required this.onApply,
  });

  @override
  State<_FilterBubble> createState() => _FilterBubbleState();
}

class _FilterBubbleState extends State<_FilterBubble> {
  late String _major = widget.initial;

  // 大分类 → kMainSections 下标；热门 = 电影·热门，作为默认综合推荐。
  static const List<String> kMajors = <String>[
    '热门', '电影', '动漫', '电视剧', '综艺', '纪录片',
  ];
  static const Map<String, int> kSectionOf = <String, int>{
    '热门': 0, '电影': 0, '动漫': 2, '电视剧': 1, '综艺': 3, '纪录片': 4,
  };

  static const Color _bg = Color(0xFFF7F8FA);
  static const Color _ink = Color(0xFF1B1D24);
  static const Color _soft = Color(0xFF646A78);

  Widget _chip(String label, bool on, VoidCallback tap) => GestureDetector(
        onTap: tap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            color: on ? widget.brand : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: on ? widget.brand : const Color(0xFFD9DEE8),
                width: 1),
          ),
          child: Text(
            label,
            style: TextStyle(
                color: on ? Colors.white : _ink,
                fontSize: 12,
                fontWeight: on ? FontWeight.w600 : FontWeight.normal),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // 小三角
        Padding(
          padding: const EdgeInsets.only(right: 26),
          child: CustomPaint(
            size: const Size(14, 8),
            painter: _TrianglePainter(_bg),
          ),
        ),
        Container(
          width: widget.width,
          // 【第八十二轮】气泡整体不超过「锚点到 Dock 上沿」的剩余空间，
          // 超高时内部滚动，绝不再盖住 Dock 栏。
          constraints: BoxConstraints(maxHeight: widget.maxHeight),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: _bg,
            borderRadius: BorderRadius.circular(14),
            boxShadow: const [
              BoxShadow(
                  color: Color(0x33000000), blurRadius: 18, offset: Offset(0, 6)),
            ],
          ),
          child: SingleChildScrollView(
            child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: const [
                  Icon(Icons.filter_list_rounded, size: 15, color: _soft),
                  SizedBox(width: 6),
                  Text('按大分类筛选',
                      style: TextStyle(
                          color: _ink, fontSize: 13, fontWeight: FontWeight.bold)),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: kMajors.map((m) {
                  return _chip(m, _major == m, () {
                    setState(() => _major = m);
                    final sec = kSectionOf[m] ?? 0;
                    widget.onApply(m, sec, 0);
                    // 电影要留在气泡里继续选子分类；其他大分类点完即关
                    if (m != '电影') Navigator.of(context).pop();
                  });
                }).toList(),
              ),
              if (_major == '电影') ...[
                const SizedBox(height: 12),
                const Text('电影子分类',
                    style: TextStyle(color: _soft, fontSize: 11)),
                const SizedBox(height: 7),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 132),
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: 7,
                      runSpacing: 7,
                      children: List.generate(widget.movieSubs.length, (i) {
                        final sub = widget.movieSubs[i];
                        return _chip(sub, false, () {
                          widget.onApply('电影', 0, i);
                          Navigator.of(context).pop();
                        });
                      }),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    widget.onApply('热门', 0, 0);
                    Navigator.of(context).pop();
                  },
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    child: Text('重置为热门',
                        style:
                            TextStyle(color: Color(0xFF2F6BFF), fontSize: 12)),
                  ),
                ),
              ),
            ],
          ),
          ),
        ),
      ],
    );
  }
}

class _TrianglePainter extends CustomPainter {
  final Color color;
  const _TrianglePainter(this.color);
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = color..style = PaintingStyle.fill;
    final path = Path()
      ..moveTo(0, size.height)
      ..lineTo(size.width / 2, 0)
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(path, p);
  }
  @override
  bool shouldRepaint(covariant _TrianglePainter old) => old.color != color;
}
