import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/prefs.dart';
import '../core/download_service.dart';
import '../core/m3u8_ad_filter.dart';
import '../state/app_state.dart';
import 'widgets.dart';
import 'theme.dart';
import 'glass/glass_widgets.dart';
import 'magic_loading.dart';

/// 播放页：顶部 16:9 小窗 → 点全屏按钮才横屏；控制条完全自绘；
/// 锁定后仅显示锁定按钮 + 底部进度条（含浅白缓存层），双击不再暂停。
class PlayerPage extends StatefulWidget {
  final Api api;
  final Prefs prefs;
  final String title;
  final String poster;
  final String videoKey;
  final String source;
  final List<String> episodes;
  final int index;
  final List<VideoItem> variants;
  final int variantIndex;
  /// 离线播放：直接播本地 mp4，不走网络/选集/源切换
  final bool offline;
  final String localPath;

  const PlayerPage({
    super.key,
    required this.api,
    required this.prefs,
    required this.title,
    required this.poster,
    required this.videoKey,
    required this.source,
    required this.episodes,
    required this.index,
    required this.variants,
    required this.variantIndex,
    this.offline = false,
    this.localPath = '',
  });

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  VideoPlayerController? _ctrl;
  int _index = 0;
  int _variant = 0;
  String _playUrl = '';
  List<String> _episodes = [];
  bool _fullscreen = false;
  bool _locked = false;
  bool _controls = true;
  bool _buffering = true;
  String _step = '正在解析地址…';
  int _speedBps = 0;
  Timer? _hideTimer;
  Timer? _saveTimer;
  StreamSubscription? _netSub;
  /// 当前播放倍速；长按临时切到 2.0 倍并在顶部显示
  double _playbackSpeed = 1.0;
  String _speedBanner = '';
  bool _showSpeedMenu = false;
  Timer? _bannerTimer;
  static const double _longPressSpeed = 2.0;
  static const List<double> _speedOptions = <double>[
    0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0,
  ];
  static const _channel = MethodChannel('com.yetvplus.nativeapp/system');
  /// 观看记录去重：同一片同一集只写一次，避免 5 秒定时器反复写磁盘
  int _lastWrittenEpisode = -1;

