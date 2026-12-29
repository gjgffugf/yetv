import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../core/api.dart';
import '../core/acgbibi_source.dart';
import '../core/secure_config.dart';
import '../core/turso_cloud.dart';
import '../core/models.dart';
import '../core/prefs.dart';
import '../core/update.dart';
import '../state/app_state.dart';
import 'widgets.dart';
import 'admin.dart';
import 'acg_verify.dart';
import 'theme.dart';
import 'glass/glass_widgets.dart';

/// 应用设置：全部卡片 / 按钮 / 开关都是 Luna 液态玻璃，无旧版实色容器。
/// 顶部不再用 AppBar（它会露黑块），改成 Luna 玻璃标题栏。
class SettingsPage extends StatefulWidget {
  final Api api;
  final Prefs prefs;
  const SettingsPage({super.key, required this.api, required this.prefs});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  /// 0 = App 设置（原有全部项），1 = 网页设置（原管理面板，仅站长可见）
  int _settingsTab = 0;
  final _picker = ImagePicker();
  /// 【第六十六轮】ACG 精品源（网页型）开关
  bool _acgbibiEnabled = true;
  /// 【第六十六轮补丁】一键探活状态；【第七十八轮】结果不再铺在设置页
  bool _acgbibiProbing = false;
  /// 【第八十六轮】Turso 云端同步
  bool _cloudSync = true;
  bool _cloudBusy = false;
  String _cloudStatus = '';
  final TextEditingController _tokenCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadAcgbibiEnabled();
    _loadCloudSync();
  }

  @override
  void dispose() {
    _tokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCloudSync() async {
    final v = await widget.prefs.cloudSyncEnabled;
    if (mounted) setState(() => _cloudSync = v);
  }

  Future<void> _cloudPush() async {
    if (_cloudBusy) return;
    setState(() => _cloudBusy = true);
    try {
      final ok = await TursoCloud.push(widget.prefs);
      if (mounted) setState(() => _cloudStatus = TursoCloud.lastDiag);
      if (mounted && !ok) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('云端同步失败，可稍后重试')));
      }
    } finally {
      if (mounted) setState(() => _cloudBusy = false);
    }
  }

  Future<void> _replaceToken() async {
    final t = _tokenCtrl.text.trim();
    if (t.isEmpty) return;
    final ok = await SecureConfig.instance.setCloudToken(t);
    _tokenCtrl.clear();
    if (mounted) {
      setState(() => _cloudStatus =
          ok ? '令牌已加密保存（Keystore）' : '令牌保存失败');
    }
  }

  Future<void> _loadAcgbibiEnabled() async {
    // 【第七十六轮】豆瓣图片源相关设置已全部去除：不再写 dataSource、
    // 不再强制改写 douban_proxy 存档；榜单海报统一走服务端 /api/douban，
    // 空封面由 Bangumi 混合补齐（见 core/bangumi.dart）。
    final v = await widget.prefs.acgbibiEnabled;
    if (mounted) setState(() => _acgbibiEnabled = v);
  }

  Future<void> _runAcgbibiProbe() async {
    if (mounted) setState(() => _acgbibiProbing = true);
    try {
      // 【第七十八轮】诊断文字不再铺在设置页；probe 仍会刷新
      // AcgbibiSource.lastDiagnosis，详情页「复制报错信息」照常能取到。
      await AcgbibiSource.probe();
    } catch (_) {
    } finally {
      if (mounted) setState(() => _acgbibiProbing = false);
    }
  }

  /// 【第七十一轮】打开可见 WebView，让用户手动通过 JS 安全验证，
  /// 验证页会在同一会话里抓全站「标题→hex」索引并落盘。
  Future<void> _openAcgVerify() async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => AcgVerifyPage(prefs: widget.prefs),
      ),
    );
    if (ok == true && mounted) {
      await _runAcgbibiProbe();
    }
  }

  Future<void> _pickBg() async {
    final st = context.read<AppState>(); // await 前取，避免跨异步用 BuildContext
    final x = await _picker.pickImage(source: ImageSource.gallery);
    if (x != null) {
      // 【第三十八轮】用户手动选过背景 → 云端背景图不再覆盖当前显示
      await st.setBg(x.path, st.bgDim);
      await widget.prefs.setBgUserPicked(true);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    final c = AppColors(st.darkMode);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          Positioned.fill(child: AppBackground(state: st)),
          SafeArea(
            child: Column(
              children: [
                // Luna 玻璃标题栏（替代会露黑块的 Material AppBar）
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                  child: GlassCard(
                    radius: 16,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 6),
                    child: Row(
                      children: [
                        GlassIconButton(
                          icon: const Icon(Icons.arrow_back_rounded,
                              color: Colors.white, size: 20),
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                        const SizedBox(width: 8),
                        const Text('设置',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 17,
                                fontWeight: FontWeight.bold)),
                        const Spacer(),
                        // 【第三十八轮补遗】构建轮次：截图反馈时看这里就能
                        // 立刻确认是不是最新包，不用猜。
                        Text('v$kCurrentVersionName · $kBuildRound',
                            style: TextStyle(
                                color: Colors.white.withOpacity(0.62),
                                fontSize: 11)),
                      ],
                    ),
                  ),
                ),
                // 【第三十一轮】原管理面板集成进设置页。只有 owner / admin
                // 才显示「网页设置」入口，非站长只能看到 App 设置。
                if (st.isManager)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: GlassCard(
                            radius: 12,
                            padding: const EdgeInsets.symmetric(vertical: 9),
                            color: _settingsTab == 0
                                ? st.brand.withOpacity(0.24)
                                : null,
                            centerContent: true,
                            onTap: () => setState(() => _settingsTab = 0),
                            child: const Text('App 设置'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: GlassCard(
                            radius: 12,
                            padding: const EdgeInsets.symmetric(vertical: 9),
                            color: _settingsTab == 1
                                ? st.brand.withOpacity(0.24)
                                : null,
                            centerContent: true,
                            onTap: () => setState(() => _settingsTab = 1),
                            child: const Text('网页设置'),
                          ),
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child: _settingsTab == 1
                      ? AdminPage(api: widget.api, prefs: widget.prefs)
                      : ListView(
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 30),
                    children: [
                      // 个性化：软件默认色（横向滑动）
                      _card(c, '个性化', [
                        const SizedBox(height: 4),
                        Text('软件默认色',
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 12)),
                        const SizedBox(height: 10),
                        SizedBox(
                          height: 74,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            clipBehavior: Clip.none,
                            padding: const EdgeInsets.symmetric(
                                vertical: 8, horizontal: 4),
                            itemCount: kThemePresets.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(width: 10),
                            itemBuilder: (_, i) {
                              final e = kThemePresets[i];
                              final on = st.themeColor == e.value;
                              return GestureDetector(
                                onTap: () => st.setThemeColor(e.value),
                                child: AnimatedScale(
                                  scale: on ? 1.08 : 1.0,
                                  duration: const Duration(milliseconds: 320),
                                  curve: Curves.elasticOut,
                                  child: Column(
                                    children: [
                                      Container(
                                        width: 38,
                                        height: 38,
                                        decoration: BoxDecoration(
                                          color: Color(e.value),
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: on
                                                ? Colors.white
                                                : Colors.transparent,
                                            width: 2,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(e.key,
                                          style: TextStyle(
                                              color: c.textSecondary,
                                              fontSize: 10)),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ]),

                      const SizedBox(height: kGap),

                      // 背景图
                      _card(c, '背景图', [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                st.bgPath.isEmpty
                                    ? '使用内置默认背景'
                                    : st.bgPath.split('/').last,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    color: c.textSecondary, fontSize: 12),
                              ),
                            ),
                            GlassTextButton(
                              onPressed: _pickBg,
                              child: const Text('从相册选择'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Text('暗化程度',
                                style: TextStyle(
                                    color: c.textSecondary, fontSize: 12)),
                            const SizedBox(width: 8),
                            Expanded(
                              child: GlassSlider(
                                value: st.bgDim,
                                min: 0,
                                max: 0.9,
                                activeColor: st.brand,
                                onChanged: (v) => st.setBg(st.bgPath, v),
                              ),
                            ),
                          ],
                        ),
                      ]),

                      const SizedBox(height: kGap),

                      // 显示：刷新率（Luna 玻璃按钮，不再是普通 Chip）
                      _card(c, '显示', [
                        Text('刷新率（设备不支持则忽略）',
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 12)),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [0, 60, 90, 120, 144].map((hz) {
                            final on = st.refreshRate == hz;
                            return GlassCard(
                              radius: 16,
                              blur: 0,
                              centerContent: true,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 7),
                              color: on ? st.brand.withOpacity(0.26) : null,
                              onTap: () => st.setRefreshRate(hz),
                              child: Text(
                                hz == 0 ? '跟随系统' : '$hz Hz',
                                style: const TextStyle(fontSize: 11),
                              ),
                            );
                          }).toList(),
                        ),
                      ]),

                      const SizedBox(height: kGap),

                      // 播放：搜索整合（Luna 玻璃开关）
                      _card(c, '播放', [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('搜索整合',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 14)),
                                  const SizedBox(height: 3),
                                  Text('同名影片合并，详情/播放页可切换源',
                                      style: TextStyle(
                                          color: c.textSecondary,
                                          fontSize: 11)),
                                ],
                              ),
                            ),
                            GlassSwitch(
                              value: st.mergeSearch,
                              onChanged: (v) => st.setMergeSearch(v),
                              activeColor: st.brand,
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('关闭振动',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 14)),
                                  const SizedBox(height: 3),
                                  Text('点按、切页、开关与玻璃按钮不再触发触感反馈',
                                      style: TextStyle(
                                          color: c.textSecondary,
                                          fontSize: 11)),
                                ],
                              ),
                            ),
                            GlassSwitch(
                              value: !st.hapticsEnabled,
                              onChanged: (v) => st.setHapticsEnabled(!v),
                              activeColor: st.brand,
                            ),
                          ],
                        ),
                      ]),

                      const SizedBox(height: kGap),


                      // 海报右上装饰：评分角标三款（对齐 MoonTVPlus RATE_BADGE_STYLE）
                      _card(c, '海报角标', [
                        Text('评分徽章款式（海报右上角）',
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 12)),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: List<Widget>.generate(3, (int i) {
                            const List<String> labels = <String>[
                              '锦旗', '勋章', '圆点',
                            ];
                            final bool sel = st.rateBadgeStyle == i;
                            return GlassTextButton(
                              onPressed: () => st.setRateBadgeStyle(i),
                              child: Text(
                                '${sel ? '✓ ' : ''}${labels[i]}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: sel ? st.brand : c.textPrimary,
                                  fontWeight:
                                      sel ? FontWeight.bold : FontWeight.normal,
                                ),
                              ),
                            );
                          }),
                        ),
                        const SizedBox(height: 6),
                        Text('高分暖金 / 中分主题色 / 低分冷灰，与网页端分档一致',
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 10)),
                        const SizedBox(height: 6),
                        Text('封面来源：豆瓣 + Bangumi 混合；Bangumi 命中时优先使用',
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 10)),
                      ]),

                      const SizedBox(height: kGap),

                      // 【第六十六轮】网页型视频源（无采集接口，播放页解析）
                      // 【第七十八轮】按用户截图删除被涂红的说明/诊断/绑定文字：
                      // 只保留开关与两个功能按钮，卡片不再铺任何调试文案。
                      _card(c, 'ACG 精品源', [
                        Row(
                          children: [
                            const Expanded(
                              child: Text('参与搜索',
                                  style: TextStyle(
                                      color: Colors.white, fontSize: 14)),
                            ),
                            GlassSwitch(
                              value: _acgbibiEnabled,
                              onChanged: (v) async {
                                await widget.prefs.setAcgbibiEnabled(v);
                                if (mounted) {
                                  setState(() => _acgbibiEnabled = v);
                                }
                              },
                              activeColor: st.brand,
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: GlassOutlinedButton(
                            onPressed: _acgbibiProbing ? null : _runAcgbibiProbe,
                            child: Text(_acgbibiProbing
                                ? '正在逐项测试…'
                                : '一键测试 ACG 源'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: GlassOutlinedButton(
                            onPressed: _openAcgVerify,
                            child: const Text('通过 JS 验证'),
                          ),
                        ),
                      ]),

                      const SizedBox(height: kGap),

                      // 【第八十六轮】Turso 云端同步：头像/偏好/搜索历史
                      _card(c, '云端同步（Turso）', [
                        Row(
                          children: [
                            const Expanded(
                              child: Text('同步偏好设置 / 搜索历史 / 头像',
                                  style: TextStyle(
                                      color: Colors.white, fontSize: 14)),
                            ),
                            GlassSwitch(
                              value: _cloudSync,
                              onChanged: (v) async {
                                await widget.prefs.setCloudSyncEnabled(v);
                                if (mounted) setState(() => _cloudSync = v);
                              },
                              activeColor: st.brand,
                            ),
                          ],
                        ),
                        if (_cloudStatus.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(_cloudStatus,
                              style: TextStyle(
                                  color: st.brand, fontSize: 11)),
                        ],
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: GlassOutlinedButton(
                            onPressed: _cloudBusy ? null : _cloudPush,
                            child: Text(
                                _cloudBusy ? '正在同步…' : '立即同步'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(children: [
                          Expanded(
                            child: TextField(
                              controller: _tokenCtrl,
                              obscureText: true,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 12),
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: '轮换后粘贴新令牌（加密保存）',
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
                            onPressed: _replaceToken,
                            child: const Text('替换',
                                style: TextStyle(fontSize: 12)),
                          ),
                        ]),
                      ]),

                      const SizedBox(height: kGap),

                      // 观看记录
                      _card(c, '观看记录', [
                        SizedBox(
                          width: double.infinity,
                          child: GlassOutlinedButton(
                            onPressed: () async {
                              await widget.prefs.clearWatchRecords();
                              await widget.prefs.clearProgress();
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content: Text('已清除全部观看记录')),
                                );
                              }
                            },
                            child: const Text('清除全部观看记录'),
                          ),
                        ),
                      ]),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 统一卡片：Luna 原版 LiquidGlassCard，纯折射无实色底。
  Widget _card(AppColors c, String title, List<Widget> children) => ElasticIn(
        child: GlassCard(
          radius: 18,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: TextStyle(
                      color: c.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.bold)),
              const SizedBox(height: 10),
              ...children,
            ],
          ),
        ),
      );
}
