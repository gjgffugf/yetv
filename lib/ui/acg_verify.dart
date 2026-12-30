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
  final TextEditingController _wordCtrl = TextEditingController();

  String get _searchUrl =>
      '${AcgbibiSource.base}/search/${Uri.encodeComponent('仙逆')}'
      '-------------.html';

  @override
  void initState() {
    super.initState();
    _controller = WebViewController();
    _init();
  }

  @override
  void dispose() {
    // WebViewController 随页面销毁，挂着的 fetch 会失效，必须清空回退 Dio。
    // 方法 tear-off 每次求值不是同一对象，不能用 identical 判定。
    // 【第九十二轮】连 session.controller / onEvent 一起清，否则详情页
    // 内嵌验证框会拿到已销毁的 controller，导致「不弹验证框、只显示 0 集」。
    AcgbibiSource.webFetch = null;
    final s = AcgWebSession.instance;
    if (s.controller == _controller) {
      s.controller = null;
      s.onEvent = null;
    }
    _wordCtrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    await _session.attach(_controller);
    // 【第九十二轮】网页里的「继续访问」点击/脚本错误回报到状态栏，
    // App 在用户点过之后主动复检，不依赖页面自己跳转。
    _session.onEvent = _onWebEvent;
    await _controller.setNavigationDelegate(NavigationDelegate(
      // 显式放行所有导航：验证脚本写 cookie 后会 reload / 跳转，
      // 不设 onNavigationRequest 时个别 WebView 版本会拦掉脚本发起的跳转。
      onNavigationRequest: (_) => NavigationDecision.navigate,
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
    // 【第七十二轮】验证挑战出现在搜索页而不是首页：用户实测
    // 「JS 验证打开的网页」就是 /search/仙逆-------------.html。
    // 旧版停在不触发验证的首页，用户根本看不到「继续访问」按钮。
    await _controller.loadRequest(Uri.parse(_searchUrl));
  }

  /// 网页内事件：点了「继续访问」→ 稍等脚本写完 cookie 后主动复检；
  /// 脚本报错 → 直接显示，避免「点了没反应」却没有任何线索。
  void _onWebEvent(String ev) {
    if (!mounted) return;
    if (ev.startsWith('error:')) {
      setState(() => _status = '网页脚本报错：${ev.substring(6)}');
      return;
    }
    if (ev == 'continue' || ev == 'found') {
      if (ev == 'continue') {
        setState(() => _status = '已收到「继续访问」点击，正在等待验证生效…');
        Future<void>.delayed(const Duration(milliseconds: 1800), () {
          if (mounted) unawaited(_onPageFinished());
        });
      }
    }
  }

  Future<void> _onPageFinished() async {
    if (_working) return;
    _working = true;
    await _session.injectClickWatch();
    if (mounted) setState(() => _status = '页面已加载，正在检查 JS 验证…');
    final ok = await _session.check(_searchUrl);
    if (!mounted) return;
    if (ok) {
      await _save();
    } else {
      // 用户点了网页按钮却没反应时，App 侧兜底触发一次（不覆盖原逻辑）。
      final tapped = await _session.tapContinue();
      if (tapped == 'clicked') {
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        if (await _session.check(_searchUrl)) {
          await _save();
          _working = false;
          return;
        }
      }
      setState(() => _status =
          '${_session.status}；请在下方网页里点「继续访问」（或点下方按钮），完成后再点「保存会话」${tapped == 'not-found' ? '（页面未找到按钮）' : ''}');
    }
    _working = false;
  }

  /// 落盘索引与已有索引合并，补抓某个词不会把全站索引冲掉。
  Future<void> _persistIndex(Map<String, String> add) async {
    final merged = AcgbibiSource.exportIndex();
    merged.addAll(add);
    AcgbibiSource.loadIndex(add);
    await widget.prefs.setAcgTitleHex(jsonEncode(merged));
  }

  /// 用已验证的 WebView 会话批量建全站索引并落盘。
  /// 【第九十二轮】必须先 check 通过：之前手动点「保存会话」会绕过验证，
  /// 把站点自设的无效 cookie 落盘，详情页误判已验证 → 不再弹验证框、永远 0 集。
  Future<void> _save() async {
    if (_working && _saved) return;
    _working = true;
    if (mounted) setState(() => _status = '正在复检 JS 验证…');
    bool ok = await _session.check(_searchUrl);
    if (!ok) {
      // 顺手替用户点一次网页按钮，再给脚本一点时间写 cookie。
      final tapped = await _session.tapContinue();
      if (tapped == 'clicked') {
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        ok = await _session.check(_searchUrl);
      }
    }
    if (!ok) {
      await widget.prefs.setAcgVerified(false);
      if (mounted) {
        setState(() => _status =
            '${_session.status}；未通过 JS 验证，不会保存无效 cookie。请在下方网页点「继续访问」');
      }
      _working = false;
      return;
    }
    if (mounted) setState(() => _status = '验证已通过，正在建立全站标题索引…');
    final all = <String, String>{};
    final pages = <String>[
      '${AcgbibiSource.base}/',
      for (int i = 1; i <= 6; i++) '${AcgbibiSource.base}/type/$i.html',
      _searchUrl,
    ];
    for (final u in pages) {
      try {
        final html = await _session.fetch(u);
        all.addAll(AcgbibiSource.indexFromHtml(html));
      } catch (_) {}
    }
    await _persistIndex(all);
    final cookie = await _session.readCookie();
    if (cookie.isNotEmpty) {
      AcgbibiSource.setCookie(cookie);
      await widget.prefs.setAcgCookie(cookie);
    }
    await widget.prefs.setAcgVerified(true);
    // 页面存活期间让同一会话继续可被适配器复用；dispose 时清空。
    AcgbibiSource.webFetch = _session.fetch;
    _saved = true;
    if (mounted) {
      setState(() => _status =
          '✓ 已通过 JS 验证：新增 ${all.length} 条索引（累计 '
          '${AcgbibiSource.exportIndex().length} 条），'
          '${cookie.isEmpty ? '未读到 cookie' : 'cookie 已保存'}；'
          '可在下方补抓其他动漫，完成后点「完成并返回」');
    }
    _working = false;
  }

  /// 【第七十二轮】用户搜不到某部动漫时，直接在已验证会话里抓它的搜索页，
  /// 把「标题 → hex」补进落盘索引。不依赖首页/分类页是否收录该作品。
  Future<void> _fetchWord() async {
    final word = _wordCtrl.text.trim();
    if (word.isEmpty) {
      if (mounted) setState(() => _status = '请先输入动漫名称');
      return;
    }
    if (_working) return;
    _working = true;
    if (mounted) setState(() => _status = '正在补抓「$word」的搜索页…');
    final u = '${AcgbibiSource.base}/search/'
        '${Uri.encodeComponent(word)}-------------.html';
    try {
      final html = await _session.fetch(u);
      if (AcgWebSession.isVerifyPage(html)) {
        if (mounted) {
          setState(() => _status =
              '「$word」搜索页仍被 JS 验证拦截，请在网页里点「继续访问」后重试');
        }
      } else {
        final m = AcgbibiSource.indexFromHtml(html);
        await _persistIndex(m);
        if (mounted) {
          setState(() => _status = m.isEmpty
              ? '「$word」搜索页已通过，但没抽到 hex 索引（可用详情页报错信息发开发者）'
              : '✓ 已补抓「$word」：${m.length} 条索引，累计 '
                  '${AcgbibiSource.exportIndex().length} 条；回详情页切 ACG 精品看集数');
        }
      }
    } catch (e) {
      if (mounted) setState(() => _status = '补抓失败：$e');
    } finally {
      _working = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0E1220),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0E1220),
        foregroundColor: Colors.white,
        title: const Text('通过 ACG 源验证', style: TextStyle(fontSize: 15)),
        actions: [
          GlassTextButton(
            onPressed: () => Navigator.of(context).pop(_saved),
            child: const Text('完成并返回',
                style: TextStyle(color: Color(0xFF7CD6FF), fontSize: 12)),
          ),
        ],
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
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _wordCtrl,
                  onSubmitted: (_) => unawaited(_fetchWord()),
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '搜不到的动漫名称（如 斗破苍穹）',
                    hintStyle: const TextStyle(
                        color: Colors.white38, fontSize: 11),
                    filled: true,
                    fillColor: Colors.white.withOpacity(0.08),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GlassOutlinedButton(
                onPressed: _working ? null : () => unawaited(_fetchWord()),
                child: const Text('补抓'),
              ),
            ]),
          ),
          const SizedBox(height: 8),
          Expanded(child: WebViewWidget(controller: _controller)),
        ],
      ),
    );
  }
}
