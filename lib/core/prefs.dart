import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'models.dart';

/// 本地持久化：与 Kotlin 版 Prefs.kt 的键名保持一致，方便双版行为对齐。
class Prefs {
  static const _defaultBase = 'https://ytv.ffurry.cc.cd';
  SharedPreferences? _sp;

  Future<SharedPreferences> get sp async =>
      _sp ??= await SharedPreferences.getInstance();

  Future<String> get baseUrl async => (await sp).getString('base_url') ?? _defaultBase;
  Future<void> setBaseUrl(String v) async =>
      (await sp).setString('base_url', v.trim().isEmpty ? _defaultBase : v.trim());

  Future<String> get apiPrefix async => (await sp).getString('api_prefix') ?? '';
  Future<void> setApiPrefix(String v) async => (await sp).setString('api_prefix', v);

  Future<String> get cookie async => (await sp).getString('cookie') ?? '';
  Future<void> setCookie(String v) async => (await sp).setString('cookie', v);
  bool isLoggedInSync(String cookie) => cookie.isNotEmpty;

  // ---- 记住密码（【第三十五轮】）----
  // 旧版只把「有没有 cookie」当作 _remember 的依据，从没真正存/回填过
  // 用户名密码，所以 cookie 一旦失效回到登录页就必须重输。这里补齐：
  // 登录成功后按勾选状态保存，进登录页时回填，取消勾选即清除。
  Future<bool> get rememberPassword async =>
      (await sp).getBool('remember_password') ?? false;
  Future<String> get savedUsername async =>
      (await sp).getString('saved_username') ?? '';
  Future<String> get savedPassword async =>
      (await sp).getString('saved_password') ?? '';
  Future<void> saveCredentials(String user, String pwd, bool remember) async {
    final p = await sp;
    await p.setBool('remember_password', remember);
    // 【第三十七轮】凭据始终保存：它是「token 24h 过期后静默续期」的
    // 唯一凭据。remember 只控制登录页是否自动回填；取消勾选不再删除，
    // 否则 24h 后无法自动换 cookie，用户就要重新登录。
    // 主动退出且未勾选时由 logout() 清理，不长期留存。
    await p.setString('saved_username', user.trim());
    await p.setString('saved_password', pwd);
  }

  Future<String> get role async => (await sp).getString('role') ?? '';
  Future<void> setRole(String v) async => (await sp).setString('role', v);

  Future<String> get storageType async => (await sp).getString('storage_type') ?? '';
  Future<void> setStorageType(String v) async => (await sp).setString('storage_type', v);
  bool _localMode(String t) => t.toLowerCase() == 'localstorage';
  Future<bool> get storageTypeIsLocal async => _localMode(await storageType);

  Future<String> get siteName async => (await sp).getString('site_name') ?? 'YETVPLUS';
  Future<void> setSiteName(String v) async => (await sp).setString('site_name', v);

  Future<String> get announcement async => (await sp).getString('announcement') ?? '';
  Future<void> setAnnouncement(String v) async => (await sp).setString('announcement', v);

  Future<bool> get registerEnabled async => (await sp).getBool('register_enabled') ?? false;
  Future<void> setRegisterEnabled(bool v) async => (await sp).setBool('register_enabled', v);

  Future<bool> get registerNeedInvite async => (await sp).getBool('reg_invite') ?? false;
  Future<void> setRegisterNeedInvite(bool v) async => (await sp).setBool('reg_invite', v);

  Future<bool> get oidcEnabled async => (await sp).getBool('oidc_enabled') ?? false;
  Future<void> setOidcEnabled(bool v) async => (await sp).setBool('oidc_enabled', v);
  Future<String> get oidcButtonText async => (await sp).getString('oidc_text') ?? '其他登录';
  Future<void> setOidcButtonText(String v) async => (await sp).setString('oidc_text', v);
  Future<String> get oidcAuthUrl async => (await sp).getString('oidc_auth') ?? '';
  Future<void> setOidcAuthUrl(String v) async => (await sp).setString('oidc_auth', v);

