import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'prefs.dart';
import 'models.dart';
import 'acgbibi_source.dart';

/// 数据源自检结果（一条 = 一次请求）。UI 按 label+start 归并展示。
class DoubanProbe {
  final String label;
  final String base;
  final int start;
  final int code;
  final int count;
  final String firstId;
  final int ms;
  final String error;

  const DoubanProbe({
    required this.label,
    required this.base,
    required this.start,
    required this.code,
    required this.count,
    required this.firstId,
    required this.ms,
    this.error = '',
  });

  bool get ok => code >= 200 && code < 300 && count > 0;
}

/// 【第三十六轮】服务端 access token 过期时常返回 **200 + 纯文本**
/// "Access token expired"（不是 401）。旧版 get() 直接 jsonDecode，
/// 于是抛 FormatException，界面显示
/// "搜索失败：FormatException: Unexpected character (at character 1) ..."。
/// 现在识别为会话过期 → 用记住的凭据静默重登 → 重发请求。
class SessionExpiredException implements Exception {
  const SessionExpiredException();
  @override
  // 【第三十七轮】不再踢登录页，文案不能误导用户去「重新登录」；
  // 6h 定时续期 + 请求级重登会自动恢复，点一下重试即可。
  String toString() => '连接已过期，正在自动恢复，请重试';
}

/// 服务器返回了非 JSON 内容（HTML 错误页 / 网关提示等）：
/// 包装成中文可读文案，不再把 FormatException 原样抛给用户。
class ApiResponseException implements Exception {
  ApiResponseException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 对应 Kotlin 版 ApiClient + Repo。
/// 只请求站点 /api/*，不加载任何网页。
class Api {
  final Prefs prefs;
  late final Dio _dio;

  /// 站点返回 401 时置为 true，界面层据此强制退出登录
  bool sessionExpired = false;
  bool lastUnauthorized = false;

  /// 【第三十六轮】会话真的过期、且自动重登也失败时触发。
  /// 由根组件挂上，切回登录页（登录页会回填记住的账号密码）。
  void Function()? onSessionExpired;
  /// 并发锁：多个请求同时撞上 token 过期，只发一次 /api/login。
  Future<bool>? _reloginFuture;
  bool _expiredFired = false;
  int _lastRefreshAt = 0;

  static const _ua =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Mobile Safari/537.36';
  // 豆瓣 rexxar 移动端接口要求 Referer 来自 douban.com，否则 400
  static const _doubanUa =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

