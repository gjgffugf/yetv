import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/prefs.dart';
import '../state/app_state.dart';
import 'widgets.dart';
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
  final _picker = ImagePicker();

  Future<void> _pickBg() async {
    final st = context.read<AppState>(); // await 前取，避免跨异步用 BuildContext
    final x = await _picker.pickImage(source: ImageSource.gallery);
    if (x != null) {
      await st.setBg(x.path, st.bgDim);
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
                        const Text('应用设置',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 17,
                                fontWeight: FontWeight.bold)),
                        const Spacer(),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: ListView(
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
                      ]),

                      const SizedBox(height: kGap),

                      // 下载设置
                      _card(c, '下载', [
                        Row(
                          children: [
                            Text('下载线程数',
                                style: TextStyle(
                                    color: c.textSecondary, fontSize: 12)),
                            const Spacer(),
                            GlassCard(
                              radius: 8,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              child: Text('${st.downloadThreads} 线程',
                                  style: TextStyle(
                                      color: st.brand, fontSize: 12)),
                            ),
                          ],
                        ),
                        GlassSlider(
                          value: st.downloadThreads.toDouble(),
                          min: 1,
                          max: 32,
                          divisions: 31,
                          label: '${st.downloadThreads}',
                          activeColor: st.brand,
                          onChanged: (v) => st.setDownloadThreads(v.round()),
                        ),
                        Text('m3u8 分片并发数 / 直链分段数；服务器不支持 Range 时自动回退单线程。',
                            style: TextStyle(
                                color: c.textSecondary, fontSize: 10)),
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
