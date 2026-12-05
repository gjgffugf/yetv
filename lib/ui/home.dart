import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/prefs.dart';
import '../state/app_state.dart';
import 'widgets.dart';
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
  final _scroll = ScrollController();

  static const _pageSize = 24;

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

  String _cacheKey() => '${_sec.type}:$_tagName:$_page';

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
      setState(() {
        _items.addAll(added);
        _loading = false;
        _loadingMore = false;
        _emptyPages = apiEmpty ? _emptyPages + 1 : 0;
        if (_emptyPages >= 2) _noMore = true;
      });
      _maybeAutoFill();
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
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = e.toString().toLowerCase().contains('timeout')
            ? '加载超时，可点下方按钮重试'
            : '加载失败：$e';
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || _error.isNotEmpty || _noMore) return;
    if (_page >= 20) return;
    final now = DateTime.now();
    if (now.difference(_lastLoadMoreAt) < const Duration(milliseconds: 350)) {
      return;
    }
    _lastLoadMoreAt = now;
    _page++;
    await _load(reset: false);
  }

  /// 数据不足以撑满一屏时（截图里只有 7 条、下面一大片空白），
  /// 列表根本滚不动 → scroll listener 永远不触发 → 看起来「没有续加载」。
  /// 这里在布局完成后主动补页，直到能滚动或接口返回空。
  void _maybeAutoFill() {
    if (_noMore || _loading || _loadingMore || _error.isNotEmpty || _page >= 20) {
      return;
    }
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
                          // 底部状态：始终显示「加载更多 / 加载中 / 已加载全部」
                          Positioned(
                            bottom: 6,
                            left: 0,
                            right: 0,
                            child: Center(
                              child: GestureDetector(
                                onTap: _noMore ? null : _loadMore,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_loadingMore)
                                      const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2),
                                      ),
                                    if (_loadingMore)
                                      const SizedBox(width: 8),
                                    Text(
                                      _loadingMore
                                          ? '正在拉取更多影视…'
                                          : (_noMore
                                              ? '已加载全部'
                                              : '上拉或点击加载更多'),
                                      style: TextStyle(
                                          color: c.textSecondary,
                                          fontSize: 11),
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
