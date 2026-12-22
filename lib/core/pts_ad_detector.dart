import 'ts_pts.dart';

/// 一个分片的「清单期望时间线 vs 实际 PTS」样本。
class PtsSample {
  /// 与 `segFiles` / `_transcriptFiles` 完全相同的 spec 口径
  /// （BYTERANGE 片为 `URL|#EXT-X-BYTERANGE:...`），保证删的时候不串片。
  final String spec;
  final String file;
  final int durationMs;
  PtsSample({required this.spec, required this.file, required this.durationMs});
}

class PtsAdResult {
  /// 判定为广告的 spec 集合（用于从清单里剔除）。
  final Set<String> adSpecs;
  final int removed;
  /// 诊断文案，下载页/日志可见
  final String reason;
  /// 是否是可信的终局结论：
  ///  - true（剥离成功 / 明确无广告段）→ 固化到 pts_ads.json 与冻结清单；
  ///  - false（可用率不足 / 超安全帽 / 候选不成立等放弃类）→ **不固化**，
  ///    「重新转译」或下次续传时会重判，分片仍在本地不需要重下。
  /// 【第五十六轮】空结论不再永久缓存，是「有时灵有时不灵」的关键修复。
  final bool conclusive;
  const PtsAdResult(this.adSpecs, this.removed, this.reason,
      {this.conclusive = true});
  bool get isEmpty => adSpecs.isEmpty;
}

/// 【第五十五轮 A 方案 / 第五十六轮增强】内容级广告检测：用分片真实
/// PTS **与编码参数指纹** 一起还原网页端播放器「按 #EXTINF 累加连续
/// 时间线、丢弃冲突分片」的机制。
///
/// 模型：令 `E[i]` = 清单里前 i 片 `#EXTINF` 的累加毫秒，
/// `r[i] = pts[i] - 90 * E[i]`（把 PTS 转成毫秒刻度后减期望）。
///  - 同一条连续时间轴上的分片，`r` 是常数平台；
///  - 广告段自带独立 PTS 轴或另一套 SPS/PID，插入/退出处各产生
///    一次变化点，因此广告段 = **短且与相邻平台不同的平台**；
///  - 正片被广告切开的前后两块仍是长平台，不会被判成广告。
///
/// 变化点是**复合信号**：r 跳变超自适应阈值，或编码指纹变化。
/// 只靠 PTS 时，源站若把广告 PTS 重写成连续就会漏判（时灵时不灵）。
///
/// 安全帽：删除片数 <= 30%、删除时长 <= 30%；超帽时按置信度**择优
/// 截断**而不是整体放弃，既不误删正片也不会整集不去广告。
class PtsAdDetector {
  /// 变化点阈值下限：300ms（换算成 90kHz ticks）。
  static const int _minJumpTicks = 300 * 90;

  /// PTS 与期望的常态偏差容忍（编码/容器抖动，通常 < 100ms）。
  static const int _noiseTicks = 250 * 90;

