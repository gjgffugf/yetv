import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/api.dart';
import '../core/prefs.dart';
import '../core/models.dart';
import '../core/update.dart';
import '../state/app_state.dart';
import 'widgets.dart';
import 'theme.dart';
import 'settings.dart';
import 'profile.dart';
import 'detail.dart';
import 'glass/glass_widgets.dart';

/// 我的页：本地观看记录、深浅模式切换、检查更新、退出登录、应用设置。
class MinePage extends StatefulWidget {
  final Api api;
  final Prefs prefs;
  final VoidCallback onLogout;
  const MinePage({
    super.key,
    required this.api,
    required this.prefs,
    required this.onLogout,
  });

  @override
  State<MinePage> createState() => _MinePageState();
}

class _MinePageState extends State<MinePage> {
  /// 观看记录横向页码必须跨 rebuild 保留：每次 ValueListenableBuilder
  /// 通知都新建 PageController 会让用户滑到第 3 部时瞬间跳回第 1 部。
  final PageController _recordCtrl = PageController(viewportFraction: 0.93);

  @override
  void dispose() {
    _recordCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    final c = AppColors(st.darkMode);
    return ListView(
      padding: EdgeInsets.fromLTRB(14, 12, 14, 24 + dockBottomInset(context)),
      children: [
        // 账号卡片 + 深浅模式切换（「我的」右边）
        ElasticIn(
          child: GlassCard(
            // 【第八十七轮】点头像或名字整块进个人信息页（换头像/改昵称）。
            onTap: () => Navigator.of(context).push(elasticRoute(
              ProfilePage(prefs: widget.prefs),
            )),
            child: Row(
              children: [
                CircleAvatar(
                  backgroundColor: st.brand.withOpacity(0.3),
                  backgroundImage: st.userAvatar.isNotEmpty &&
                          File(st.userAvatar).existsSync()
                      ? FileImage(File(st.userAvatar))
                      : null,
                  child: st.userAvatar.isEmpty ||
                          !File(st.userAvatar).existsSync()
                      ? Icon(Icons.person, color: st.brand)
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(st.userName.isEmpty ? '我的' : st.userName,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold)),
                      Text(
                        st.role.isEmpty ? '已登录 · 点击编辑资料' : '角色：${st.role} · 点击编辑资料',
                        style: TextStyle(color: c.textSecondary, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                // 深浅模式：旧版 AnimatedSwitcher 的 TransformLayer 会
                // 让这颗玻璃按钮的背景留在旧坐标，直接渲染。
                GlassIconButton(
                    key: ValueKey(st.darkMode),
                    icon: Icon(
                      st.darkMode ? Icons.light_mode : Icons.dark_mode,
                      color: st.brand,
                    ),
                    onPressed: () => st.setDarkMode(!st.darkMode),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: kGap),

        // 观看记录（本地）
        ElasticIn(
          delayMs: 60,
          child: GlassCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text('观看记录',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.bold)),
                    ),
                    GlassTextButton(
                      onPressed: () async {
                        await widget.prefs.clearWatchRecords();
                        await widget.prefs.clearProgress();
                        setState(() {});
                      },
                      child: const Text('清空', style: TextStyle(fontSize: 11)),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ValueListenableBuilder<int>(
                  valueListenable: widget.prefs.watchRecordsVersion,
                  builder: (_, __, ___) => FutureBuilder<List<WatchRecord>>(
                  future: widget.prefs.watchRecords,
                  builder: (_, snap) {
                    final list = snap.data ?? [];
                    if (list.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text('暂无观看记录',
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 12)),
                      );
                    }
                    // 【第二十八轮】多影视横向滑动：每部片一张卡片，
                    // 不再纵向堆 ListTile。用轻量单层描边卡片，避免
                    // 玻璃嵌玻璃在矮卡片上出现折射错位。
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          height: 96,
                          child: PageView.builder(
                            controller: _recordCtrl,
                            itemCount: list.length,
                            itemBuilder: (_, i) {
                              final WatchRecord r = list[i];
                              return Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.055),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                        color: Colors.white
                                            .withOpacity(0.14)),
                                  ),
                                  child: InkWell(
                                    borderRadius:
                                        BorderRadius.circular(14),
                                    onTap: () {
                                      st.openDetail(
                                        video: VideoItem(
                                          key: r.videoKey,
                                          title: r.title,
                                          poster: r.poster,
                                        ),
                                      );
                                      Navigator.of(context).push(
                                          elasticRoute(DetailPage(
                                              api: widget.api,
                                              prefs: widget.prefs)));
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.all(8),
                                      child: Row(
                                        children: [
                                          ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            child: SizedBox(
                                              width: 46,
                                              height: 72,
                                              child: PosterImage(
                                                url: r.poster,
                                                baseUrl: st.baseUrl,
                                                fit: BoxFit.cover,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(r.title,
                                                    maxLines: 2,
                                                    overflow: TextOverflow
                                                        .ellipsis,
                                                    style: TextStyle(
                                                        color:
                                                            c.textPrimary,
                                                        fontSize: 13,
                                                        fontWeight:
                                                            FontWeight
                                                                .bold)),
                                                const SizedBox(height: 5),
                                                Text('观看至第 ${r.episode} 集',
                                                    style: TextStyle(
                                                        color:
                                                            c.textSecondary,
                                                        fontSize: 11)),
                                              ],
                                            ),
                                          ),
                                          GlassIconButton(
                                            icon: const Icon(
                                                Icons.delete_outline,
                                                size: 18),
                                            onPressed: () async {
                                              await widget.prefs
                                                  .removeWatchRecord(
                                                      r.videoKey);
                                              if (mounted) setState(() {});
                                            },
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text('共 ${list.length} 部 · 左右滑动查看',
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 10)),
                      ],
                    );
                  },
                ),
              ), // ValueListenableBuilder
              ],
            ),
          ),
        ),
        const SizedBox(height: kGap),

        // 检查更新
        //
        // 【第二十六轮真正修复】上轮只换了 InkWell/ListTile，没解决。
        // 根因是这两张是矮卡片（单行 ≈62px），却和前两张大卡片一样走
        // Luna shader + 自绘 RefractionEdge 双层：shader 顶部高光带在矮
        // 卡片上占掉上半部分，与下层描边分离成「上方白条 + 下方框」。
        // 前两张高度够大、用户明确说可以，保持原样一行不动。
        // 这两张改 blur:0 —— 单层自绘清透玻璃（无模糊、有 Fresnel 边缘光
        // 与斜向折射带），轮廓和高光始终在同一矩形内，绝不会错位。
        ElasticIn(
          delayMs: 120,
          child: GlassCard(
            blur: 0,
            onTap: () => checkUpdate(context, widget.prefs, showNoUpdate: true),
            child: const Row(
              children: [
                Icon(Icons.system_update, color: Colors.white70, size: 20),
                SizedBox(width: 12),
                Expanded(
                  child: Text('检查更新',
                      style: TextStyle(color: Colors.white, fontSize: 14)),
                ),
                Icon(Icons.chevron_right, color: Colors.white54, size: 18),
              ],
            ),
          ),
        ),
        const SizedBox(height: kGap),

        // 应用设置
        ElasticIn(
          delayMs: 180,
          child: GlassCard(
            blur: 0,
            onTap: () => Navigator.of(context).push(elasticRoute(
              SettingsPage(api: widget.api, prefs: widget.prefs),
            )),
            child: const Row(
              children: [
                Icon(Icons.settings, color: Colors.white70, size: 20),
                SizedBox(width: 12),
                Expanded(
                  child: Text('设置',
                      style: TextStyle(color: Colors.white, fontSize: 14)),
                ),
                Icon(Icons.chevron_right, color: Colors.white54, size: 18),
              ],
            ),
          ),
        ),
        const SizedBox(height: kGap),

        // 退出登录
        ElasticIn(
          delayMs: 240,
          child: SizedBox(
            width: double.infinity,
            height: 46,
            child: GlassOutlinedButton(
              onPressed: () async {
                await widget.api.logout();
                st.clearSession();
                widget.onLogout();
              },
              child: const Text('退出登录',
                  style: TextStyle(color: Colors.redAccent)),
            ),
          ),
        ),
      ],
    );
  }
}
