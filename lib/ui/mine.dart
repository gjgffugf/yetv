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
  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    final c = AppColors(st.darkMode);
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        // 账号卡片 + 深浅模式切换（「我的」右边）
        ElasticIn(
          child: glassCard(
            color: c.surface.withOpacity(0.85),
            child: Row(
              children: [
                CircleAvatar(
                  backgroundColor: st.brand.withOpacity(0.3),
                  child: Icon(Icons.person, color: st.brand),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('我的',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold)),
                      Text(
                        st.role.isEmpty ? '已登录' : '角色：${st.role}',
                        style: TextStyle(color: c.textSecondary, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                // 深浅模式：只切非彩色，不影响个性化主色
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 320),
                  transitionBuilder: (w, a) =>
                      ScaleTransition(scale: a, child: w),
                  child: GlassIconButton(
                    key: ValueKey(st.darkMode),
                    icon: Icon(
                      st.darkMode ? Icons.light_mode : Icons.dark_mode,
                      color: st.brand,
                    ),
                    onPressed: () => st.setDarkMode(!st.darkMode),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: kGap),

        // 观看记录（本地）
        ElasticIn(
          delayMs: 60,
          child: glassCard(
            color: c.surface.withOpacity(0.85),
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
                FutureBuilder(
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
                    return Column(
                      children: list.map((r) => ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: SizedBox(
                                width: 46,
                                height: 64,
                                child: PosterImage(
                                  url: r.poster,
                                  baseUrl: st.baseUrl,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                            title: Text(r.title,
                                maxLines: 1,
                                style: TextStyle(
                                    color: c.textPrimary, fontSize: 13)),
                            subtitle: Text('观看至第 ${r.episode} 集',
                                style: TextStyle(
                                    color: c.textSecondary, fontSize: 11)),
                            trailing: GlassIconButton(
                              icon: const Icon(Icons.delete_outline, size: 18),
                              onPressed: () async {
                                await widget.prefs
                                    .removeWatchRecord(r.videoKey);
                                setState(() {});
                              },
                            ),
                            onTap: () {
                              st.openDetail(
                                video: VideoItem(
                                  key: r.videoKey,
                                  title: r.title,
                                  poster: r.poster,
                                ),
                              );
                              Navigator.of(context).push(elasticRoute(
                                DetailPage(
                                    api: widget.api, prefs: widget.prefs),
                              ));
                            },
                          )).toList(),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: kGap),

        // 检查更新
        ElasticIn(
          delayMs: 120,
          child: glassCard(
            color: c.surface.withOpacity(0.85),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
            child: InkWell(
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
        ),
        const SizedBox(height: kGap),

        // 应用设置
        ElasticIn(
          delayMs: 180,
          child: glassCard(
            color: c.surface.withOpacity(0.85),
            padding: EdgeInsets.zero,
            child: ListTile(
              leading: const Icon(Icons.settings, color: Colors.white70, size: 20),
              title: const Text('应用设置',
                  style: TextStyle(color: Colors.white, fontSize: 14)),
              trailing: const Icon(Icons.chevron_right,
                  color: Colors.white54, size: 18),
              onTap: () => Navigator.of(context).push(elasticRoute(
                SettingsPage(api: widget.api, prefs: widget.prefs),
              )),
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
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Colors.redAccent),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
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
