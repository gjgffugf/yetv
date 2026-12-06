import '../core/models.dart';

/// 补量池的一项（大栏目 type + 子标签 tag）。
class HomePoolItem {
  final String type;
  final String tag;
  const HomePoolItem(this.type, this.tag);
}

/// 单个 (大栏目, 子栏目) 的完整状态。
class HomeTabState {
  final List<DoubanItem> items = <DoubanItem>[];
  int page = 0;
  bool loading = false;
  bool loadingMore = false;
  int emptyPages = 0;
  bool noMore = false;
  String error = '';
  int dupPages = 0;
  bool pagingUnsupported = false;
  bool bigPageTried = false;
  int supplementCursor = 0;
  bool supplementing = false;
  int supplementSources = 0;
  List<HomePoolItem>? pool;
  double scrollOffset = 0.0;
  bool initialized = false;
  int lastUsed = 0;
}

/// 【第二十八轮：完全修复切分类回来重新加载】
///
/// 上一轮把状态放在 `_HomePageState` 里，但 main.dart 的
/// `IndexedStack(key: ValueKey(_current))` 会在切 Dock 分类时换 key，
/// Flutter 随即销毁整棵子树、重建所有子页 State —— 分槽根本没机会生效。
///
/// 现在状态放在**进程级单例**里：即使 HomePage 的 State 被销毁重建
/// （不管是换 key、热重载、旋转屏幕还是内存回收后恢复），已加载的
/// 第 2 页、滚动位置、补量游标全都还在。切回来是纯内存渲染，
/// 不读缓存、不解码、不转圈、不发请求、不跳回顶部。
class HomeTabsStore {
  HomeTabsStore._();

  static final Map<String, HomeTabState> tabs = <String, HomeTabState>{};
  static String _scope = '';

  /// 绑定当前服务器地址：换站点时旧榜单自然失效。
  static void bind(String baseUrl) {
    if (_scope != baseUrl) {
      tabs.clear();
      _scope = baseUrl;
    }
  }

  /// 退出登录 / 切换账号时彻底清空。
  static void clear() {
    tabs.clear();
    _scope = '';
  }

  static HomeTabState of(String key) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final HomeTabState? hit = tabs[key];
    if (hit != null) {
      hit.lastUsed = now;
      return hit;
    }
    // LRU：最多保留 12 个栏目组合，长期切换不会无限占内存
    if (tabs.length >= 12) {
      String victim = tabs.keys.first;
      int oldest = 1 << 62;
      for (final MapEntry<String, HomeTabState> e in tabs.entries) {
        if (e.value.lastUsed < oldest) {
          oldest = e.value.lastUsed;
          victim = e.key;
        }
      }
      tabs.remove(victim);
    }
    final HomeTabState t = HomeTabState()..lastUsed = now;
    tabs[key] = t;
    return t;
  }
}
