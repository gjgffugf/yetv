import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/acg_web_session.dart';
import '../core/acgbibi_source.dart';
import '../core/prefs.dart';
import 'glass/glass_widgets.dart';

/// 【第七十一轮】ACG 源 JS 安全验证页。
///
/// acgbibi 的搜索/详情页有「因访问过多，请点击【继续访问】」的混淆 JS
/// 验证，纯 HTTP 客户端拿不到真实 HTML。这里显示一个真实 WebView，
/// 用户手动点一次「继续访问」；验证通过后在同一个浏览器会话里用
/// fetch(credentials:'include') 批量抓首页/分类/搜索页，抽出全站
/// 「标题 → hex」索引并落盘。之后每部动漫都能用自己的播放页抽集数，
/// 不再只有写死的那一部能看。
class AcgVerifyPage extends StatefulWidget {
  final Prefs prefs;
  const AcgVerifyPage({super.key, required this.prefs});

  @override
  State<AcgVerifyPage> createState() => _AcgVerifyPageState();
}

class _AcgVerifyPageState extends State<AcgVerifyPage> {
  late final WebViewController _controller;
  final AcgWebSession _session = AcgWebSession.instance;
  String _status = '正在加载站点…';
  bool _working = false;
  bool _saved = false;

  String get _searchUrl =>
      '${AcgbibiSource.base}/search/${Uri.encodeComponent('仙逆')}'
      '-------------.html';

  @override
  void initState() {
    super.initState();
    _controller = WebViewController();
    _init();
  }

  Future<void> _init() async {
    await _session.attach(_controller);
    await _controller.setNavigationDelegate(NavigationDelegate(
      onPageFinished: (_) => unawaited(_onPageFinished()),
      onWebResourceError: (e) {
        if (mounted) setState(() => _status = '加载异常：${e.description}');
      },
    ));
    // 冷启动有旧 cookie 时先灌进去，避免每次都重新验证。
    final cookie = await widget.prefs.acgCookie;
    if (cookie.isNotEmpty) AcgbibiSource.setCookie(cookie);
    final idx = await widget.prefs.acgTitleHex;
    if (idx.isNotEmpty) {
      // acgTitleHex 落盘的是 JSON 字符串，loadIndex 要 Map<String,String>，
      // 直接传 String 会触发 argument_type_not_assignable。
      try {
        final m = jsonDecode(idx);
        if (m is Map) {
          AcgbibiSource.loadIndex(m.map(
              (k, v) => MapEntry<String, String>('$k', '$v')));
        }
      } catch (_) {}
    }
    await _controller.loadRequest(Uri.parse('${AcgbibiSource.base}/'));
  }

  Future<void> _onPageFinished() async {
    if (_working) return;
    _working = true;
    if (mounted) setState(() => _status = '页面已加载，正在检查 JS 验证…');
    final ok = await _session.check(_searchUrl);
    if (!mounted) return;
    if (ok) {
      await _save();
    } else {
      setState(() => _status =
          '${_session.status}；请在下方网页里点「继续访问」，完成后再点「保存会话」');
    }
    _working = false;
  }

  /// 用已验证的 WebView 会话批量建全站索引并落盘。
  Future<void> _save() async {
    if (_working && _saved) return;
    _working = true;
    if (mounted) setState(() => _status = '验证已通过，正在建立全站标题索引…');
    final all = <String, String>{};
    final pages = <String>[
      '${AcgbibiSource.base}/',
      '${AcgbibiSource.base}/type/1.html',
      '${AcgbibiSource.base}/type/2.html',
      _searchUrl,
    ];
    for (final u in pages) {
      try {
        final html = await _session.fetch(u);
        all.addAll(AcgbibiSource.indexFromHtml(html));
      } catch (_) {}
    }
    AcgbibiSource.loadIndex(all);
    final cookie = await _session.readCookie();
    if (cookie.isNotEmpty) {
      AcgbibiSource.setCookie(cookie);
      await widget.prefs.setAcgCookie(cookie);
    }
    await widget.prefs.setAcgTitleHex(jsonEncode(all));
    // 验证会话只用于「抓一次全站索引」：索引与 cookie 已落盘，
    // 适配器全程走 Dio + 持久化索引，页面销毁后不会残留失效的 WebView。
    _saved = true;
    if (mounted) {
      setState(() => _status =
          '✓ 已通过 JS 验证：建立 ${all.length} 条标题索引，'
          '${cookie.isEmpty ? '未读到 cookie' : 'cookie 已保存'}');
    }
    _working = false;
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0E1220),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0E1220),
        foregroundColor: Colors.white,
        title: const Text('通过 ACG 源验证', style: TextStyle(fontSize: 15)),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              '站点有 JS 安全验证。若网页出现「因访问过多，请点击继续访问」，'
              '点一下通过验证，App 会在同一会话里抓取全站标题与播放页，'
              '之后其他动漫也能正常出集数。',
              style: TextStyle(color: Colors.white70, fontSize: 11, height: 1.5),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(_status,
                style: const TextStyle(color: Color(0xFF7CD6FF), fontSize: 11)),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: GlassOutlinedButton(
                onPressed: _working ? null : () => unawaited(_save()),
                child: Text(_working ? '正在处理…' : '保存会话并抓取全站索引'),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(child: WebViewWidget(controller: _controller)),
        ],
      ),
    );
  }
}
