import 'dart:convert';

import 'package:dio/dio.dart';

import 'prefs.dart';
import 'secure_config.dart';

/// 【第八十六轮】Turso 云端同步（MoonTVPlus 之外的用户数据）。
///
/// 存的是「头像/背景、偏好设置、搜索历史」这类小文本，不是影视数据：
/// 视频源与播放链路仍完全走既有采集源 / ACG 精品线路，云端不参与。
///
/// 协议：Dart 没有官方 libsql 客户端，所以把用户给的
/// `libsql://yetvplus-yegaoteng.aws-ap-northeast-1.turso.io` 换成 https，
/// 走官方 Hrana-over-HTTP `POST /v2/pipeline`（docs.turso.tech/sdk/http）：
///   {"requests":[{"type":"execute","stmt":{"sql":"...","args":[...]}},
///                {"type":"close"}]}
/// Authorization: Bearer <token>，token 由 SecureConfig 从 Keystore 取。
/// args 的 value 一律编码成 JSON 字符串（Hrana 的约定，避免 int64 精度损失）。
class TursoCloud {
  TursoCloud._();
  static final TursoCloud instance = TursoCloud._();

  static const String base =
      'https://yetvplus-yegaoteng.aws-ap-northeast-1.turso.io';
  static const String table = 'yetv_user';
  static const String endpoint = '$base/v2/pipeline';

