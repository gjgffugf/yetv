import 'dart:async';
import 'dart:convert';

import 'package:webview_flutter/webview_flutter.dart';

/// 【第七十一轮】acgbibi 的搜索页 / 详情页带 JS 安全验证
/// （「因访问过多，请点击【继续访问】」+ 混淆 JS 执行后才写 cookie）。
/// Dio 直接请求只会拿到验证页，拿不到真实 HTML，所以其他动漫永远 0 集。
///
/// 这里用一个真实（可见）WebView 承载验证会话：用户在页面上点一次
/// 「继续访问」通过验证，之后所有站内请求都在 WebView 内以
/// `fetch(url, {credentials:'include'})` 发出，天然带验证 cookie、UA、
/// Referer 与同一套浏览器环境，不需要复刻混淆算法。
///
/// 【第九十二轮】网页里的「继续访问」点了没反应时，App 侧也能推进：
///  * 页面加载完注入 click 监听与 window.onerror 捕获，网页按钮一被点就
///    通过 JS 通道通知 App 复检；脚本报错也会回报到状态栏便于定位；
///  * [injectClickWatch] / [tapContinue] 提供不覆盖原页面逻辑的兜底点击；
///  * 只有 [check] 真正通过才允许落盘 cookie 与「已验证」标记。
class AcgWebSession {
  AcgWebSession._();
  static final AcgWebSession instance = AcgWebSession._();

  static const String channelName = 'AcgFetchBridge';
  static const String _sep = '\u0001';
  static const String _evt = '__EVT__';

  WebViewController? controller;
  String lastCookie = '';
  bool verified = false;
  String status = '未验证';

  /// 网页内发生的事件（点击「继续访问」、脚本报错）回调给宿主页面。
  void Function(String event)? onEvent;

  final Map<String, Completer<String>> _pending =
      <String, Completer<String>>{};
  int _seq = 0;

  /// 由验证页在 WebView 创建后调用，注册 JS 桥并开启 JS。
  Future<void> attach(WebViewController c) async {
    controller = c;
    await c.addJavaScriptChannel(
      channelName,
      onMessageReceived: _onMessage,
    );
    await c.setJavaScriptMode(JavaScriptMode.unrestricted);
    await c.setUserAgent(
        'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36');
  }

  void _onMessage(JavaScriptMessage msg) {
    final s = msg.message;
    final i = s.indexOf(_sep);
    if (i < 0) return;
    final id = s.substring(0, i);
    final body = s.substring(i + 1);
    if (id == _evt) {
      final cb = onEvent;
      if (cb != null) cb(body);
      return;
    }
    _pending.remove(id)?.complete(body);
  }

  /// 页面加载完成后注入：监听「继续访问」点击、捕获网页脚本错误。
  /// 只加监听、不覆盖任何原有 onclick / href，避免破坏站点验证逻辑。
  Future<void> injectClickWatch() async {
    final c = controller;
    if (c == null) return;
    final js = '(function(){'
        'if(window.__yetvWatch)return;window.__yetvWatch=1;'
        'function say(x){try{$channelName.postMessage('
        '${jsonEncode('$_evt$_sep')}+x);}catch(e){}}'
        'window.addEventListener("error",function(e){'
        'say("error:"+(e&&e.message?e.message:"unknown"));});'
        'document.addEventListener("click",function(e){'
        'var n=e&&e.target;var hop=0;'
        'while(n&&hop++<6){'
        'var t=((n.innerText||n.value||n.alt||"")+"").trim();'
        'if(t.indexOf("继续访问")>=0||t.indexOf("继续")>=0){'
        'say("continue");return;}'
        'n=n.parentElement;}},true);'
        'var b=document.querySelectorAll("a,button,div,span,input");'
        'for(var i=0;i<b.length;i++){'
        'var t=((b[i].innerText||b[i].value||"")+"").trim();'
        'if(t.indexOf("继续访问")>=0){say("found");break;}}'
        '})();';
    try {
      await c.runJavaScript(js);
    } catch (_) {}
  }

