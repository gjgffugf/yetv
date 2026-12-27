import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../core/acgbibi_source.dart';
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

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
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
      setState(() => _loading = false);
      if (_episodes.isEmpty) await _fetchDetail();
      // 【第七十七轮】进详情页就解析精品线路集数，不用等用户切到该源。
      unawaited(_prefetchAcgEpisodes());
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
  }

  /// 【第七十七轮】进入详情页即后台解析 ACG 精品线路集数并回填按钮，
  /// 不阻塞首屏；切源时 `episodes` 已非空，无需再等一次网络往返。
  Future<void> _prefetchAcgEpisodes() async {
    for (int i = 0; i < _variants.length; i++) {
      final VideoItem v = _variants[i];
      if (v.key != AcgbibiSource.key && v.source != AcgbibiSource.key) continue;
      if (v.episodes.isNotEmpty) continue;
      try {
        final DetailInfo d = await widget.api.detail(v);
        if (!mounted || d.episodes.isEmpty || i >= _variants.length) continue;
        setState(() {
          _variants[i] = _variants[i].copyWith(episodes: d.episodes);
          if (i == _variant) {
            _info = DetailInfo(item: _info.item, episodes: d.episodes);
          }
        });
      } catch (_) {}
    }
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
  }

  /// 【第七十二轮】详情页直接复制 ACG 源报错信息，不用回设置页抓诊断。
  /// 把标题、变体、索引/验证状态与适配器三段诊断打包，发开发者即可对准。
  Future<void> _copyAcgReport() async {
    final VideoItem v = _variants.isEmpty
        ? const VideoItem()
        : _variants[_variant];
    final String report = <String>[
      'YETVPlus ACG 源报错',
      '标题: $_title',
      '当前源: ${v.key} / id: ${v.id} / 集数: ${v.episodes.length}',
      '全站索引: ${AcgbibiSource.exportIndex().length} 条',
      '精确绑定: ${AcgbibiSource.boundIdCount} 条',
      '衍生标识: ${AcgbibiSource.variantTagOf(_title)}',
      '绑定剧名: ${AcgbibiSource.boundVodName.isEmpty ? '无' : AcgbibiSource.boundVodName}',
      'cookie: ${AcgbibiSource.cookie.isEmpty ? '无' : '有'} / '
          'needsVerify: ${AcgbibiSource.needsVerify} / '
          'webFetch: ${AcgbibiSource.webFetch == null ? '否' : '是'}',
      '--- lastDiagnosis ---',
      AcgbibiSource.lastDiagnosis,
      '--- 精确绑定 ---',
      AcgbibiSource.lastBindTrace,
      '--- lastEpisodesTrace ---',
      AcgbibiSource.lastEpisodesTrace,
      '--- lastDiscoverTrace ---',
      AcgbibiSource.lastDiscoverTrace,
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: report));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已复制 ACG 源报错信息，发给开发者即可')),
      );
    }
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
                                            '${sourceDisplayName(v.key, v.source, st.sourceNames)} · ${v.episodes.length}集',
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
                        // 【第七十二轮】ACG 源 0 集时，详情页直接给报错入口
                        if (_variants.any((v) => v.key == AcgbibiSource.key))
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Row(children: [
                              Expanded(
                                child: Text(
                                  'ACG 精品仍是 0 集？点右侧复制诊断信息发开发者',
                                  style: TextStyle(
                                      color: c.textSecondary, fontSize: 10),
                                ),
                              ),
                              GlassTextButton(
                                onPressed: _copyAcgReport,
                                child: const Text('复制报错信息',
                                    style: TextStyle(fontSize: 11)),
                              ),
                            ]),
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
