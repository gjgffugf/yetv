import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:path_provider/path_provider.dart';
import 'prefs.dart';
import 'update.dart';
import '../state/app_state.dart';

/// 【第三十八轮】开屏页拉取的云端配置。
///
/// 数据源与「检查更新」是同一份文件（更新仓库 yetvplusupdate.json、
/// 同一组 GitHub raw / 代理镜像），额外支持三个字段：
///   bgUrl         背景图直链（不再使用内置 assets 作为主背景）
///   bgVersion     背景图版本标识；变化就重新下载覆盖
///   announcement  站点公告（服务端 /api/admin/config 拿不到时兜底）
///
/// 背景图落在应用私有 documents 目录永久保存，不随临时缓存被清掉。
class RemoteConfig {
  final int versionCode;
  final String versionName;
  final String apkUrl;
  final String changelog;
  final bool force;
  final String bgUrl;
  final String bgVersion;
  final String announcement;

  const RemoteConfig({
    this.versionCode = 0,
    this.versionName = '',
    this.apkUrl = '',
    this.changelog = '',
    this.force = false,
    this.bgUrl = '',
    this.bgVersion = '',
    this.announcement = '',
  });

  factory RemoteConfig.fromJson(Map<String, dynamic> m) => RemoteConfig(
        versionCode: m['versionCode'] is int
            ? m['versionCode'] as int
            : int.tryParse('${m['versionCode'] ?? 0}') ?? 0,
        versionName: '${m['versionName'] ?? ''}',
        apkUrl: '${m['apkUrl'] ?? ''}',
        changelog: '${m['changelog'] ?? ''}',
        force: m['force'] == true,
        bgUrl: '${m['bgUrl'] ?? m['backgroundUrl'] ?? m['bg'] ?? ''}'.trim(),
        bgVersion:
            '${m['bgVersion'] ?? m['bgHash'] ?? m['bgUpdatedAt'] ?? ''}'.trim(),
        announcement:
            '${m['announcement'] ?? m['Announcement'] ?? m['notice'] ?? ''}'
                .trim(),
      );

  bool get hasBg => bgUrl.isNotEmpty;
  bool get hasAnnouncement => announcement.isNotEmpty;

  /// 没配 bgVersion 时用直链本身当版本：换链接 = 换图。
  String get bgTag => bgVersion.isNotEmpty ? bgVersion : bgUrl;

  UpdateInfo toUpdateInfo() => UpdateInfo(
        versionCode: versionCode,
        versionName: versionName,
        apkUrl: apkUrl,
        changelog: changelog,
        force: force,
      );
}

List<String> _configUrls() {
  const raw =
      'https://raw.githubusercontent.com/$kUpdateOwner/$kUpdateRepo/$kUpdateBranch/$kUpdateFile';
  return <String>[
    raw,
    'https://ghproxy.net/$raw',
    'https://gh-proxy.com/$raw',
    'https://gh.llkk.cc/$raw',
    'https://raw.gitmirror.com/$kUpdateOwner/$kUpdateRepo/$kUpdateBranch/$kUpdateFile',
    'https://cdn.jsdelivr.net/gh/$kUpdateOwner/$kUpdateRepo@$kUpdateBranch/$kUpdateFile',
  ];
}

Dio _newDio() {
  final d = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(seconds: 30),
    validateStatus: (_) => true,
    responseType: ResponseType.plain,
  ));
  (d.httpClientAdapter as IOHttpClientAdapter).onHttpClientCreate = (c) {
    c.badCertificateCallback = (_, __, ___) => true;
    return c;
  };
  return d;
}

/// 多镜像依次尝试，拿到第一份合法 JSON 就返回（失败静默）。
Future<RemoteConfig?> fetchRemoteConfig() async {
  final dio = _newDio();
  for (final u in _configUrls()) {
    try {
      final r = await dio.get(u);
      if (r.statusCode != 200) continue;
      final j = jsonDecode('${r.data}');
      if (j is Map) return RemoteConfig.fromJson(Map<String, dynamic>.from(j));
    } catch (_) {}
  }
  return null;
}

/// 远程背景图固定落盘路径（永久保存）。
Future<String> remoteBgFilePath() async {
  final d = await getApplicationDocumentsDirectory();
  return '${d.path}/yetv_remote_bg.img';
}

/// 同步背景图：文件缺失或云端版本变化才重新下载，成功后原子覆盖。
/// 用户手动从相册选过背景时只下载保存、不覆盖当前显示。
Future<void> syncRemoteBackground(
    RemoteConfig cfg, Prefs prefs, AppState st) async {
  if (!cfg.hasBg) return;
  final String path = await remoteBgFilePath();
  final File f = File(path);
  final bool exists = await f.exists();
  final String saved = await prefs.remoteBgVersion;
  final bool needDownload = !exists || saved != cfg.bgTag;

  if (needDownload) {
    final String tmp = '$path.tmp';
    try {
      final dio = _newDio();
      final r = await dio.download(cfg.bgUrl, tmp);
      final File tf = File(tmp);
      if (r.statusCode != 200 || !await tf.exists() ||
          await tf.length() < 512) {
        try {
          await tf.delete();
        } catch (_) {}
        return;
      }
      // 只认 JPEG / PNG / WEBP 头：网关 200 + HTML 错误页不能当背景图
      // 落盘，否则 AppBackground 会一直回退到内置默认图。
      final head = await tf.openRead(0, 12).expand((x) => x).take(12).toList();
      bool image = false;
      if (head.length >= 3) {
        final jpeg = head[0] == 0xFF && head[1] == 0xD8 && head[2] == 0xFF;
        final png = head.length >= 8 &&
            head[0] == 0x89 && head[1] == 0x50 && head[2] == 0x4E &&
            head[3] == 0x47;
        final webp = head.length >= 12 &&
            head[0] == 0x52 && head[1] == 0x49 && head[2] == 0x46 &&
            head[3] == 0x46 && head[8] == 0x57 && head[9] == 0x45 &&
            head[10] == 0x42 && head[11] == 0x50;
        image = jpeg || png || webp;
      }
      if (!image) {
        try {
          await tf.delete();
        } catch (_) {}
        return;
      }
      if (exists) {
        try {
          await f.delete();
        } catch (_) {}
      }
      await tf.rename(path);
      await prefs.setRemoteBgVersion(cfg.bgTag);
      await prefs.setRemoteBgPath(path);
    } catch (_) {
      return;
    }
  }
  if (await prefs.bgUserPicked) return;
  if (await f.exists()) await st.setBg(path, st.bgDim);
}
