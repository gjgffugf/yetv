import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../core/api.dart';
import '../core/acgbibi_source.dart';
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
  /// 【第六十六轮补丁】一键探活结果与状态
  bool _acgbibiProbing = false;
  String _acgbibiDiag = AcgbibiSource.lastDiagnosis;
  /// 【第六十七轮补丁】手动绑定播放页 URL（绕开数字 id 伪静态路由）
  final TextEditingController _acgBindCtrl = TextEditingController();
  bool _acgBinding = false;
  String _acgBindResult = '';

  @override
  void initState() {
    super.initState();
    _loadAcgbibiEnabled();

  }

  Future<void> _loadAcgbibiEnabled() async {
    // 【第七十六轮】豆瓣图片源相关设置已全部去除：不再写 dataSource、
    // 不再强制改写 douban_proxy 存档；榜单海报统一走服务端 /api/douban，
    // 空封面由 Bangumi 混合补齐（见 core/bangumi.dart）。
    final v = await widget.prefs.acgbibiEnabled;
    final h = await widget.prefs.acgBindHex;
    if (h.isNotEmpty) {
      _acgBindCtrl.text = '${AcgbibiSource.base}/anime/$h/play/1/1.html';
      _acgBindResult = '已绑定 $h';
    } else {
      // 【第七十轮】用户实测 200 的播放页直接填好，点一下即可绑定。
      _acgBindCtrl.text = AcgbibiSource.defaultSampleUrl;
      _acgBindResult = '已填入你提供的播放页，点「绑定并生效」即可';
    }
    if (mounted) setState(() => _acgbibiEnabled = v);
  }

  /// 网页端搜到片 → 点开「精品」线路 → 复制地址栏整条 URL 粘进来。
  Future<void> _bindAcg() async {
    final raw = _acgBindCtrl.text.trim();
    if (raw.isEmpty) {
      if (mounted) setState(() => _acgBindResult = '请先粘贴播放页地址');
      return;
    }
    if (mounted) setState(() => _acgBinding = true);
    try {
      final hex = await AcgbibiSource.bindFromUrl(raw);
      await widget.prefs.setAcgBindHex(hex);
      await widget.prefs.setAcgBindName(AcgbibiSource.boundVodName);
      if (mounted) {
        setState(() => _acgBindResult =
            '绑定成功 $hex ${AcgbibiSource.boundTitle}'
            '${AcgbibiSource.boundVodName.isEmpty ? '' : '（${AcgbibiSource.boundVodName}）'}；'
            '回详情页切「ACG 精品」即可');
      }
    } catch (e) {
      if (mounted) setState(() => _acgBindResult = '绑定失败：$e');
    } finally {
      if (mounted) setState(() => _acgBinding = false);
    }
  }

  Future<void> _runAcgbibiProbe() async {
    if (mounted) setState(() => _acgbibiProbing = true);
    try {
      final d = await AcgbibiSource.probe();
      if (mounted) setState(() => _acgbibiDiag = d);
    } catch (e) {
      if (mounted) setState(() => _acgbibiDiag = '探活异常：$e');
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
      setState(() => _acgBindResult = 'JS 验证已完成，全站标题索引已更新');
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
                      _card(c, 'ACG 精品源', [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('参与搜索',
                                      style: TextStyle(
                                          color: Colors.white, fontSize: 14)),
                                  const SizedBox(height: 3),
                                  Text(
                                    '单文件 MP4 直链线路；同名合并后不会单独出卡片，详情页「选择源」里可见',
                                    style: TextStyle(
                                        color: c.textSecondary, fontSize: 11),
                                  ),
                                ],
                              ),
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
                                : '一键测试 ACG 源（不用抓包）'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: GlassOutlinedButton(
                            onPressed: _openAcgVerify,
                            child: const Text('通过 JS 验证（其他动漫也能出集数）'),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '搜索页有混淆 JS 安全验证，会显示网页让你点「继续访问」；'
                          '通过后抓取全站标题索引并保存，不再只认写死的那一部',
                          style: TextStyle(
                              color: c.textSecondary, fontSize: 10),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '逐项请求首页 / suggest / 搜索页 / 播放页 / 播放器页，'
                          '再试搜「仙逆」与地址兑换；结果可直接复制发开发者',
                          style: TextStyle(
                              color: c.textSecondary, fontSize: 10),
                        ),
                        const SizedBox(height: 6),
                        SelectableText(
                          _acgbibiDiag.isEmpty ? '尚未测试' : _acgbibiDiag,
                          style: TextStyle(
                              color: st.brand, fontSize: 10, height: 1.5),
                        ),

                        const SizedBox(height: 12),
                        Text('手动绑定播放页（自动搜索不到集数时用这个）',
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 11)),
                        const SizedBox(height: 4),
                        Text(
                          '网页端搜到片 → 点「精品」线路 → 复制地址栏整条 URL 粘进来',
                          style: TextStyle(
                              color: c.textSecondary, fontSize: 10),
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: _acgBindCtrl,
                          onSubmitted: (_) => _bindAcg(),
                          style: TextStyle(
                              color: c.textPrimary, fontSize: 12),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: 'https://www.acgbibi.com/anime/…/play/1/1.html',
                            hintStyle: TextStyle(
                                color: c.textSecondary, fontSize: 10),
                            filled: true,
                            fillColor: Colors.white.withOpacity(0.08),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(children: [
                          Expanded(
                            child: GlassOutlinedButton(
                              onPressed: _acgBinding ? null : _bindAcg,
                              child: Text(_acgBinding ? '正在绑定…' : '绑定并生效'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          GlassOutlinedButton(
                            onPressed: () async {
                              await widget.prefs.setAcgBindHex('');
                              await widget.prefs.setAcgBindName('');
                              AcgbibiSource.boundHex = '';
                              AcgbibiSource.boundVodName = '';
                              _acgBindCtrl.clear();
                              if (mounted) {
                                setState(() => _acgBindResult = '已清除绑定');
                              }
                            },
                            child: const Text('清除'),
                          ),
                        ]),
                        if (_acgBindResult.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(_acgBindResult,
                              style: TextStyle(
                                  color: st.brand, fontSize: 10, height: 1.4)),
                        ],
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