  Future<int> get themeColor async => (await sp).getInt('theme_color') ?? 0xFF7C6BFF;
  Future<void> setThemeColor(int v) async => (await sp).setInt('theme_color', v);

  Future<bool> get darkMode async => (await sp).getBool('dark_mode') ?? true;
  Future<void> setDarkMode(bool v) async => (await sp).setBool('dark_mode', v);

  Future<int> get refreshRate async => (await sp).getInt('refresh_rate') ?? 60;
  Future<void> setRefreshRate(int v) async => (await sp).setInt('refresh_rate', v);

  Future<String> get bgPath async => (await sp).getString('bg_path') ?? '';
  Future<void> setBgPath(String v) async => (await sp).setString('bg_path', v);
  // 【第三十一轮】普通下载固定 1 线程（设置页不再暴露该开关）。
  Future<int> get downloadThreads async => 1;
  Future<void> setDownloadThreads(int _) async {}

  /// 整合下载并发数：一个 ZIP 任务同时下几集，默认 2，范围 1~8。
  Future<int> get bundleConcurrency async =>
      ((await sp).getInt('bundle_concurrency') ?? 2).clamp(1, 8);
  Future<void> setBundleConcurrency(int v) async =>
      (await sp).setInt('bundle_concurrency', v.clamp(1, 8));

  /// 公告内容 hash：内容变化才弹一次，避免每次进 App 都打扰。
  Future<String> get announcementHash async =>
      (await sp).getString('announcement_hash') ?? '';
  Future<void> setAnnouncementHash(String v) async =>
      (await sp).setString('announcement_hash', v);

  // ---- 【第三十八轮】公告「72 小时不再提示」 ----
  // 勾选后写 now+72h；静默期内连公告数据都不拉取（省流量、也不打扰）。
  Future<int> get announcementMutedUntil async =>
      (await sp).getInt('announcement_muted_until') ?? 0;
  Future<bool> get announcementMuted async {
    final int until = await announcementMutedUntil;
    return DateTime.now().millisecondsSinceEpoch < until;
  }
  Future<void> muteAnnouncementFor72h() async {
    final int until = DateTime.now().millisecondsSinceEpoch +
        const Duration(hours: 72).inMilliseconds;
    await (await sp).setInt('announcement_muted_until', until);
  }
  Future<void> clearAnnouncementMute() async =>
      (await sp).remove('announcement_muted_until');

  /// 公告预拉取缓存：开屏页先取到，进首页立即弹，不再有延迟。
  /// 【第五十三轮】服务端源中文名缓存，冷启动第一帧就能显示中文名。
  static const _sourceNamesKey = 'yetvplus_source_names';
  Future<Map<String, String>> get sourceNamesCache async {
    try {
      final sp = await SharedPreferences.getInstance();
      final s = sp.getString(_sourceNamesKey) ?? '';
      if (s.isEmpty) return <String, String>{};
      return (jsonDecode(s) as Map)
          .map((dynamic k, dynamic v) =>
              MapEntry<String, String>('$k', '$v'));
    } catch (_) {
      return <String, String>{};
    }
  }

