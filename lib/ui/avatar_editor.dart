import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

/// 【第九十轮】头像编辑页。
///
/// 选图后先进这里：圆形预览框，可单指滑动调整显示位置、双指缩放，
/// 点「确定」才把圆形对应的正方形区域按**原始像素 1:1 裁出 PNG**
/// （无损、不压缩、不缩小），返回裁剪文件路径给个人信息页提交上传。
/// 图片变换与裁剪全部用 dart:ui Canvas，不引入任何第三方图像处理库。
class AvatarEditorPage extends StatefulWidget {
  final String imagePath;
  final Color brand;

  const AvatarEditorPage({
    super.key,
    required this.imagePath,
    required this.brand,
  });

  @override
  State<AvatarEditorPage> createState() => _AvatarEditorPageState();
}

class _AvatarEditorPageState extends State<AvatarEditorPage> {
  ui.Image? _image;
  String _error = '';
  bool _busy = false;

  /// 相对「cover 基准」的放大倍数与平移（逻辑像素）。
  double _scale = 1;
  Offset _offset = Offset.zero;
  double _startScale = 1;
  Offset _startOffset = Offset.zero;
  Offset _startFocal = Offset.zero;

  static const double _maxScale = 4;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await File(widget.imagePath).readAsBytes();
      final c = Completer<ui.Image>();
      ui.decodeImageFromList(bytes, (ui.Image img) => c.complete(img));
      final img = await c.future;
      if (mounted) setState(() => _image = img);
    } catch (e) {
      if (mounted) setState(() => _error = '图片读取失败：$e');
    }
  }

  /// cover 基准：把原图按逻辑像素铺满预览框（短边贴合）。
  double _baseScale(double s, ui.Image img) =>
      (s / img.width) > (s / img.height) ? s / img.width : s / img.height;

  /// 原图在预览坐标系里的绘制矩形。
  Rect _drawRect(double s, ui.Image img) {
    final a = _baseScale(s, img) * _scale;
    final w = img.width * a;
    final h = img.height * a;
    return Rect.fromCenter(
      center: Offset(s / 2, s / 2) + _offset,
      width: w,
      height: h,
    );
  }

  /// 平移边界：绘制矩形必须始终盖满整个预览框，不留空白。
  Offset _clampOffset(Offset o, double s, ui.Image img) {
    final r = _drawRect(s, img);
    // 由 center 允许区间 [s-w/2, w/2] 反推 offset 允许区间。
    final double dx = (r.width - s) / 2;
    final double dy = (r.height - s) / 2;
    return Offset(o.dx.clamp(-dx, dx), o.dy.clamp(-dy, dy));
  }

  void _onScaleStart(ScaleStartDetails d, double s, ui.Image img) {
    _startScale = _scale;
    _startOffset = _offset;
    _startFocal = d.focalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails d, double s, ui.Image img) {
    setState(() {
      _scale = (_startScale * d.scale).clamp(1.0, _maxScale);
      _offset = _clampOffset(
          _startOffset + (d.focalPoint - _startFocal), s, img);
    });
  }

  /// 点确定：按当前可见区域从原图 1:1 裁出正方形 PNG，返回路径。
  Future<void> _confirm(double s) async {
    final img = _image;
    if (img == null || _busy) return;
    setState(() => _busy = true);
    try {
      final a = _baseScale(s, img) * _scale;
      final r = _drawRect(s, img);
      // 预览框 [0,s] 在原图像素坐标里对应的区域。
      final double crop = s / a;
      double x = (0 - r.left) / a;
      double y = (0 - r.top) / a;
      x = x.clamp(0.0, (img.width - crop).clamp(0.0, img.width.toDouble()));
      y = y.clamp(0.0, (img.height - crop).clamp(0.0, img.height.toDouble()));
      final int outW = crop.round().clamp(1, img.width);
      final int outH = crop.round().clamp(1, img.height);

      final rec = ui.PictureRecorder();
      final cv = Canvas(rec);
      cv.drawImageRect(
        img,
        Rect.fromLTWH(x, y, outW.toDouble(), outH.toDouble()),
        Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
        Paint(),
      );
      final ui.Image out = await rec.endRecording().toImage(outW, outH);
      final ByteData? bd =
          await out.toByteData(format: ui.ImageByteFormat.png);
      if (bd == null) throw StateError('PNG 编码失败');
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/yetv_avatar_crop.png');
      if (await f.exists()) await f.delete();
      await f.writeAsBytes(
          bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes),
          flush: true);
      if (!mounted) return;
      Navigator.of(context).pop(f.path);
    } catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = '裁剪失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final img = _image;
    final double s =
        (MediaQuery.sizeOf(context).width - 56).clamp(200.0, 320.0);
    return Scaffold(
      backgroundColor: const Color(0xFF0B0B12),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(children: [
                GestureDetector(
                  onTap: () => Navigator.of(context).pop(),
                  behavior: HitTestBehavior.opaque,
                  child: const Padding(
                    padding: EdgeInsets.all(8),
                    child: Icon(Icons.close, color: Colors.white, size: 24),
                  ),
                ),
                const SizedBox(width: 6),
                const Text('编辑头像',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold)),
              ]),
            ),
            const Spacer(),
            if (img == null)
              Padding(
                padding: const EdgeInsets.all(28),
                child: Text(_error.isEmpty ? '正在载入图片…' : _error,
                    style: const TextStyle(color: Colors.white70, fontSize: 13)),
              )
            else ...[
              // 圆形预览框：滑动调整位置、双指缩放
              ClipOval(
                child: SizedBox(
                  width: s,
                  height: s,
                  child: GestureDetector(
                    onScaleStart: (d) => _onScaleStart(d, s, img),
                    onScaleUpdate: (d) => _onScaleUpdate(d, s, img),
                    child: CustomPaint(
                      painter: _AvatarPainter(
                        image: img,
                        scale: _baseScale(s, img) * _scale,
                        offset: _offset,
                        size: s,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text('滑动图片调整显示位置 · 双指缩放',
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.65), fontSize: 12)),
            ],
            const Spacer(),
            if (_error.isNotEmpty && img != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_error,
                    style: const TextStyle(
                        color: Color(0xFFFFC46B), fontSize: 11)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 22),
              child: Row(children: [
                Expanded(
                  child: GestureDetector(
                    onTap: () => Navigator.of(context).pop(),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.white38),
                        color: Colors.white.withOpacity(0.06),
                      ),
                      child: const Center(
                        child: Text('取消',
                            style:
                                TextStyle(color: Colors.white, fontSize: 14)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: GestureDetector(
                    onTap: img == null || _busy ? null : () => _confirm(s),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        color: widget.brand.withOpacity(
                            img == null || _busy ? 0.4 : 1.0),
                      ),
                      child: Center(
                        child: Text(_busy ? '处理中…' : '确定',
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ),
                ),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

class _AvatarPainter extends CustomPainter {
  final ui.Image image;
  final double scale;
  final Offset offset;
  final double size;

  const _AvatarPainter({
    required this.image,
    required this.scale,
    required this.offset,
    required this.size,
  });

  @override
  void paint(Canvas canvas, Size s) {
    canvas.clipRect(Offset.zero & s);
    final Rect dst = Rect.fromCenter(
      center: Offset(size / 2, size / 2) + offset,
      width: image.width * scale,
      height: image.height * scale,
    );
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      dst,
      Paint()..filterQuality = FilterQuality.high,
    );
  }

  @override
  bool shouldRepaint(covariant _AvatarPainter old) =>
      old.image != image || old.scale != scale || old.offset != offset;
}