  static String lastDiag = '尚未同步';

  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 15),
    responseType: ResponseType.json,
    validateStatus: (_) => true,
    headers: <String, dynamic>{'Content-Type': 'application/json'},
  ));

  static Map<String, dynamic> _text(String v) =>
      <String, dynamic>{'type': 'text', 'value': v};
  static Map<String, dynamic> _int(int v) =>
      <String, dynamic>{'type': 'integer', 'value': '$v'};

  static Map<String, dynamic> _exec(String sql,
          [List<Map<String, dynamic>> args = const []]) =>
      <String, dynamic>{
        'type': 'execute',
        'stmt': <String, dynamic>{'sql': sql, 'args': args},
      };

  /// 发一次 pipeline；HTTP 200 也可能带 error step，必须逐个检查。
  static Future<List<Map<String, dynamic>>?> _pipeline(
      List<Map<String, dynamic>> requests, String token) async {
    try {
      final r = await _dio.post<dynamic>(endpoint,
          options: Options(headers: <String, dynamic>{
            'Authorization': 'Bearer $token',
          }),
          data: jsonEncode(<String, dynamic>{
            'requests': <Map<String, dynamic>>[
              ...requests,
              <String, dynamic>{'type': 'close'},
            ],
          }));
      if (r.statusCode != 200) {
        lastDiag = 'Turso HTTP ${r.statusCode}';
        return null;
      }
      final dynamic j = r.data is String ? jsonDecode(r.data) : r.data;
      if (j is! Map) {
        lastDiag = 'Turso 返回非 JSON';
        return null;
      }
      final arr = j['results'];
      if (arr is! List) {
        lastDiag = 'Turso 无 results';
        return null;
      }
      final out = <Map<String, dynamic>>[];
      for (final e in arr) {
        if (e is! Map) continue;
        final m = Map<String, dynamic>.from(e);
        if (m['type'] == 'error') {
          final err = m['error'];
          lastDiag = 'Turso SQL 失败：${err is Map ? err['message'] : err}';
          return null;
        }
        out.add(m);
      }
      return out;
    } catch (e) {
      lastDiag = 'Turso 请求失败：$e';
      return null;
    }
  }

  static Future<String> _token() => SecureConfig.instance.cloudToken();

  static Future<bool> ensureSchema() async {
    final t = await _token();
    if (t.isEmpty) {
      lastDiag = '令牌未就绪（Keystore 不可用）';
      return false;
    }
    final r = await _pipeline([
      _exec('CREATE TABLE IF NOT EXISTS $table '
          '(k TEXT PRIMARY KEY, v TEXT NOT NULL, updated_at INTEGER NOT NULL)')
    ], t);
    return r != null;
  }

  /// 收集本地待同步数据。只放小文本，头像/背景存路径字符串不传文件。
  static Future<Map<String, String>> _collect(Prefs p) async {
    final sp = await p.sp;
    final prefsJson = <String, dynamic>{
      'theme_color': sp.getInt('theme_color') ?? 0xFF7C6BFF,
      'dark_mode': sp.getBool('dark_mode') ?? true,
      'haptics_enabled': sp.getBool('haptics_enabled') ?? true,
      'merge_search': sp.getBool('merge_search') ?? true,
      'player_super_scale': sp.getString('player_super_scale') ?? 'auto',
      'player_interpolation': sp.getString('player_interpolation') ?? 'auto',
      'player_enhance_backend': sp.getString('player_enhance_backend') ?? 'auto',
      'player_ratio': sp.getString('player_ratio') ?? '适应',
      'acgbibi_enabled': sp.getBool('acgbibi_enabled') ?? true,
    };
    return <String, String>{
      'prefs': jsonEncode(prefsJson),
      'search_history': jsonEncode(sp.getStringList('search_history') ?? <String>[]),
      // 【第八十七轮】个人信息页的昵称/头像也进云端同步（头像存本机路径）。
      'profile_name': sp.getString('user_name') ?? '',
      'avatar': sp.getString('user_avatar') ?? '',
    };
  }

  /// 上推：三行 UPSERT 一次 pipeline 完成。
  static Future<bool> push(Prefs p) async {
    final t = await _token();
    if (t.isEmpty) {
      lastDiag = '令牌未就绪（Keystore 不可用）';
      return false;
    }
    final data = await _collect(p);
    final now = DateTime.now().millisecondsSinceEpoch;
    final reqs = <Map<String, dynamic>>[
      _exec('CREATE TABLE IF NOT EXISTS $table '
          '(k TEXT PRIMARY KEY, v TEXT NOT NULL, updated_at INTEGER NOT NULL)'),
      for (final e in data.entries)
        _exec('INSERT OR REPLACE INTO $table(k,v,updated_at) VALUES(?,?,?)',
            [_text(e.key), _text(e.value), _int(now)]),
    ];
    final r = await _pipeline(reqs, t);
    if (r == null) return false;
    await p.setCloudLastSync(now);
    lastDiag = '已上推 ${data.length} 项（偏好 / 搜索历史 / 头像）';
    return true;
  }

  /// 下拉：读取云端三行，应用回本地；返回云端最大 updated_at。
  static Future<int> pull(Prefs p, {bool apply = true}) async {
    final t = await _token();
    if (t.isEmpty) {
      lastDiag = '令牌未就绪（Keystore 不可用）';
      return 0;
    }
    final r = await _pipeline([
      _exec('SELECT k,v,updated_at FROM $table '
          "WHERE k IN ('prefs','search_history','avatar','profile_name')")
    ], t);
    if (r == null || r.isEmpty) return 0;
    final resp = r.first['response'];
    if (resp is! Map) return 0;
    final result = resp['result'];
    if (result is! Map) return 0;
    final rows = result['rows'];
    if (rows is! List) return 0;
    String cell(dynamic v) {
      if (v is Map) return '${v['value'] ?? ''}';
      return '$v';
    }

    int newest = 0;
    for (final row in rows) {
      if (row is! List || row.length < 3) continue;
      final k = cell(row[0]);
      final v = cell(row[1]);
      final ts = int.tryParse(cell(row[2])) ?? 0;
      if (ts > newest) newest = ts;
      if (!apply) continue;
      try {
        if (k == 'prefs') {
          final m = jsonDecode(v);
          if (m is Map) {
            final sp = await p.sp;
            for (final e in m.entries) {
              final key = '$e.key';
              final val = e.value;
              if (val is bool) {
                await sp.setBool(key, val);
              } else if (val is int) {
                await sp.setInt(key, val);
              } else if (val is String) {
                await sp.setString(key, val);
              }
            }
          }
        } else if (k == 'search_history') {
          final a = jsonDecode(v);
          if (a is List) {
            await (await p.sp).setStringList(
                'search_history', a.map((e) => '$e').take(20).toList());
          }
        } else if (k == 'profile_name') {
          await p.setUserName(v);
        } else if (k == 'avatar' && v.isNotEmpty) {
          await p.setUserAvatar(v);
        }
      } catch (_) {}
    }
    if (apply && newest > 0) await p.setCloudLastSync(newest);
    lastDiag = apply
        ? '已下拉云端数据（${rows.length} 行）'
        : '云端最新时间戳 $newest';
    return newest;
  }

  /// 自动同步：云端比本地新就下拉，否则上推。任何失败都静默，不阻塞启动。
  static Future<bool> autoSync(Prefs p) async {
    if (!await p.cloudSyncEnabled) return false;
    try {
      final remote = await pull(p, apply: false);
      final local = await p.cloudLastSync;
      if (remote > local) {
        await pull(p, apply: true);
        return true;
      }
      return await push(p);
    } catch (_) {
      return false;
    }
  }
}
