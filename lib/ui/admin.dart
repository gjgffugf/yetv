import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/prefs.dart';
import '../state/app_state.dart';
import 'widgets.dart';
import 'theme.dart';
import 'glass/glass_widgets.dart';

/// 管理面板：仅 owner / admin 可见。栏目切换带横向滑入 + 淡入过渡。
class AdminPage extends StatefulWidget {
  final Api api;
  final Prefs prefs;
  const AdminPage({super.key, required this.api, required this.prefs});

  @override
  State<AdminPage> createState() => _AdminPageState();
}

class _AdminPageState extends State<AdminPage> {
  static const _tabs = ['站点配置', '视频源', '用户', '分类'];
  int _tab = 0;
  bool _loading = true;
  String _tip = '';
  String _announcement = '';
  bool _register = false;
  bool _oidc = false;
  String _oidcText = '其他登录';
  String _oidcUrl = '';
  List<SourceItem> _sources = [];
  List<UserItem> _users = [];
  List<String> _categories = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final adm = await widget.api.adminConfig();
      _announcement = adm.announcement;
      _sources = adm.sources;
      _users = adm.users;
      _categories = adm.categories;
      if (adm.role.isNotEmpty) await context.read<AppState>().setRole(adm.role);
    } catch (e) {
      _tip = '读取失败：$e';
    }
    _register = await widget.prefs.registerEnabled;
    _oidc = await widget.prefs.oidcEnabled;
    _oidcText = await widget.prefs.oidcButtonText;
    _oidcUrl = await widget.prefs.oidcAuthUrl;
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _saveSite() async {
    final err = await widget.api.saveSite({
      'Announcement': _announcement,
      'EnableRegistration': _register,
    });
    await context.read<AppState>().setRegister(_register);
    setState(() => _tip = err ?? '已保存');
  }

  Future<void> _sourceAction(String action, SourceItem s, {String? name, String? api}) async {
    final err = await widget.api.sourceAction(action, {
      'key': s.key,
      'name': name ?? s.name,
      'api': api ?? s.api,
      'from': s.from,
    });
    setState(() => _tip = err ?? '操作成功');
    if (err == null) await _load();
  }

  Future<void> _userAction(String action, String username, {String? pwd, String? role}) async {
    final err = await widget.api.userAction(action, {
      'targetUsername': username,
      if (pwd != null) 'targetPassword': pwd,
      if (role != null) 'role': role,
    });
    setState(() => _tip = err ?? '操作成功');
    if (err == null) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AppState>();
    final c = AppColors(st.darkMode);
    return Column(
      children: [
        // 顶部栏目
        SizedBox(
          height: 46,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            itemCount: _tabs.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) => GestureDetector(
              onTap: () => setState(() => _tab = i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 340),
                curve: Curves.easeOutBack,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: i == _tab ? st.brand.withOpacity(0.28) : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: i == _tab ? st.brand : Colors.transparent),
                ),
                child: Text(_tabs[i],
                    style: TextStyle(
                        color: i == _tab ? Colors.white : c.textSecondary,
                        fontSize: 13)),
              ),
            ),
          ),
        ),
        Expanded(
          child: _loading
              ? Center(child: CircleLoading(text: '正在读取配置…', color: st.brand))
              : AnimatedSwitcher(
                  duration: const Duration(milliseconds: 280),
                  transitionBuilder: (w, a) => SlideTransition(
                    position: Tween<Offset>(
                            begin: const Offset(0.12, 0), end: Offset.zero)
                        .animate(CurvedAnimation(
                            parent: a, curve: Curves.easeOutBack)),
                    child: FadeTransition(opacity: a, child: w),
                  ),
                  child: SingleChildScrollView(
                    key: ValueKey(_tab),
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                    child: _buildTab(st, c),
                  ),
                ),
        ),
        if (_tip.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(_tip,
                style: const TextStyle(color: Color(0xFFFFC46B), fontSize: 12)),
          ),
      ],
    );
  }

  Widget _buildTab(AppState st, AppColors c) {
    switch (_tab) {
      case 0:
        return _siteTab(st, c);
      case 1:
        return _sourcesTab(st, c);
      case 2:
        return _usersTab(st, c);
      default:
        return _categoriesTab(st, c);
    }
  }

  Widget _card(AppColors c, List<Widget> children) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: kGap),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.surface.withOpacity(0.85),
          borderRadius: BorderRadius.circular(kCardRadius),
        ),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );

  Widget _siteTab(AppState st, AppColors c) => Column(children: [
        _card(c, [
          const Text('站点公告',
              style: TextStyle(
                  color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(
            controller: TextEditingController(text: _announcement)
              ..selection = TextSelection.collapsed(offset: _announcement.length),
            maxLines: 4,
            style: TextStyle(color: c.textPrimary, fontSize: 13),
            onChanged: (v) => _announcement = v,
            decoration: InputDecoration(
              filled: true,
              fillColor: c.surfaceLight,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none),
            ),
          ),
          const SizedBox(height: 10),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('开启注册',
                style: TextStyle(color: Colors.white, fontSize: 13)),
            value: _register,
            activeColor: st.brand,
            onChanged: (v) => setState(() => _register = v),
          ),
          SizedBox(
            width: double.infinity,
            child: GlassButton(
              onPressed: _saveSite,
              child: const Text('保存站点配置'),
            ),
          ),
        ]),
        // OIDC 登录配置
        _card(c, [
          const Text('OIDC 登录',
              style: TextStyle(
                  color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
          Text('开启后登录页显示对应按钮，点击跳转授权地址。',
              style: TextStyle(color: c.textSecondary, fontSize: 11)),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('启用 OIDC 登录',
                style: TextStyle(color: Colors.white, fontSize: 13)),
            value: _oidc,
            activeColor: st.brand,
            onChanged: (v) => setState(() => _oidc = v),
          ),
          TextField(
            controller: TextEditingController(text: _oidcText),
            decoration: const InputDecoration(labelText: '按钮文字'),
            onChanged: (v) => _oidcText = v,
          ),
          TextField(
            controller: TextEditingController(text: _oidcUrl),
            decoration: const InputDecoration(labelText: '授权地址'),
            onChanged: (v) => _oidcUrl = v,
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: GlassButton(
              onPressed: () async {
                await widget.prefs.setOidcEnabled(_oidc);
                await widget.prefs.setOidcButtonText(_oidcText);
                await widget.prefs.setOidcAuthUrl(_oidcUrl.trim());
                await st.setOidc(_oidc);
                setState(() => _tip = 'OIDC 配置已保存');
              },
              child: const Text('保存 OIDC 配置'),
            ),
          ),
        ]),
      ]);

  Widget _sourcesTab(AppState st, AppColors c) => Column(
        children: _sources.isEmpty
            ? [Text('未读取到视频源', style: TextStyle(color: c.textSecondary))]
            : _sources.map((s) => _card(c, [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(s.name.isEmpty ? s.key : s.name,
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 14)),
                            Text(
                              s.isCustom ? '自定义源 · 可删改' : '配置源 · 仅可启停',
                              style: TextStyle(
                                  color: c.textSecondary, fontSize: 10),
                            ),
                          ],
                        ),
                      ),
                      GlassTextButton(
                        onPressed: () =>
                            _sourceAction(s.disabled ? 'enable' : 'disable', s),
                        child: Text(s.disabled ? '启用' : '禁用'),
                      ),
                      if (s.isCustom) ...[
                        GlassTextButton(
                          onPressed: () => _editSource(st, s),
                          child: const Text('编辑'),
                        ),
                        GlassTextButton(
                          onPressed: () => _confirmDelete(st, s),
                          child: const Text('删除',
                              style: TextStyle(color: Colors.redAccent)),
                        ),
                      ],
                    ],
                  ),
                ])).toList(),
      );

  void _editSource(AppState st, SourceItem s) {
    final name = TextEditingController(text: s.name);
    final api = TextEditingController(text: s.api);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('编辑视频源'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: '名称')),
            TextField(controller: api, decoration: const InputDecoration(labelText: '接口地址')),
          ],
        ),
        actions: [
          GlassTextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消')),
          GlassTextButton(
            onPressed: () {
              Navigator.pop(context);
              _sourceAction('add', s, name: name.text, api: api.text);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  void _confirmDelete(AppState st, SourceItem s) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('真的要删除吗'),
        content: Text('将删除「${s.name}」，此操作不可撤销。'),
        actions: [
          GlassTextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消')),
          GlassTextButton(
            onPressed: () {
              Navigator.pop(context);
              _sourceAction('delete', s);
            },
            child: const Text('删除', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
  }

  Widget _usersTab(AppState st, AppColors c) {
    final addU = TextEditingController();
    final addP = TextEditingController();
    return Column(children: [
      _card(c, [
        const Text('添加用户',
            style: TextStyle(
                color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
        TextField(controller: addU, decoration: const InputDecoration(labelText: '用户名')),
        TextField(controller: addP, decoration: const InputDecoration(labelText: '密码')),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: GlassButton(
            onPressed: () async {
              final err = await widget.api.userAction('add', {
                'targetUsername': addU.text.trim(),
                'targetPassword': addP.text,
              });
              setState(() => _tip = err ?? '用户已添加');
              if (err == null) await _load();
            },
            child: const Text('添加用户'),
          ),
        ),
      ]),
      ..._users.map((u) => _card(c, [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(u.username,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 14)),
                      Text('${u.role}${u.banned ? ' · 已封禁' : ''}',
                          style: TextStyle(
                              color: c.textSecondary, fontSize: 10)),
                    ],
                  ),
                ),
                if (u.role != 'owner') ...[
                  GlassTextButton(
                    onPressed: () => _userAction(u.banned ? 'unban' : 'ban', u.username),
                    child: Text(u.banned ? '解封' : '封禁'),
                  ),
                  GlassTextButton(
                    onPressed: () => _userAction(
                      u.role == 'admin' ? 'cancelAdmin' : 'setAdmin',
                      u.username,
                    ),
                    child: Text(u.role == 'admin' ? '取消管理' : '设为管理'),
                  ),
                  GlassTextButton(
                    onPressed: () => _confirmDeleteUser(u),
                    child: const Text('删除',
                        style: TextStyle(color: Colors.redAccent)),
                  ),
                ],
              ],
            ),
          ])),
    ]);
  }

  void _confirmDeleteUser(UserItem u) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('真的要删除吗'),
        content: Text('将删除用户「${u.username}」。'),
        actions: [
          GlassTextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消')),
          GlassTextButton(
            onPressed: () {
              Navigator.pop(context);
              _userAction('deleteUser', u.username);
            },
            child: const Text('删除', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
  }

  Widget _categoriesTab(AppState st, AppColors c) => _card(c, [
        const Text('自定义分类',
            style: TextStyle(
                color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        if (_categories.isEmpty)
          Text('暂无自定义分类',
              style: TextStyle(color: c.textSecondary, fontSize: 12))
        else
          Wrap(
            spacing: 8,
            children: _categories
                .map((e) => Chip(label: Text(e, style: const TextStyle(fontSize: 11))))
                .toList(),
          ),
      ]);
}
