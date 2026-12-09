import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/prefs.dart';
import '../state/app_state.dart';
import 'glass/glass_widgets.dart';
import 'player.dart';
import 'theme.dart';
import 'widgets.dart';

/// 直链播放（【第三十一轮】Dock「管理」让位）。
///
/// 完全本地：填 m3u8 / mp4 直链或选一个本地视频，直接进播放页，
/// 不调用站点任何后端接口（不做搜索、不解析、不依赖 /api/*）。
/// 在线 m3u8 仍会走播放页自带的「去广告分片」，那是对直链本身
/// 的清单做过滤，不是服务器解析。
class DirectPlayPage extends StatefulWidget {
  final Api api;
  final Prefs prefs;
  const DirectPlayPage({super.key, required this.api, required this.prefs});

  @override
  State<DirectPlayPage> createState() => _DirectPlayPageState();
}

class _DirectPlayPageState extends State<DirectPlayPage> {
  final TextEditingController _url = TextEditingController();
  final TextEditingController _title = TextEditingController();
  /// 用户手动改过标题后，不再被 URL 自动提取覆盖
  bool _titleTouched = false;

  @override
  void initState() {
    super.initState();
    _url.addListener(_syncTitleFromUrl);
  }

  /// 【第三十五轮】从直链里提取视频名：去掉查询串、取末段、
  /// 去 .mp4/.m3u8 等扩展名并 URL 解码。取不到返回空串。
  String _nameFromUrl(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return '';
    String last;
    try {
      final u = Uri.parse(t);
      last = u.pathSegments.isNotEmpty
          ? u.pathSegments.lastWhere((e) => e.isNotEmpty, orElse: () => '')
          : '';
    } catch (_) {
      last = '';
    }
    if (last.isEmpty) last = t.split(RegExp(r'[/\\]')).last;
    try {
      last = Uri.decodeComponent(last);
    } catch (_) {}
    final name = last
        .replaceAll(
            RegExp(r'\.(mp4|m3u8|mkv|avi|mov|ts|flv|webm|wmv)$',
                caseSensitive: false),
            '')
        .split('?').first
        .trim();
    return name;
  }

  void _syncTitleFromUrl() {
    if (_titleTouched) return;
    final n = _nameFromUrl(_url.text);
    if (n.isEmpty) return;
    if (_title.text != n) {
      _title.value = TextEditingValue(
        text: n,
        selection: TextSelection.collapsed(offset: n.length),
      );
      if (mounted) setState(() {});
    }
  }

  @override
  void dispose() {
    _url.removeListener(_syncTitleFromUrl);
    _url.dispose();
    _title.dispose();
    super.dispose();
  }

  void _tip(String s) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(s)));

  Future<void> _pickLocal() async {
    try {
      final x = await ImagePicker().pickVideo(source: ImageSource.gallery);
      if (x == null) return;
      _url.text = x.path;
      _syncTitleFromUrl();
      if (_title.text.trim().isEmpty && !_titleTouched) {
        _title.text = x.name.replaceAll(RegExp(r'\.[^.]+$'), '');
      }
      if (mounted) setState(() {});
    } catch (e) {
      _tip('选择本地视频失败：$e');
    }
  }

  void _play() {
    final raw = _url.text.trim();
    if (raw.isEmpty) {
      _tip('请先填入直链地址或选择本地视频');
      return;
    }
    final bool local = raw.startsWith('/') ||
        raw.startsWith('file://') ||
        raw.startsWith('content://');
    final String path =
        raw.startsWith('file://') ? raw.substring(7) : raw;
    final autoName = _nameFromUrl(raw);
    final String title = _title.text.trim().isNotEmpty
        ? _title.text.trim()
        : (autoName.isNotEmpty
            ? autoName
            : (local ? path.split(RegExp(r'[/\\]')).last : '直链播放'));
    Navigator.of(context).push(elasticRoute(PlayerPage(
      api: widget.api,
      prefs: widget.prefs,
      title: title,
      poster: '',
      videoKey: 'direct:${raw.hashCode}',
      source: '直链',
      episodes: local ? const <String>[] : <String>[raw],
      index: 0,
      variants: const <VideoItem>[],
      variantIndex: 0,
      offline: local,
      localPath: local ? path : '',
      // 【第三十五轮】直链播放：不显示集数区、不显示「下载剧集」按钮
      directLink: true,
    )));
  }

  InputDecoration _fieldDeco(BuildContext context, String hint, bool dark) =>
      InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(color: Colors.white38, fontSize: 12),
        filled: true,
        // 与登录页 _field 完全同款：圆润矩形 + 半透明填充
        fillColor: Colors.white.withOpacity(dark ? 0.10 : 0.30),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          Positioned.fill(child: AppBackground(state: st)),
          SafeArea(
            child: ListView(
              padding: EdgeInsets.fromLTRB(14, 10, 14, 20 + dockBottomInset(context)),
              children: [
                GlassCard(
                  radius: 16,
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                  child: Row(
                    children: const [
                      SizedBox(width: 8),
                      Icon(Icons.link_rounded, color: Colors.white, size: 20),
                      SizedBox(width: 10),
                      Text('直链播放',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 17,
                              fontWeight: FontWeight.bold)),
                      Spacer(),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                GlassCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('视频地址',
                          style: TextStyle(color: Colors.white70, fontSize: 13)),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _url,
                        maxLines: 3,
                        minLines: 1,
                        style: const TextStyle(color: Colors.white, fontSize: 14),
                        decoration: _fieldDeco(
                          context,
                          'https://…/index.m3u8 或 .mp4\n也支持 /storage/… 本地路径',
                          st.darkMode,
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Text('视频名称（自动提取，可修改）',
                          style: TextStyle(color: Colors.white70, fontSize: 13)),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _title,
                        onChanged: (_) => _titleTouched = true,
                        style: const TextStyle(color: Colors.white, fontSize: 14),
                        decoration: _fieldDeco(
                          context,
                          '自动从链接提取，去掉 .mp4 等后缀',
                          st.darkMode,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: GlassOutlinedButton(
                        onPressed: _pickLocal,
                        child: const Text('选择本地视频'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: GlassOutlinedButton(
                        onPressed: _play,
                        child: const Text('立即播放'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '不经过站点后端：填好地址后直接进入播放器。\n'
                    '在线 m3u8 会自动去除广告分片；本地文件走离线通道。',
                    style: TextStyle(
                        color: AppColors(st.darkMode).textSecondary, fontSize: 11),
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
