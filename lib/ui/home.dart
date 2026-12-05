import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/prefs.dart';
import '../state/app_state.dart';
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
  int _page = 0;
  final List<DoubanItem> _items = [];
  bool _loading = false;
  bool _loadingMore = false;
  int _emptyPages = 0;    // 连续「接口返回空列表」计数，2 次才判定到底
  DateTime _lastLoadMoreAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _noMore = false;
  String _error = '';
  int _generation = 0; // 竞态保护：切栏目时丢弃旧请求的结果
  String _lastResult = '尚未请求';
  int _dupPages = 0; // 连续「返回数据但全重复」的页数
  String _diag = '';
  /// 已实测：服务端 /api/douban 忽略 start 与 page，永远回同一页。
  /// 置位后不再傻翻页，改走「大 page_size 试探 + 轮转其他子栏目补量」。
  bool _pagingUnsupported = false;
  bool _bigPageTried = false;
  int _supplementCursor = 0;
  bool _supplementing = false;
  int _supplementSources = 0;
  /// 补量池：跨全部大栏目的所有 (type, tag)，服务端不支持分页时轮转用
  List<_SourceItem>? _pool;
  final _scroll = ScrollController();

  // 与网页端抓包一致（limit=25），start 按 25 步进，避免边界重复
  static const _pageSize = 25;

  MainSection get _sec => kMainSections[_section];
  String get _tagName =>
      _sec.tags.isEmpty ? '热门' : _sec.tags[_tag.clamp(0, _sec.tags.length - 1)];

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
      for (final String t in sec.tags) {
        if (sec.type == _sec.type && t == _tagName) continue;
        p.add(_SourceItem(sec.type, t));
      }
    }
    _pool = p;
    return p;
  }

  String _cacheKey() => '${_sec.type}:$_tagName:$_page';

  /// 生成一段可直接复制发给开发者的诊断文本。用户不需要懂接口，
  /// 只需点「复制诊断信息」粘贴过来，就能判断是分页参数、代理缓存
  /// 还是网络问题。
  void _updateDiag(String result) {
    final start = _page * _pageSize;
    _diag = [
      'YETV PLUS 首页加载诊断',
      '服务器: ${context.read<AppState>().baseUrl}',
      '数据源: ${context.read<AppState>().doubanProxyEnabled ? "直连豆瓣 CDN 代理（rexxar recent_hot，start/limit 生效）" : "站点 /api/douban（服务端忽略分页）"}',
      '接口: ${context.read<AppState>().doubanProxyEnabled ? "rexxar/api/v2/subject/recent_hot/{kind}" : "/api/douban"}',
      '栏目: ${_sec.name}  type=${_sec.type}  tag=$_tagName',
      '分页: page=$_page  page_size=$_pageSize  start=$start  page参数=${_page + 1}',
      '已加载: ${_items.length} 条',
      '最近一次: $result',
      '连续重复页: $_dupPages  已判到底: $_noMore',
      '服务端分页: ${_pagingUnsupported ? "不支持（start/page/page_start/page_limit 四组均返回同一页，已实测）" : "未判定"}',
      '数据源: ${context.read<AppState>().doubanProxyEnabled ? "直连豆瓣 CDN 代理" : "站点 /api/douban"}',
      '补量: 已尝试 $_supplementSources 个来源 / 池 ${_poolItems.length} 项 / page_size=100 ${_bigPageTried ? "已试" : "未试"}',
      '时间: ${DateTime.now()}',
    ].join('\n');
  }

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

  Future<void> _copyDiag() async {
    await Clipboard.setData(ClipboardData(text: _diag));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('诊断信息已复制，直接粘贴发给开发者即可'),
          duration: Duration(seconds: 2)),
    );
  }

  Future<void> _load({bool reset = true, String? fallbackTag}) async {
    final gen = ++_generation;
    final tag = fallbackTag ?? _tagName;
    final type = _sec.type;
    if (reset) {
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
      final list = await widget.api.douban(type, tag,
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
      final String result = apiEmpty
          ? '接口返回空列表'
          : '返回 ${list.length} 条 / 新增 ${added.length} 条'
              '${added.isEmpty ? "（疑似重复页，服务端可能忽略 start/page）" : ""}';
      _lastResult = result;
      setState(() {
        _items.addAll(added);
        _loading = false;
        _loadingMore = false;
        _emptyPages = apiEmpty ? _emptyPages + 1 : 0;
        // 重复页不判死：交给 _supplement() 从其他子栏目补内容。
        // 只有「接口真的返回空」且没有补量来源时才算到底。
        if (_emptyPages >= 2 && !_pagingUnsupported) _noMore = true;
      });
      _updateDiag(result);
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
      _lastResult = '异常: $e';
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = e.toString().toLowerCase().contains('timeout')
            ? '加载超时，可点下方「重试」'
            : '加载失败：$e';
      });
      _updateDiag(_lastResult);
    }
  }

  Future<void> _loadMore() async {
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
      _supplementing = false;
    }
  }

  Future<void> _fetchSupplement({
    required String type,
    required String tag,
    required int limit,
    required String label,
  }) async {
    if (!mounted) return;
    setState(() => _loadingMore = true);
    try {
      final list = await widget.api.douban(type, tag,
          limit: limit, start: 0);
      if (!mounted) return;
      final known = _items.map((e) => e.id).toSet();
      final added = list.where((e) => !known.contains(e.id)).toList();
      // page_size=100 也只回同一批 ⇒ 服务端连 page_size 都忽略，
      // 等于一份写死的快照。直接判定「不支持分页」，省掉之后必然
      // 重复的一次翻页请求（Cloudflare 链路慢，少一个请求很值）。
      if (label.startsWith('page_size=100') && added.isEmpty) {
        _pagingUnsupported = true;
      }
      _lastResult = '$label 返回 ${list.length} 条 / 新增 ${added.length} 条'
          '${added.isEmpty ? "（服务端忽略该参数）" : ""}';
      setState(() {
        _items.addAll(added);
        _loadingMore = false;
      });
      _updateDiag(_lastResult);
    } catch (e) {
      _lastResult = '$label 异常: $e';
      if (mounted) setState(() => _loadingMore = false);
      _updateDiag(_lastResult);
    }
    // 补完若仍不满一屏，继续自动补；满屏则等用户上拉
    _maybeAutoFill();
  }

  /// 数据不足以撑满一屏时（截图里只有 7 条、下面一大片空白），
  /// 列表根本滚不动 → scroll listener 永远不触发 → 看起来「没有续加载」。
  /// 这里在布局完成后主动补页，直到能滚动或接口返回空。
  void _maybeAutoFill() {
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

  void _changeSection(int i) {
    if (_section == i) return;
    setState(() {
      _section = i;
      _tag = 0;
    });
    _load(reset: true);
  }

  void _changeTag(int i) {
    if (_tag == i) return;
    setState(() => _tag = i);
    _load(reset: true);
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
    return Column(
      children: [
        // 大栏目
        SizedBox(
          height: 44,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            itemCount: kMainSections.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final active = i == _section;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: GlassCard(
                  radius: 20,
                  blur: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  color: active ? state.brand.withOpacity(0.22) : null,
                  onTap: () => _changeSection(i),
                  child: Text(
                    kMainSections[i].name,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: state.darkMode
                          ? Colors.white
                          : (active ? Colors.white : c.textSecondary),
                      fontSize: active ? 15 : 14,
                      fontWeight: active ? FontWeight.bold : FontWeight.normal,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        // 子栏目
        SizedBox(
          height: 38,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            itemCount: _sec.tags.length,
            separatorBuilder: (_, __) => const SizedBox(width: 6),
            itemBuilder: (_, i) {
              final active = i == _tag;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: GlassCard(
                  radius: 18,
                  blur: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  color: active ? state.brand.withOpacity(0.26) : null,
                  onTap: () => _changeTag(i),
                  child: Text(
                    _sec.tags[i],
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      color: state.darkMode
                              ? Colors.white
                              : (active ? Colors.white : c.textSecondary),
                    ),
                  ),
                ),
              );
            },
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
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 34),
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
                                        badgeStyle: RateBadgeStyle.fromIndex(
                                            state.rateBadgeStyle),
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
                                    if (_error.isNotEmpty || _pagingUnsupported)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: _copyDiag,
                                          child: Text(
                                            '复制诊断信息（含分页实测结论）',
                                            style: TextStyle(
                                                color: state.brand,
                                                fontSize: 10,
                                                decoration:
                                                    TextDecoration.underline),
                                          ),
                                        ),
                                      ),
                                    if (_error.isEmpty && !_pagingUnsupported)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Text(
                                          '已 ${_items.length} 条 · $_lastResult',
                                          style: TextStyle(
                                              color: c.textSecondary
                                                  .withOpacity(0.7),
                                              fontSize: 9),
                                        ),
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


/// 补量池的一项（大栏目 type + 子标签 tag）。
class _SourceItem {
  final String type;
  final String tag;
  const _SourceItem(this.type, this.tag);
}
