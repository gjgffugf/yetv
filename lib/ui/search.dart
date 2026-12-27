import 'package:flutter/material.dart';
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

class SearchPage extends StatefulWidget {
  final Api api;
  final Prefs prefs;
  const SearchPage({super.key, required this.api, required this.prefs});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _ctrl = TextEditingController();
  bool _loading = false;
  String _error = '';
  List<String> _history = [];
  /// 异步从豆瓣补全的评分：title → 真实分数
  final Map<String, String> _extraRates = <String, String>{};
  int _rateGen = 0;

  @override
  void initState() {
    super.initState();
    final st = context.read<AppState>();
    _ctrl.text = st.keyword;
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    _history = await widget.prefs.searchHistory;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit(String q, {bool force = false}) async {
    final query = q.trim();
    if (query.isEmpty) return;
    final st = context.read<AppState>();
    st.keyword = query;
    // 切回页面时复用结果，不重载
    if (!force && st.submitted == query && st.loadedQuery == query) {
      st.submitted = query;
      return;
    }
    await widget.prefs.addSearchHistory(query);
    await _loadHistory();
    setState(() {
      _loading = true;
      _error = '';
    });
    st.submitted = query;
    try {
      final groups = await widget.api.searchGrouped(query, merge: st.mergeSearch);
      st.setSearchResult(query, groups);
      setState(() => _loading = false);
      // /api/search 实测：每条都带 douban_id，但 rate 为空。
      // 优先用 id 精确查豆瓣评分，查不到再退回按片名搜；补不到就不画
      // 空角标（不编造数字）。异步执行，不阻塞列表展示。
      final gen = ++_rateGen;
      if (groups.any((g) => g.rate.isEmpty)) {
        // ignore: unawaited_futures
        widget.api.lookupRatesForGroups(groups).then((m) {
          if (!mounted || gen != _rateGen || m.isEmpty) return;
          setState(() => _extraRates.addAll(m));
        });
      }
    } catch (e) {
      if (!mounted) return; // 会话过期时根组件会切登录页，本页可能已销毁
      final msg = e.toString();
      setState(() {
        _loading = false;
        // 【第三十六轮】过期/非 JSON 响应已经有中文可读文案，
        // 不再拼成 "搜索失败：FormatException: Unexpected character…"。
        _error = msg.toLowerCase().contains('timeout')
            ? '搜索超时'
            : (e is SessionExpiredException || e is ApiResponseException)
                ? msg
                : '搜索失败：$msg';
      });
    }
  }

  void _open(SearchGroup g, AppState st) {
    st.openDetail(group: g);
    Navigator.of(context).push(elasticRoute(DetailPage(api: widget.api, prefs: widget.prefs)));
  }

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    final c = AppColors(st.darkMode);
    final showHistory = st.submitted.isEmpty && !_loading;
    // 【第三十六轮】改回 1 倍字体，撤销 1.5 倍缩放包裹。
    return Column(
      children: [
        // 搜索框
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: TextField(
            controller: _ctrl,
            textInputAction: TextInputAction.search,
            onSubmitted: (v) => _submit(v),
            onChanged: (v) => st.keyword = v,
            style: TextStyle(color: c.textPrimary, fontSize: 14),
            decoration: InputDecoration(
              hintText: '搜索影视名称…',
              hintStyle: TextStyle(color: c.textSecondary, fontSize: 13),
              prefixIcon: Icon(Icons.search, color: c.textSecondary, size: 20),
              // 必须固定尺寸：suffixIcon 的松弛约束会把任意自适应按钮拉满
              suffixIcon: SizedBox(
                width: 40,
                height: 40,
                child: GlassIconButton(
                  icon: Icon(Icons.arrow_forward_rounded,
                      color: st.brand, size: 20),
                  onPressed: () => _submit(_ctrl.text),
                  padding: const EdgeInsets.all(6),
                ),
              ),
              filled: true,
              fillColor: Colors.white.withOpacity(0.10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),

        // 搜索历史（搜索时隐藏）
        if (showHistory && _history.isNotEmpty)
          // 【第八十二轮】搜索历史改自适应流式布局：字数不一也能完整显示，
          // 多了自动换行，不再挤在固定 40 高的一行横向列表里。
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: List<Widget>.generate(_history.length, (i) =>
                        GlassCard(
                          radius: 16,
                          blur: 0,
                          centerContent: true,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 7),
                          onTap: () {
                            _ctrl.text = _history[i];
                            _submit(_history[i]);
                          },
                          child: Text(_history[i],
                              style: const TextStyle(fontSize: 11)),
                        )),
                  ),
                ),
                const SizedBox(width: 6),
                GlassIconButton(
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: () async {
                    await widget.prefs.clearSearchHistory();
                    _loadHistory();
                  },
                ),
              ],
            ),
          ),

        Expanded(
          child: _loading
              ? Center(child: CircleLoading(text: '搜索中…', color: st.brand))
              : _error.isNotEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error, style: TextStyle(color: c.hint, fontSize: 13)),
                          const SizedBox(height: 10),
                          GlassButton(
                            onPressed: () => _submit(_ctrl.text, force: true),
                            child: const Text('重试'),
                          ),
                        ],
                      ),
                    )
                  : st.groups.isEmpty
                      ? Center(
                          child: Text(
                            st.submitted.isEmpty ? '输入关键词开始搜索' : '没有找到相关影视',
                            style: TextStyle(color: c.textSecondary, fontSize: 13),
                          ),
                        )
                      : GridView.builder(
                          padding: EdgeInsets.fromLTRB(12, 8, 12, 12 + dockBottomInset(context)),
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            childAspectRatio: 0.62,
                            crossAxisSpacing: 8,
                            mainAxisSpacing: 10,
                          ),
                          itemCount: st.groups.length,
                          itemBuilder: (_, i) {
                            final g = st.groups[i];
                            return ElasticIn(
                              delayMs: (i % 9) * 35,
                              child: GestureDetector(
                                onTap: () => _open(g, st),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(10),
                                        child: PosterImage(
                                          url: g.poster,
                                          baseUrl: st.baseUrl,
                                          fit: BoxFit.cover,
                                          // 右上角评分角标：优先站点自带评分，
                                          // 否则用异步补全的真实分数；都没有
                                          // 就不画空旗（只有星星没数字很突兀）。
                                          badge: g.rate.isNotEmpty
                                              ? g.rate
                                              : _extraRates[g.title],
                                          badgeStyle: rateBadgeStyleFromIndex(st.rateBadgeStyle),
                                          badgeAccent: st.brand,
                                          sourceBadge: g.sourceCount > 1
                                              ? '${g.sourceCount}源'
                                              : null,
                                          // 【第六十六轮补丁】同名合并后 ACG 变体
                                          // 不会单独出卡片，右下角标出来源名。
                                          sourceName: g.variants
                                                  .any((v) =>
                                                      v.source == 'acgbibi')
                                              ? 'ACG 精品'
                                              : null,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 5),
                                    Text(
                                      g.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          color: c.textPrimary, fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
        ),
      ],
    );
  }
}