  static Future<PtsAdResult> detect(List<PtsSample> samples) async {
    if (samples.length < 8) {
      return const PtsAdResult(<String>{}, 0, '分片过少，跳过 PTS 检测',
          conclusive: false);
    }
    final List<TsSegmentInfo> info = <TsSegmentInfo>[];
    for (final PtsSample s in samples) {
      info.add(await TsPts.readInfo(s.file));
    }
    final List<int?> pts = info.map((TsSegmentInfo e) => e.pts).toList();
    final List<String> keys =
        info.map((TsSegmentInfo e) => e.codecKey).toList();
    final int valid = pts.where((int? e) => e != null).length;
    final int validKey = keys.where((String e) => e.isNotEmpty).length;
    // PTS 或编码指纹任一足够可用即可继续，不再因单一信号缺失整集放弃。
    if (valid * 100 < samples.length * 60 &&
        validKey * 100 < samples.length * 60) {
      return const PtsAdResult(<String>{}, 0,
          'PTS / 编码指纹可用率不足，跳过内容级检测',
          conclusive: false);
    }

    // 期望累计毫秒 -> ticks（90kHz）
    final List<int> expect = <int>[];
    int acc = 0;
    for (final PtsSample s in samples) {
      expect.add(acc * 90);
      acc += s.durationMs;
    }
    final int totalMs = acc;
    final List<int?> r = <int?>[];
    for (int i = 0; i < samples.length; i++) {
      final int? p = pts[i];
      r.add(p == null ? null : p - expect[i]);
    }

    // 自适应变化点阈值：至少要大于典型分片时长的 1.5 倍，
    // 否则长分片源（4~7s/片）的正常抖动会被切成一堆假平台。
    final List<int> ds = samples
        .map((PtsSample e) => e.durationMs)
        .where((int e) => e > 0)
        .toList()
      ..sort();
    final int medianDur =
        ds.isEmpty ? 4000 : ds[ds.length ~/ 2];
    final int jumpTicks = math_max(_minJumpTicks, (medianDur * 3 ~/ 2) * 90);

    // ---- 复合变化点切平台 ----
    // r 跳变超阈值，或编码指纹发生切换（且前后都有有效值）即切。
    // 缺失信号的分片归入当前平台，不制造假边界。
    final List<List<int>> plateaus = <List<int>>[<int>[]];
    for (int i = 0; i < r.length; i++) {
      if (plateaus.last.isNotEmpty) {
        final int j = plateaus.last.last;
        final int? a = r[j], b = r[i];
        final bool jump = a != null && b != null && (b - a).abs() > jumpTicks;
        final bool codec = keys[j].isNotEmpty &&
            keys[i].isNotEmpty &&
            keys[j] != keys[i];
        if (jump || codec) plateaus.add(<int>[]);
      }
      plateaus.last.add(i);
    }
    if (plateaus.length < 2) {
      return const PtsAdResult(<String>{}, 0,
          'PTS 与编码参数均连续，无广告段');
    }

    int _ms(Iterable<int> idx) =>
        idx.fold<int>(0, (int a, int i) => a + samples[i].durationMs);
    final List<int> plateauMs =
        plateaus.map((List<int> p) => _ms(p)).toList();
    final List<int> sorted = List<int>.from(plateauMs)..sort();
    final int median = sorted[sorted.length ~/ 2];

    int? _level(List<int> seg) {
      for (final int i in seg) {
        if (r[i] != null) return r[i];
      }
      return null;
    }
    String _key(List<int> seg) {
      for (final int i in seg) {
        if (keys[i].isNotEmpty) return keys[i];
      }
      return '';
    }

    /// 候选段：短平台 + 与相邻平台在「时间轴或编码指纹」上不同。
    /// 返回 (平台下标, 置信度)，置信度用于超安全帽时择优截断。
    final List<MapEntry<int, int>> candidates = <MapEntry<int, int>>[];
    for (int pi = 0; pi < plateaus.length; pi++) {
      final List<int> p = plateaus[pi];
      final int ms = plateauMs[pi];
      // 短平台：相对主流平台明显偏短，且绝对时长不超过 90s
      final bool short = ms <= 90000 && ms * 100 < median * 75;
      if (!short) continue;
      final int? lv = _level(p);
      final String k = _key(p);
      final int? before = pi > 0 ? _level(plateaus[pi - 1]) : null;
      final int? after =
          pi + 1 < plateaus.length ? _level(plateaus[pi + 1]) : null;
      final String kb = pi > 0 ? _key(plateaus[pi - 1]) : '';
      final String ka =
          pi + 1 < plateaus.length ? _key(plateaus[pi + 1]) : '';
      final bool ptsDifferent = lv != null &&
          (before == null || (lv - before).abs() > _noiseTicks) &&
          (after == null || (lv - after).abs() > _noiseTicks) &&
          (before != null || after != null);
      final bool codecDifferent = k.isNotEmpty &&
          (kb.isEmpty || kb != k) &&
          (ka.isEmpty || ka != k) &&
          (kb.isNotEmpty || ka.isNotEmpty);
      if (!ptsDifferent && !codecDifferent) continue;
      final int confidence = (ptsDifferent ? 2 : 0) +
          (codecDifferent ? 2 : 0) +
          (pi == 0 || pi == plateaus.length - 1 ? 1 : 0);
      candidates.add(MapEntry<int, int>(pi, confidence));
    }
    if (candidates.isEmpty) {
      return const PtsAdResult(<String>{}, 0,
          '未发现 PTS / 编码参数冲突广告段');
    }

    // ---- 安全帽：超帽按置信度择优截断，而不是整体放弃 ----
    candidates.sort((MapEntry<int, int> a, MapEntry<int, int> b) {
      final int c = b.value.compareTo(a.value);
      return c != 0 ? c : a.key.compareTo(b.key);
    });
    final Set<int> adIdx = <int>{};
    int removedMs = 0;
    for (final MapEntry<int, int> c in candidates) {
      final List<int> p = plateaus[c.key];
      final int ms = plateauMs[c.key];
      // BYTERANGE 片（spec 含 '|'）不参与删除：同 URL 多 range 会误伤正片。
      if (p.every((int i) => samples[i].spec.contains('|'))) continue;
      if ((adIdx.length + p.length) * 100 > samples.length * 30) continue;
      if (totalMs > 0 && (removedMs + ms) * 100 > totalMs * 30) continue;
      adIdx.addAll(p);
      removedMs += ms;
    }
    if (adIdx.isEmpty) {
      return const PtsAdResult(<String>{}, 0,
          'PTS 候选超安全帽，已按上限截断为空',
          conclusive: false);
    }
    final Set<String> specs = <String>{};
    for (final int i in adIdx) {
      final String s = samples[i].spec;
      if (!s.contains('|')) specs.add(s);
    }
    if (specs.isEmpty) {
      return const PtsAdResult(<String>{}, 0,
          '候选均为 BYTERANGE 片，已放弃',
          conclusive: false);
    }
    return PtsAdResult(specs, specs.length,
        'PTS / 编码参数冲突：剥离 ${specs.length} 片 / '
            '${(removedMs / 1000).round()}s');
  }

  static int math_max(int a, int b) => a > b ? a : b;
}
