import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/api.dart';
import '../core/prefs.dart';
import '../state/app_state.dart';
import 'widgets.dart';
import 'theme.dart';
import 'glass/glass_widgets.dart';

/// 登录页：进入即渲染，不发任何网络请求；点「登录」才访问站点。
class LoginPage extends StatefulWidget {
  final AppState state;
  final Prefs prefs;
  final Api api;
  final VoidCallback onSuccess;

  const LoginPage({
    super.key,
    required this.state,
    required this.prefs,
    required this.api,
    required this.onSuccess,
  });

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _userCtrl = TextEditingController();
  final _pwdCtrl = TextEditingController();
  final _inviteCtrl = TextEditingController();
  bool _busy = false;
  bool _showPwd = false;
  bool _remember = false;
  bool _showRegister = false;
  String _error = '';

  // 打字机
  String _shown = '';
  bool _cursor = true;
  Timer? _typeTimer;
  Timer? _cursorTimer;

  @override
  void initState() {
    super.initState();
    _initFields();
    _startTypewriter();
    _cursorTimer = Timer.periodic(const Duration(milliseconds: 530), (_) {
      if (mounted) setState(() => _cursor = !_cursor);
    });
  }

  Future<void> _initFields() async {
    final last = await widget.prefs.cookie;
    _userCtrl.text = '';
    if (last.isNotEmpty) _remember = true;
    _pwdCtrl.text = '';
    if (mounted) setState(() {});
  }

  void _startTypewriter() {
    final text = widget.state.siteName.toUpperCase().isEmpty
        ? 'YETVPLUS'
        : widget.state.siteName.toUpperCase();
    int i = 0;
    bool deleting = false;
    _typeTimer?.cancel();
    _typeTimer = Timer.periodic(const Duration(milliseconds: 140), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (!deleting) {
        i++;
        setState(() => _shown = text.substring(0, i));
        if (i >= text.length) {
          t.cancel();
          Future.delayed(const Duration(milliseconds: 1500), () {
            _deleteThenRestart(text);
          });
        }
      }
    });
  }

  void _deleteThenRestart(String text) {
    int i = text.length;
    _typeTimer?.cancel();
    _typeTimer = Timer.periodic(const Duration(milliseconds: 70), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      i--;
      setState(() => _shown = i <= 0 ? '' : text.substring(0, i));
      if (i <= 0) {
        t.cancel();
        Future.delayed(const Duration(milliseconds: 450), () {
          if (mounted) _startTypewriter();
        });
      }
    });
  }

  @override
  void dispose() {
    _typeTimer?.cancel();
    _cursorTimer?.cancel();
    _userCtrl.dispose();
    _pwdCtrl.dispose();
    _inviteCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    final local = await widget.prefs.storageTypeIsLocal;
    final err = await widget.api.login(
      _userCtrl.text.trim(),
      _pwdCtrl.text,
      local,
    );
    if (err != null) {
      if (mounted) setState(() {
        _busy = false;
        _error = err;
      });
      return;
    }
    await widget.state.setRole('user');
    try {
      final adm = await widget.api.adminConfig();
      if (adm.role.isNotEmpty) await widget.state.setRole(adm.role);
    } catch (_) {}
    if (mounted) {
      setState(() => _busy = false);
      widget.onSuccess();
    }
  }

  Future<void> _register() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final err = await widget.api.register(
      _userCtrl.text.trim(),
      _pwdCtrl.text,
      _inviteCtrl.text.trim(),
    );
    if (err != null) {
      setState(() {
        _busy = false;
        _error = err;
      });
      return;
    }
    setState(() {
      _busy = false;
      _showRegister = false;
    });
    await _submit();
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors(widget.state.darkMode);
    return Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          Positioned.fill(child: AppBackground(state: widget.state)),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 26),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 顶部打字机
                    SizedBox(
                      height: 34,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _shown,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 2,
                            ),
                          ),
                          AnimatedOpacity(
                            opacity: _cursor ? 1 : 0,
                            duration: const Duration(milliseconds: 200),
                            child: Container(
                              width: 2,
                              height: 22,
                              color: widget.state.brand,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 40),

                    ElasticIn(
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: c.surface.withOpacity(0.88),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: Colors.white.withOpacity(0.12)),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.35),
                              blurRadius: 24,
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              '登 录',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: c.textPrimary,
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 18),
                            _field(
                              controller: _userCtrl,
                              label: '用户名',
                              icon: Icons.person_outline,
                              c: c,
                            ),
                            const SizedBox(height: 12),
                            _field(
                              controller: _pwdCtrl,
                              label: '密码',
                              icon: Icons.lock_outline,
                              c: c,
                              obscure: !_showPwd,
                              suffix: GlassIconButton(
                                icon: Icon(
                                  _showPwd ? Icons.visibility : Icons.visibility_off,
                                  size: 18,
                                  color: c.textSecondary,
                                ),
                                onPressed: () => setState(() => _showPwd = !_showPwd),
                              ),
                            ),
                            if (_showRegister && (widget.state.registerEnabled)) ...[
                              const SizedBox(height: 12),
                              _field(
                                controller: _inviteCtrl,
                                label: '邀请码（若需要）',
                                icon: Icons.vpn_key_outlined,
                                c: c,
                              ),
                            ],
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Checkbox(
                                  value: _remember,
                                  onChanged: (v) => setState(() => _remember = v ?? false),
                                  activeColor: widget.state.brand,
                                ),
                                Text('记住密码',
                                    style: TextStyle(color: c.textSecondary, fontSize: 12)),
                              ],
                            ),
                            if (_error.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Text(_error,
                                    style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
                              ),
                            const SizedBox(height: 6),
                            SizedBox(
                              height: 46,
                              child: GlassButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: widget.state.brand,
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12)),
                                ),
                                onPressed: _busy
                                    ? null
                                    : (_showRegister ? _register : _submit),
                                child: _busy
                                    ? const Center(
                                        child: SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: AspectRatio(
                                            aspectRatio: 1,
                                            child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: Colors.white),
                                          ),
                                        ),
                                      )
                                    : Text(_showRegister ? '注 册' : '登 录',
                                        style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 15,
                                            fontWeight: FontWeight.bold)),
                              ),
                            ),
                            if (widget.state.registerEnabled)
                              GlassTextButton(
                                onPressed: () =>
                                    setState(() => _showRegister = !_showRegister),
                                child: Text(
                                  _showRegister ? '已有账号？登录' : '没有账号？注册',
                                  style: TextStyle(color: widget.state.brand, fontSize: 13),
                                ),
                              ),
                            if (widget.state.oidcEnabled)
                              GlassOutlinedButton(
                                onPressed: () async {
                                  final url = await widget.prefs.oidcAuthUrl;
                                  // 交给系统浏览器（对应原版 Intent.ACTION_VIEW）
                                  final uri = Uri.tryParse(url);
                                  if (uri != null) {
                                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                                  }
                                },
                                child: const Text('其他登录'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    required AppColors c,
    bool obscure = false,
    Widget? suffix,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      style: TextStyle(color: c.textPrimary, fontSize: 14),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: TextStyle(color: c.textSecondary, fontSize: 13),
        prefixIcon: Icon(icon, size: 18, color: c.textSecondary),
        suffixIcon: suffix,
        filled: true,
        fillColor: c.surfaceLight.withOpacity(0.6),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}
