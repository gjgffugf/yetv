import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../core/prefs.dart';

/// 应用内更新：GitHub raw + 多代理，弹窗提示（可强制），应用内下载 + 系统安装器。
const String kUpdateOwner = 'gjgffugf';
const String kUpdateRepo = 'update';
const String kUpdateBranch = 'main';
const String kUpdateFile = 'yetvplusupdate.json';
const int kCurrentVersionCode = 3;
const String kCurrentVersionName = '1.0.2';
/// 【第三十八轮补遗】构建轮次标记：显示在「我的 → 设置」标题栏，
/// 一眼分辨手机上装的是不是最新交付包（避免反复出现「怎么不一样」）。
const String kBuildRound = 'r40';

const _raw =
    'https://raw.githubusercontent.com/$kUpdateOwner/$kUpdateRepo/$kUpdateBranch/$kUpdateFile';

List<String> _urls() => [
      _raw,
      'https://ghproxy.net/$_raw',
      'https://gh-proxy.com/$_raw',
      'https://gh.llkk.cc/$_raw',
      'https://raw.gitmirror.com/$kUpdateOwner/$kUpdateRepo/$kUpdateBranch/$kUpdateFile',
      'https://cdn.jsdelivr.net/gh/$kUpdateOwner/$kUpdateRepo@$kUpdateBranch/$kUpdateFile',
    ];

class UpdateInfo {
  final int versionCode;
  final String versionName;
  final String apkUrl;
  final String changelog;
  final bool force;
  UpdateInfo({
    required this.versionCode,
    required this.versionName,
    required this.apkUrl,
    required this.changelog,
    required this.force,
  });
  factory UpdateInfo.fromJson(Map<String, dynamic> m) => UpdateInfo(
        versionCode: (m['versionCode'] is int)
            ? m['versionCode']
            : int.tryParse('${m['versionCode'] ?? 0}') ?? 0,
        versionName: m['versionName'] ?? '',
        apkUrl: m['apkUrl'] ?? '',
        changelog: m['changelog'] ?? '',
        force: m['force'] == true,
      );
}

Future<UpdateInfo?> fetchUpdate() async {
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(seconds: 20),
    validateStatus: (_) => true,
  ));
  for (final u in _urls()) {
    try {
      final r = await dio.get(u);
      if (r.statusCode != 200) continue;
      final m = jsonDecode('${r.data}');
      if (m is Map && (m.containsKey('versionCode') || m.containsKey('versionName'))) {
        return UpdateInfo.fromJson(Map<String, dynamic>.from(m));
      }
    } catch (_) {}
  }
  return null;
}

/// 每次进入应用调用；有新版本弹窗，force=true 时不提供「稍后再说」
Future<void> checkUpdate(BuildContext context, Prefs prefs,
    {bool showNoUpdate = false, UpdateInfo? preloaded}) async {
  // 轻提示：手动检查（要真的发请求）才显示「正在检查更新」；
  // 开屏 bootstrap 已复用同一份 json，直接出结果，不再闪一下转圈。
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.hideCurrentSnackBar();
  if (preloaded == null) {
    messenger?.showSnackBar(
      const SnackBar(
        content: Row(
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 10),
            Text('正在检查更新…'),
          ],
        ),
        duration: Duration(seconds: 30),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  // 【第三十八轮】开屏 bootstrap 已拉过同一份 json：直接复用，
  // 不再发第二次网络请求（preloaded 为 null 时保持原行为）。
  final info = preloaded ?? await fetchUpdate();
  messenger?.hideCurrentSnackBar();
  if (!context.mounted) return;

  void toast(String text) {
    messenger?.showSnackBar(
      SnackBar(
        content: Text(text),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  if (info == null) {
    if (showNoUpdate) toast('检查失败或暂无更新信息');
    return;
  }
  final newer = info.versionCode > kCurrentVersionCode ||
      (info.versionCode == 0 && info.versionName != kCurrentVersionName);
  if (!newer) {
    if (showNoUpdate) toast('已是最新版本 v$kCurrentVersionName');
    return;
  }
  // 有新版本：轻提示换成版本弹窗
  // ignore: use_build_context_synchronously
  showDialog(
    context: context,
    barrierDismissible: !info.force,
    builder: (ctx) => _UpdateDialog(info: info),
  );
}

class _UpdateDialog extends StatefulWidget {
  final UpdateInfo info;
  const _UpdateDialog({required this.info});

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  double _progress = 0;
  bool _downloading = false;
  String _msg = '';
  static const _channel = MethodChannel('com.yetvplus.nativeapp/system');

  Future<void> _download() async {
    if (widget.info.apkUrl.isEmpty) {
      setState(() => _msg = '更新包地址为空');
      return;
    }
    setState(() {
      _downloading = true;
      _progress = 0;
      _msg = '正在下载…';
    });
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = '${dir.path}/yetvplus_update.apk';
      final dio = Dio(BaseOptions(validateStatus: (_) => true));
      await dio.download(
        widget.info.apkUrl,
        file,
        onReceiveProgress: (done, total) {
          if (total > 0 && mounted) {
            setState(() => _progress = done / total);
          }
        },
      );
      // 调系统安装器（MainActivity 里用 FileProvider 授权）
      await _channel.invokeMethod('installApk', {'path': file});
      if (mounted) setState(() => _msg = '已调起安装器');
    } catch (e) {
      if (mounted) setState(() {
        _downloading = false;
        _msg = '下载失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('发现新版本 ${widget.info.versionName}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.info.changelog.isNotEmpty) Text(widget.info.changelog),
            const SizedBox(height: 12),
            if (_downloading)
              LinearProgressIndicator(value: _progress > 0 ? _progress : null),
            if (_msg.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_msg, style: const TextStyle(fontSize: 12)),
              ),
          ],
        ),
        actions: [
          if (!widget.info.force && !_downloading)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('稍后再说'),
            ),
          if (!_downloading)
            TextButton(
              onPressed: _download,
              child: const Text('立即更新'),
            ),
        ],
      );
}
