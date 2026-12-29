import 'dart:convert';

import 'package:flutter/material.dart';
import '../core/acgbibi_source.dart';
import '../core/haptics.dart';
import '../core/prefs.dart';
import '../core/models.dart';

/// 全局可观察状态（对应原版 UiState + themeArgbState + darkModeState）。
/// 任何字段改动都会 notifyListeners，界面立即重组，无需重启。
class AppState extends ChangeNotifier {
  final Prefs prefs;
  AppState(this.prefs);

  int themeColor = 0xFF7C6BFF;
  bool darkMode = true;
  String baseUrl = 'https://ytv.ffurry.cc.cd';
  String role = '';
  int refreshRate = 60;
  bool mergeSearch = true;
  /// 【第六十六轮补丁】触感反馈，false = 关闭振动
  bool hapticsEnabled = true;
  int downloadThreads = 1;
  int bundleConcurrency = 2;
  /// 后台读到新公告时置入，MainShell 弹窗后清空。
  String pendingAnnouncement = '';
  int rateBadgeStyle = 0; // 0 锦旗 / 1 勋章 / 2 圆点
  bool doubanProxyEnabled = true;
  String doubanProxyBase = Prefs.defaultDoubanProxy;
  /// 【第六十二轮】数据来源：'server' 服务端 / 'direct' 直连
  String dataSource = 'server';
  /// 【第六十五轮】超分 / 插帧 / 后端各自独立；播放比例
  String superScale = 'auto';
  String frameInterpolation = 'auto';
  String enhanceBackend = 'auto';
  String playRatio = '适应';
  /// 全屏播放时为 true：全局下载圆环此时隐藏
  bool fullscreenActive = false;
  String bgPath = '';
  double bgDim = 0.0;
  /// 【第八十七轮】个人信息：昵称 / 头像本地路径
  String userName = '';
  String userAvatar = '';
  String siteName = 'YETVPLUS';
  /// 【第五十三轮】采集源 key → 中文名（服务端配置 + 内置兜底表）。
  /// 详情页 / 播放页「选择源」用它显示中文名，不再显示 yzzy 这类 key。
  Map<String, String> sourceNames = <String, String>{};

  void setSourceNames(Map<String, String> names) {
    if (names.isEmpty) return;
    sourceNames = <String, String>{...sourceNames, ...names};
    notifyListeners();
  }
  String announcement = '';
  bool registerEnabled = false;
  bool oidcEnabled = false;

  // 搜索状态：切到别的 Dock 页再回来不重载
  String keyword = '';
  String submitted = '';
  String loadedQuery = '';
  List<SearchGroup> groups = [];

  // 详情/播放之间传递的参数（对应原版 NavArgs）
  SearchGroup? navGroup;
  DoubanItem? navDouban;
  VideoItem? navVideo;
  int navVariantIndex = 0;

  bool get isManager => role == 'owner' || role == 'admin';

  Color get brand => Color(themeColor);

  Future<void> init() async {
    themeColor = await prefs.themeColor;
    darkMode = await prefs.darkMode;
    baseUrl = await prefs.baseUrl;
    role = await prefs.role;
    refreshRate = await prefs.refreshRate;
    mergeSearch = await prefs.mergeSearch;
    hapticsEnabled = await prefs.hapticsEnabled;
    AppHaptics.enabled = hapticsEnabled;
    AcgbibiSource.boundHex = await prefs.acgBindHex;
    AcgbibiSource.boundVodName = await prefs.acgBindName;
    AcgbibiSource.loadHexById(await prefs.acgHexById);
    // 【第七十一轮】冷启动恢复 JS 验证会话产物，索引命中后无需再联网验证。
    AcgbibiSource.setCookie(await prefs.acgCookie);
    final idx = await prefs.acgTitleHex;
    if (idx.isNotEmpty) {
      try {
        final m = jsonDecode(idx);
        if (m is Map) {
          AcgbibiSource.loadIndex(m.map(
              (k, v) => MapEntry<String, String>('$k', '$v')));
        }
      } catch (_) {}
    }
    downloadThreads = await prefs.downloadThreads;
    bundleConcurrency = await prefs.bundleConcurrency;
    rateBadgeStyle = await prefs.rateBadgeStyle;
    doubanProxyEnabled = await prefs.doubanProxyEnabled;
    doubanProxyBase = await prefs.doubanProxyBase;
    dataSource = await prefs.dataSource;
    superScale = await prefs.superScale;
    frameInterpolation = await prefs.frameInterpolation;
    enhanceBackend = await prefs.enhanceBackend;
    playRatio = await prefs.playRatio;
    bgPath = await prefs.bgPath;
    bgDim = await prefs.bgDim;
    userName = await prefs.userName;
    userAvatar = await prefs.userAvatar;
    siteName = await prefs.siteName;
    announcement = await prefs.announcement;
    registerEnabled = await prefs.registerEnabled;
    oidcEnabled = await prefs.oidcEnabled;
    notifyListeners();
  }

  /// 【第八十七轮】云端下拉后把昵称/头像重新灌进内存并刷新「我的」页。
  Future<void> refreshProfile() async {
    userName = await prefs.userName;
    userAvatar = await prefs.userAvatar;
    notifyListeners();
  }

