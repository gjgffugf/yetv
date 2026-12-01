import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'prefs.dart';
import 'models.dart';

/// 对应 Kotlin 版 ApiClient + Repo。
/// 只请求站点 /api/*，不加载任何网页。
class Api {
  final Prefs prefs;
  late final Dio _dio;

  /// 站点返回 401 时置为 true，界面层据此强制退出登录
  bool sessionExpired = false;
  bool lastUnauthorized = false;

  static const _ua =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Mobile Safari/537.36';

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

  Future<Map<String, String>> _headers() async {
    final base = await prefs.baseUrl;
    return {
      'User-Agent': _ua,
      'Accept': 'application/json, text/plain, */*',
      'Referer': '$base/',
      if ((await prefs.cookie).isNotEmpty) 'Cookie': await prefs.cookie,
    };
  }

  Future<String> _url(String path) async {
    final base = (await prefs.baseUrl).replaceAll(RegExp(r'/+$'), '');
    final prefix = await prefs.apiPrefix;
    final p = path.startsWith('/') ? path : '/$path';
    return '$base${prefix.isEmpty ? '' : prefix}$p';
  }

  Future<dynamic> get(String path, {Map<String, String>? params}) async {
    try {
      final resp = await _dio.get(
        await _url(path),
        queryParameters: params,
        options: Options(headers: await _headers()),
      );
      _checkCode(resp);
      final body = '${resp.data}';
      if (body.trim().isEmpty) return null;
      return jsonDecode(body);
    } catch (e) {
      rethrow;
    }
  }

  Future<dynamic> post(String path, Map<String, dynamic> body,
      {bool saveCookie = false}) async {
    final resp = await _dio.post(
      await _url(path),
      data: jsonEncode(body),
      options: Options(
        headers: {
          ...await _headers(),
          'Content-Type': 'application/json; charset=utf-8',
        },
      ),
    );
    _checkCode(resp);
    if (saveCookie) {
      final raw = resp.headers['set-cookie']?.join('; ') ?? '';
      if (raw.isNotEmpty) await prefs.setCookie(raw);
    }
    final s = '${resp.data}';
    return s.trim().isEmpty ? null : jsonDecode(s);
  }

  void _checkCode(Response resp) {
    lastUnauthorized = resp.statusCode == 401;
    if (lastUnauthorized && !sessionExpired) sessionExpired = true;
  }

  /// 带状态码/原始文本的诊断请求（原版 getRaw）
  Future<({int code, String body})> raw(String path) async {
    try {
      final r = await _dio.get(await _url(path),
          options: Options(headers: await _headers()));
      return (code: r.statusCode ?? 0, body: '${r.data}');
    } catch (e) {
      return (code: -1, body: '$e');
    }
  }

  // ---------------- 业务接口 ----------------

  Future<SiteConfig> serverConfig() async {
    final j = await get('/api/server-config');
    if (j is! Map) return const SiteConfig();
    final m = Map<String, dynamic>.from(j);
    return SiteConfig(
      siteName: _s(m, ['SiteName', 'siteName'], def: 'YETVPLUS'),
      storageType: _s(m, ['StorageType', 'storageType']),
      enableRegister: _b(m, ['EnableRegistration', 'enableRegistration']),
      requireInvite: _b(m, [
        'RequireRegistrationInviteCode',
        'requireRegistrationInviteCode'
      ]),
      homeBackgroundImage: _s(m, ['homeBackgroundImage']),
    );
  }

  /// 公告藏在 /api/admin/config → Config.SiteConfig.Announcement
  Future<({String announcement, List<SourceItem> sources, List<UserItem> users, List<String> categories, String role})>
      adminConfig() async {
    String announcement = '';
    final sources = <SourceItem>[];
    final users = <UserItem>[];
    final categories = <String>[];
    String role = '';
    try {
      final j = await get('/api/admin/config');
      if (j is Map) {
        final m = Map<String, dynamic>.from(j);
        role = _s(m, ['Role', 'role']);
        final cfg = m['Config'];
        final root = cfg is Map ? Map<String, dynamic>.from(cfg) : m;

        final site = _findMap(root, ['SiteConfig', 'siteConfig']);
        if (site != null) {
          announcement = _s(site, ['Announcement', 'announcement']);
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
    return (
      announcement: announcement,
      sources: sources,
      users: users,
      categories: categories.where((e) => e.isNotEmpty).toList(),
      role: role,
    );
  }

  Future<List<VideoItem>> search(String q) async {
    final j = await get('/api/search', params: {'q': q});
    if (j is! Map) return [];
    final arr = _findList(Map<String, dynamic>.from(j), ['results', 'list', 'data']);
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
          rate: _s(m, ['rate', 'Rate']),
          desc: _s(m, ['desc', 'Desc', 'vod_content']),
          episodes: _episodes(m),
        ));
      }
    }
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

  Future<List<DoubanItem>> douban(String type, String tag,
      {int limit = 24, int start = 0}) async {
    final j = await get('/api/douban', params: {
      'type': type,
      'tag': tag,
      'page_size': '$limit',
      'start': '$start',
    });
    if (j is! Map) return [];
    final m = Map<String, dynamic>.from(j);
    // code 非 0 且 message 含失败字样视为空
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
    return out;
  }

  Future<String?> login(String username, String password, bool localMode) async {
    final body = localMode
        ? {'password': password}
        : {'username': username, 'password': password};
    final j = await post('/api/login', body, saveCookie: true);
    if (j is Map) {
      final m = Map<String, dynamic>.from(j);
      final ok = _b(m, ['ok', 'success', 'Success'], def: true);
      if (!ok) return _s(m, ['message', 'Message', 'error'], def: '登录失败');
    }
    return null;
  }

  Future<String?> register(String username, String password, String invite) async {
    final j = await post('/api/register', {
      'username': username,
      'password': password,
      if (invite.isNotEmpty) 'inviteCode': invite,
    }, saveCookie: true);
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
      await post('/api/logout', {});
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
