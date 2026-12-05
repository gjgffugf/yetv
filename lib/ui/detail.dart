import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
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
  int _variant = 0;
  DetailInfo _info = const DetailInfo();
  bool _loading = true;
  bool _switching = false;
  String _error = '';
  String _lockedPoster = ''; // 切源不换海报
  int _segStart = 0;
  bool _asc = true;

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

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final st = context.read<AppState>();
    final g = st.navGroup;
    if (g != null && g.variants.isNotEmpty) {
      _variants = g.variants;
      _variant = st.navVariantIndex.clamp(0, g.variants.length - 1);
      _info = DetailInfo(item: g.best, episodes: g.best.episodes);
      _lockPoster();
      setState(() => _loading = false);
      if (_episodes.isEmpty) await _fetchDetail();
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
  }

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
    setState(() => _info = d);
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
  }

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
    )));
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
                        // 海报 + 简介（切源有过渡）
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 220),
                          child: Row(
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
                                    if (_info.item.rate.isNotEmpty)
                                      Text('评分 ${_info.item.rate}',
                                          style: TextStyle(
                                              color: c.hint, fontSize: 12)),
                                    const SizedBox(height: 6),
                                    Text(
                                      _info.item.desc.isNotEmpty
                                          ? _info.item.desc
                                          : '暂无简介',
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
                        ),
                        const SizedBox(height: 14),

                        // 源切换条
                        if (_variants.length > 1)
                          SizedBox(
                            height: 40,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: _variants.length,
                              separatorBuilder: (_, __) => const SizedBox(width: 6),
                              itemBuilder: (_, i) {
                                final v = _variants[i];
                                final active = i == _variant;
                                return GestureDetector(
                                  onTap: () => _switchSource(i),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 300),
                                    curve: Curves.easeOutBack,
                                    padding: const EdgeInsets.symmetric(horizontal: 12),
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: active
                                          ? st.brand.withOpacity(0.28)
                                          : c.surface.withOpacity(0.7),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                          color: active ? st.brand : Colors.transparent),
                                    ),
                                    child: Text(
                                      '${v.source.isEmpty ? v.key : v.source} · ${v.episodes.length}集',
                                      style: TextStyle(
                                        color: active ? Colors.white : c.textSecondary,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        const SizedBox(height: 10),

                        // 分段 + 正序/倒序
                        Row(
                          children: [
                            Expanded(
                              child: segCount > 1
                                  ? SizedBox(
                                      height: 36,
                                      child: ListView.separated(
                                        scrollDirection: Axis.horizontal,
                                        itemCount: segCount,
                                        separatorBuilder: (_, __) =>
                                            const SizedBox(width: 6),
                                        itemBuilder: (_, s) => GlassCard(
                                          radius: 12,
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 12, vertical: 7),
                                          color: s == seg
                                              ? st.brand.withOpacity(0.26)
                                              : null,
                                          onTap: () =>
                                              setState(() => _segStart = s * segSize),
                                          child: Text(
                                            '${s * segSize + 1}-${((s + 1) * segSize).clamp(0, eps.length)}集',
                                            style: const TextStyle(fontSize: 11),
                                          ),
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
                                    _asc ? Icons.arrow_downward : Icons.arrow_upward,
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

                        // 选集网格（切源淡入）
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          child: _loading || _switching
                              ? SizedBox(
                                  height: 180,
                                  child: Center(
                                      child: CircleLoading(
                                          text: '正在解析剧集…', color: st.brand)),
                                )
                              : _error.isNotEmpty
                                  ? Padding(
                                      padding: const EdgeInsets.all(20),
                                      child: Text(_error,
                                          style: TextStyle(color: c.hint, fontSize: 13)),
                                    )
                                  : LayoutBuilder(builder: (ctx, box) {
                                      // 按可用宽度算列数与按钮宽度，右侧不再留一缺列；
                                      // 最后一排补足同款玻璃占位，整排填满。
                                      const spacing = 8.0;
                                      final cols = ((box.maxWidth + spacing) /
                                              (52 + spacing))
                                          .floor()
                                          .clamp(1, 12);
                                      final itemW = (box.maxWidth -
                                              (cols - 1) * spacing) /
                                          cols;
                                      final pad =
                                          (cols - indices.length % cols) % cols;
                                      return Wrap(
                                        key: ValueKey('$_variant:$seg:$_asc'),
                                        spacing: spacing,
                                        runSpacing: 8,
                                        children: [
                                          ...indices.map((i) {
                                            return SizedBox(
                                              width: itemW,
                                              child: FutureBuilder<double>(
                                                future: widget.prefs.getProgress(
                                                    _base.videoKey, i),
                                                builder: (_, snap) {
                                                  final p = snap.data ?? 0.0;
                                                  return GestureDetector(
                                                    onTap: () => _play(i),
                                                    child: Container(
                                                      width: itemW,
                                                      height: 40,
                                                      decoration: BoxDecoration(
                                                        borderRadius:
                                                            BorderRadius.circular(8),
                                                        border: Border.all(
                                                          color: p > 0
                                                              ? const Color(0xFFFFD54F)
                                                              : Colors.white12,
                                                          width: p > 0 ? 1.6 : 1,
                                                        ),
                                                      ),
                                                      child: GlassCard(
                                                        radius: 8,
                                                        padding: EdgeInsets.zero,
                                                        color: c.surfaceLight
                                                            .withOpacity(0.7),
                                                        child: Stack(
                                                          alignment: Alignment.center,
                                                          children: [
                                                            if (p > 0 && p < 1)
                                                              Positioned.fill(
                                                                child: Align(
                                                                  alignment:
                                                                      Alignment.centerLeft,
                                                                  child:
                                                                      FractionallySizedBox(
                                                                    widthFactor: p,
                                                                    child: Container(
                                                                      decoration:
                                                                          BoxDecoration(
                                                                        color: st.brand
                                                                            .withOpacity(
                                                                                0.35),
                                                                        borderRadius:
                                                                            BorderRadius.circular(
                                                                                7),
                                                                      ),
                                                                    ),
                                                                  ),
                                                                ),
                                                              ),
                                                            Text('${i + 1}',
                                                                style: TextStyle(
                                                                    color: c.textPrimary,
                                                                    fontSize: 12)),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  );
                                                },
                                              ),
                                            );
                                          }),
                                          // 补齐最后一排，视觉上不再「缺一排」
                                          ...List.generate(
                                            pad,
                                            (_) => SizedBox(
                                              width: itemW,
                                              height: 40,
                                              child: GlassCard(
                                                radius: 8,
                                                padding: EdgeInsets.zero,
                                                child: const SizedBox.expand(),
                                              ),
                                            ),
                                          ),
                                        ],
                                      );
                                    }),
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