  /// 【第八十七轮】个人信息页保存后即时刷新「我的」页头像与名字。
  Future<void> setProfile(String name, String avatar) async {
    userName = name.trim();
    userAvatar = avatar.trim();
    await prefs.setUserName(userName);
    await prefs.setUserAvatar(userAvatar);
    notifyListeners();
  }

  Future<void> setDoubanProxyEnabled(bool v) async {
    doubanProxyEnabled = v;
    await prefs.setDoubanProxyEnabled(v);
    notifyListeners();
  }

  Future<void> setDoubanProxyBase(String v) async {
    doubanProxyBase = v.trim().replaceAll(RegExp(r'/+$'), '').isEmpty
        ? Prefs.defaultDoubanProxy
        : v.trim().replaceAll(RegExp(r'/+$'), '');
    await prefs.setDoubanProxyBase(doubanProxyBase);
    notifyListeners();
  }

  Future<void> setDataSource(String v) async {
    dataSource = Prefs.dataSourceKeys.contains(v) ? v : 'server';
    await prefs.setDataSource(dataSource);
    notifyListeners();
  }

  Future<void> setSuperScale(String v) async {
    superScale = Prefs.enhanceKeys.contains(v) ? v : 'auto';
    await prefs.setSuperScale(superScale);
    notifyListeners();
  }

  Future<void> setFrameInterpolation(String v) async {
    frameInterpolation = Prefs.enhanceKeys.contains(v) ? v : 'auto';
    await prefs.setFrameInterpolation(frameInterpolation);
    notifyListeners();
  }

  Future<void> setEnhanceBackend(String v) async {
    enhanceBackend = Prefs.backendKeys.contains(v) ? v : 'auto';
    await prefs.setEnhanceBackend(enhanceBackend);
    notifyListeners();
  }

  Future<void> setPlayRatio(String v) async {
    playRatio = Prefs.playRatioOptions.contains(v) ? v : '适应';
    await prefs.setPlayRatio(playRatio);
    notifyListeners();
  }

  Future<void> setRateBadgeStyle(int v) async {
    rateBadgeStyle = v.clamp(0, 2).toInt();
    await prefs.setRateBadgeStyle(rateBadgeStyle);
    notifyListeners();
  }

  Future<void> setThemeColor(int v) async {
    themeColor = v;
    await prefs.setThemeColor(v);
    notifyListeners();
  }

  Future<void> setDarkMode(bool v) async {
    darkMode = v;
    await prefs.setDarkMode(v);
    notifyListeners();
  }

  Future<void> setBg(String path, double dim) async {
    bgPath = path;
    bgDim = dim;
    await prefs.setBgPath(path);
    await prefs.setBgDim(dim);
    notifyListeners();
  }

  Future<void> setRole(String v) async {
    role = v;
    await prefs.setRole(v);
    notifyListeners();
  }

  Future<void> setRefreshRate(int v) async {
    refreshRate = v;
    await prefs.setRefreshRate(v);
    notifyListeners();
  }

  Future<void> setMergeSearch(bool v) async {
    mergeSearch = v;
    await prefs.setMergeSearch(v);
    notifyListeners();
  }

  Future<void> setHapticsEnabled(bool v) async {
    hapticsEnabled = v;
    AppHaptics.enabled = v;
    await prefs.setHapticsEnabled(v);
    notifyListeners();
  }

  Future<void> setDownloadThreads(int v) async {
    downloadThreads = v.clamp(1, 32);
    await prefs.setDownloadThreads(downloadThreads);
    notifyListeners();
  }

  Future<void> setBundleConcurrency(int v) async {
    bundleConcurrency = v.clamp(1, 8);
    await prefs.setBundleConcurrency(bundleConcurrency);
    notifyListeners();
  }

  void showAnnouncement(String text) {
    pendingAnnouncement = text;
    notifyListeners();
  }

  void clearAnnouncement() {
    if (pendingAnnouncement.isEmpty) return;
    pendingAnnouncement = '';
    notifyListeners();
  }

  void setFullscreen(bool v) {
    if (fullscreenActive == v) return;
    fullscreenActive = v;
    notifyListeners();
  }

  Future<void> setRegister(bool v) async {
    registerEnabled = v;
    await prefs.setRegisterEnabled(v);
    notifyListeners();
  }

  Future<void> setOidc(bool v) async {
    oidcEnabled = v;
    await prefs.setOidcEnabled(v);
    notifyListeners();
  }

  Future<void> setSite(String name, String ann) async {
    siteName = name;
    announcement = ann;
    await prefs.setSiteName(name);
    await prefs.setAnnouncement(ann);
    notifyListeners();
  }

  void openDetail({SearchGroup? group, DoubanItem? douban, VideoItem? video}) {
    navGroup = group;
    navDouban = douban;
    navVideo = video;
    navVariantIndex = 0;
    notifyListeners();
  }

  void setSearchResult(String q, List<SearchGroup> g) {
    submitted = q;
    loadedQuery = q;
    groups = g;
    notifyListeners();
  }

  void clearSession() {
    role = '';
    keyword = '';
    submitted = '';
    loadedQuery = '';
    groups = [];
    notifyListeners();
  }
}