  /// 兜底：App 侧主动触发网页里的「继续访问」元素（不改变其原有行为）。
  Future<String> tapContinue() async {
    final c = controller;
    if (c == null) return 'no-controller';
    final js = '(function(){'
        'var b=document.querySelectorAll("a,button,div,span,input,[onclick]");'
        'for(var i=0;i<b.length;i++){'
        'var t=((b[i].innerText||b[i].value||b[i].alt||"")+"").trim();'
        'if(t.indexOf("继续访问")>=0||t.indexOf("继续")>=0){'
        'try{b[i].click();}catch(e){}return "clicked";}}'
        'return "not-found";})();';
    try {
      final dynamic r = await c.runJavaScriptReturningResult(js);
      String s = '$r';
      if (s.startsWith('"') && s.endsWith('"')) {
        try {
          s = jsonDecode(s) as String;
        } catch (_) {}
      }
      return s;
    } catch (e) {
      return 'error:$e';
    }
  }

  Future<void> reload() async {
    final c = controller;
    if (c == null) return;
    try {
      await c.reload();
    } catch (_) {}
  }

  /// 读当前页面的非 HttpOnly cookie（JS 验证 cookie 由脚本写入，可读）。
  Future<String> readCookie() async {
    final c = controller;
    if (c == null) return '';
    try {
      final dynamic r = await c
          .runJavaScriptReturningResult('document.cookie || ""');
      if (r is String) {
        var s = r.trim();
        if (s.startsWith('"') && s.endsWith('"')) {
          s = jsonDecode(s) as String;
        }
        lastCookie = s;
        return s;
      }
    } catch (_) {}
    return '';
  }

  /// 在 WebView 会话里抓一个站内 URL 的完整 HTML。
  Future<String> fetch(String url) async {
    final c = controller;
    if (c == null) throw StateError('WebView 会话未就绪，请先在设置页通过验证');
    final id = 'q${++_seq}';
    final comp = Completer<String>();
    _pending[id] = comp;
    final u = jsonEncode(url);
    final js = '(function(){var _id=${jsonEncode(id)};'
        'fetch($u,{credentials:"include"})'
        '.then(function(r){return r.text().then(function(t){'
        '$channelName.postMessage(_id+${jsonEncode(_sep)}+t);});})'
        '.catch(function(e){$channelName.postMessage(_id+'
        '${jsonEncode(_sep)}+"__ERR__"+e);});})();';
    try {
      await c.runJavaScript(js);
    } catch (e) {
      _pending.remove(id);
      throw StateError('WebView fetch 执行失败：$e');
    }
    final body = await comp.future.timeout(
      const Duration(seconds: 25),
      onTimeout: () {
        _pending.remove(id);
        return '__ERR__timeout';
      },
    );
    if (body.startsWith('__ERR__')) {
      throw StateError('站内请求失败：${body.substring(7)}');
    }
    return body;
  }

  /// 与适配器共用同一套验证页判定。
  static bool isVerifyPage(String html) {
    if (html.length > 20000) return false;
    final h = html.toLowerCase();
    return h.contains('继续访问') ||
        h.contains('访问过多') ||
        h.contains('安全验证') ||
        h.contains('just a moment') ||
        h.contains('cf-challenge') ||
        h.contains('cf_chl_');
  }

  /// 用真实搜索页探一次：不再出现「继续访问 / 安全验证」即视为已通过。
  Future<bool> check(String searchUrl) async {
    try {
      final html = await fetch(searchUrl);
      if (isVerifyPage(html)) {
        status = '仍被 JS 验证拦截，请在页面里点「继续访问」';
        verified = false;
        return false;
      }
      lastCookie = await readCookie();
      verified = true;
      status = '已通过 JS 验证${lastCookie.isEmpty ? '' : '（cookie 已就绪）'}';
      return true;
    } catch (e) {
      status = '验证检查失败：$e';
      verified = false;
      return false;
    }
  }
}
