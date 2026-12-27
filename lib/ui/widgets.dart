import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../core/api.dart';
import '../state/app_state.dart';
import 'rate_badge.dart';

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
  /// 【第二十九轮】全屏播放时由播放页传 0.85：直接替换（而不是叠加）
  /// 用户设置值，保证精确 85% 且不会双层复合变 90%+。竖屏传 null，
  /// 仍按设置里的「暗化程度」实时生效。
  final double? dimOverride;
  const AppBackground({super.key, required this.state, this.dimOverride});

  @override
  Widget build(BuildContext context) {
    final dim = (dimOverride ?? state.bgDim).clamp(0.0, 0.9);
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
    // 默认不加整屏黑遮罩（实机反馈背景发灰）。只有用户主动把「暗化程度」
    // 调到 > 0、或调用方给了 dimOverride（全屏播放 85%）时才叠加。
    // 用替换而非叠加，避免 0.85 与 0.35 复合成 0.90。
    return Stack(children: [
      Positioned.fill(child: image),
      if (dim > 0.001)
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
  /// 评分（右上角锦旗/勋章/圆点）
  final String? badge;
  /// 评分角标款式，默认锦旗
  final RateBadgeStyle badgeStyle;
  /// 中分档用主题色
  final Color badgeAccent;
  /// 无评分时仍显示角标（只画星，不编造数字）
  final bool badgeAllowEmpty;
  /// 来源数量（左上角「N源」）
  final String? sourceBadge;
  /// 来源名（右下角「极速资源」）
  final String? sourceName;
  /// 季数（左上角「S2」，与 sourceBadge 二选一）
  final int? season;

  const PosterImage({
    super.key,
    required this.url,
    required this.baseUrl,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.badge,
    this.badgeStyle = RateBadgeStyle.flag,
    this.badgeAccent = const Color(0xFFEC4899),
    this.badgeAllowEmpty = false,
    this.sourceBadge,
    this.sourceName,
    this.season,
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
              // 【第七十六轮】混合海报：豆瓣图床要带 movie.douban.com 的
              // Referer，Bangumi 图床（lain.bgm.tv）带豆瓣 Referer 反而
              // 容易被拦，按 host 分开。
              httpHeaders: widget.url.contains('bgm.tv')
                  ? <String, String>{
                      'User-Agent':
                          'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36',
                    }
                  : <String, String>{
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
          // 右上：评分锦旗 / 勋章 / 圆点（MoonTVPlus .mtv-rate-* 复刻）
          if ((widget.badge != null && widget.badge!.isNotEmpty) ||
              widget.badgeAllowEmpty)
            Positioned(
              right: 6,
              top: 0,
              child: RateBadge(
                rate: widget.badge ?? '',
                style: widget.badgeStyle,
                accent: widget.badgeAccent,
                scale: 0.82,
                allowEmpty: widget.badgeAllowEmpty,
              ),
            ),
          // 左上：季数或来源数量
          if (widget.season != null)
            Positioned(
              left: 5,
              top: 5,
              child: SeasonBadge(widget.season!),
            )
          else if (widget.sourceBadge != null &&
              widget.sourceBadge!.isNotEmpty)
            Positioned(
              left: 5,
              top: 5,
              child: SourceCountBadge(widget.sourceBadge!),
            ),
          // 右下：来源名标签
          if (widget.sourceName != null && widget.sourceName!.isNotEmpty)
            Positioned(
              right: 5,
              bottom: 5,
              child: SourceNameTag(widget.sourceName!),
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