  Api(this.prefs) {
    _dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 60),
      sendTimeout: const Duration(seconds: 30),
      responseType: ResponseType.plain,
      validateStatus: (_) => true,
    ));
    // 与原版一致：忽略证书校验，兼容自签名采集源
    (_dio.httpClientAdapter as IOHttpClientAdapter).onHttpClientCreate = (client) {
      client.badCertificateCallback = (_, __, ___) => true;
      return client;
    };
  }

  Future<Map<String, String>> _headers({bool withCookie = true}) async {
    final base = await prefs.baseUrl;
    // 【第三十七轮】登录 / 注册 / 静默重登必须能「不带已过期的 cookie」：
    // 服务端中间件会在校验 body 之前先校验 Cookie 里的 token，token 一过期
    // 就直接返回 "Access token expired"，导致自动重登永远失败 → 24h 后
    // 必被踢回登录页。这是上一轮没根治的真因。
    final cookie = withCookie ? await prefs.cookie : '';
    return {
      'User-Agent': _ua,
      'Accept': 'application/json, text/plain, */*',
      'Referer': '$base/',
      if (cookie.isNotEmpty) 'Cookie': cookie,
    };
  }

  Future<String> _url(String path) async {
    final base = (await prefs.baseUrl).replaceAll(RegExp(r'/+$'), '');
    final prefix = await prefs.apiPrefix;
    final p = path.startsWith('/') ? path : '/$path';
    return '$base${prefix.isEmpty ? '' : prefix}$p';
  }

  /// 【第三十六轮】正文是否为「token 过期」提示。
  /// 站点常见形态：HTTP 200 + 纯文本 `Access token expired`，也有包在
  /// JSON 错误对象里的。只认明确的过期文案，**不把单纯 401 当过期** ——
  /// /api/admin/config 对普通用户 401 是常态，第三十一轮特意修过
  /// 「任意 401 都踢登录」，这里必须保持。
  bool _tokenExpiredText(String body) {
    final t = body.trim().toLowerCase();
    if (t.isEmpty) return false;
    return t.contains('access token expired') ||
        t.contains('token expired') ||
        t.contains('session expired') ||
        t.contains('token已过期') ||
        t.contains('登录已过期') ||
        t.contains('登录状态已失效');
  }

  /// 用「记住密码」保存的凭据静默重新登录一次，换一张新 cookie。
  /// 带并发锁：同一波请求只发一次 /api/login。
  Future<bool> _silentRelogin() async {
    final running = _reloginFuture;
    if (running != null) return await running;
    final f = _doRelogin();
    _reloginFuture = f;
    try {
      final ok = await f;
      if (ok) _expiredFired = false; // 重登成功，允许后续再次判定
      return ok;
    } finally {
      if (identical(_reloginFuture, f)) _reloginFuture = null;
    }
  }

  Future<bool> _doRelogin() async {
    try {
      // 凭据在登录成功时始终保存（勾选只决定登录页是否回填），
      // 因此这里不再要求 rememberPassword == true。
      final u = await prefs.savedUsername;
      final p = await prefs.savedPassword;
      if (u.isEmpty || p.isEmpty) return false;
      final old = await prefs.cookie;
      // 关键：先摘掉过期 cookie，否则 /api/login 会被中间件直接挡回
      // "Access token expired"，重登永远拿不到新 token。
      if (old.isNotEmpty) await prefs.setCookie('');
      try {
        final err = await login(u, p, await prefs.storageTypeIsLocal);
        if (err == null && (await prefs.cookie).isNotEmpty) {
          _lastRefreshAt = DateTime.now().millisecondsSinceEpoch;
          return true;
        }
        // 失败也恢复原 cookie：绝不因为一次续期失败就把用户踢下线。
        if (old.isNotEmpty) await prefs.setCookie(old);
        return false;
      } catch (_) {
        if (old.isNotEmpty) await prefs.setCookie(old);
        return false;
      }
    } catch (_) {
      return false;
    }
  }

  /// 【第三十六轮】每次冷启动在法阵开屏期间主动续期一次。
  /// 服务端 access token 约 24 小时过期；提前换 cookie 后，24h 后
  /// 第一次搜索不会再撞上 "Access token expired" 纯文本。
  /// 没登录 / 没记住密码时直接跳过，绝不动当前有效的 cookie。
  /// 【第三十八轮】账号 token 不再每 24 小时（更不会每 6 小时）重置，
  /// 主动续期周期改为 7 天。服务端 access token 若中途过期，仍由
  /// 请求级 _silentRelogin 无感兜底，用户不会被踢下线。
  static const int kTokenRefreshIntervalMs = 7 * 24 * 60 * 60 * 1000;

  Future<bool> refreshSession() async {
    if ((await prefs.cookie).isEmpty) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastRefreshAt < 5 * 60 * 1000) return true;
    final int last = await prefs.lastTokenRefreshAt;
    if (now - last < kTokenRefreshIntervalMs) return true;
    final bool ok = await _silentRelogin();
    if (ok) await prefs.setLastTokenRefreshAt(now);
    return ok;
  }

  Future<void> _fireExpired() async {
    // 【第三十七轮】绝不清 cookie、绝不切登录页。
    // 第三十六轮在「自动重登失败」时 prefs.logout() + onSessionExpired()
    // 回登录页，这正是用户反复反馈的「24 小时之后还是这样」。登录态只由
    // 用户主动退出决定；这里仅留诊断标记，请求抛中文异常给「重试」，
    // 6h 定时器 / 下次回前台 / 下次冷启动会继续尝试换 cookie。
    if (_expiredFired) return;
    _expiredFired = true;
    sessionExpired = true; // 仅诊断用，界面不再据此强制登出
  }

  /// 非 JSON 正文统一包装，避免界面出现
  /// "FormatException: Unexpected character (at character 1)"。
  dynamic _decode(String body) {
    try {
      return jsonDecode(body);
    } on FormatException {
      final t = body.trim();
      final preview = t.length > 90 ? '${t.substring(0, 90)}…' : t;
      throw ApiResponseException('服务器返回异常内容：$preview');
    }
  }

  /// 【第三十七轮】外部数据源（豆瓣 CDN 代理 / 采集源）专用解析：
  /// 它们自己的 access token 也可能 24h 过期并返回 200 + 纯文本
  /// "Access token expired"，这与站点登录态无关。一律静默返回 null
  /// 让上层回退，绝不把 FormatException 抛到界面上。
  dynamic _decodeExternal(String body) {
    final t = body.trim();
    if (t.isEmpty) return null;
    if (_tokenExpiredText(t)) return null;
    try {
      return jsonDecode(t);
    } catch (_) {
      return null;
    }
  }

  Future<dynamic> get(String path,
          {Map<String, String>? params, bool omitCookie = false}) =>
      _getOnce(path, params, true, omitCookie: omitCookie);

  Future<dynamic> _getOnce(String path, Map<String, String>? params,
      bool allowRelogin, {bool omitCookie = false}) async {
    Future<Response<dynamic>> send() async {
      return _dio.get(
        await _url(path),
        queryParameters: params,
        options: Options(headers: await _headers(withCookie: !omitCookie)),
      );
    }
    var resp = await send();
    _checkCode(resp);
    var body = '${resp.data}';
    if (_tokenExpiredText(body)) {
      if (allowRelogin && await _silentRelogin()) {
        resp = await send(); // 新 cookie 已写入 prefs，_headers() 会自动带上
        _checkCode(resp);
        body = '${resp.data}';
      }
      if (_tokenExpiredText(body)) {
        await _fireExpired();
        throw const SessionExpiredException();
      }
    }
    if (body.trim().isEmpty) return null;
    return _decode(body);
  }

  Future<dynamic> post(String path, Map<String, dynamic> body,
          {bool saveCookie = false, bool omitCookie = false}) =>
      _postOnce(path, body, saveCookie, true, omitCookie: omitCookie);

  Future<dynamic> _postOnce(String path, Map<String, dynamic> body,
      bool saveCookie, bool allowRelogin, {bool omitCookie = false}) async {
    Future<Response<dynamic>> send() async {
      return _dio.post(
        await _url(path),
        data: jsonEncode(body),
        options: Options(
          headers: {
            ...await _headers(withCookie: !omitCookie),
            'Content-Type': 'application/json; charset=utf-8',
          },
        ),
      );
    }
    var resp = await send();
    _checkCode(resp);
    var text = '${resp.data}';
    if (_tokenExpiredText(text)) {
      if (allowRelogin && await _silentRelogin()) {
        resp = await send();
        _checkCode(resp);
        text = '${resp.data}';
      }
      if (_tokenExpiredText(text)) {
        // allowRelogin=false 说明这是重登链路里的 /api/login 本身，
        // 此时不触发回调切页，避免递归。
        if (allowRelogin) await _fireExpired();
        throw const SessionExpiredException();
      }
    }
    if (saveCookie) {
      final raw = resp.headers['set-cookie']?.join('; ') ?? '';
      if (raw.isNotEmpty) await prefs.setCookie(raw);
    }
    return text.trim().isEmpty ? null : _decode(text);
  }

  void _checkCode(Response resp) {
    // 【第三十一轮】只记录，不再把 401 直接判成「登录态过期」。
    // /api/admin/config 用于公告、采集源/豆瓣代理偶发 401 都是常态，
    // 旧版任何一次 401 都会触发 main.dart 的轮询 logout()，导致
    // 不到一天就被踢回登录页。现在**单纯 401 一律不判过期**；
    // 只有正文明确写 "Access token expired" 才走第三十六轮的
    // 「静默重登 → 重发」，重登也失败才清 cookie 回登录页。
    lastUnauthorized = resp.statusCode == 401;
  }

  /// 带状态码/原始文本的诊断请求（原版 getRaw）
  Future<({int code, String body})> raw(String path,
      {Map<String, String>? params}) async {
    try {
      final r = await _dio.get(await _url(path),
          queryParameters: params,
          options: Options(headers: await _headers()));
      return (code: r.statusCode ?? 0, body: '${r.data}');
    } catch (e) {
      return (code: -1, body: '$e');
    }
  }

  /// 【第五十七轮】服务端代理清单：网页端「去广告」按钮背后的同一条
  /// 链路。按候选路径依次请求，返回第一份有效 m3u8 正文。
  ///
  /// 只拿清单文本、不让服务端代管分片：分片仍由 App 直连 CDN 下载，
  /// 后台下载速度与断点续传完全不变，也不增加服务端流量。
  Future<({String path, String body})> proxyM3u8(String url,
      {String source = ''}) async {
    final Map<String, String> base = <String, String>{
      'url': url,
      if (source.isNotEmpty) 'source': source,
    };
    for (final String p in <String>[
      '/api/proxy-m3u8',
      '/api/proxy/adfree/m3u8',
      '/api/ad-free/m3u8',
    ]) {
      final ({int code, String body}) r = await raw(p, params: base);
      if (r.code >= 200 && r.code < 300 && r.body.contains('#EXTM3U')) {
        return (path: p, body: r.body);
      }
    }
    // 部分部署要求显式 adblock=true 才执行过滤
    for (final String p in <String>[
      '/api/proxy-m3u8',
      '/api/proxy/adfree/m3u8',
    ]) {
      final ({int code, String body}) r = await raw(p,
          params: <String, String>{...base, 'adblock': 'true'});
      if (r.code >= 200 && r.code < 300 && r.body.contains('#EXTM3U')) {
        return (path: '$p?adblock', body: r.body);
      }
    }
    return (path: '', body: '');
  }

  /// 【第五十七轮】站长是否在后台配了自定义去广告脚本。
  /// /api/ad-filter 是公开接口（无需站长权限），下发 code + version。
  /// 仅用于诊断展示，不执行脚本（App 没有 JS 引擎，由服务端代理执行）。
  Future<({int version, bool configured})> adFilterStatus() async {
    try {
      final dynamic j = await get('/api/ad-filter');
      if (j is Map) {
        final Map<String, dynamic> m = Map<String, dynamic>.from(j);
        final int v = int.tryParse('${m['version'] ?? m['Version'] ?? 0}') ?? 0;
        final String code = _s(m, ['code', 'Code', 'customAdFilterCode']);
        return (version: v, configured: v > 0 || code.isNotEmpty);
      }
    } catch (_) {}
    return (version: 0, configured: false);
  }

  // ---------------- 业务接口 ----------------

  Future<SiteConfig> serverConfig() async {
    final j = await get('/api/server-config');
    if (j is! Map) return const SiteConfig();
    final m = Map<String, dynamic>.from(j);
    return SiteConfig(
      siteName: _s(m, ['SiteName', 'siteName'], def: 'YETVPLUS'),
      // 【第三十五轮】公告字段也可能直接挂在 server-config 上；
      // admin/config 对部分部署会 401 / 返回非 JSON，这里是第二来源。
      announcement: _s(m, [
        'Announcement', 'announcement',
        'SiteAnnouncement', 'siteAnnouncement'
      ]),
      storageType: _s(m, ['StorageType', 'storageType']),
      enableRegister: _b(m, ['EnableRegistration', 'enableRegistration']),
      requireInvite: _b(m, [
        'RequireRegistrationInviteCode',
        'requireRegistrationInviteCode'
      ]),
      homeBackgroundImage: _s(m, ['homeBackgroundImage']),
    );
  }

  /// 【第五十三轮】公开的采集源配置：普通用户也能拿到 key→中文名。
  /// /api/admin/config 往往要求站长权限（401），所以详情页源名先看这里，
  /// 拿不到再回退 adminConfig 的 SourceConfig 与内置中文名表。
  /// 返回空 Map 表示接口不可用，调用方静默降级即可。
  Future<Map<String, String>> sourceNames() async {
    final Map<String, String> out = <String, String>{};
    void collect(dynamic node) {
      if (node is! Map) return;
      final Map<String, dynamic> m = Map<String, dynamic>.from(node);
      // 形态 A：{"sources":[{"key":"yzzy","name":"优质资源"}, ...]}
      for (final String k in <String>['sources', 'SourceConfig',
          'sourceConfig', 'api_site', 'apiSite']) {
        final dynamic v = m[k];
        if (v is List) {
          for (final dynamic e in v) {
            if (e is Map) {
              final Map<String, dynamic> x = Map<String, dynamic>.from(e);
              final String key = _s(x, ['key', 'Key', 'siteKey']);
              final String name = _s(x, ['name', 'Name', 'siteName']);
              if (key.isNotEmpty && name.isNotEmpty) out[key] = name;
            }
          }
        } else if (v is Map) {
          final Map<String, dynamic> x = Map<String, dynamic>.from(v);
          // 形态 B：{"api_site":{"yzzy":{"name":"优质资源"}}}
          x.forEach((dynamic k, dynamic val) {
            if (val is Map) {
              final String name = _s(Map<String, dynamic>.from(val),
                  ['name', 'Name']);
              if (name.isNotEmpty) out['$k'] = name;
            }
          });
        }
      }
      // 形态 C：{"Config":{"SourceConfig":[...]}}
      for (final String k in <String>['Config', 'config',
          'SiteConfig', 'siteConfig']) {
        final dynamic v = m[k];
        if (v is Map) collect(v);
      }
    }
    try {
      final dynamic j = await get('/api/config/sources');
      collect(j);
      if (out.isNotEmpty) return out;
    } catch (_) {}
    try {
      final r = await raw('/api/config/sources');
      if (r.code >= 200 && r.code < 300 && r.body.isNotEmpty) {
        collect(jsonDecode(r.body));
      }
    } catch (_) {}
    return out;
  }

  /// 公告藏在 /api/admin/config → Config.SiteConfig.Announcement
  Future<({String announcement, List<SourceItem> sources, List<UserItem> users, List<String> categories, String role})>
      adminConfig() async {
    String announcement = '';
    final sources = <SourceItem>[];
    final users = <UserItem>[];
    final categories = <String>[];
    String role = '';
    dynamic j;
    String rawBody = '';
    try {
      j = await get('/api/admin/config');
    } catch (_) {
      // 【第三十五轮】get() 里 jsonDecode 一失败就会把整段吞掉（旧版
      // catch(_){} 直接返回空公告），于是弹窗永远不显示。这里改用
      // raw() 拿原始文本，再用正则兜底抠出 Announcement 字段。
      try {
        final r = await raw('/api/admin/config');
        rawBody = r.body;
      } catch (_) {}
    }
    // 多路径解析：不同 MoonTVPlus 版本公告挂在
    //   Config.SiteConfig.Announcement / Config.Announcement /
    //   SiteConfig.Announcement / 根 Announcement
    String _annFrom(dynamic node) {
      if (node is! Map) return '';
      final m = Map<String, dynamic>.from(node);
      final direct = _s(m, [
        'Announcement', 'announcement',
        'SiteAnnouncement', 'siteAnnouncement',
        'Notice', 'notice'
      ]);
      if (direct.isNotEmpty) return direct;
      for (final k in ['SiteConfig', 'siteConfig', 'Config', 'config']) {
        final v = m[k];
        if (v is Map) {
          final got = _annFrom(v);
          if (got.isNotEmpty) return got;
        }
      }
      return '';
    }

    try {
      if (j is Map) {
        final m = Map<String, dynamic>.from(j);
        role = _s(m, ['Role', 'role']);
        final cfg = m['Config'];
        final root = cfg is Map ? Map<String, dynamic>.from(cfg) : m;

        announcement = _annFrom(m);
        if (announcement.isEmpty) announcement = _annFrom(root);
        final site = _findMap(root, ['SiteConfig', 'siteConfig']);
        if (announcement.isEmpty && site != null) {
          announcement = _annFrom(site);
        }

        // SourceConfig 数组
        final src = _findList(root, ['SourceConfig', 'sourceConfig', 'sources']);
        for (final e in src ?? []) {
          if (e is Map) {
            final x = Map<String, dynamic>.from(e);
            sources.add(SourceItem(
              key: _s(x, ['key', 'Key']),
              name: _s(x, ['name', 'Name']),
              api: _s(x, ['api', 'Api']),
              detail: _s(x, ['detail', 'Detail']),
              from: _s(x, ['from', 'From']),
              disabled: _b(x, ['disabled', 'Disabled']),
              weight: _i(x, ['weight', 'Weight']),
            ));
          }
        }
        // ConfigFile 里的 api_site（旧形态兜底）
        if (sources.isEmpty) {
          final file = _s(root, ['ConfigFile', 'configFile']);
          if (file.isNotEmpty) {
            try {
              final c = jsonDecode(file);
              final siteMap = c is Map ? c['api_site'] : null;
              if (siteMap is Map) {
                siteMap.forEach((k, v) {
                  if (v is Map) {
                    sources.add(SourceItem(
                      key: '$k',
                      name: _s(Map<String, dynamic>.from(v), ['name']),
                      api: _s(Map<String, dynamic>.from(v), ['api']),
                      from: 'config',
                    ));
                  }
                });
              }
            } catch (_) {}
          }
        }

        // 用户
        final userCfg = _findMap(root, ['UserConfig', 'userConfig']);
        final ul = _findList(userCfg ?? root, ['Users', 'users']);
        for (final e in ul ?? []) {
          if (e is Map) {
            final x = Map<String, dynamic>.from(e);
            users.add(UserItem(
              username: _s(x, ['username', 'Username']),
              role: _s(x, ['role', 'Role'], def: 'user'),
              banned: _b(x, ['banned', 'Banned']),
            ));
          }
        }

        final cats = _findList(root, ['CustomCategories', 'customCategories']);
        for (final e in cats ?? []) {
          if (e is Map) {
            final x = Map<String, dynamic>.from(e);
            categories.add(_s(x, ['name', 'Name', 'title']));
          } else if (e is String) {
            categories.add(e);
          }
        }
      }
    } catch (_) {}
    // 原始文本兜底：接口返回 HTML/401 但正文里仍带 Announcement 字段，
    // 或 get() 成功却是个 {"error":...} 的 Map（字段对不上）时，再拉一次
    // 原始文本用正则抓。只在公告为空时才多发这一个请求。
    if (announcement.isEmpty && rawBody.isEmpty) {
      try {
        final r = await raw('/api/admin/config');
        rawBody = r.body;
      } catch (_) {}
    }
    if (announcement.isEmpty && rawBody.isNotEmpty) {
      final re = RegExp(
          r'"(?:Announcement|announcement|Notice|notice)"\s*:\s*"((?:\\.|[^"\\])*)"');
      final m = re.firstMatch(rawBody);
      if (m != null) {
        try {
          announcement = jsonDecode('"${m.group(1)}"') as String;
        } catch (_) {
          announcement = m.group(1) ?? '';
        }
      }
    }
    if (announcement.isEmpty && j is String) {
      final m = RegExp(r'"(?:Announcement|announcement)"\s*:\s*"((?:\\.|[^"\\])*)"')
          .firstMatch(j);
      if (m != null) announcement = m.group(1) ?? '';
    }
    return (
      announcement: announcement,
      sources: sources,
      users: users,
      categories: categories.where((e) => e.isNotEmpty).toList(),
      role: role,
    );
  }

  /// 【第三十八轮】公告专用拉取：加载页一启动就并行发起，避免进首页
  /// 才请求造成弹窗延迟。72 小时静默期由调用方判断是否调用本方法，
  /// 静默期内连这一个请求都不发。
  Future<String> fetchAnnouncement() async {
    try {
      final adm = await adminConfig();
      final a = adm.announcement.trim();
      if (a.isNotEmpty) return a;
    } catch (_) {}
    try {
      final cfg = await serverConfig();
      final a = cfg.announcement.trim();
      if (a.isNotEmpty) return a;
    } catch (_) {}
    return '';
  }

  Future<List<VideoItem>> search(String q) async {
    // 【第六十六轮补丁】网页型源与服务端搜索并行发起：既不拖慢主搜索，
    // 服务端返回异常时 ACG 结果也不会被 `if (j is! Map) return []` 丢掉。
    Future<List<VideoItem>>? acgFuture;
    try {
      if (await prefs.acgbibiEnabled) acgFuture = AcgbibiSource.search(q);
    } catch (e) {
      AcgbibiSource.lastDiagnosis = '搜索分流异常：$e';
    }
    final j = await get('/api/search', params: {'q': q});
    final arr = j is Map
        ? _findList(Map<String, dynamic>.from(j), ['results', 'list', 'data'])
        : null;
    final out = <VideoItem>[];
    for (final e in arr ?? []) {
      if (e is Map) {
        final m = Map<String, dynamic>.from(e);
        out.add(VideoItem(
          source: _s(m, ['source', 'Source']),
          id: _s(m, ['id', 'Id']),
          key: _s(m, ['key', 'Key', 'source']),
          title: _s(m, ['title', 'Title', 'vod_name']),
          poster: _s(m, ['poster', 'Poster', 'vod_pic']),
          year: _s(m, ['year', 'Year']),
          rate: _extractRate(m),
          doubanId: _extractDoubanId(m),
          desc: _s(m, ['desc', 'Desc', 'vod_content']),
          episodes: _episodes(m),
        ));
      }
    }
    // 【第六十六轮】网页型视频源与采集源并列出现在搜索结果里。
    // 补丁：不再静默吞掉异常，设置页一键测试能看到具体原因。
    if (acgFuture != null) {
      try {
        out.addAll(await acgFuture);
        // 【第七十五轮】精确绑定落盘，冷启动后从历史/收藏进详情也能对上。
        await prefs.setAcgHexById(AcgbibiSource.exportHexById());
      } catch (e) {
        AcgbibiSource.lastDiagnosis = '搜索分流异常：$e';
      }
    }
    await _warmRateCacheFromSearch(out);
    return out;
  }

  /// 采集源返回的 `douban_id` 是精确豆瓣条目号。
  /// 截图实测（/api/search?q=仙逆）：37472452 / 36999840 / ...，
  /// 而 `rate` 全为空、`vod_remarks` 只是 "HD国语" 这类清晰度标记。
  /// 所以评分不该靠片名猜，直接用这个 id 查豆瓣最准。
  static String _extractDoubanId(Map<String, dynamic> m) {
    for (final k in <String>[
      'douban_id', 'doubanId', 'vod_douban_id', 'dbid', 'db_id',
    ]) {
      final v = m[k];
      if (v == null) continue;
      final t = '$v'.trim();
      if (RegExp(r'^\d{5,12}$').hasMatch(t)) return t;
    }
    return '';
  }

  /// 采集源的评分字段名五花八门，且常把「豆瓣8.6」塞进备注。
  /// 这里只提取真实存在的数值，绝不编造分数。
  static String _extractRate(Map<String, dynamic> m) {
    final String direct = _rateFromMap(m);
    if (direct.isNotEmpty) return direct;
    for (final k in <String>[
      'vod_score', 'score', 'douban_score',
      'rating_value', 'vod_douban_score',
      'doubanRating', 'dbScore',
    ]) {
      final v = m[k];
      if (v == null) continue;
      if (v is num) {
        final d = v.toDouble();
        if (d > 0 && d <= 10) return d.toStringAsFixed(1);
      } else if (v is String) {
        final t = v.trim();
        final hit = RegExp(r'\d{1,2}(?:\.\d{1,2})?').firstMatch(t);
        if (hit != null) {
          final d = double.tryParse(hit.group(0)!) ?? 0;
          if (d > 0 && d <= 10) return d.toStringAsFixed(1);
        }
      }
    }
    // 兜底：从备注/简介里找「x.x 分」「豆瓣 x.x」。
    // 要求带小数点，所以 "HD国语" / "2026" / "第148集" 都不会误判。
    final note = <String>[
      for (final k in <String>[
        'vod_remarks', 'remarks', 'note', 'vod_content', 'desc'
      ])
        if (m[k] != null) m[k].toString(),
    ].join(' ');
    final mm = RegExp(r'(?:豆瓣|评分|评分[:：]?\s*)?(\d{1,2}\.\d{1,2})\s*分?')
        .firstMatch(note);
    if (mm != null) {
      final d = double.tryParse(mm.group(1)!) ?? 0;
      if (d > 0 && d <= 10) return d.toStringAsFixed(1);
    }
    return '';
  }

  /// 从豆瓣返回的条目 Map 里取评分（兼容 rate / rating.value / score）。
  static String _rateFromMap(Map<String, dynamic> m) {
    final dynamic rating = m['rating'];
    final dynamic v = m['rate'] ??
        m['score'] ??
        (rating is Map ? Map<String, dynamic>.from(rating)['value'] : null) ??
        (rating is num ? rating : null);
    if (v == null) return '';
    final d = v is num ? v.toDouble() : double.tryParse('$v'.trim());
    if (d == null || d <= 0 || d > 10) return '';
    return d.toStringAsFixed(1);
  }

  Future<Map<String, String>> _doubanHeaders() async => <String, String>{
        'User-Agent': _doubanUa,
        'Accept': 'application/json, text/plain, */*',
        'Referer': 'https://m.douban.com/',
      };

  /// 首页榜单（代理 / 站点回退两条路径）都自带 id + rate，顺手预热缓存。
  /// 之后搜索按同一个 douban_id 补分时直接命中，连网络请求都省掉。
  Future<void> _warmRateCache(List<DoubanItem> items) async {
    final pairs = <String, String>{};
    for (final d in items) {
      final id = d.id.trim();
      final r = double.tryParse(d.rate.trim());
      if (id.isEmpty || r == null || r <= 0 || r > 10) continue;
      pairs[Prefs.rateCacheKeyById(id)] = r.toStringAsFixed(1);
    }
    if (pairs.isNotEmpty) await prefs.putCachedRates(pairs);
  }

  /// /api/search 里若某源自带 rate，也按 douban_id 预热一条。
  Future<void> _warmRateCacheFromSearch(List<VideoItem> items) async {
    final pairs = <String, String>{};
    for (final v in items) {
      final r = double.tryParse(v.rate.trim());
      if (r == null || r <= 0 || r > 10 || v.doubanId.isEmpty) continue;
      pairs[Prefs.rateCacheKeyById(v.doubanId)] = r.toStringAsFixed(1);
    }
    if (pairs.isNotEmpty) await prefs.putCachedRates(pairs);
  }

  /// 按豆瓣条目 id 精确查评分（首选路径）。
  /// rexxar subject 详情返回 `rating.value`；个别代理只给 `rate`。
  /// 72h 内命中缓存直接返回，不请求网络；查到后写回缓存。
  Future<String> lookupRateById(String id) async {
    if (!RegExp(r'^\d{5,12}$').hasMatch(id)) return '';
    final key = Prefs.rateCacheKeyById(id);
    final hit = await prefs.cachedRate(key);
    if (hit != null && hit.isNotEmpty) return hit;
    final base = (await prefs.doubanProxyBase).replaceAll(RegExp(r'/+$'), '');
    final url = '$base/rexxar/api/v2/subject/$id';
    try {
      final resp = await _dio.get(
        url,
        options: Options(
          headers: await _doubanHeaders(),
          receiveTimeout: const Duration(seconds: 5),
          sendTimeout: const Duration(seconds: 5),
        ),
      );
      if (resp.statusCode == null ||
          resp.statusCode! < 200 ||
          resp.statusCode! >= 300) {
        return '';
      }
      // 【第三十七轮】代理自己 token 过期时静默返回空，绝不抛 FormatException
      final dynamic j = _decodeExternal('${resp.data}');
      if (j is! Map) return '';
      final rate = _rateFromMap(Map<String, dynamic>.from(j));
      if (rate.isNotEmpty) await prefs.putCachedRates(<String, String>{key: rate});
      return rate;
    } catch (_) {
      return '';
    }
  }

  /// 按片名模糊查评分（id 查不到时的回退路径），同样走 72h 缓存。
  Future<String> lookupRate(String title) async {
    final t = title.trim();
    if (t.isEmpty) return '';
    final key = Prefs.rateCacheKeyByTitle(t);
    final hit = await prefs.cachedRate(key);
    if (hit != null && hit.isNotEmpty) return hit;
    final base = (await prefs.doubanProxyBase).replaceAll(RegExp(r'/+$'), '');
    final url = '$base/rexxar/api/v2/subject/search'
        '?q=${Uri.encodeComponent(t)}&count=1';
    try {
      final resp = await _dio.get(
        url,
        options: Options(
          headers: await _doubanHeaders(),
          receiveTimeout: const Duration(seconds: 5),
          sendTimeout: const Duration(seconds: 5),
        ),
      );
      if (resp.statusCode == null ||
          resp.statusCode! < 200 ||
          resp.statusCode! >= 300) {
        return '';
      }
      final dynamic j = _decodeExternal('${resp.data}');
      if (j is! Map) return '';
      final dynamic arr = j['subjects'] ?? j['items'] ?? j['data'];
      if (arr is! List || arr.isEmpty || arr.first is! Map) return '';
      final rate = _rateFromMap(Map<String, dynamic>.from(arr.first as Map));
      if (rate.isNotEmpty) await prefs.putCachedRates(<String, String>{key: rate});
      return rate;
    } catch (_) {
      return '';
    }
  }

  /// 按片名批量补全（兼容旧调用点），最多 12 个、并发。
  Future<Map<String, String>> lookupRates(List<String> titles) async {
    final out = <String, String>{};
    final list = titles.where((t) => t.trim().isNotEmpty).take(12).toList();
    await Future.wait(list.map((t) async {
      final r = await lookupRate(t);
      if (r.isNotEmpty) out[t] = r;
    }));
    return out;
  }

  /// 【截图实测后新增】搜索结果优先用采集源自带的 douban_id 精确补分，
  /// 同一个合并组可能有多个源、多个 id，逐个试；全失败再退回按片名搜。
  /// 返回 title → 真实评分，供搜索页角标使用。
  ///
  /// 【72h 缓存】先一次性读快照批量命中，命中的组完全不发网络请求；
  /// 只有未命中的组才走网络，查到后由 lookupRateById / lookupRate 写回。
  Future<Map<String, String>> lookupRatesForGroups(
      List<SearchGroup> groups) async {
    final out = <String, String>{};
    final targets = groups
        .where((g) => g.rate.isEmpty && g.title.trim().isNotEmpty)
        .take(12)
        .toList();
    if (targets.isEmpty) return out;
    final snapshot = await prefs.rateCacheSnapshot;
    final pending = <SearchGroup>[];
    for (final g in targets) {
      String? hit;
      for (final id in g.doubanIds) {
        hit = snapshot[Prefs.rateCacheKeyById(id)];
        if (hit != null && hit.isNotEmpty) break;
      }
      hit ??= snapshot[Prefs.rateCacheKeyByTitle(g.title.trim())];
      if (hit != null && hit.isNotEmpty) {
        out[g.title] = hit;
      } else {
        pending.add(g);
      }
    }
    await Future.wait(pending.map((g) async {
      for (final id in g.doubanIds.take(2)) {
        final r = await lookupRateById(id);
        if (r.isNotEmpty) {
          out[g.title] = r;
          return;
        }
      }
      final r = await lookupRate(g.title);
      if (r.isNotEmpty) out[g.title] = r;
    }));
    return out;
  }

  /// 同名影片合并（对应原版「搜索整合」开关）
  Future<List<SearchGroup>> searchGrouped(String q, {bool merge = true}) async {
    final list = await search(q);
    if (!merge) {
      return list
          .map((v) => SearchGroup(title: v.title, poster: v.poster, variants: [v]))
          .toList();
    }
    final groups = <String, SearchGroup>{};
    for (final v in list) {
      final norm = _normalize(v.title);
      final g = groups[norm];
      if (g == null) {
        groups[norm] = SearchGroup(title: v.title, poster: v.poster, variants: [v]);
      } else {
        groups[norm] = SearchGroup(
          title: g.title,
          poster: g.poster.isEmpty ? v.poster : g.poster,
          variants: [...g.variants, v],
        );
      }
    }
    return groups.values.toList();
  }

  Future<DetailInfo> detail(VideoItem v) async {
    // 【第六十六轮】网页型源没有采集接口，剧集靠播放页 HTML 解析。
    if (v.source == AcgbibiSource.key) {
      return DetailInfo(item: v, episodes: await AcgbibiSource.episodes(v));
    }
    if (v.episodes.isNotEmpty) return DetailInfo(item: v, episodes: v.episodes);
    try {
      final j = await get('/api/detail',
          params: {'source': v.source, 'id': v.id});
      if (j is Map) {
        final m = Map<String, dynamic>.from(j);
        final eps = _episodes(m);
        if (eps.isNotEmpty) {
          return DetailInfo(
            item: v.copyWith(poster: _s(m, ['poster', 'Poster'])),
            episodes: eps,
          );
        }
      }
    } catch (_) {}
    return DetailInfo(item: v);
  }

  /// 网页端同款豆瓣 CDN 直连：`recent_hot` 榜单，start/limit 真分页。
  ///
  /// 上游响应结构与站点 /api/douban 不同：
  ///   { total, items: [ {id, title, card_subtitle, pic:{large,normal},
  ///                       rating:{value}} ] }
  /// 这里统一转成 App 内部的 DoubanItem。
  Future<List<DoubanItem>> _doubanViaProxy(String type, String tag,
      {required int limit, required int start, String? baseOverride}) async {
    // 【第六十二轮】直连模式会按候选列表逐个试豆瓣 CDN 代理。
    final String base =
        (baseOverride ?? await prefs.doubanProxyBase).replaceAll(
            RegExp(r'/+$'), '');
    final String kind = type == 'tv' ? 'tv' : 'movie';
    final (String category, String region) = _proxyParams(kind, tag);
    final String url = '$base/rexxar/api/v2/subject/recent_hot/$kind'
        '?start=$start&limit=$limit'
        '&category=${Uri.encodeComponent(category)}'
        '&type=${Uri.encodeComponent(region)}';
    final resp = await _dio.get(
      url,
      options: Options(headers: <String, String>{
        'User-Agent': _doubanUa,
        'Accept': 'application/json, text/plain, */*',
        'Referer': 'https://m.douban.com/',
      }),
    );
    if (resp.statusCode == null ||
        resp.statusCode! < 200 ||
        resp.statusCode! >= 300) {
      return <DoubanItem>[];
    }
    // 【第三十七轮】豆瓣 CDN 代理的 access token 24h 过期会返回 200 +
    // 纯文本 "Access token expired"；旧版裸 jsonDecode 直接抛
    // FormatException，搜索/首页整页失败。这里静默返回空，由 douban()
    // 的 catch 回退站点 /api/douban。
    final dynamic j = _decodeExternal('${resp.data}');
    if (j is! Map) return <DoubanItem>[];
    final dynamic rawItems = j['items'];
    if (rawItems is! List) return <DoubanItem>[];
    final List<DoubanItem> out = <DoubanItem>[];
    for (final dynamic e in rawItems) {
      if (e is! Map) continue;
      final Map<String, dynamic> m = Map<String, dynamic>.from(e);
      final dynamic picRaw = m['pic'];
      final Map<String, dynamic> pic = picRaw is Map
          ? Map<String, dynamic>.from(picRaw)
          : <String, dynamic>{};
      final dynamic ratingRaw = m['rating'];
      final Map<String, dynamic> rating = ratingRaw is Map
          ? Map<String, dynamic>.from(ratingRaw)
          : <String, dynamic>{};
      final dynamic v = rating['value'];
      final String rate = v is num
          ? v.toDouble().toStringAsFixed(1)
          : (v == null ? '' : '$v');
      final String sub = '${m['card_subtitle'] ?? ''}';
      final String year = RegExp(r'(\d{4})').firstMatch(sub)?.group(1) ?? '';
      final String id = '${m['id'] ?? ''}';
      if (id.isEmpty) continue;
      out.add(DoubanItem(
        id: id,
        title: '${m['title'] ?? ''}',
        poster: '${pic['normal'] ?? pic['large'] ?? ''}',
        rate: rate,
        year: year,
      ));
    }
    return out;
  }

  /// 【第六十二轮】直连模式的「其他影视数据接口」：不带登录 cookie，
  /// 直接请求站点型 /api/douban 的电影/剧集榜单（{code,message,list}）。
  /// 与豆瓣 CDN 并列作为候选，失败由 douban() 继续回退服务端，不会白屏。
  Future<List<DoubanItem>> _doubanViaDirectSite(String type, String tag,
      {required int limit, required int start}) async {
    final String base = (await prefs.baseUrl).replaceAll(RegExp(r'/+$'), '');
    final resp = await _dio.get(
      '$base/api/douban',
      queryParameters: <String, dynamic>{
        'type': type,
        'tag': tag,
        'page_size': '$limit',
        'page_limit': '$limit',
        'page_start': '$start',
      },
      options: Options(headers: <String, String>{
        'User-Agent': _ua,
        'Accept': 'application/json, text/plain, */*',
      }),
    );
    if (resp.statusCode == null ||
        resp.statusCode! < 200 ||
        resp.statusCode! >= 300) {
      return <DoubanItem>[];
    }
    final dynamic j = _decodeExternal('${resp.data}');
    if (j is! Map) return <DoubanItem>[];
    final Map<String, dynamic> m = Map<String, dynamic>.from(j);
    final String msg = _s(m, ['message', 'Message']);
    final int code = _i(m, ['code', 'Code']);
    if (code != 0 && (msg.contains('失败') || msg.toLowerCase().contains('fail'))) {
      return <DoubanItem>[];
    }
    final arr = _findList(m, ['list', 'List', 'results', 'data']);
    final List<DoubanItem> out = <DoubanItem>[];
    for (final dynamic e in arr ?? <dynamic>[]) {
      if (e is! Map) continue;
      final Map<String, dynamic> x = Map<String, dynamic>.from(e);
      if (_s(x, ['id', 'Id']).isEmpty) continue;
      out.add(DoubanItem(
        id: _s(x, ['id', 'Id']),
        title: _s(x, ['title', 'Title']),
        poster: _s(x, ['poster', 'Poster', 'cover']),
        rate: _s(x, ['rate', 'Rate']),
        year: _s(x, ['year', 'Year']),
      ));
    }
    return out;
  }

  /// App 的中文子栏目 → rexxar 的 (category, type)。
  ///
  /// 电影：category 是榜单名（热门/最新/豆瓣高分/冷门佳片），
  ///       type 是地区（全部/华语/欧美/韩国/日本）—— 与用户抓包一致。
  /// 剧集：category=tv/show，type 是细分类型（tv / tv_domestic /
  ///       tv_animation / tv_documentary / show 等）。
  /// 不认识的组合返回基准值；上游若返回空会自动回退 /api/douban，
  /// 所以不会把错榜单塞给用户。
  (String, String) _proxyParams(String kind, String tag) {
    if (kind == 'movie') {
      const Set<String> cats = <String>{
        '热门', '最新', '豆瓣高分', '冷门佳片',
      };
      const Map<String, String> alias = <String, String>{
        '经典': '豆瓣高分',
        '高分': '豆瓣高分',
        '豆瓣高分': '豆瓣高分',
      };
      if (cats.contains(tag)) return (tag, '全部');
      if (alias.containsKey(tag)) return (alias[tag]!, '全部');
      const Set<String> regions = <String>{'华语', '欧美', '韩国', '日本'};
      if (regions.contains(tag)) return ('热门', tag);
      return ('热门', '全部');
    }
    if (tag == '综艺' || tag == '脱口秀') {
      return ('show', tag == '脱口秀' ? 'show_domestic' : 'show');
    }
    const Map<String, String> tvRegions = <String, String>{
      '美剧': 'tv_american',
      '英剧': 'tv_english',
      '日剧': 'tv_japanese',
      '韩剧': 'tv_korean',
      '国产剧': 'tv_domestic',
      '日本动画': 'tv_animation',
      '国产动画': 'tv_animation',
      '动画': 'tv_animation',
      '纪录片': 'tv_documentary',
      '人文': 'tv_documentary',
    };
    final String? r = tvRegions[tag];
    if (r != null) return ('tv', r);
    return ('tv', 'tv');
  }

  /// 数据源自检：不再靠用户抓包，App 自己把结果吐出来。
  ///
  /// 对每个候选分别请求 start=0 / start=25，比较首条 id：
  ///   ✅ 分页生效 = 两次都 200、都有数据、首条 id 不同
  ///   ⚠️ 可达但不分页 = 两次都 200 但首条 id 相同（服务端忽略 start）
  ///   ❌ 不可达 = 403 / 超时 / 解析失败
  ///
  /// 最后一项固定测站点 /api/douban（page_start=0 vs 25），用来向用户
  /// 证明「服务端忽略所有分页参数」是服务端行为，不是 App 猜错参数名。
  Future<List<DoubanProbe>> probeDouban() async {
    final String custom =
        (await prefs.doubanProxyBase).replaceAll(RegExp(r'/+$'), '');
    final List<String> hosts = <String>{
      Prefs.defaultDoubanProxy,
      'https://m.douban.cmliussss.com',
      'https://m.douban.com',
      if (custom.isNotEmpty) custom,
    }.toList();
    final List<DoubanProbe> out = <DoubanProbe>[];
    for (final String base in hosts) {
      out.add(await _probeOne(base, 0));
      out.add(await _probeOne(base, 25));
      // 合并成一行展示由 UI 层按 label 归并；这里保留两条便于复制
    }
    // 站点 /api/douban 对照
    for (final int start in <int>[0, 25]) {
      final Stopwatch sw = Stopwatch()..start();
      int code = 0;
      int count = 0;
      String first = '';
      try {
        final resp = await _dio.get(
          await _url('/api/douban'),
          queryParameters: <String, String>{
            'type': 'movie',
            'tag': '热门',
            'page_start': '$start',
            'page_limit': '25',
            'start': '$start',
            'page_size': '25',
          },
          options: Options(
            headers: await _headers(),
            receiveTimeout: const Duration(seconds: 8),
            sendTimeout: const Duration(seconds: 8),
          ),
        );
        code = resp.statusCode ?? 0;
        final dynamic j = _decodeExternal('${resp.data}');
        if (j is Map) {
          final dynamic arr = j['list'] ?? j['List'] ?? j['results'];
          if (arr is List) {
            count = arr.length;
            if (arr.isNotEmpty && arr.first is Map) {
              first = '${arr.first['id'] ?? arr.first['Id'] ?? ''}';
            }
          }
        }
      } catch (_) {}
      sw.stop();
      out.add(DoubanProbe(
        label: '站点 /api/douban',
        base: await prefs.baseUrl,
        start: start,
        code: code,
        count: count,
        firstId: first,
        ms: sw.elapsedMilliseconds,
      ));
    }
    return out;
  }

  Future<DoubanProbe> _probeOne(String base, int start) async {
    final String url = '$base/rexxar/api/v2/subject/recent_hot/movie'
        '?start=$start&limit=25'
        '&category=${Uri.encodeComponent('热门')}'
        '&type=${Uri.encodeComponent('全部')}';
    final Stopwatch sw = Stopwatch()..start();
    int code = 0;
    int count = 0;
    String first = '';
    String err = '';
    try {
      final resp = await _dio.get(
        url,
        options: Options(
          headers: <String, String>{
            'User-Agent': _doubanUa,
            'Accept': 'application/json, text/plain, */*',
            'Referer': 'https://m.douban.com/',
          },
          receiveTimeout: const Duration(seconds: 8),
          sendTimeout: const Duration(seconds: 8),
        ),
      );
      code = resp.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        final dynamic j = _decodeExternal('${resp.data}');
        if (j is Map && j['items'] is List) {
          final List<dynamic> arr = j['items'] as List<dynamic>;
          count = arr.length;
          if (arr.isNotEmpty && arr.first is Map) {
            first = '${(arr.first as Map)['id'] ?? ''}';
          }
        }
      } else {
        err = '${resp.data}'.replaceAll('\n', ' ');
        if (err.length > 90) err = err.substring(0, 90);
      }
    } catch (e) {
      err = '$e'.replaceAll('\n', ' ');
      if (err.length > 90) err = err.substring(0, 90);
    }
    sw.stop();
    return DoubanProbe(
      label: Uri.tryParse(base)?.host ?? base,
      base: base,
      start: start,
      code: code,
      count: count,
      firstId: first,
      ms: sw.elapsedMilliseconds,
      error: err,
    );
  }

  Future<List<DoubanItem>> douban(String type, String tag,
      {int limit = 24, int start = 0}) async {
    // 实测结论：站点 /api/douban 忽略 start 与 page，永远回同一页；
    // 而网页端分页正常，是因为它根本没走这个接口 —— MoonTVPlus 在配置了
    // NEXT_PUBLIC_DOUBAN_PROXY_TYPE=cmliussss-cdn-* 时，浏览器直接请求
    //   m.douban.cmliussss.net/rexxar/api/v2/subject/recent_hot/{movie|tv}
    //   ?start=N&limit=N&category=热门&type=全部
    // start/limit 天然生效。App 默认也直连这个代理；返回空或失败时自动
    // 回退站点 /api/douban，不会白屏。
    // 【第六十二轮】数据来源分流：
    //   server = 现在的效果（服务端 /api/douban 取海报数据）
    //   direct = 依次尝试直连豆瓣 CDN 代理 → 备用豆瓣镜像 →
    //            其他影视数据接口（站点型 /api/douban 裸请求）
    // 全部失败才回退服务端，绝不白屏；旧 douban_proxy 开关仍生效。
    final bool directMode = await prefs.dataSource == 'direct';
    if (directMode || await prefs.doubanProxyEnabled) {
      final List<String> bases = directMode
          ? <String>[
              await prefs.doubanProxyBase,
              ...Prefs.alternateDoubanBases,
            ]
          : <String>[await prefs.doubanProxyBase];
      for (final String b in bases) {
        try {
          final direct = await _doubanViaProxy(type, tag,
              limit: limit, start: start, baseOverride: b);
          if (direct.isNotEmpty) {
            await _warmRateCache(direct);
            return direct;
          }
        } catch (_) {
          // 该候选不可用 → 试下一个
        }
      }
      if (directMode) {
        try {
          final alt = await _doubanViaDirectSite(type, tag,
              limit: limit, start: start);
          if (alt.isNotEmpty) {
            await _warmRateCache(alt);
            return alt;
          }
        } catch (_) {
          // 其他接口不可用 → 回退站点接口
        }
      }
    }

    // 回退路径：把常见分页参数名全带上。
    // MoonTV 原版 route.ts 构造上游 URL 时用的是
    //   movie.douban.com/j/search_subjects?...&page_limit=N&page_start=N
    // 所以服务端很可能只读 `page_start` / `page_limit`，用户实测的
    // `start` / `page` 自然被忽略。多带几组不改变语义，命中哪组由
    // 服务端决定。
    final j = await get('/api/douban', params: {
      'type': type,
      'tag': tag,
      'page_size': '$limit',
      'page_limit': '$limit',
      'limit': '$limit',
      'start': '$start',
      'page_start': '$start',
      'page': '${start ~/ (limit <= 0 ? 1 : limit) + 1}',
    });
    if (j is! Map) return [];
    final m = Map<String, dynamic>.from(j);
    // 站点实测返回 {"code":200,"message":"获取成功","list":[...]}：
    // 200 是它自己的成功码（不是 HTTP 状态码），别误判成失败。
    // 只有 code 非 0 且 message 明确含失败字样时才当作空。
    final code = _i(m, ['code', 'Code']);
    final msg = _s(m, ['message', 'Message']);
    if (code != 0 && (msg.contains('失败') || msg.toLowerCase().contains('fail'))) {
      return [];
    }
    final arr = _findList(m, ['list', 'List', 'results', 'data']);
    final out = <DoubanItem>[];
    for (final e in arr ?? []) {
      if (e is Map) {
        final x = Map<String, dynamic>.from(e);
        out.add(DoubanItem(
          id: _s(x, ['id', 'Id']),
          title: _s(x, ['title', 'Title']),
          poster: _s(x, ['poster', 'Poster', 'cover']),
          rate: _s(x, ['rate', 'Rate']),
          year: _s(x, ['year', 'Year']),
        ));
      }
    }
    await _warmRateCache(out);
    return out;
  }

  Future<String?> login(String username, String password, bool localMode) async {
    final body = localMode
        ? {'password': password}
        : {'username': username, 'password': password};
    // 【第三十六轮】登录本身不走自动重登，否则 _silentRelogin → login
    // → 再重登会死循环。
    final j = await _postOnce('/api/login', body, true, false,
        omitCookie: true);
    if (j is Map) {
      final m = Map<String, dynamic>.from(j);
      final ok = _b(m, ['ok', 'success', 'Success'], def: true);
      if (!ok) return _s(m, ['message', 'Message', 'error'], def: '登录失败');
    }
    return null;
  }

  Future<String?> register(String username, String password, String invite) async {
    // 注册不触发自动重登：否则会用旧的记住凭据把新账号的 cookie 覆盖掉。
    final j = await _postOnce('/api/register', {
      'username': username,
      'password': password,
      if (invite.isNotEmpty) 'inviteCode': invite,
    }, true, false, omitCookie: true);
    if (j is Map) {
      final m = Map<String, dynamic>.from(j);
      if (!_b(m, ['ok', 'success'], def: true)) {
        return _s(m, ['message', 'Message', 'error'], def: '注册失败');
      }
    }
    return null;
  }

  Future<void> logout() async {
    try {
      // 用户主动退出绝不能被自动重登抵消。
      await _postOnce('/api/logout', {}, false, false);
    } catch (_) {}
    await prefs.logout();
  }

  /// 管理接口：靠 action 分派（原版校准过的官方语义）
  Future<String?> sourceAction(String action, Map<String, dynamic> payload) =>
      _adminPost('/api/admin/source', {...payload, 'action': action});
  Future<String?> userAction(String action, Map<String, dynamic> payload) =>
      _adminPost('/api/admin/user', {...payload, 'action': action});
  Future<String?> saveSite(Map<String, dynamic> payload) =>
      _adminPost('/api/admin/site', payload);

  Future<String?> _adminPost(String path, Map<String, dynamic> body) async {
    final j = await post(path, body);
    if (j is Map) {
      final m = Map<String, dynamic>.from(j);
      if (!_b(m, ['ok', 'success', 'Success'], def: true)) {
        return _s(m, ['message', 'Message', 'error'], def: '操作失败');
      }
    }
    return null;
  }

  // ---------------- 解析辅助 ----------------

  static String _normalize(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '');

  static List<String> _episodes(Map<String, dynamic> m) {
    final out = <String>[];
    final raw = m['episodes'] ?? m['Episodes'] ?? m['vod_play_url'];
    if (raw is List) {
      for (final e in raw) {
        if (e is String) out.add(e);
        else if (e is Map) out.add(_s(Map<String, dynamic>.from(e), ['url', 'Url']));
      }
    } else if (raw is String && raw.isNotEmpty) {
      for (final part in raw.split(RegExp(r'[$#]'))) {
        if (part.contains('http')) {
          final u = part.split('=').lastWhere((e) => e.contains('http'),
              orElse: () => '');
          if (u.isNotEmpty) out.add(u.trim());
        }
      }
    }
    return out.where((e) => e.isNotEmpty).toList();
  }

  static String _s(Map<String, dynamic> m, List<String> keys, {String def = ''}) {
    for (final k in keys) {
      final v = m[k];
      if (v != null && v.toString().isNotEmpty) return v.toString();
    }
    return def;
  }

  static bool _b(Map<String, dynamic> m, List<String> keys, {bool def = false}) {
    for (final k in keys) {
      final v = m[k];
      if (v is bool) return v;
      if (v is num) return v != 0;
      if (v is String) return v == 'true' || v == '1';
    }
    return def;
  }

  static int _i(Map<String, dynamic> m, List<String> keys, {int def = 0}) {
    for (final k in keys) {
      final v = m[k];
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v) ?? def;
    }
    return def;
  }

  static Map<String, dynamic>? _findMap(Map<String, dynamic> root, List<String> keys) {
    for (final k in keys) {
      final v = root[k];
      if (v is Map) return Map<String, dynamic>.from(v);
    }
    for (final v in root.values) {
      if (v is Map) {
        final found = _findMap(Map<String, dynamic>.from(v), keys);
        if (found != null) return found;
      }
    }
    return null;
  }

  static List<dynamic>? _findList(Map<String, dynamic> root, List<String> keys) {
    for (final k in keys) {
      final v = root[k];
      if (v is List) return v;
    }
    for (final v in root.values) {
      if (v is Map) {
        final found = _findList(Map<String, dynamic>.from(v), keys);
        if (found != null) return found;
      }
    }
    return null;
  }
}

/// 图片代理回退地址（豆瓣图床防盗链时走站点代理）
String imageProxyUrl(String base, String url) =>
    '${base.replaceAll(RegExp(r'/+$'), '')}/api/image-proxy?url=${Uri.encodeComponent(url)}';
