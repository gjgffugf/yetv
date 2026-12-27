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
import '../core/acgbibi_source.dart';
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
  /// 【第三十五轮】直链播放：不显示集数区、不显示「下载视频」按钮，
  /// 因为它只有一个链接，没有"剧集"概念。
  final bool directLink;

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
    this.directLink = false,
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
  int _lastBufferedMs = -1;
  int _lastBufferedAt = 0;
  Timer? _hideTimer;
  Timer? _saveTimer;
  StreamSubscription? _netSub;
  /// 当前播放倍速；纯长按（不滑动）临时切到 2.0 倍并在顶部显示
  double _playbackSpeed = 1.0;
  String _speedBanner = '';
  bool _showSpeedMenu = false;
  Timer? _bannerTimer;
  /// 【第六十二轮】右上角设置按钮 → 80% 不透明侧边栏
  bool _showSettingsPanel = false;
  /// 【第六十五轮】超分 / 插帧 / 后端 三个独立值
  String _superScale = 'auto';
  String _interp = 'auto';
  String _backend = 'auto';
  String _playRatio = '适应';
  static const double _longPressSpeed = 2.0;

  // ---- 【第二十九轮】长按 0.25s + 左右滑动精确调进度 ----
  // 用 Listener 自管 Pointer 状态机：GestureDetector 的 onLongPress 与
  // onHorizontalDrag* 会互相抢手势竞技场（long press 赢了之后 drag 不再
  // 触发），拿不到连续位移。Listener 是 raw pointer，和 tap/doubleTap 共存。
  Timer? _longPressTimer;
  Offset _seekDownPos = Offset.zero;
  bool _seekArmed = false;      // 250ms 已到
  bool _seekDragging = false;   // 已进入左右拖动
  int _seekBaseMs = -1;         // 拖动开始时冻结的播放位置，避免边播边漂
  Duration _seekTarget = Duration.zero;
  String _seekBanner = '';      // 仅拖动期间显示，松手立即清空
  /// 抑制误触 tap 的截止时间（毫秒时间戳）。用带时限的标记而不是 bool：
  /// 若 GestureDetector 最终没把这次 pointer 判成 tap，标记会自动过期，
  /// 不会把用户「下一次真正的单击」也吃掉。
  int _suppressTapUntil = 0;
  static const List<double> _speedOptions = <double>[
    0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0,
  ];
  static const _channel = MethodChannel('com.yetvplus.nativeapp/system');
  /// 观看记录去重：同一片同一集只写一次，避免 5 秒定时器反复写磁盘
  int _lastWrittenEpisode = -1;
  /// 【第四十六轮】完成态去重：进度 listener 每帧触发，不能每帧写盘
  int _finishedWrittenEpisode = -1;
  /// 【第四十三轮】修复「返回首页后后台还在播视频」。
  /// _start() 是 async：await M3u8AdFilter.prepare() / c.initialize() 期间
  /// 用户可能已经点返回，旧版没有任何 disposed / 退出检查，异步流程会在
  /// 页面销毁后继续建 controller 并 await c.play() —— 声音在首页响起来，
  /// 且播放器已不在树上，只能重进该影视才能暂停。
  bool _disposed = false;
  bool _leaving = false;
  ModalRoute<dynamic>? _route;
  /// 【第四十轮】播放页选集网格的观看进度。旧版这里完全不读进度，
  /// 所以「视频已经看到一半，按钮上却没有进度」；详情页有、播放页没有。
  /// 用 ValueNotifier 局部刷新，5 秒一次的进度保存不会重建整页。
  final ValueNotifier<Map<int, double>> _progress =
      ValueNotifier<Map<int, double>>(const <int, double>{});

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
    unawaited(_loadProgress());
    unawaited(_loadPlayerPrefs());
  }

  // 【第六十四轮】控制条统一取值：单内核（Exo / video_player）。
  Duration get _pos => _ctrl?.value.position ?? Duration.zero;
  Duration get _dur => _ctrl?.value.duration ?? Duration.zero;
  bool get _initialized => _ctrl?.value.isInitialized ?? false;

  /// 【第六十五轮】读三项独立设置并把加速后端/高刷请求下发给原生层。
  /// 原生未实现时静默忽略；画面后处理与播放比例纯 Dart 即时生效。
  Future<void> _loadPlayerPrefs() async {
    final String scale = await widget.prefs.superScale;
    final String interp = await widget.prefs.frameInterpolation;
    final String backend = await widget.prefs.enhanceBackend;
    final String ratio = await widget.prefs.playRatio;
    if (_disposed) return;
    setState(() {
      _superScale = scale;
      _interp = interp;
      _backend = backend;
      _playRatio = ratio;
    });
    final st = context.read<AppState>();
    await st.setSuperScale(scale);
    await st.setFrameInterpolation(interp);
    await st.setEnhanceBackend(backend);
    await st.setPlayRatio(ratio);
    await _pushEnhance();
  }

  /// 把三档设置一次性下发到原生：GPU 后端按插帧档位请求高刷显示模式，
  /// CPU 后端只走软件侧轻量矩阵，不碰显示刷新率。
  Future<void> _pushEnhance() async {
    try {
      await _channel.invokeMethod('setVideoEnhance', <String, dynamic>{
        'superRes': _superScale,
        'interp': _interp,
        'backend': _backend,
      });
      // 旧通道保留兼容：老版本原生只认 setSuperResolution。
      await _channel.invokeMethod('setSuperResolution',
          <String, dynamic>{'mode': _superScale});
    } catch (_) {}
  }

  Future<void> _setSuperScale(String v) async {
    if (!mounted) return;
    setState(() => _superScale = v);
    await widget.prefs.setSuperScale(v);
    await context.read<AppState>().setSuperScale(v);
    await _pushEnhance();
  }

  /// 【第六十五轮】插帧独立控制，不再与超分共用同一个下拉。
  Future<void> _setInterpolation(String v) async {
    if (!mounted) return;
    setState(() => _interp = v);
    await widget.prefs.setFrameInterpolation(v);
    await context.read<AppState>().setFrameInterpolation(v);
    await _pushEnhance();
  }

  /// 【第六十五轮】GPU 加速 / CPU 加速 / 自动 后端切换。
  Future<void> _setBackend(String v) async {
    if (!mounted) return;
    setState(() => _backend = v);
    await widget.prefs.setEnhanceBackend(v);
    await context.read<AppState>().setEnhanceBackend(v);
    await _pushEnhance();
  }

  Future<void> _setPlayRatio(String v) async {
    if (!mounted) return;
    setState(() => _playRatio = v);
    await widget.prefs.setPlayRatio(v);
    await context.read<AppState>().setPlayRatio(v);
  }

  /// 选集网格一次性批量读进度（与详情页同口径，仍然是 0 基集号）。
  /// 【第四十六轮】合并而不是覆盖：_loadProgress 是 await 的，5 秒定时器
  /// 可能先把当前集写进 _progress.value，旧版整张替换会把这个新值冲掉，
  /// 表现为「按钮上的进度时有时无」。别名由 Prefs 统一处理。
  Future<void> _loadProgress() async {
    final m = await widget.prefs.allProgress(widget.videoKey,
        title: widget.title);
    if (_disposed) return;
    final merged = <int, double>{...m};
    _progress.value.forEach((i, p) {
      if (p > (merged[i] ?? 0)) merged[i] = p;
    });
    _progress.value = merged;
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
    // 【第六十六轮】网页型源：marker → 签名 MP4 直链，每次播放前重新兑换。
    if (!widget.offline && AcgbibiSource.isMarker(playUrl)) {
      if (mounted) setState(() => _step = '正在解析精品线路…');
      playUrl = await AcgbibiSource.resolve(playUrl);
    } else if (!widget.offline && playUrl.contains('.m3u8')) {
      if (mounted) setState(() => _step = '正在去除广告分片…');
      // 【第六十轮】不再向服务端代理要判定：代理清单与本地清单常不是
      // 同一窗口，差集会误删正片。播放页只用本地去广告逻辑。
      playUrl = await M3u8AdFilter.prepare(playUrl);
    }
    // 去广告是网络请求，期间用户极可能已经返回：这里必须停手，
    // 否则下面会在已销毁的页面上创建 controller 并 play()。
    if (_disposed || _leaving) return;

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
      // initialize() 同样是 await：转场/返回可能就发生在这几秒里。
      if (_disposed || _leaving) {
        await c.dispose();
        return;
      }
      await c.play();
      // 续播：2%~95% 才跳（离线本地文件不写观看记录）
      if (!widget.offline) {
        final p = await widget.prefs.getProgress(widget.videoKey, _index,
            title: widget.title);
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
    // 【第三十五轮】缓冲速率：按「已缓冲时长增量 / 真实经过时间」估算。
    // 旧代码无论快慢恒写 1024*512（512KB/s）或 0，完全不准。这里用
    // buffered 末端的增量换算成等效下载字节率（按约 1.5Mbps 码率折算），
    // 并做一次指数平滑，避免抖成 0 / 峰值。
    if (v.isInitialized && v.duration.inMilliseconds > 0) {
      final bufferedMs = v.buffered.isEmpty
          ? 0
          : v.buffered.last.end.inMilliseconds;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final prev = _lastBufferedMs;
      final prevAt = _lastBufferedAt;
      if (prev >= 0 && prevAt > 0 && nowMs > prevAt) {
        final dMs = bufferedMs - prev;
        final dt = nowMs - prevAt;
        if (dMs > 0 && dt > 0) {
          // 1.5Mbps ≈ 187500 B/s 每秒视频；dMs(毫秒)/dt(毫秒) 是缓冲倍速
          final inst = (187500.0 * dMs / dt).round();
          _speedBps = _speedBps > 0
              ? ((_speedBps * 0.6) + (inst * 0.4)).round()
              : inst;
        } else if (dMs <= 0 && !v.isBuffering) {
          _speedBps = 0; // 缓冲不再增长且未在缓冲 → 无下载
        }
      }
      _lastBufferedMs = bufferedMs;
      _lastBufferedAt = nowMs;
    }
    // 完成态只写一次：controller 的 listener 每帧都会进来，若每帧都
    // setFinished，progressVersion 会被刷爆，后台详情页跟着疯狂 rebuild。
    if (v.position >= v.duration && v.duration.inMilliseconds > 0) {
      if (_finishedWrittenEpisode != _index) {
        _finishedWrittenEpisode = _index;
        unawaited(widget.prefs.setFinished(widget.videoKey, _index, true,
            title: widget.title));
      }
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

  /// 【第四十六轮】把「当前集当前位置」立刻落盘并同步到选集按钮。
  /// 定时器、切集前、退出页前都走这一条，避免最后一段 5 秒窗口永远丢。
  void _saveProgress() {
    if (!_initialized || _dur.inMilliseconds <= 0) return;
    final p = (_pos.inMilliseconds / _dur.inMilliseconds).clamp(0.0, 1.0);
    unawaited(widget.prefs.setProgress(widget.videoKey, _index, p,
        title: widget.title));
    // 让播放页自己的选集按钮实时跟上（旧版只写磁盘、界面不刷新）。
    if (!_disposed) {
      _progress.value = <int, double>{..._progress.value, _index: p};
    }
    if (p > 0.95) {
      unawaited(widget.prefs.setFinished(widget.videoKey, _index, true,
          title: widget.title));
    }
    _writeWatchRecord();
  }

  /// 【第六十四轮】倍速 / seek 统一薄封装（单内核）。
  Future<void> _applySpeed(double v) async {
    await _ctrl?.setPlaybackSpeed(v);
  }

  Future<void> _applySeek(Duration d) async {
    await _ctrl?.seekTo(d);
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
    await _applySpeed(v);
    if (mounted) setState(() => _showSpeedMenu = false);
    _flashBanner('${_speedText(v)}倍播放');
  }

  Future<void> _onLongPressStart() async {
    await _applySpeed(_longPressSpeed);
    _bannerTimer?.cancel();
    if (mounted) setState(() => _speedBanner = '${_speedText(_longPressSpeed)}倍播放');
  }

  Future<void> _onLongPressEnd() async {
    await _applySpeed(_playbackSpeed);
    if (mounted) setState(() => _speedBanner = '');
  }

  /// 手指按下：启动 250ms 计时；期间若移动超过 10px 就取消（普通滑动）。
  void _onSeekDown(PointerDownEvent e) {
    _suppressTapUntil = 0;
    _seekBanner = '';
    if (_locked || !_initialized) return;
    _seekDownPos = e.position;
    _seekArmed = false;
    _seekDragging = false;
    _seekBaseMs = -1;
    _seekTarget = Duration.zero;
    _longPressTimer?.cancel();
    _longPressTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || _locked) return;
      _seekArmed = true;
      _onLongPressStart(); // 纯长按仍是临时 2.0x + 顶部「2.0倍播放」
    });
  }

  /// 左右滑动：只在 250ms 已到之后进入拖动，按像素换算秒数，实时提示
  /// +Xs / -Xs（不 seek）。松手才真正跳转。
  void _onSeekMove(PointerMoveEvent e, double width) {
    if (_locked) return;
    if (!_seekArmed) {
      if ((e.position - _seekDownPos).distance > 10) {
        _longPressTimer?.cancel(); // 快速滑动，不算长按
      }
      return;
    }
    if (!_initialized || width <= 0) return;
    if (!_seekDragging) {
      _seekDragging = true;
      _bannerTimer?.cancel();
      _speedBanner = '';
      _applySpeed(_playbackSpeed); // 退出临时 2.0x，别边拖边快放
    }
    _seekBaseMs = _seekBaseMs < 0
        ? _pos.inMilliseconds
        : _seekBaseMs;
    final Duration dur = _dur;
    // 滑过整屏 ≈ 全片 1/4；短片保底 0.2s/px，保证「精确」而不是一滑到底
    final double secPerPx =
        math.max(0.2, dur.inSeconds / (width * 4.0));
    final int delta = ((e.position.dx - _seekDownPos.dx) * secPerPx).round();
    final int targetMs =
        (_seekBaseMs + delta * 1000).clamp(0, dur.inMilliseconds).toInt();
    _seekTarget = Duration(milliseconds: targetMs);
    final String sign = delta >= 0 ? '+' : '-';
    setState(() {
      _seekBanner = delta == 0 ? '' : '$sign${delta.abs()}s';
    });
  }

  /// 松手：真正 seek 到目标；提示立即消失（用户要求「松手不提示」）。
  void _onSeekUp(PointerUpEvent e) {
    _longPressTimer?.cancel();
    if (_seekDragging && _initialized) {
      _applySeek(_seekTarget);
    }
    _finishSeekGesture();
  }

  void _onSeekCancel(PointerCancelEvent e) {
    _longPressTimer?.cancel();
    _finishSeekGesture();
  }

  void _finishSeekGesture() {
    // 从「松手这一刻」开抑制窗口，而不是从 250ms 触发时刻算：
    // 用户可能长按好几秒，固定窗口早就过期了。tap 一定在 pointer up
    // 之后才由 GestureDetector 判定，所以从 up 起 400ms 必然覆盖得到。
    final bool wasGesture = _seekArmed || _seekDragging;
    if (_seekArmed && !_seekDragging) {
      _onLongPressEnd(); // 纯长按：恢复倍速、清顶部 banner
    } else if (_seekDragging) {
      _applySpeed(_playbackSpeed);
    }
    _seekBanner = '';
    _seekArmed = false;
    _seekDragging = false;
    _seekBaseMs = -1;
    // 只有真的发生过长按/拖动才抑制；普通短按仍要正常切控制条。
    if (wasGesture) _suppressTapFor(400);
    if (mounted) setState(() {});
  }

  /// 纯长按（250ms 已到）或拖动结束后，GestureDetector 仍可能把这次
  /// pointer 判成 tap —— 因为系统 longPress recognizer 已被移除。
  /// 这里吃掉，避免松手瞬间控制条被误切、也避免刚显示出来的倍速提示
  /// 因为控制栏状态突变而闪没。400ms 后自动失效，不残留。
  void _suppressTapFor(int ms) {
    _suppressTapUntil =
        DateTime.now().millisecondsSinceEpoch + ms;
  }

  void _maybeToggle() {
    if (DateTime.now().millisecondsSinceEpoch <= _suppressTapUntil) {
      _suppressTapUntil = 0;
      return;
    }
    // 【第六十二轮】侧边栏打开时，点画面只收侧边栏，不切控制条。
    if (_showSettingsPanel) {
      setState(() => _showSettingsPanel = false);
      _resetHideTimer();
      return;
    }
    _toggleControls();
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
    // 【第六十二轮】设置侧边栏是模态操作，打开期间控制条常驻，
    // 否则 4 秒自动隐藏会把侧边栏一起带没。
    if (_showSettingsPanel) return;
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && !_locked && !_showSettingsPanel) {
        setState(() => _controls = false);
      }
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
    if (i >= _episodes.length || i < 0) return;
    final url = _episodes[i];
    // 【第五十二轮】切源后同集按钮点不动的根因：_switchVariant 只换
    // _episodes / _variant，_index 和 _playUrl 保持不变（切源不打断当前
    // 播放）。此时网格里是源 B 的集，正在播的却是源 A 的同集；旧版用
    // `i == _index` 早退，于是「正在播放的那一集」永远无响应，点其他集
    // 反而正常。改为比较实际播放地址：同一地址才无需重载，不同地址
    // （换源后同集）正常切到新源并按原集号继续。
    if (url == _playUrl) return;
    // 【第四十六轮】切集前先把旧集当前位置落盘：旧版直接改 _index 再
    // _start()，下一次 5 秒定时器写的是新集，旧集进度永远停在 5 秒前或 0，
    // 集数按钮上就看不到已观看进度。
    _saveProgress();
    setState(() {
      _index = i;
      _playUrl = url;
    });
    _finishedWrittenEpisode = -1;
    _writeWatchRecord(); // 换集立刻更新「观看至第 N 集」
    _start(); // 实际播放地址变了才重新加载
    unawaited(_loadProgress()); // 把新集的磁盘进度并回选集按钮
  }

  /// 【第六十六轮】网页型源搜索结果不带剧集，切源时按源详情懒加载一次。
  final Map<int, List<String>> _variantEpisodes = <int, List<String>>{};

  Future<void> _switchVariant(int v) async {
    // 切源不打断当前播放：只换候选集列表，playUrl 不变。
    // 【第五十二轮】想按新源播放时，点选集网格里任意一集即可；
    // 同集也可点（_pickEpisode 现在按播放地址判重，不再按集号早退）。
    if (v < 0 || v >= widget.variants.length) return;
    setState(() => _variant = v);
    List<String> eps = widget.variants[v].episodes;
    if (eps.isEmpty) {
      eps = _variantEpisodes[v] ?? const <String>[];
      if (eps.isEmpty) {
        try {
          eps = (await widget.api.detail(widget.variants[v])).episodes;
        } catch (_) {}
        _variantEpisodes[v] = eps;
      }
    }
    if (!mounted || _variant != v) return;
    setState(() => _episodes = eps);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 【第四十三轮】pop 转场一开始就暂停：elasticRoute 有动画，
    // 页面在动画期间仍 mounted、还没走到 dispose，声音会多响几百毫秒。
    final ModalRoute<dynamic>? r = ModalRoute.of(context);
    if (!identical(r, _route)) {
      _route?.animation?.removeStatusListener(_onRouteStatus);
      _route = r;
      r?.animation?.addStatusListener(_onRouteStatus);
    }
  }

  void _onRouteStatus(AnimationStatus s) {
    if (s == AnimationStatus.reverse || s == AnimationStatus.dismissed) {
      _leaving = true;
      final c = _ctrl;
      if (c != null && c.value.isInitialized) unawaited(c.pause());
    } else if (s == AnimationStatus.forward) {
      // 手势返回被取消（iOS 侧滑回弹）：允许后续 _start 继续
      _leaving = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _leaving = true;
    _route?.animation?.removeStatusListener(_onRouteStatus);
    try {
      context.read<AppState>().setFullscreen(false);
    } catch (_) {}
    // 先暂停再释放，避免 dispose 与 ExoPlayer 释放竞态时留一段尾音。
    final c0 = _ctrl;
    if (c0 != null && c0.value.isInitialized) unawaited(c0.pause());
    // 【第四十六轮】退出播放页前把最后一段进度落盘：5 秒定时器在
    // dispose 里被 cancel，若用户正好在两次 tick 之间返回，这一段永远丢，
    // 回详情页看集数按钮就是「进度不生效」。fire-and-forget 即可，
    // SharedPreferences 会写进自己的异步队列，不依赖本页还活着。
    try { _saveProgress(); } catch (_) {}
    _hideTimer?.cancel();
    _longPressTimer?.cancel();
    _bannerTimer?.cancel();
    _saveTimer?.cancel();
    _netSub?.cancel();
    _ctrl?.removeListener(_onTick);
    _ctrl?.dispose();
    _progress.dispose();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  // ---------------- 下载弹窗 ----------------
  void _openDownloadSheet() {
    final selected = <int>{_index};
    // 【第三十一轮】选多集时才出现的「整合下载」勾选：多集合并为一个
    // 下载任务，完成后自动打包成 {剧集名}(01-12集).zip。
    bool mergeBundle = false;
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
                      child: Text('选择要下载的视频',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold)),
                    ),
                    if (selected.length > 1)
                      GestureDetector(
                        onTap: () =>
                            setSheet(() => mergeBundle = !mergeBundle),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('整合下载',
                                style: TextStyle(
                                    color: mergeBundle
                                        ? context.read<AppState>().brand
                                        : Colors.white60,
                                    fontSize: 12)),
                            SizedBox(
                              width: 26,
                              height: 26,
                              child: Checkbox(
                                value: mergeBundle,
                                activeColor: context.read<AppState>().brand,
                                side: const BorderSide(color: Colors.white38),
                                onChanged: (v) =>
                                    setSheet(() => mergeBundle = v ?? false),
                              ),
                            ),
                          ],
                        ),
                      ),
                    GlassTextButton(
                      onPressed: () => setSheet(() {
                        if (selected.isEmpty && mergeBundle) mergeBundle = false;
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
                          if (selected.length < 2) mergeBundle = false;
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
              // 【第五十八轮】下载前明示广告风险：资源站侧注入的广告
              // 无法在清单/内容层稳定剥离，改为在点「立即下载」之前
              // 直接告知用户，避免误信视频里的广告内容。
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.warning_amber_rounded,
                        size: 16, color: Colors.amberAccent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('下载的视频可能有广告，请勿相信视频中的广告',
                          style: const TextStyle(
                              color: Colors.amberAccent,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              height: 1.35)),
                    ),
                  ],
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
                            final sorted = selected.toList()..sort();
                            final items = sorted.map((i) => NewDownload(
                                  videoKey: widget.videoKey,
                                  title: widget.title,
                                  poster: widget.poster,
                                  source: widget.source,
                                  episodeIndex: i,
                                  episodeName: '第 ${i + 1} 集',
                                  url: _episodes[i],
                                )).toList();
                            final bool useBundle = mergeBundle && items.length > 1;
                            String pad2(int n) =>
                                n.toString().padLeft(2, '0');
                            final zipName = useBundle
                                ? '${widget.title}('
                                    '${pad2(sorted.first + 1)}-'
                                    '${pad2(sorted.last + 1)}集).zip'
                                : '';
                            final added = useBundle
                                ? dl.enqueueBundle(items, zipName: zipName)
                                : dl.enqueue(items);
                            Navigator.pop(ctx);
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                              content: Text(added > 0
                                  ? (useBundle
                                      ? '已创建整合下载任务：$zipName\n下载的视频可能有广告，请勿相信视频中的广告'
                                      : '已加入 $added 个下载任务，可在底部「下载」页查看进度\n下载的视频可能有广告，请勿相信视频中的广告')
                                  : '所选剧集均已在下载列表中'),
                              duration: const Duration(seconds: 5),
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
      onToggle: _maybeToggle,
      onDoubleTapPlayPause: _onDoubleTapPlayPause,
      seekBanner: _seekBanner,
      seekTarget: _seekTarget,
      durationForSeek: _ctrl?.value.duration ?? Duration.zero,
      onSeekDown: _onSeekDown,
      onSeekMove: _onSeekMove,
      onSeekUp: _onSeekUp,
      onSeekCancel: _onSeekCancel,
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
        await _applySeek(
            Duration(milliseconds: (duration.inMilliseconds * r).round()));
        _resetHideTimer();
      },
      onClose: () => Navigator.of(context).pop(),
      // 【第六十二轮】右上角设置按钮 / 80% 侧边栏
      showSettingsPanel: _showSettingsPanel,
      superScale: _superScale,
      interp: _interp,
      backend: _backend,
      playerAspect: _playRatio,
      onOpenSettings: () => setState(() {
            _showSettingsPanel = true;
            _showSpeedMenu = false;
            _resetHideTimer();
          }),
      onCloseSettings: () {
        setState(() => _showSettingsPanel = false);
        _resetHideTimer();
      },
      onSuperScaleChanged: _setSuperScale,
      onInterpChanged: _setInterpolation,
      onBackendChanged: _setBackend,
      onPlayRatioChanged: _setPlayRatio,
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
            // 播放页背景也用自定义背景。
            // 【第二十九轮】全屏（横屏 contain 的上下/左右留边会露出壁纸）
            // 时把壁纸暗化固定到 85%；竖屏预览页仍按设置里的暗化程度。
            Positioned.fill(
              child: AppBackground(
                state: st,
                dimOverride: _fullscreen ? 0.85 : null,
              ),
            ),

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
                              widget.directLink
                                  ? '直链播放 · 本地通道'
                                  : (widget.offline
                                      ? '离线播放 · 本地文件'
                                      : '第 ${_index + 1} 集 · ${widget.source}'),
                              style: TextStyle(
                                  color: c.textSecondary, fontSize: 12)),
                            const SizedBox(height: 14),

                            // 下载按钮（离线、直链时隐藏；普通剧集改为「下载视频」）
                            if (!widget.offline && !widget.directLink) ...[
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
                                          Text('下载视频',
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
                                    onTap: () => unawaited(_switchVariant(i)),
                                    child: Text(
                                      '${sourceDisplayName(widget.variants[i].key, widget.variants[i].source, st.sourceNames)} · ${widget.variants[i].episodes.length}集',
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                  ),
                                ),
                              ),
                            const SizedBox(height: 10),

                            // 【第三十五轮】选集：直链播放不显示（没有剧集
                            // 概念）；其余与详情页同款——整块只挂 1 个液态
                            // 玻璃背板，格子轻量绘制，169 集也不卡。旧代码
                            // 这里用的是普通 Container 实色方块，被用户发现
                            // 「怎么和详情页不同、不是液态玻璃」，已统一。
                            if (!widget.directLink && _episodes.isNotEmpty)
                              ValueListenableBuilder<Map<int, double>>(
                                valueListenable: _progress,
                                builder: (_, progress, __) => GlassCard(
                                radius: 18,
                                padding: const EdgeInsets.all(8),
                                child: LayoutBuilder(builder: (ctx, box) {
                                  const spacing = 8.0;
                                  final usable = (box.maxWidth - 16.0)
                                      .clamp(1.0, double.infinity)
                                      .toDouble();
                                  final cols =
                                      ((usable + spacing) / (52 + spacing))
                                          .floor()
                                          .clamp(1, 12);
                                  final itemW = (usable -
                                          (cols - 1) * spacing) /
                                      cols;
                                  final rows = (_episodes.length / cols).ceil();
                                  return RepaintBoundary(
                                    child: SizedBox(
                                      height: rows * 40.0 +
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
                                          childAspectRatio: itemW / 40.0,
                                        ),
                                        itemCount: _episodes.length,
                                        itemBuilder: (_, i) {
                                          final active =
                                              _episodes[i] == _playUrl;
                                          // 【第四十轮】与详情页同款进度：
                                          // 顶部横向轨宽度填满按钮 + 从左按比例
                                          // 填充的淡色块，都取自同一个 videoKey。
                                          final p = (progress[i] ?? 0.0)
                                              .clamp(0.0, 1.0);
                                          final seen = p > 0.01;
                                          return GestureDetector(
                                            onTap: () => _pickEpisode(i),
                                            child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                color: Colors.white.withOpacity(
                                                    active ? 0.16 : (seen ? 0.13 : 0.08)),
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                                border: Border.all(
                                                  color: active
                                                      ? const Color(0xFFFFD54F)
                                                      : (seen
                                                          ? st.brand.withOpacity(0.85)
                                                          : Colors.white
                                                              .withOpacity(0.14)),
                                                  width: active ? 2 : 1,
                                                ),
                                              ),
                                              child: ClipRRect(
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                                child: Stack(children: [
                                                  if (seen && p < 1)
                                                    Positioned.fill(
                                                      child: FractionallySizedBox(
                                                        alignment: Alignment.centerLeft,
                                                        widthFactor: p,
                                                        child: ColoredBox(
                                                            color: st.brand
                                                                .withOpacity(0.30)),
                                                      ),
                                                    ),
                                                  if (seen)
                                                    Positioned(
                                                      top: 0,
                                                      left: 0,
                                                      right: 0,
                                                      height: 3,
                                                      child: Stack(children: [
                                                        Positioned.fill(
                                                            child: ColoredBox(
                                                                color: Colors.white
                                                                    .withOpacity(0.18))),
                                                        FractionallySizedBox(
                                                          alignment:
                                                              Alignment.centerLeft,
                                                          widthFactor: p,
                                                          child: ColoredBox(
                                                              color: st.brand),
                                                        ),
                                                      ]),
                                                    ),
                                                  Center(
                                                    child: Text('${i + 1}',
                                                        style: TextStyle(
                                                            color: c.textPrimary,
                                                            fontSize: 12)),
                                                  ),
                                                ]),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  );
                                }),
                              ),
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
  final String speedBanner;
  /// 长按 0.25s + 左右滑动精确调进度（仅拖动期间显示，松手清空）
  final String seekBanner;
  final Duration seekTarget;
  final Duration durationForSeek;
  final ValueChanged<PointerDownEvent> onSeekDown;
  final void Function(PointerMoveEvent e, double width) onSeekMove;
  final ValueChanged<PointerUpEvent> onSeekUp;
  final ValueChanged<PointerCancelEvent> onSeekCancel;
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
  // 【第六十二轮】右上角设置侧边栏
  final bool showSettingsPanel;
  final String superScale;
  final String interp;
  final String backend;
  /// 【第六十二轮补丁】与进度比 double playRatio 区分：这是播放比例模式
  final String playerAspect;
  final VoidCallback onOpenSettings;
  final VoidCallback onCloseSettings;
  final ValueChanged<String> onSuperScaleChanged;
  final ValueChanged<String> onInterpChanged;
  final ValueChanged<String> onBackendChanged;
  final ValueChanged<String> onPlayRatioChanged;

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
    required this.speedBanner,
    required this.seekBanner,
    required this.seekTarget,
    required this.durationForSeek,
    required this.onSeekDown,
    required this.onSeekMove,
    required this.onSeekUp,
    required this.onSeekCancel,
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
    required this.showSettingsPanel,
    required this.superScale,
    required this.interp,
    required this.backend,
    required this.playerAspect,
    required this.onOpenSettings,
    required this.onCloseSettings,
    required this.onSuperScaleChanged,
    required this.onInterpChanged,
    required this.onBackendChanged,
    required this.onPlayRatioChanged,
  });

  static BoxFit _fitOf(String ratio) {
    if (ratio == '填充') return BoxFit.cover;
    if (ratio == '拉伸') return BoxFit.fill;
    return BoxFit.contain;
  }

  /// 【第六十五轮】超分 / 插帧共用档位表，但各自独立取值，含「关闭」。
  static const List<(String, String)> _scaleItems = <(String, String)>[
    ('off', '关闭'), ('auto', '自动'), ('2', '2x'), ('3', '3x'), ('4', '4x'),
  ];

  /// 档位 → 后处理强度。off 恒为 0，不挂任何层，零额外开销。
  static double _strengthOf(String v) {
    switch (v) {
      case 'off': return 0.0;
      case 'auto': return 0.45;
      case '2': return 0.30;
      case '3': return 0.60;
      case '4': return 0.90;
      default: return 0.45;
    }
  }

  static String _labelOf(String v) => _scaleItems
      .firstWhere((e) => e.$1 == v, orElse: () => ('auto', '自动'))
      .$2;

  /// 【第六十五轮】GPU/CPU 双后端可见后处理：
  /// GPU 路径走完整对比度+饱和度矩阵（Skia GPU 光栅）并配合原生高刷；
  /// CPU 路径只走轻量对比度矩阵、不请求高刷，帧开销更低。
  /// 返回 ColorFilter.matrix 的 20 项（4×5 行主序），强度全 0 时返回 null。
  static ColorFilter? _enhanceFilter(String srKey, String ipKey, String backend) {
    final double sr = _strengthOf(srKey);
    final double ip = _strengthOf(ipKey);
    if (sr == 0.0 && ip == 0.0) return null;
    final bool cpu = backend == 'cpu';
    final double c = 1.0 + (cpu ? 0.22 : 0.30) * sr - 0.06 * ip;
    final double sat = 1.0 + (cpu ? 0.0 : 0.20) * sr + 0.10 * ip;
    final double b = 0.012 * sr;
    final double k = c * sat;
    final double d = c * (1.0 - sat);
    final double bias = 0.5 - 0.5 * c + b;
    return ColorFilter.matrix(<double>[
      k + d * 0.2126, d * 0.7152, d * 0.0722, 0, bias,
      d * 0.2126, k + d * 0.7152, d * 0.0722, 0, bias,
      d * 0.2126, d * 0.7152, k + d * 0.0722, 0, bias,
      0, 0, 0, 1, 0,
    ]);
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  /// 【第六十二轮】播放比例真实作用于画面：
  /// 适应=contain / 填充=cover / 拉伸=fill / 16:9、4:3=固定画幅居中。
  Widget _videoLayer(VideoPlayerController controller) {
    Widget layer = FittedBox(
      fit: _fitOf(playerAspect),
      child: SizedBox(
        width: controller.value.size.width,
        height: controller.value.size.height,
        child: VideoPlayer(controller),
      ),
    );
    if (playerAspect == '16:9' || playerAspect == '4:3') {
      layer = Center(
        child: AspectRatio(
          aspectRatio: playerAspect == '16:9' ? 16 / 9 : 4 / 3,
          child: layer,
        ),
      );
    }
    // 【第六十五轮】超分/插帧即时生效；关闭时完全不挂层，保持流畅度。
    final ColorFilter? f = _enhanceFilter(superScale, interp, backend);
    return f == null ? layer : ColorFiltered(colorFilter: f, child: layer);
  }

  /// 【第六十五轮】超分 / 插帧共用外观但各自独立取值。
  Widget _enhanceDropdown(String value, ValueChanged<String> onChanged) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white24),
        ),
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          underline: const SizedBox.shrink(),
          dropdownColor: const Color(0xFF1A1A26),
          style: const TextStyle(color: Colors.white, fontSize: 13),
          items: _scaleItems
              .map((e) => DropdownMenuItem<String>(
                    value: e.$1,
                    child: Text(e.$2),
                  ))
              .toList(),
          onChanged: (v) => onChanged(v ?? 'off'),
        ),
      );

  /// 【第六十五轮】GPU 加速 / CPU 加速 / 自动。
  Widget _backendDropdown(String value, ValueChanged<String> onChanged) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white24),
        ),
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          underline: const SizedBox.shrink(),
          dropdownColor: const Color(0xFF1A1A26),
          style: const TextStyle(color: Colors.white, fontSize: 13),
          items: List<DropdownMenuItem<String>>.generate(
            Prefs.backendKeys.length,
            (int i) => DropdownMenuItem<String>(
              value: Prefs.backendKeys[i],
              child: Text(Prefs.backendLabels[i]),
            ),
          ),
          onChanged: (v) => onChanged(v ?? 'auto'),
        ),
      );

  /// 右上角设置按钮点开的侧边栏：不透明度 80%（0xCC）。
  Widget _settingsPanel() {
    return Material(
      color: Colors.transparent,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xCC101018),
          border: Border(left: BorderSide(color: Colors.white.withOpacity(0.16))),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text('播放设置',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.bold)),
                    ),
                    _plainPlayerIcon(Icons.close_rounded, onCloseSettings),
                  ],
                ),
                const SizedBox(height: 12),
                const Text('超分（清晰度增强）',
                    style: TextStyle(color: Colors.white70, fontSize: 12)),
                const SizedBox(height: 6),
                _enhanceDropdown(superScale, onSuperScaleChanged),
                const SizedBox(height: 16),
                const Text('插帧（运动顺滑）',
                    style: TextStyle(color: Colors.white70, fontSize: 12)),
                const SizedBox(height: 6),
                _enhanceDropdown(interp, onInterpChanged),
                const SizedBox(height: 16),
                const Text('加速方式',
                    style: TextStyle(color: Colors.white70, fontSize: 12)),
                const SizedBox(height: 6),
                _backendDropdown(backend, onBackendChanged),
                const SizedBox(height: 8),
                Text(
                  backend == 'cpu'
                      ? 'CPU 加速：轻量软件矩阵，不请求高刷，帧开销最低'
                      : (backend == 'gpu'
                          ? 'GPU 加速：显示侧光栅 + 按插帧档位请求高刷新率'
                          : '自动：按设备能力在 GPU / CPU 之间选择'),
                  style: const TextStyle(color: Colors.white54, fontSize: 10),
                ),
                const SizedBox(height: 6),
                const Text('两项互不影响，选「关闭」即不做任何后处理；'
                    '真 AI 插帧需播放内核支持，当前为 GPU 后处理 + 高刷顺滑',
                    style: TextStyle(color: Colors.white54, fontSize: 10)),
                const SizedBox(height: 18),
                const Text('播放比例',
                    style: TextStyle(color: Colors.white70, fontSize: 12)),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: DropdownButton<String>(
                    value: playerAspect,
                    isExpanded: true,
                    underline: const SizedBox.shrink(),
                    dropdownColor: const Color(0xFF1A1A26),
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    items: Prefs.playRatioOptions
                        .map((v) => DropdownMenuItem<String>(
                              value: v,
                              child: Text(v),
                            ))
                        .toList(),
                    onChanged: (v) => onPlayRatioChanged(v ?? '适应'),
                  ),
                ),
                const Spacer(),
                const Text('设置即时生效并本地保存',
                    style: TextStyle(color: Colors.white38, fontSize: 10)),
              ],
            ),
          ),
        ),
      ),
    );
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
      // 【第二十九轮】用 Listener 自管 0.25s 长按 + 连续水平位移。
      // GestureDetector 的 onLongPress 与 onHorizontalDrag* 会在手势竞技场
      // 互斥（long press 胜出后 drag 不再触发），拿不到连续 dx；Listener
      // 是 raw pointer，不参与竞技，tap / doubleTap 仍由内层识别。
      return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: locked ? null : onSeekDown,
      onPointerMove: locked ? null : (e) => onSeekMove(e, box.maxWidth),
      onPointerUp: locked ? null : onSeekUp,
      onPointerCancel: locked ? null : onSeekCancel,
      child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      // 锁定后画面手势全部禁掉：双击不再暂停 / 播放，长按不再精确 seek，
      // 单击也不再切换控制条。未锁定时三者照常可用。
      onTap: locked ? null : onToggle,
      onDoubleTap: locked ? null : onDoubleTapPlayPause,
      child: Stack(
        children: [
          // 视频画面
          Positioned.fill(
            child: ctrl != null && ctrl!.value.isInitialized
                ? _videoLayer(ctrl!)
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
                            if (_enhanceFilter(superScale, interp, backend) != null)
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Text(
                                  '超分${_labelOf(superScale)} · 插帧${_labelOf(interp)}'
                                  '${backend == 'cpu' ? ' · CPU' : ' · GPU'}',
                                  style: const TextStyle(
                                      color: Colors.white70, fontSize: 10),
                                ),
                              ),
                            _plainPlayerIcon(
                                Icons.tune_rounded, onOpenSettings),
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

                      // 【第六十二轮】点右上角设置按钮后从右侧滑出，80% 不透明
                  if (showSettingsPanel && !locked)
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onCloseSettings,
                        child: const ColoredBox(color: Colors.black26),
                      ),
                    ),
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    top: 0,
                    bottom: 0,
                    right: showSettingsPanel && !locked ? 0 : -320,
                    width: 300,
                    child: IgnorePointer(
                      ignoring: !showSettingsPanel,
                      child: _settingsPanel(),
                    ),
                  ),
            ],
              ),
            ),
            // 【第二十九轮】全屏锁按钮改成「跟随控制条显隐、不常驻」。
            // 仍挂在根 Stack（保证定位基准是整屏，右侧留白位置不变），
            // 但用 AnimatedOpacity 跟 controls 一起淡入淡出；4s 自动隐藏
            // 后不可点。锁定时 controls 恒为 true，按钮保持可见以便解锁。
            if (fullscreen)
              Positioned(
                right: 12,
                top: 0,
                bottom: 0,
                child: Center(
                  child: AnimatedOpacity(
                    opacity: controls ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 180),
                    child: IgnorePointer(
                      ignoring: !controls,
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

            // 【第三十轮】控制栏隐藏时，纯长按的「2.0倍播放」仍要显示。
            //
            // 旧版 speedBanner 只画在 `if (controls)` 的顶部渐变 Row 里，
            // 控制栏 4s 自动隐藏后整层不渲染 —— 于是 setPlaybackSpeed
            // 确实生效（视频快放），但屏幕上看不到任何提示。
            // 这里补一层独立提示：只在 !controls 时启用（controls 显示时
            // 仍用原来 Row 里的，避免两处重复），且独立于控制层显隐。
            if (!controls && speedBanner.isNotEmpty)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      margin: const EdgeInsets.only(top: 14),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 7),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.66),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Text(
                        speedBanner,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ),
              ),

            // 长按 0.25s 后左右滑动精确调进度：只在拖动期间显示 +Xs / -Xs，
            // 松手 _finishSeekGesture 清空 seekBanner，提示立即消失。
            // 独立于 controls 层，控制条自动隐藏时也看得见。
            if (seekBanner.isNotEmpty)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      margin: const EdgeInsets.only(top: 52),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.72),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(seekBanner,
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 22,
                                  fontWeight: FontWeight.bold)),
                          const SizedBox(height: 2),
                          Text(
                            '${_fmt(seekTarget)} / ${_fmt(durationForSeek)}',
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
        ],
      ),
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
