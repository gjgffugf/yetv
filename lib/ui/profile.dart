import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../core/prefs.dart';
import '../core/turso_cloud.dart';
import '../state/app_state.dart';
import 'widgets.dart';
import 'theme.dart';
import 'glass/glass_widgets.dart';
import 'avatar_editor.dart';

/// 【第八十七轮】个人信息页：「我的」顶部头像或名字点击进入。
/// 可更换头像（先进圆形编辑页调整显示区域）、修改昵称，保存后立即同步到 Turso。
class ProfilePage extends StatefulWidget {
  final Prefs prefs;
  const ProfilePage({super.key, required this.prefs});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  final ImagePicker _picker = ImagePicker();
  late final TextEditingController _nameCtrl;
  late String _avatar;
  bool _saving = false;
  String _status = '';

  @override
  void initState() {
    super.initState();
    final st = context.read<AppState>();
    _nameCtrl = TextEditingController(text: st.userName);
    _avatar = st.userAvatar;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  /// 【第九十轮】选图后先弹出圆形头像编辑页，用户滑动/缩放确定显示区域；
  /// 点「确定」拿到无损 PNG 裁剪结果后才提交上传（本地 + Turso）。
  /// 原图不做任何压缩/缩小：pickImage 不带尺寸与质量参数，裁剪按原始
  /// 像素 1:1 输出 PNG，base64 上传的就是这块区域的原始数据。
  Future<void> _pickAvatar() async {
    try {
      final x = await _picker.pickImage(source: ImageSource.gallery);
      if (x == null || !mounted) return;
      final st = context.read<AppState>();
      final String? cropped = await Navigator.of(context).push<String>(
        MaterialPageRoute<String>(
          builder: (_) => AvatarEditorPage(
            imagePath: x.path,
            brand: st.brand,
          ),
        ),
      );
      if (cropped == null || cropped.isEmpty || !mounted) return;
      final bytes = await File(cropped).readAsBytes();
      await widget.prefs
          .setUserAvatarData('data:image/png;base64,${base64Encode(bytes)}');
      await widget.prefs.setUserAvatar(cropped);
      await st.setProfile(_nameCtrl.text, cropped);
      if (!mounted) return;
      setState(() {
        _avatar = cropped;
        _status = '头像已上传';
      });
      // 确定之后才真正提交到云端。
      try {
        await TursoCloud.push(widget.prefs);
      } catch (_) {}
    } catch (_) {}
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final st = context.read<AppState>();
    await st.setProfile(_nameCtrl.text, _avatar);
    // 头像/昵称属于云端同步的三类数据之一，改完立刻上推一次。
    // 云端同步默认开启且不可关闭，保存后立即上推一次。
    try {
      await TursoCloud.push(widget.prefs);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _saving = false;
      _status = '已保存';
    });
    ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('个人信息已保存')));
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
                Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 10),
                  child: Row(children: [
                    GlassIconButton(
                      icon: const Icon(Icons.arrow_back, color: Colors.white),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 10),
                    Text('个人信息',
                        style: TextStyle(
                            color: c.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.bold)),
                  ]),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
                    children: [
                      GlassCard(
                        padding: const EdgeInsets.all(18),
                        child: Column(children: [
                          GestureDetector(
                            onTap: _pickAvatar,
                            child: CircleAvatar(
                              radius: 46,
                              backgroundColor: st.brand.withOpacity(0.3),
                              backgroundImage: _avatar.isNotEmpty &&
                                      File(_avatar).existsSync()
                                  ? FileImage(File(_avatar))
                                  : null,
                              child: _avatar.isEmpty || !File(_avatar).existsSync()
                                  ? Icon(Icons.person,
                                      size: 44, color: st.brand)
                                  : null,
                            ),
                          ),
                          const SizedBox(height: 10),
                          GlassTextButton(
                            onPressed: _pickAvatar,
                            child: Text('更换头像',
                                style: TextStyle(
                                    color: st.brand, fontSize: 12)),
                          ),
                        ]),
                      ),
                      const SizedBox(height: kGap),
                      GlassCard(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('昵称',
                                style: TextStyle(
                                    color: c.textPrimary,
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold)),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _nameCtrl,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 14),
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: '输入昵称（留空显示「我的」）',
                                hintStyle: const TextStyle(
                                    color: Colors.white38, fontSize: 12),
                                filled: true,
                                fillColor: Colors.white.withOpacity(0.08),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                            SizedBox(
                              width: double.infinity,
                              child: GlassOutlinedButton(
                                onPressed: _saving ? null : _save,
                                child: Text(_saving ? '正在保存…' : '保存'),
                              ),
                            ),
                            if (_status.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text(_status,
                                  style: TextStyle(
                                      color: c.textSecondary, fontSize: 11)),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: kGap),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          '选图后可在圆形编辑页滑动调整显示位置，点确定后无损上传；'
                          '观看记录只按片名记看到第几集。',
                          style: TextStyle(
                              color: c.textSecondary, fontSize: 11, height: 1.5),
                        ),
                      ),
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
}