  @override
  void initState() {
    super.initState();
    _index = widget.index;
    _variant = widget.variantIndex;
    _episodes = widget.episodes;
    _playUrl = widget.offline
        ? widget.localPath
        : (_episodes.isNotEmpty
            ? _episodes[_index.clamp(0, _episodes.length - 1)]
            : '');
    if (widget.offline) {
      _start();
    } else {
      _checkNetworkThenStart();
      // 根因修复：此前 putWatchRecord 从未被调用，观看记录永远是空的。
      // 进播放页立刻记一条，切集时再更新，返回「我的」页即可见。
      _writeWatchRecord();
      _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _saveProgress());
    }
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  }

  Future<void> _checkNetworkThenStart() async {
    try {
      final res = await Connectivity().checkConnectivity();
      final mobile = res.any((e) => e == ConnectivityResult.mobile);
      if (mobile && mounted) {
        final go = await showDialog<bool>(
          context: context,
          builder: (_) => AlertDialog(
            title: const Text('移动数据提醒'),
            content: const Text('当前使用的是移动数据，播放会消耗流量，是否继续？'),
            actions: [
              GlassTextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消')),
              GlassTextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('继续播放')),
            ],
          ),
        );
        if (go != true) {
          if (mounted) Navigator.of(context).pop();
          return;
        }
      }
    } catch (_) {}
    await _start();
  }

  Future<void> _start() async {
    if (_playUrl.isEmpty) {
      setState(() {
        _buffering = false;
        _step = '没有可播放的地址';
      });
      return;
    }
    setState(() {
      _buffering = true;
      _step = widget.offline ? '正在打开本地文件…' : '正在缓冲…';
    });
    final old = _ctrl;
    _ctrl?.removeListener(_onTick);

    // 【第二十八轮】在线 m3u8 默认去广告（无开关）：按网页端
    // filterAdsFromM3U8 的规则过滤分片，写成 URL 已绝对化的本地清单
    // 再交给播放器。_playUrl 保持原始地址，下载按钮仍拿得到源 URL。
    String playUrl = _playUrl;
    if (!widget.offline && playUrl.contains('.m3u8')) {
      if (mounted) setState(() => _step = '正在去除广告分片…');
      playUrl = await M3u8AdFilter.prepare(playUrl);
    }

    // 离线播放用 file controller；在线才走 networkUrl + UA/Referer
    final c = widget.offline
        ? VideoPlayerController.file(File(widget.localPath))
        : VideoPlayerController.networkUrl(
            Uri.parse(playUrl),
            httpHeaders: const {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36',
              'Referer': 'https://ytv.ffurry.cc.cd/',
            },
          );
    _ctrl = c;
    c.addListener(_onTick);
    try {
      await c.initialize();
      await c.play();
      // 续播：2%~95% 才跳（离线本地文件不写观看记录）
      if (!widget.offline) {
        final p = await widget.prefs.getProgress(widget.videoKey, _index);
        if (p > 0.02 && p < 0.95 && c.value.duration.inMilliseconds > 0) {
          await c.seekTo(Duration(
              milliseconds: (c.value.duration.inMilliseconds * p).round()));
        }
      }
      if (mounted) {
        setState(() {
          _buffering = false;
          _step = '';
        });
        _resetHideTimer();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _buffering = false;
          _step = '播放失败：$e';
        });
      }
    }
    await old?.dispose();
  }

  void _onTick() {
    if (!mounted) return;
    final v = _ctrl!.value;
    final buffering = v.isBuffering || (!v.isInitialized && _playUrl.isNotEmpty);
    if (buffering != _buffering && !v.hasError) {
      _buffering = buffering;
      _step = buffering ? (widget.offline ? '正在读取本地文件…' : '正在缓冲…') : '';
    }
    // 近似网速（用缓冲位置相对播放位置的增长）
    if (v.isInitialized && v.duration.inMilliseconds > 0) {
      final bufferedMs = v.buffered.isEmpty
          ? 0
          : v.buffered.last.end.inMilliseconds;
      _speedBps = bufferedMs > v.position.inMilliseconds ? 1024 * 512 : 0;
    }
    if (v.position >= v.duration && v.duration.inMilliseconds > 0) {
      widget.prefs.setFinished(widget.videoKey, _index, true);
    }
    setState(() {});
  }

  /// 写入/更新本地观看记录（离线播放不写，避免把本地文件混进历史）。
  void _writeWatchRecord() {
    if (widget.offline || widget.title.trim().isEmpty) return;
    if (_lastWrittenEpisode == _index) return;
    _lastWrittenEpisode = _index;
    widget.prefs.putWatchRecord(WatchRecord(
      videoKey: widget.videoKey,
      title: widget.title,
      poster: widget.poster,
      episode: _index + 1,
    ));
  }

  void _saveProgress() {
    final c = _ctrl;
    if (c == null || !c.value.isInitialized || c.value.duration.inMilliseconds <= 0) return;
    final p = c.value.position.inMilliseconds / c.value.duration.inMilliseconds;
    widget.prefs.setProgress(widget.videoKey, _index, p);
    if (p > 0.95) widget.prefs.setFinished(widget.videoKey, _index, true);
    _writeWatchRecord();
  }

  String _speedText(double v) =>
      v.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');

  void _flashBanner(String text, {int ms = 1200}) {
    _bannerTimer?.cancel();
    setState(() => _speedBanner = text);
    _bannerTimer = Timer(Duration(milliseconds: ms), () {
      if (mounted) setState(() => _speedBanner = '');
    });
  }

  Future<void> _setSpeed(double v) async {
    _playbackSpeed = v;
    await _ctrl?.setPlaybackSpeed(v);
    if (mounted) setState(() => _showSpeedMenu = false);
    _flashBanner('${_speedText(v)}倍播放');
  }

  Future<void> _onLongPressStart() async {
    await _ctrl?.setPlaybackSpeed(_longPressSpeed);
    _bannerTimer?.cancel();
    if (mounted) setState(() => _speedBanner = '${_speedText(_longPressSpeed)}倍播放');
  }

  Future<void> _onLongPressEnd() async {
    await _ctrl?.setPlaybackSpeed(_playbackSpeed);
    if (mounted) setState(() => _speedBanner = '');
  }

  void _onDoubleTapPlayPause() {
    final c = _ctrl;
    if (c == null) return;
    if (c.value.isPlaying) {
      c.pause();
    } else {
      c.play();
      _resetHideTimer();
    }
    setState(() {});
  }

  void _resetHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && !_locked) setState(() => _controls = false);
    });
  }

  void _toggleControls() {
    setState(() => _controls = !_controls);
    if (_controls) _resetHideTimer();
  }

  Future<void> _setFullscreen(bool v) async {
    setState(() => _fullscreen = v);
    // 全屏播放时隐藏全局下载圆环
    if (mounted) context.read<AppState>().setFullscreen(v);
    await _channel.invokeMethod('setOrientation', {'landscape': v});
    await SystemChrome.setPreferredOrientations(v
        ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
        : [DeviceOrientation.portraitUp]);
    if (v) await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    else await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  Future<bool> _onWillPop() async {
    // 全屏时点左上返回 / 系统返回键：恢复竖屏后直接回详情页，
    // 不再停在竖屏播放预览页。
    if (_fullscreen) await _setFullscreen(false);
    return true;
  }

  void _pickEpisode(int i) {
    if (i >= _episodes.length) return;
    final url = _episodes[i];
    setState(() {
      _index = i;
      _playUrl = url;
    });
    _writeWatchRecord(); // 换集立刻更新「观看至第 N 集」
    _start(); // 实际播放地址变了才重新加载
  }

  void _switchVariant(int v) {
    // 切源不打断当前播放：只换候选集列表，playUrl 不变
    if (v < 0 || v >= widget.variants.length) return;
    setState(() {
      _variant = v;
      _episodes = widget.variants[v].episodes;
    });
  }

  @override
  void dispose() {
    try {
      context.read<AppState>().setFullscreen(false);
    } catch (_) {}
    _hideTimer?.cancel();
    _saveTimer?.cancel();
    _netSub?.cancel();
    _ctrl?.removeListener(_onTick);
    _ctrl?.dispose();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  // ---------------- 下载弹窗 ----------------
  void _openDownloadSheet() {
    final selected = <int>{_index};
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Container(
          height: MediaQuery.of(ctx).size.height * 0.72,
          decoration: BoxDecoration(
            color: const Color(0xFF171722),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            border: Border.all(color: Colors.white12),
          ),
          child: Column(
            children: [
              const SizedBox(height: 12),
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text('选择要下载的剧集',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold)),
                    ),
                    GlassTextButton(
                      onPressed: () => setSheet(() {
                        if (selected.length == _episodes.length) {
                          selected.clear();
                        } else {
                          selected.addAll(List.generate(_episodes.length, (i) => i));
                        }
                      }),
                      child: const Text('全选'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: GlassCard(
                    radius: 18,
                    padding: const EdgeInsets.all(8),
                    child: GridView.builder(
                      padding: EdgeInsets.zero,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 4,
                    childAspectRatio: 2.0,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                  ),
                  itemCount: _episodes.length,
                      itemBuilder: (_, i) {
                        final on = selected.contains(i);
                        final brand = context.read<AppState>().brand;
                        return GestureDetector(
                      onTap: () => setSheet(() {
                        if (on) {
                          selected.remove(i);
                        } else {
                          selected.add(i);
                        }
                      }),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOutBack,
                        alignment: Alignment.center,
                        // 轻量格子：折射由外层共享玻璃背板提供，每集不再挂 GPU 滤镜
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(on ? 0.16 : 0.07),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: on
                                ? brand
                                : Colors.white.withOpacity(0.14),
                          ),
                        ),
                        child: Text('第 ${i + 1} 集',
                            style: TextStyle(
                                color: on ? Colors.white : Colors.white70,
                                fontSize: 12)),
                      ),
                    );
                      },
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                child: SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: GlassButton(
                    onPressed: selected.isEmpty
                        ? null
                        : () {
                            final dl = context.read<DownloadService>();
                            final items = selected.map((i) => NewDownload(
                                  videoKey: widget.videoKey,
                                  title: widget.title,
                                  poster: widget.poster,
                                  source: widget.source,
                                  episodeIndex: i,
                                  episodeName: '第 ${i + 1} 集',
                                  url: _episodes[i],
                                )).toList();
                            final added = dl.enqueue(items);
                            Navigator.pop(ctx);
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                              content: Text(added > 0
                                  ? '已加入 $added 个下载任务，可在底部「下载」页查看进度'
                                  : '所选剧集均已在下载列表中'),
                            ));
                          },
                    child: Text('立即下载（${selected.length}）',
                        style: const TextStyle(color: Colors.white)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _surface(AppState st, AppColors c, Duration position, Duration duration,
      double playRatio, double bufRatio) {
    final ctrl = _ctrl;
    return _PlayerSurface(
      ctrl: ctrl,
      buffering: _buffering,
      step: _step,
      speedBps: _speedBps,
      brand: st.brand,
      controls: _controls,
      locked: _locked,
      fullscreen: _fullscreen,
      playRatio: playRatio,
      bufRatio: bufRatio,
      position: position,
      duration: duration,
      onToggle: _toggleControls,
      onDoubleTapPlayPause: _onDoubleTapPlayPause,
      onLongPressStart: _onLongPressStart,
      onLongPressEnd: _onLongPressEnd,
      speedBanner: _speedBanner,
      playbackSpeed: _playbackSpeed,
      showSpeedMenu: _showSpeedMenu,
      speedOptions: _speedOptions,
      onSpeedSelected: _setSpeed,
      onToggleSpeedMenu: () => setState(() {
            _showSpeedMenu = !_showSpeedMenu;
            if (_showSpeedMenu) _resetHideTimer();
          }),
      onToggleFullscreen: () => _setFullscreen(!_fullscreen),
      onToggleLock: () => setState(() {
            _locked = !_locked;
            _controls = true;
          }),
      onPlayPause: () {
        if (ctrl == null) return;
        if (ctrl.value.isPlaying) {
          ctrl.pause();
        } else {
          ctrl.play();
          _resetHideTimer();
        }
        setState(() {});
      },
      onSeek: (r) async {
        if (ctrl == null || duration.inMilliseconds <= 0) return;
        await ctrl.seekTo(
            Duration(milliseconds: (duration.inMilliseconds * r).round()));
        _resetHideTimer();
      },
      onClose: () => Navigator.of(context).pop(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    final c = AppColors(st.darkMode);
    final ctrl = _ctrl;
    final value = ctrl?.value;
    final duration = value?.duration ?? Duration.zero;
    final position = value?.position ?? Duration.zero;
    final buffered = (value != null && value.buffered.isNotEmpty)
        ? value.buffered.last.end
        : Duration.zero;
    double playRatio = 0, bufRatio = 0;
    if (duration.inMilliseconds > 0) {
      playRatio =
          (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
      bufRatio =
          (buffered.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
    }

    return WillPopScope(
      onWillPop: _onWillPop,
      child: Scaffold(
        backgroundColor: Colors.black,
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            // 播放页背景也用自定义背景
            Positioned.fill(child: AppBackground(state: st)),

            // 全屏：播放器铺满整屏
            if (_fullscreen)
              Positioned.fill(
                child: _surface(st, c, position, duration, playRatio, bufRatio),
              ),

            if (!_fullscreen)
              SafeArea(
                bottom: false,
                child: Column(
                  children: [
                    // 顶部 16:9 小窗
                    AspectRatio(
                      aspectRatio: 16 / 9,
                      child: _surface(
                          st, c, position, duration, playRatio, bufRatio),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(widget.title,
                                maxLines: 2,
                                style: TextStyle(
                                    color: c.textPrimary,
                                    fontSize: 17,
                                    fontWeight: FontWeight.bold)),
                            const SizedBox(height: 4),
                            Text(
                              widget.offline
                                  ? '离线播放 · 本地文件'
                                  : '第 ${_index + 1} 集 · ${widget.source}',
                              style: TextStyle(
                                  color: c.textSecondary, fontSize: 12)),
                            const SizedBox(height: 14),

                            // 下载按钮（离线播放时隐藏）
                            if (!widget.offline) ...[
                              Row(
                                children: [
                                  Expanded(
                                    child: GlassOutlinedButton(
                                      onPressed: _openDownloadSheet,
                                      radius: 14,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 14, vertical: 11),
                                      child: Row(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        mainAxisSize: MainAxisSize.min,
                                        children: const [
                                          Icon(Icons.download_rounded,
                                              size: 18, color: Colors.white),
                                          SizedBox(width: 8),
                                          Text('下载剧集',
                                              style: TextStyle(
                                                  color: Colors.white,
                                                  fontWeight: FontWeight.w700)),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                            ],

                            // 源切换（横向滑动，切源不打断当前播放）
                            if (widget.variants.length > 1)
                              SizedBox(
                                height: 38,
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: widget.variants.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(width: 6),
                                  itemBuilder: (_, i) => GlassCard(
                                    radius: 12,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 8),
                                    color: i == _variant
                                        ? st.brand.withOpacity(0.26)
                                        : null,
                                    onTap: () => _switchVariant(i),
                                    child: Text(
                                      '${widget.variants[i].source.isEmpty ? widget.variants[i].key : widget.variants[i].source} · ${widget.variants[i].episodes.length}集',
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                  ),
                                ),
                              ),
                            const SizedBox(height: 10),

                            // 选集（金色边框标记当前播放集）
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: List.generate(_episodes.length, (i) {
                                final active = _episodes[i] == _playUrl;
                                return GestureDetector(
                                  onTap: () => _pickEpisode(i),
                                  child: Container(
                                    width: 52,
                                    height: 40,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: c.surfaceLight.withOpacity(0.7),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: active
                                            ? const Color(0xFFFFD54F)
                                            : Colors.white12,
                                        width: active ? 2 : 1,
                                      ),
                                    ),
                                    child: Text('${i + 1}',
                                        style: TextStyle(
                                            color: c.textPrimary,
                                            fontSize: 12)),
                                  ),
                                );
                              }),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 播放画面 + 自绘控制层

/// 播放控制条专用：纯图标，无圆形玻璃底（实机反馈按钮背景太重、与进度条不统一）
Widget _plainPlayerIcon(IconData icon, VoidCallback onPressed) => IconButton(
      onPressed: onPressed,
      icon: Icon(icon, color: Colors.white, size: 22),
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      splashRadius: 22,
    );

class _PlayerSurface extends StatelessWidget {
  final VideoPlayerController? ctrl;
  final bool buffering;
  final String step;
  final int speedBps;
  final Color brand;
  final bool controls;
  final bool locked;
  final bool fullscreen;
  final double playRatio;
  final double bufRatio;
  final Duration position;
  final Duration duration;
  final VoidCallback onToggle;
  final VoidCallback onDoubleTapPlayPause;
  final VoidCallback onLongPressStart;
  final VoidCallback onLongPressEnd;
  final String speedBanner;
  final double playbackSpeed;
  final bool showSpeedMenu;
  final List<double> speedOptions;
  final ValueChanged<double> onSpeedSelected;
  final VoidCallback onToggleSpeedMenu;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onToggleLock;
  final VoidCallback onPlayPause;
  final ValueChanged<double> onSeek;
  final VoidCallback onClose;

  const _PlayerSurface({
    required this.ctrl,
    required this.buffering,
    required this.step,
    required this.speedBps,
    required this.brand,
    required this.controls,
    required this.locked,
    required this.fullscreen,
    required this.playRatio,
    required this.bufRatio,
    required this.position,
    required this.duration,
    required this.onToggle,
    required this.onDoubleTapPlayPause,
    required this.onLongPressStart,
    required this.onLongPressEnd,
    required this.speedBanner,
    required this.playbackSpeed,
    required this.showSpeedMenu,
    required this.speedOptions,
    required this.onSpeedSelected,
    required this.onToggleSpeedMenu,
    required this.onToggleFullscreen,
    required this.onToggleLock,
    required this.onPlayPause,
    required this.onSeek,
    required this.onClose,
  });

  static String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    // BoxFit.contain 时视频画面上下会留边：进度条要贴在「画面下边缘」，
    // 而不是屏幕最底（否则落在壁纸上，横屏几乎看不见）。
    return LayoutBuilder(builder: (context, box) {
      final double ar = (ctrl != null &&
              ctrl!.value.isInitialized &&
              ctrl!.value.aspectRatio > 0)
          ? ctrl!.value.aspectRatio
          : 16 / 9;
      final double videoH =
          math.min(box.maxHeight, box.maxWidth / ar).toDouble();
      final double videoBottomInset =
          ((box.maxHeight - videoH) / 2).clamp(0.0, box.maxHeight);
      return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // 锁定后画面手势全部禁掉：双击不再暂停 / 播放，长按不再切 2.0x，
      // 单击也不再切换控制条。未锁定时三者照常可用。
      onTap: locked ? null : onToggle,
      onDoubleTap: locked ? null : onDoubleTapPlayPause,
      onLongPress: locked ? null : onLongPressStart,
      onLongPressUp: locked ? null : onLongPressEnd,
      child: Stack(
        children: [
          // 视频画面
          Positioned.fill(
            child: ctrl != null && ctrl!.value.isInitialized
                ? FittedBox(
                    fit: BoxFit.contain,
                    child: SizedBox(
                      width: ctrl!.value.size.width,
                      height: ctrl!.value.size.height,
                      child: VideoPlayer(ctrl!),
                    ),
                  )
                : const ColoredBox(color: Colors.black),
          ),

          // 缓冲提示：符阵动效（对齐 MoonTVPlus .mtv-on-dark 116px 规格）
          if (buffering)
            Positioned.fill(
              child: Center(
                child: MagicTalismanLoader(
                  size: 116,
                  accent: brand,
                  dark: true,
                  message: kLoadingCaption,
                  icon: TalismanIcon.spinner,
                  // 原来的「正在解析地址」等阶段文案移到副标题，
                  // 主文案统一为应用加载提示；网速仍优先显示。
                  subLabel: speedBps > 0 ? formatSpeed(speedBps) : step,
                  activeStepIdx: 0,
                  stepCount: 1,
                ),
              ),
            ),

          // 控制层（渐变遮罩，无整块灰底）
          if (controls)
            AnimatedOpacity(
              opacity: 1,
              duration: const Duration(milliseconds: 180),
              child: Stack(
                children: [
                  // 顶部渐变
                  if (!locked)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 2),
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.black87, Colors.transparent],
                          ),
                        ),
                        child: Row(
                          children: [
                            _plainPlayerIcon(Icons.arrow_back, onClose),
                            const Spacer(),
                            if (speedBanner.isNotEmpty)
                              Text(
                                speedBanner,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold),
                              ),
                            const Spacer(),
                          ],
                        ),
                      ),
                    ),

                  // 底部控制条（与进度条同一层、同一显隐）
                  if (!locked)
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Colors.black87],
                          ),
                        ),
                        child: Row(
                          children: [
                            _plainPlayerIcon(
                              (ctrl?.value.isPlaying ?? false)
                                  ? Icons.pause
                                  : Icons.play_arrow,
                              onPlayPause,
                            ),
                            Text(_fmt(position),
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 11)),
                            Expanded(
                              child: _ProgressBar(
                                playRatio: playRatio,
                                bufRatio: bufRatio,
                                brand: brand,
                                onSeek: onSeek,
                              ),
                            ),
                            Text(_fmt(duration),
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 11)),
                            // 倍速按钮：固定 56×44 点击区（之前只有
                            // 约 30×24 的文字区域，实机反馈「难按」）。
                            SizedBox(
                              width: 56,
                              height: 44,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: onToggleSpeedMenu,
                                child: Center(
                                  child: Text(
                                    '${playbackSpeed.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '')}x',
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold),
                                  ),
                                ),
                              ),
                            ),
                            // 横屏按钮不再右移，取代原锁图标的位置（最右）
                            _plainPlayerIcon(
                              fullscreen
                                  ? Icons.fullscreen_exit
                                  : Icons.fullscreen,
                              onToggleFullscreen,
                            ),
                          ],
                        ),
                      ),
                    ),

                  // 倍速菜单：从倍速按钮向上弹出
                  if (showSpeedMenu && !locked)
                    Positioned(
                      bottom: 58,
                      right: 54,
                      child: Material(
                        color: Colors.transparent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xE61A1A26),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.white24),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: speedOptions.map((v) {
                              final active = (v - playbackSpeed).abs() < 0.001;
                              return InkWell(
                                onTap: () => onSpeedSelected(v),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 22, vertical: 11),
                                  child: Text(
                                    '${v.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '')}x',
                                    style: TextStyle(
                                      color: active ? brand : Colors.white70,
                                      fontSize: 12,
                                      fontWeight: active
                                          ? FontWeight.bold
                                          : FontWeight.normal,
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                    ),

                ],
              ),
            ),
            // 全屏时锁按钮常驻在根 Stack：不受 controls 自动隐藏影响。
            // 位置改到屏幕右侧（横屏视频右边的留白区域），不再压在画面顶部中间。
            if (fullscreen)
              Positioned(
                right: 12,
                top: 0,
                bottom: 0,
                child: Center(
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: _plainPlayerIcon(
                      locked ? Icons.lock : Icons.lock_open,
                      onToggleLock,
                    ),
                  ),
                ),
              ),
            // 锁定态进度预览条：从上方向下平移、吸附在**视频画面下边缘**。
            //
            // 前两版分别用 AnimatedSlide（位移相对自身高度，只有几像素）
            // 和 AnimatedPositioned + FractionallySizedBox（Stack 宽松约束下
            // widthFactor 可能取不到有界宽度，蓝色层宽度变 0）—— 这就是
            //「横屏还是没有蓝色进度条」的根因。
            //
            // 现在：Positioned 固定位置（不依赖定位动画），用
            // TweenAnimationBuilder 做 26px 真实像素的向下滑入；条内改用
            // LayoutBuilder 手动算像素宽度，蓝色层给 3px 最小可见宽度，
            // 再加一颗蓝色 thumb 圆点，哪怕 duration 尚未就绪也能看见蓝色。
            // 本轮：整体下移 12px、粗细 8→4、thumb 8→5，更贴底更纤细。
            if (locked)
              Positioned(
                left: 0,
                right: 0,
                // 再往下贴 12px（bottom 越小越靠屏幕底边），并留出 0 下限，
                // 避免竖屏 contain 无留边时被裁到屏幕外。
                bottom: math.max(0.0, videoBottomInset - 12.0),
                child: TweenAnimationBuilder<double>(
                  key: const ValueKey('locked-progress'),
                  tween: Tween<double>(begin: 26.0, end: 0.0),
                  duration: const Duration(milliseconds: 380),
                  curve: Curves.easeOutBack,
                  builder: (BuildContext _, double dy, Widget? child) =>
                      Transform.translate(
                    offset: Offset(0, dy),
                    child: child ?? const SizedBox.shrink(),
                  ),
                  child: IgnorePointer(
                    child: _LockedProgress(
                      playRatio: playRatio,
                      bufRatio: bufRatio,
                      brand: brand,
                    ),
                  ),
                ),
              ),
        ],
      ),
      );
    });
  }
}

/// 锁定后底部细进度条：轨道 / 浅白缓存 / 主题色已播 / 蓝色 thumb。
/// 用 LayoutBuilder 手算像素宽度，避开 FractionallySizedBox 在 Stack
/// 宽松约束下取不到有界宽度导致蓝色层为 0 的问题。
class _LockedProgress extends StatelessWidget {
  const _LockedProgress({
    required this.playRatio,
    required this.bufRatio,
    required this.brand,
  });

  final double playRatio;
  final double bufRatio;
  final Color brand;

  @override
  Widget build(BuildContext context) {
    final p = playRatio.clamp(0.0, 1.0).toDouble();
    final b = bufRatio.clamp(0.0, 1.0).toDouble();
    return Container(
      height: 4,
      color: Colors.black.withValues(alpha: 0.72),
      child: LayoutBuilder(
        builder: (BuildContext _, BoxConstraints box) {
          final w = box.maxWidth;
          return Stack(
            children: <Widget>[
              Positioned.fill(
                child: ColoredBox(
                  color: Colors.white.withValues(alpha: 0.28),
                ),
              ),
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: w * b,
                child: ColoredBox(
                  color: Colors.white.withValues(alpha: 0.72),
                ),
              ),
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: math.max(w * p, 3.0),
                child: ColoredBox(color: brand),
              ),
              // 蓝色圆点：ratio=0 时也明确可见，不会再被误认为「没有蓝色」
              Align(
                alignment: Alignment(-1 + 2 * p, 0),
                child: Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: brand,
                    shape: BoxShape.circle,
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: brand.withValues(alpha: 0.7),
                        blurRadius: 5,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ProgressBar extends StatelessWidget {
  final double playRatio;
  final double bufRatio;
  final Color brand;
  final ValueChanged<double> onSeek;
  const _ProgressBar({
    required this.playRatio,
    required this.bufRatio,
    required this.brand,
    required this.onSeek,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 28,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) {
          final box = context.findRenderObject() as RenderBox;
          onSeek((d.localPosition.dx / box.size.width).clamp(0.0, 1.0));
        },
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            Container(
              height: 3,
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.25),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            FractionallySizedBox(
              widthFactor: bufRatio,
              child: Container(
                height: 3,
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.55),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            FractionallySizedBox(
              widthFactor: playRatio,
              child: Container(
                height: 3,
                decoration: BoxDecoration(
                  color: brand,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            // 白点
            Align(
              alignment: Alignment(playRatio * 2 - 1, 0),
              child: Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
