import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 整合下载产出的一个条目：本地文件路径 → zip 内文件名。
class ZipEntry {
  final String path;
  final String name;
  const ZipEntry({required this.path, required this.name});
}

/// 零依赖 ZIP（store 模式）写入器。
///
/// MP4 本身已是压缩格式，再 deflate 只会白耗 CPU 且不缩小体积，因此用
/// store（compression=0）：直接按字节写数据，进度 = 已写入字节 / 总字节，
/// 是真实百分比，不是「先转圈再突然 100%」。
///
/// 不引入 archive 等三方包：pub get 少一个依赖解析点，也不增加包体。
/// UTF-8 文件名（通用标志位 bit 11），中文剧集名在任意解压工具里不乱码。
class ZipWriter {
  ZipWriter._();

  static const int _sigLocal = 0x04034b50;
  static const int _sigCentral = 0x02014b50;
  static const int _sigEnd = 0x06054b50;

  static final List<int> _crcTable = List<int>.generate(256, (int i) {
    int c = i;
    for (int k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1);
    }
    return c & 0xFFFFFFFF;
  });

  static int _crcUpdate(int crc, List<int> bytes) {
    for (final int b in bytes) {
      crc = (_crcTable[(crc ^ b) & 0xFF] ^ (crc >> 8)) & 0xFFFFFFFF;
    }
    return crc;
  }

  /// 文件名清洗（Windows / Android 都不允许的字符），保留 .zip 后缀。
  static String safeName(String s) {
    final cleaned = s.replaceAll(RegExp(r'[/\\:*?"<>|\r\n]+'), '_');
    final r = cleaned.runes.toList();
    return r.length <= 90 ? cleaned : String.fromCharCodes(r.take(90));
  }

  /// [onProgress] 0~99，完成后由调用方置 100。
  static Future<String> writeStore({
    required String outPath,
    required List<ZipEntry> entries,
    required void Function(int percent) onProgress,
  }) async {
    final out = File(outPath);
    await out.parent.create(recursive: true);
    if (await out.exists()) await out.delete();

    // 预备：过滤不存在的文件，统计总字节，逐个算 CRC32。
    final meta = <_EntryMeta>[];
    int totalBytes = 0;
    for (final e in entries) {
      final f = File(e.path);
      if (!await f.exists()) continue;
      final len = await f.length();
      int crc = 0xFFFFFFFF;
      await for (final chunk in f.openRead()) {
        crc = _crcUpdate(crc, chunk);
      }
      crc = (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
      meta.add(_EntryMeta(
        file: f,
        nameBytes: utf8.encode(e.name),
        crc: crc,
        size: len,
      ));
      totalBytes += len;
    }
    if (meta.isEmpty) throw StateError('整合下载：没有可打包的视频文件');

    int written = 0;
    int offset = 0;
    final raf = await out.open(mode: FileMode.write);
    final central = BytesBuilder();
    try {
      for (final m in meta) {
        final int localOffset = offset;
        // ---------- Local file header ----------
        final lh = Uint8List(30 + m.nameBytes.length);
        final lb = ByteData.sublistView(lh);
        lb.setUint32(0, _sigLocal, Endian.little);
        lb.setUint16(4, 20, Endian.little); // version needed
        lb.setUint16(6, 0x0800, Endian.little); // UTF-8 文件名
        lb.setUint16(8, 0, Endian.little); // store
        lb.setUint16(10, 0, Endian.little); // time
        lb.setUint16(12, 0, Endian.little); // date
        lb.setUint32(14, m.crc, Endian.little);
        lb.setUint32(18, m.size, Endian.little);
        lb.setUint32(22, m.size, Endian.little);
        lb.setUint16(26, m.nameBytes.length, Endian.little);
        lb.setUint16(28, 0, Endian.little);
        lh.setRange(30, 30 + m.nameBytes.length, m.nameBytes);
        await raf.writeFrom(lh);
        offset += lh.length;

        // ---------- 数据（按块写，逐块回报真实进度） ----------
        await for (final chunk in m.file.openRead()) {
          await raf.writeFrom(chunk);
          written += chunk.length;
          offset += chunk.length;
          if (totalBytes > 0) {
            onProgress((written * 100 ~/ totalBytes).clamp(0, 99));
          }
        }

        // ---------- Central directory header ----------
        final ch = Uint8List(46 + m.nameBytes.length);
        final cb = ByteData.sublistView(ch);
        cb.setUint32(0, _sigCentral, Endian.little);
        cb.setUint16(4, 20, Endian.little); // version made by
        cb.setUint16(6, 20, Endian.little); // version needed
        cb.setUint16(8, 0x0800, Endian.little);
        cb.setUint16(10, 0, Endian.little);
        cb.setUint16(12, 0, Endian.little);
        cb.setUint16(14, 0, Endian.little);
        cb.setUint32(16, m.crc, Endian.little);
        cb.setUint32(20, m.size, Endian.little);
        cb.setUint32(24, m.size, Endian.little);
        cb.setUint16(28, m.nameBytes.length, Endian.little);
        cb.setUint16(30, 0, Endian.little); // extra
        cb.setUint16(32, 0, Endian.little); // comment
        cb.setUint16(34, 0, Endian.little); // disk start
        cb.setUint16(36, 0, Endian.little); // internal attrs
        cb.setUint32(38, 0, Endian.little); // external attrs
        cb.setUint32(42, localOffset, Endian.little);
        ch.setRange(46, 46 + m.nameBytes.length, m.nameBytes);
        central.add(ch);
      }

      final cdBytes = central.takeBytes();
      final int cdOffset = offset;
      await raf.writeFrom(cdBytes);
      offset += cdBytes.length;

      final end = Uint8List(22);
      final eb = ByteData.sublistView(end);
      eb.setUint32(0, _sigEnd, Endian.little);
      eb.setUint16(4, 0, Endian.little);
      eb.setUint16(6, 0, Endian.little);
      eb.setUint16(8, meta.length, Endian.little);
      eb.setUint16(10, meta.length, Endian.little);
      eb.setUint32(12, cdBytes.length, Endian.little);
      eb.setUint32(16, cdOffset, Endian.little);
      eb.setUint16(20, 0, Endian.little);
      await raf.writeFrom(end);
    } finally {
      await raf.close();
    }
    onProgress(99);
    return outPath;
  }
}

class _EntryMeta {
  final File file;
  final List<int> nameBytes;
  final int crc;
  final int size;
  const _EntryMeta({
    required this.file,
    required this.nameBytes,
    required this.crc,
    required this.size,
  });
}