  Future<void> setSourceNamesCache(Map<String, String> names) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_sourceNamesKey, jsonEncode(names));
    } catch (_) {}
  }

  Future<String> get announcementCache async =>
      (await sp).getString('announcement_cache') ?? '';
  Future<void> setAnnouncementCache(String v) async =>
      (await sp).setString('announcement_cache', v);

  // ---- 【第三十八轮】账号 token 7 天，不再 24 小时重置 ----
  // 服务端 access token 仍可能 24h 过期，但那由请求级「静默重登」兜底；
  // App 主动续期周期改为 7 天，避免频繁重置把用户踢下线。
  Future<int> get lastTokenRefreshAt async =>
      (await sp).getInt('last_token_refresh_at') ?? 0;
  Future<void> setLastTokenRefreshAt(int v) async =>
      (await sp).setInt('last_token_refresh_at', v);

  // ---- 【第三十八轮】开屏页 24 小时显示一次 + 远程背景版本 ----
  Future<int> get lastSplashShownAt async =>
      (await sp).getInt('last_splash_shown_at') ?? 0;
  Future<void> setLastSplashShownAt(int v) async =>
      (await sp).setInt('last_splash_shown_at', v);
  Future<bool> shouldShowSplash() async {
    final int last = await lastSplashShownAt;
    return DateTime.now().millisecondsSinceEpoch - last >=
        const Duration(hours: 24).inMilliseconds;
  }
  /// 远程背景图的云端版本标识（hash / 时间戳），变化才重新下载覆盖。
  Future<String> get remoteBgVersion async =>
      (await sp).getString('remote_bg_version') ?? '';
  Future<void> setRemoteBgVersion(String v) async =>
      (await sp).setString('remote_bg_version', v);
  /// 远程背景图落盘路径（永久保存，不随缓存清理）。
  Future<String> get remoteBgPath async =>
      (await sp).getString('remote_bg_path') ?? '';
  Future<void> setRemoteBgPath(String v) async =>
      (await sp).setString('remote_bg_path', v);
  /// 用户是否手动从相册选过背景：选过就不再被远程图覆盖。
  Future<bool> get bgUserPicked async =>
      (await sp).getBool('bg_user_picked') ?? false;
  Future<void> setBgUserPicked(bool v) async =>
      (await sp).setBool('bg_user_picked', v);

  /// 默认 0：不再给背景蒙灰。只有用户在设置里拖过「暗化程度」才存值。
  Future<double> get bgDim async {
    final p = await sp;
    if (!p.containsKey('bg_dim')) return 0.0;
    return p.getDouble('bg_dim') ?? 0.0;
  }
  Future<void> setBgDim(double v) async => (await sp).setDouble('bg_dim', v);

  // 海报评分角标：0 锦旗 / 1 勋章 / 2 圆点（对应网页端 RATE_BADGE_STYLE）
  Future<int> get rateBadgeStyle async =>
      (await sp).getInt('rate_badge_style') ?? 0;
  Future<void> setRateBadgeStyle(int v) async =>
      (await sp).setInt('rate_badge_style', v.clamp(0, 2).toInt());

  // ---- 【第六十五轮】超分 / 插帧各自独立 + GPU/CPU 加速后端 ----
  /// 两项共用的档位表：'off'（关闭）| 'auto' | '2' | '3' | '4'
  /// 'off' 时不挂任何后处理层，零额外开销。
  static const List<String> enhanceKeys = <String>['off', 'auto', '2', '3', '4'];
  static const List<String> enhanceLabels = <String>['关闭', '自动', '2x', '3x', '4x'];
  /// 兼容旧调用点的别名（超分仍叫 superScale）
  static const List<String> superScaleKeys = enhanceKeys;
  static const List<String> superScaleLabels = enhanceLabels;
  /// 加速后端：'gpu'（GPU 光栅 + 高刷显示）| 'cpu'（软件光栅轻量矩阵）| 'auto'
  static const List<String> backendKeys = <String>['gpu', 'cpu', 'auto'];
  static const List<String> backendLabels = <String>['GPU 加速', 'CPU 加速', '自动'];

  Future<String> _enh(String key) async =>
      (await sp).getString(key) ?? 'auto';
  Future<void> _setEnh(String key, String v) async =>
      (await sp).setString(key, enhanceKeys.contains(v) ? v : 'auto');

  /// 超分（分辨率/清晰度增强），与插帧完全独立
  Future<String> get superScale => _enh('player_super_scale');
  Future<void> setSuperScale(String v) => _setEnh('player_super_scale', v);

  /// 插帧（运动平滑/高刷顺滑），与超分完全独立
  Future<String> get frameInterpolation => _enh('player_interpolation');
  Future<void> setFrameInterpolation(String v) =>
      _setEnh('player_interpolation', v);

  /// 后端：GPU 加速 / CPU 加速 / 自动（按设备能力选）
  Future<String> get enhanceBackend async =>
      (await sp).getString('player_enhance_backend') ?? 'auto';
  Future<void> setEnhanceBackend(String v) async =>
      (await sp).setString('player_enhance_backend',
          backendKeys.contains(v) ? v : 'auto');

  /// 播放比例：'适应' | '填充' | '拉伸' | '16:9' | '4:3'
  static const List<String> playRatioOptions = <String>[
    '适应', '填充', '拉伸', '16:9', '4:3',
  ];
  Future<String> get playRatio async =>
      (await sp).getString('player_ratio') ?? '适应';
  Future<void> setPlayRatio(String v) async => (await sp).setString(
      'player_ratio', playRatioOptions.contains(v) ? v : '适应');

  /// 数据来源：'server'（服务端 /api/* 取海报数据）| 'direct'（直连豆瓣代理等）
  static const List<String> dataSourceKeys = <String>['server', 'direct'];
  Future<String> get dataSource async =>
      (await sp).getString('data_source') ?? 'server';
  Future<void> setDataSource(String v) async => (await sp).setString(
      'data_source', dataSourceKeys.contains(v) ? v : 'server');
  /// 直连模式下备用豆瓣 CDN（主地址用 doubanProxyBase 配置）
  static const List<String> alternateDoubanBases = <String>[
    'https://m.douban.cmliussss.net',
    'https://m.douban.cmliusssn.net',
  ];

  /// 【第六十六轮】ACG 精品源（网页型）是否参与搜索，默认开启。
  Future<bool> get acgbibiEnabled async =>
      (await sp).getBool('acgbibi_enabled') ?? true;
  Future<void> setAcgbibiEnabled(bool v) async =>
      (await sp).setBool('acgbibi_enabled', v);

  /// 【第六十七轮补丁】ACG 精品源手动绑定的作品 hex（绕开伪静态路由猜测）。
  Future<String> get acgBindHex async =>
      (await sp).getString('acg_bind_hex') ?? '';
  Future<void> setAcgBindHex(String v) async =>
      (await sp).setString('acg_bind_hex', v);

  /// 【第七十三轮】绑定播放页的真实剧名，用于衍生标识一致性校验。
  Future<String> get acgBindName async =>
      (await sp).getString('acg_bind_name') ?? '';
  Future<void> setAcgBindName(String v) async =>
      (await sp).setString('acg_bind_name', v);

  /// 【第七十五轮】suggest 数字 id → 播放页 hex 的精确绑定表（JSON）。
  Future<String> get acgHexById async =>
      (await sp).getString('acg_hex_by_id') ?? '';
  Future<void> setAcgHexById(String v) async =>
      (await sp).setString('acg_hex_by_id', v);

  /// 【第七十六轮】Bangumi 封面缓存（标题归一化 → 图片 URL，JSON）。
  Future<String> get bangumiPosterMap async =>
      (await sp).getString('bangumi_poster_map') ?? '';
  Future<void> setBangumiPosterMap(String v) async =>
      (await sp).setString('bangumi_poster_map', v);

  /// 【第六十六轮补丁】关闭振动：false 时全局触感反馈短路。
  Future<bool> get hapticsEnabled async =>
      (await sp).getBool('haptics_enabled') ?? true;
  Future<void> setHapticsEnabled(bool v) async =>
      (await sp).setBool('haptics_enabled', v);

  // ---- 【第八十七轮】个人信息：昵称 / 头像（本地路径），可云端同步 ----
  Future<String> get userName async =>
      (await sp).getString('user_name') ?? '';
  Future<void> setUserName(String v) async =>
      (await sp).setString('user_name', v.trim());
  Future<String> get userAvatar async =>
      (await sp).getString('user_avatar') ?? '';
  Future<void> setUserAvatar(String v) async =>
      (await sp).setString('user_avatar', v.trim());

  // ---- 【第八十九轮】头像图片本体：压缩后 base64，随云端同步上传 ----
  // 云端只存这段文本（data:image/jpeg;base64,...），启动时读一次后
  // 写回本机缓存文件并缓存路径，换设备也能显示头像。
  Future<String> get userAvatarData async =>
      (await sp).getString('user_avatar_data') ?? '';
  Future<void> setUserAvatarData(String v) async =>
      (await sp).setString('user_avatar_data', v);

  // ---- 【第八十九轮】Bangumi 日历落盘缓存：网络失败时用上次好数据 ----
  Future<String> get bangumiCalendarCache async =>
      (await sp).getString('bangumi_calendar_cache') ?? '';
  Future<void> setBangumiCalendarCache(String v) async =>
      (await sp).setString('bangumi_calendar_cache', v);

  // ---- 【第八十六轮】Turso 云端同步开关 / 最后同步时间戳 ----
  // 【第八十九轮】云端同步默认开启、不可关闭，设置页不再显示开关。
  Future<bool> get cloudSyncEnabled async => true;
  Future<void> setCloudSyncEnabled(bool v) async {
    await (await sp).setBool('cloud_sync_enabled', true);
  }
  Future<int> get cloudLastSync async =>
      (await sp).getInt('cloud_last_sync') ?? 0;
  Future<void> setCloudLastSync(int v) async =>
      (await sp).setInt('cloud_last_sync', v);

  Future<bool> get mergeSearch async => (await sp).getBool('merge_search') ?? true;
  Future<void> setMergeSearch(bool v) async => (await sp).setBool('merge_search', v);

  // ---- 豆瓣数据源：直连网页端同款 CDN 代理 ----
  // 站点 /api/douban 忽略 start/page（实测永远回同一页），但网页端走的是
  // 浏览器直连 m.douban.cmliussss.net 代理，start/limit 天然生效。
  // App 默认也直连；关掉则回退站点 /api/douban。
  static const defaultDoubanProxy = 'https://m.douban.cmliussss.net';
  Future<bool> get doubanProxyEnabled async =>
      (await sp).getBool('douban_proxy') ?? true;
  Future<void> setDoubanProxyEnabled(bool v) async =>
      (await sp).setBool('douban_proxy', v);
  Future<String> get doubanProxyBase async =>
      (await sp).getString('douban_proxy_base') ?? defaultDoubanProxy;
  Future<void> setDoubanProxyBase(String v) async {
    final t = v.trim().replaceAll(RegExp(r'/+$'), '');
    await (await sp).setString(
        'douban_proxy_base', t.isEmpty ? defaultDoubanProxy : t);
  }

  // ---- 启动加载缓存（24 小时）----
  Future<int> get splashLoadedAt async => (await sp).getInt('splash_loaded_at') ?? 0;
  Future<void> setSplashLoadedAt(int v) async => (await sp).setInt('splash_loaded_at', v);
  Future<bool> get splashValid async {
    final t = await splashLoadedAt;
    return DateTime.now().millisecondsSinceEpoch - t < 24 * 60 * 60 * 1000;
  }

  // ---- 搜索历史 ----
  Future<List<String>> get searchHistory async =>
      (await sp).getStringList('search_history') ?? <String>[];
  Future<void> addSearchHistory(String q) async {
    final t = q.trim();
    if (t.isEmpty) return;
    final list = await searchHistory;
    list
      ..remove(t)
      ..insert(0, t);
    await (await sp).setStringList('search_history', list.take(20).toList());
  }
  Future<void> removeSearchHistory(String q) async {
    final list = await searchHistory;
    list.remove(q);
    await (await sp).setStringList('search_history', list);
  }
  Future<void> clearSearchHistory() async =>
      (await sp).setStringList('search_history', []);

  // ---- 观看进度（集数记忆）----
  /// 【第四十六轮】进度版本：每次写盘自增。详情页/播放页监听它即时刷新
  /// 选集按钮，不再依赖「从播放页返回时手动 setState」这一条脆弱路径。
  final ValueNotifier<int> progressVersion = ValueNotifier<int>(0);

  /// 第四十轮把 videoKey 改成「标题键」，但详情页、播放页、下载页、直链
  /// 页传进来的键并不总来自同一处（有的来自 _base.videoKey，有的是
  /// 'direct:xxx'，有的仍是 source::id）。单独一个前缀会让「写 A 读 B」，
  /// 表现为集数按钮上的已观看进度不生效。
  /// 统一在这里做别名双写/合并读：调用方把片名一起传进来即可。
  static List<String> progressAliases(String videoKey, String title) {
    final out = <String>[videoKey.trim()];
    final t = VideoItem.progressKeyForTitle(title);
    if (t.isNotEmpty && !out.contains(t)) out.add(t);
    return out.where((e) => e.isNotEmpty).toList();
  }

  Future<double> getProgress(String videoKey, int index, {String title = ''}) async {
    final p = await sp;
    double best = 0;
    for (final a in progressAliases(videoKey, title)) {
      final v = p.getDouble('wp_${a}_$index') ?? 0.0;
      if (v > best) best = v;
    }
    return best;
  }

  Future<void> setProgress(String videoKey, int index, double p,
      {String title = ''}) async {
    final sp0 = await sp;
    final v = p.clamp(0.0, 1.0);
    for (final a in progressAliases(videoKey, title)) {
      await sp0.setDouble('wp_${a}_$index', v);
    }
    progressVersion.value++;
  }

  Future<bool> isFinished(String videoKey, int index, {String title = ''}) async {
    final p = await sp;
    for (final a in progressAliases(videoKey, title)) {
      if (p.getBool('wf_${a}_$index') ?? false) return true;
    }
    return false;
  }

  Future<void> setFinished(String videoKey, int index, bool v,
      {String title = ''}) async {
    final sp0 = await sp;
    for (final a in progressAliases(videoKey, title)) {
      await sp0.setBool('wf_${a}_$index', v);
    }
    progressVersion.value++;
  }

  /// 一次遍历读出某部片全部集数的观看进度，供选集网格批量使用
  /// （避免每格一个 FutureBuilder / 一次 SharedPreferences 读取）。
  /// 别名前缀合并，同一集取较大值，避免旧键与新键互相遮蔽。
  Future<Map<int, double>> allProgress(String videoKey,
      {String title = ''}) async {
    final p = await sp;
    final out = <int, double>{};
    for (final a in progressAliases(videoKey, title)) {
      final prefix = 'wp_${a}_';
      for (final k in p.getKeys()) {
        if (!k.startsWith(prefix)) continue;
        final idx = int.tryParse(k.substring(prefix.length));
        if (idx == null) continue;
        final v = p.getDouble(k) ?? 0.0;
        if (v > (out[idx] ?? 0.0)) out[idx] = v;
      }
    }
    return out;
  }

  Future<void> clearProgress() async {
    final p = await sp;
    for (final k in p.getKeys().toList()) {
      if (k.startsWith('wp_') || k.startsWith('wf_')) p.remove(k);
    }
  }

  /// 【第四十轮】把旧 videoKey 下的进度搬到新的「标题键」，只跑一次。
  ///
  /// 旧键形如 `wp_{source}::{id}_{集号}`（正常的逐片键）；观看记录里存了
  /// videoKey 与 title，正好能建立映射。
  /// **故意跳过不含 '::' 的旧键**：那正是退化成采集源名的脏键
  /// （`wp_dyttzy_0`），里面混着多部片的进度，迁过去只会把错误扩散。
  /// 这些脏键留在磁盘上但新键不再引用，等同失效。
  Future<void> migrateLegacyProgress() async {
    final p = await sp;
    if (p.getBool('progress_key_migrated_v40') ?? false) return;
    try {
      final keys = p.getKeys().toList();
      for (final r in await watchRecords) {
        final nk = VideoItem.progressKeyForTitle(r.title);
        final ok = r.videoKey.trim();
        if (nk.isEmpty || ok.isEmpty || ok == nk || !ok.contains('::')) continue;
        for (final k in keys) {
          const preW = 'wp_';
          const preF = 'wf_';
          if (k.startsWith('$preW${ok}_')) {
            final idx = k.substring(('$preW${ok}_').length);
            final n = '$preW${nk}_$idx';
            if (!p.containsKey(n)) await p.setDouble(n, p.getDouble(k) ?? 0.0);
          } else if (k.startsWith('$preF${ok}_')) {
            final idx = k.substring(('$preF${ok}_').length);
            final n = '$preF${nk}_$idx';
            if (!p.containsKey(n)) await p.setBool(n, p.getBool(k) ?? false);
          }
        }
      }
    } catch (_) {
      // 迁移失败不阻塞启动；最坏是旧进度不可见，不影响新进度。
    } finally {
      await p.setBool('progress_key_migrated_v40', true);
    }
  }

  // ---- 观看记录：精确去重（同一部片只留最新），最多保留 20 部 ----
  // 版本通知：我的页用 ValueListenableBuilder 监听，播放器写入后立刻刷新。
  final ValueNotifier<int> watchRecordsVersion = ValueNotifier<int>(0);

  Future<List<WatchRecord>> get watchRecords async =>
      WatchRecord.decode((await sp).getString('watch_records') ?? '[]');
  Future<void> putWatchRecord(WatchRecord r) async {
    final list = await watchRecords;
    // 旧版用 OR 去重：只要片名相同或 videoKey 相同就删，聚合源里
    // videoKey 常常退化成同一个前缀，结果「只记录一个影视」。
    // 改成 AND —— 必须同一部片（key 与标题都一致）才更新它。
    list.removeWhere(
        (e) => e.videoKey == r.videoKey && e.title == r.title);
    list.insert(0, r);
    if (list.length > 20) list.removeRange(20, list.length);
    await (await sp).setString('watch_records', WatchRecord.encode(list));
    watchRecordsVersion.value++;
  }
  Future<void> removeWatchRecord(String key) async {
    final list = await watchRecords;
    list.removeWhere((e) => e.videoKey == key);
    await (await sp).setString('watch_records', WatchRecord.encode(list));
    watchRecordsVersion.value++;
  }
  Future<void> clearWatchRecords() async {
    await (await sp).setString('watch_records', '[]');
    watchRecordsVersion.value++;
  }

  // ---- 首页榜单 24h 缓存 ----
  Future<String?> getCache(String key) async {
    final p = await sp;
    final ts = p.getInt('cache_${key}_ts') ?? 0;
    if (DateTime.now().millisecondsSinceEpoch - ts > 24 * 60 * 60 * 1000) {
      return null;
    }
    return p.getString('cache_$key');
  }
  Future<void> putCache(String key, String json) async {
    final p = await sp;
    await p.setString('cache_$key', json);
    await p.setInt('cache_${key}_ts', DateTime.now().millisecondsSinceEpoch);
  }
  Future<void> clearCache() async {
    final p = await sp;
    for (final k in p.getKeys().toList()) {
      if (k.startsWith('cache_')) p.remove(k);
    }
  }

  // ---- 评分缓存（72 小时）----
  // 首页榜单本来就带 id + rate，预热后搜索按 douban_id 补分命中即零请求。
  // 结构：{ "id:37472452": {"r":"8.6","t":1700000000000}, "t:仙逆": {...} }
  static const int rateCacheTtlMs = 72 * 60 * 60 * 1000;
  static const int _rateCacheMax = 1000;
  static String rateCacheKeyById(String id) => 'id:${id.trim()}';
  static String rateCacheKeyByTitle(String title) => 't:${title.trim()}';

  static int _rateCacheTs(dynamic e) =>
      (e is Map && e['t'] is int) ? e['t'] as int : 0;

  Future<Map<String, Map<String, dynamic>>> _rateCacheRaw() async {
    final raw = (await sp).getString('rate_cache') ?? '{}';
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return <String, Map<String, dynamic>>{};
      return j.map((k, v) => MapEntry('$k',
          v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{}));
    } catch (_) {
      return <String, Map<String, dynamic>>{};
    }
  }

  bool _rateEntryValid(Map<String, dynamic> e) {
    final ts = e['t'];
    if (ts is! int) return false;
    if (DateTime.now().millisecondsSinceEpoch - ts >= rateCacheTtlMs) {
      return false;
    }
    final v = double.tryParse('${e['r'] ?? ''}');
    return v != null && v > 0 && v <= 10;
  }

  Future<String?> cachedRate(String key) async {
    final m = await _rateCacheRaw();
    final e = m[key];
    if (e == null || !_rateEntryValid(e)) return null;
    return '${e['r']}';
  }

  /// 一次读出全部有效条目，批量命中时避免重复解析 JSON。
  Future<Map<String, String>> get rateCacheSnapshot async {
    final m = await _rateCacheRaw();
    m.removeWhere((_, e) => !_rateEntryValid(e));
    return m.map((k, v) => MapEntry(k, '${v['r']}'));
  }

  Future<void> putCachedRates(Map<String, String> pairs) async {
    if (pairs.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final m = await _rateCacheRaw();
    m.removeWhere((_, e) => !_rateEntryValid(e));
    for (final kv in pairs.entries) {
      final k = kv.key.trim();
      final v = double.tryParse(kv.value.trim());
      if (k.isEmpty || v == null || v <= 0 || v > 10) continue;
      m[k] = <String, dynamic>{'r': v.toStringAsFixed(1), 't': now};
    }
    // 防止长期积累无限膨胀：超过上限按写入时间保留最新
    if (m.length > _rateCacheMax) {
      final keys = m.keys.toList()
        ..sort((a, b) => _rateCacheTs(m[b]).compareTo(_rateCacheTs(m[a])));
      for (final k in keys.skip(_rateCacheMax)) m.remove(k);
    }
    await (await sp).setString('rate_cache', jsonEncode(m));
  }

  Future<int> get rateCacheCount async =>
      (await rateCacheSnapshot).length;

  Future<void> clearRateCache() async {
    final p = await sp;
    await p.remove('rate_cache');
  }

  /// 【第七十一轮】WebView 验证会话抓到的全站「标题 → hex」索引 JSON。
  Future<String> get acgTitleHex async =>
      (await sp).getString('acg_title_hex') ?? '';
  Future<void> setAcgTitleHex(String v) async =>
      (await sp).setString('acg_title_hex', v);

  /// 【第七十一轮】ACG 源 JS 验证后的会话 cookie（跨启动复用）。
  Future<String> get acgCookie async =>
      (await sp).getString('acg_cookie') ?? '';
  Future<void> setAcgCookie(String v) async =>
      (await sp).setString('acg_cookie', v);

  /// 【第九十二轮】只有 WebView 会话里「搜索页不再出现验证挑战」才算通过。
  /// 之前只看 cookie 字符串非空：验证页点了「保存会话」但「继续访问」没生效时，
  /// 会把站点自设的无效 cookie 落盘，详情页据此跳过验证引导 → 永远 0 集。
  Future<bool> get acgVerified async =>
      (await sp).getBool('acg_verified') ?? false;
  Future<void> setAcgVerified(bool v) async =>
      (await sp).setBool('acg_verified', v);

  Future<void> logout() async {
    await setCookie('');
    await setRole('');
    // 用户主动退出且没勾「记住密码」→ 清掉续期凭据，不长期留存。
    if (!(await rememberPassword)) {
      final p = await sp;
      await p.remove('saved_username');
      await p.remove('saved_password');
    }
  }
}
