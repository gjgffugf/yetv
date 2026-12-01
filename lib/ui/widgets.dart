import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../core/api.dart';
import '../state/app_state.dart';
import 'theme.dart';

/// 内置背景：动态扫 assets/bg_1.jpg … bg_20.jpg，一张没有就回退 bg_default.jpg。
/// pubspec 里声明了整个 assets/ 目录，所以往里丢图即可，不用改代码。
Future<String> pickBuiltInBg() async {
  final found = <String>[];
  await Future.wait(List.generate(20, (i) async {
    final p = 'assets/bg_${i + 1}.jpg';
    try {
      await rootBundle.load(p);
      found.add(p);
    } catch (_) {}
  }));
  found.sort();
  if (found.isEmpty) return 'assets/bg_default.jpg';
  return found[DateTime.now().millisecondsSinceEpoch % found.length];
}

/// 全局背景：相册图 > 内置随机 / bg_default > 纯色。
/// 空路径也一定有兜底 —— 这就是「登录前有背景、登录后变纯色」的修复点。
class AppBackground extends StatelessWidget {
  final AppState state;
  const AppBackground({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final dim = state.bgDim.clamp(0.0, 0.9);
    final path = state.bgPath;
    final Widget image = path.isNotEmpty && !path.startsWith('assets/')
        ? Image.file(
            File(path),
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            errorBuilder: (_, __, ___) => Image.asset(
              'assets/bg_default.jpg',
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
            ),
          )
        : Image.asset(
            path.isEmpty ? 'assets/bg_default.jpg' : path,
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          );
    return Stack(children: [
      Positioned.fill(child: image),
      Positioned.fill(child: ColoredBox(color: Colors.black.withOpacity(dim))),
    ]);
  }
}

/// 默认海报占位（替换 assets/poster_placeholder.jpg 即可）
///
/// 修复「等待海报缩在左上角、还特别小」：之前根 Stack 只有 Positioned.fill
/// （定位子项不参与尺寸计算），Stack 会收缩到 0×0，图自然塌成一小块。
/// 这里用 SizedBox.expand 给它一个撑满父约束的非定位子项。
class DefaultPoster extends StatelessWidget {
  final bool spinner;
  const DefaultPoster({super.key, this.spinner = false});

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: Image.asset(
              'assets/poster_placeholder.jpg',
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Color(0xFF22222F), Color(0xFF3A3550)],
                  ),
                ),
                child: const Icon(Icons.play_arrow,
                    color: Colors.white54, size: 30),
              ),
            ),
          ),
          if (spinner)
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
        ],
      ),
    );
  }
}

/// 海报：UA + Referer 直连，失败自动回退站点图片代理；Fit 不裁切不拉伸。
class PosterImage extends StatefulWidget {
  final String url;
  final String baseUrl;
  final double? width;
  final double? height;
  final BoxFit fit;
  final String? badge;

  const PosterImage({
    super.key,
    required this.url,
    required this.baseUrl,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.badge,
  });

  @override
  State<PosterImage> createState() => _PosterImageState();
}

class _PosterImageState extends State<PosterImage> {
  bool _useProxy = false;

  @override
  void didUpdateWidget(covariant PosterImage old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _useProxy = false;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.url.isEmpty) return const DefaultPoster();
    final url = _useProxy ? imageProxyUrl(widget.baseUrl, widget.url) : widget.url;
    // 用 SizedBox 锁住尺寸，让 placeholder / errorWidget 拿到明确约束
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: Stack(
        children: [
          Positioned.fill(
            child: CachedNetworkImage(
              imageUrl: url,
              fit: widget.fit,
              httpHeaders: const {
                'User-Agent':
                    'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36',
                'Referer': 'https://movie.douban.com/',
              },
              memCacheWidth: 320,
              placeholder: (_, __) => const DefaultPoster(spinner: true),
              errorWidget: (_, __, ___) {
                if (!_useProxy && widget.url.startsWith('http')) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) setState(() => _useProxy = true);
                  });
                }
                return const DefaultPoster();
              },
            ),
          ),
          if (widget.badge != null && widget.badge!.isNotEmpty)
            Positioned(
              right: 5,
              top: 5,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.6),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  widget.badge!,
                  style: const TextStyle(color: Color(0xFFFFC46B), fontSize: 10),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 圆形旋转加载（详情页 / 切源 / 缓冲共用）
class CircleLoading extends StatelessWidget {
  final String text;
  final Color color;
  const CircleLoading({super.key, this.text = '加载中…', required this.color});

  @override
  Widget build(BuildContext context) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 30,
              height: 30,
              child: CircularProgressIndicator(color: color, strokeWidth: 2.5),
            ),
            if (text.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(text,
                    style: const TextStyle(fontSize: 12, color: Colors.white70)),
              ),
          ],
        ),
      );
}

/// 通用卡片
Widget glassCard({required Widget child, required Color color, EdgeInsets? padding}) =>
    Container(
      width: double.infinity,
      padding: padding ?? const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(kCardRadius),
        border: Border.all(color: Colors.white.withOpacity(0.08)),
      ),
      child: child,
    );
