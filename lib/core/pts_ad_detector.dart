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
  const PtsAdResult(this.adSpecs, this.removed, this.reason);
  bool get isEmpty => adSpecs.isEmpty;
}

/// 【第五十五轮 A 方案】内容级广告检测：用分片真实 PTS 还原
/// 网页端播放器「按 #EXTINF 累加连续时间线、丢弃 PTS 冲突分片」的机制。
///
/// 模型：令 `E[i]` = 清单里前 i 片 `#EXTINF` 的累加毫秒，
/// `r[i] = pts[i] - 90 * E[i]`（把 PTS 转成毫秒刻度后减期望）。
///  - 同一条连续时间轴上的分片，`r` 是常数平台；
///  - 广告段自带独立 PTS 轴，插入/退出处各产生一次 `r` 跳变，
///    因此广告段 = **夹在两个变化点之间的短平台**；
///  - 正片被广告切开的前后两块仍是长平台，不会被判成广告。
///
/// 安全帽：删除片数 <= 30%、删除时长 <= 30%，且至少保留 70% 分片；
/// 任一不满足就整体放弃（宁可留广告，绝不删正片）。PTS 缺失的分片
/// 不参与断裂判定，也绝不单独判为广告。
class PtsAdDetector {
  /// 变化点阈值：r 相邻跳变超过 600ms 视为时间轴切换。
  static const int _jumpTicks = 600 * 90;

  /// PTS 与期望的常态偏差容忍（编码/容器抖动，通常 < 100ms）。
  static const int _noiseTicks = 250 * 90;

  static Future<PtsAdResult> detect(List<PtsSample> samples) async {
    if (samples.length < 8) {
      return const PtsAdResult(<String>{}, 0, '分片过少，跳过 PTS 检测');
    }
    final List<int?> pts = <int?>[];
    for (final PtsSample s in samples) {
      pts.add(await TsPts.firstPts(s.file));
    }
    final int valid = pts.where((int? e) => e != null).length;
    if (valid * 100 < samples.length * 60) {
      return const PtsAdResult(<String>{}, 0, 'PTS 可用率不足，跳过内容级检测');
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

    // ---- 变化点切平台 ----
    // 只在「相邻两片都有 PTS」且 r 跳变超阈值处切；缺失 PTS 的分片
    // 归入当前平台，不制造假边界。
    final List<List<int>> plateaus = <List<int>>[<int>[]];
    for (int i = 0; i < r.length; i++) {
      if (plateaus.last.isNotEmpty) {
        final int prevIdx = plateaus.last.last;
        final int? a = r[prevIdx], b = r[i];
        if (a != null && b != null && (b - a).abs() > _jumpTicks) {
          plateaus.add(<int>[]);
        }
      }
      plateaus.last.add(i);
    }
    if (plateaus.length < 2) {
      return const PtsAdResult(<String>{}, 0, 'PTS 时间线单一，无广告段');
    }

    int _ms(Iterable<int> idx) =>
        idx.fold<int>(0, (int a, int i) => a + samples[i].durationMs);
    final List<int> plateauMs =
        plateaus.map((List<int> p) => _ms(p)).toList();
    final List<int> sorted = List<int>.from(plateauMs)
      ..sort();
    final int median = sorted[sorted.length ~/ 2];

    int? _level(List<int> seg) {
      for (final int i in seg) {
        if (r[i] != null) return r[i];
      }
      return null;
    }
    final Set<int> adIdx = <int>{};
    for (int pi = 0; pi < plateaus.length; pi++) {
      final List<int> p = plateaus[pi];
      final int ms = plateauMs[pi];
      // 条件 1：短平台（相对主流平台明显偏短，且绝对时长 <= 60s）
      final bool short = ms <= 60000 && ms * 100 < median * 60;
      // 条件 2：独立时间轴 —— 与相邻平台（有几个比几个）的 r 都不同。
      // 片头/片尾贴片广告是极常见形态，不能只认「夹在中间」的段。
      final int? lv = _level(p);
      final int? before =
          pi > 0 ? _level(plateaus[pi - 1]) : null;
      final int? after =
          pi + 1 < plateaus.length ? _level(plateaus[pi + 1]) : null;
      bool isolated = lv != null &&
          (before == null || (lv - before).abs() > _noiseTicks) &&
          (after == null || (lv - after).abs() > _noiseTicks) &&
          (before != null || after != null);
      if (short && isolated) adIdx.addAll(p);
    }
    if (adIdx.isEmpty) {
      return const PtsAdResult(<String>{}, 0, '未发现 PTS 冲突广告段');
    }

    // ---- 安全帽 ----
    final int removedMs =
        adIdx.fold<int>(0, (int a, int i) => a + samples[i].durationMs);
    if (adIdx.length * 100 > samples.length * 30 ||
        (totalMs > 0 && removedMs * 100 > totalMs * 30) ||
        (samples.length - adIdx.length) * 100 < samples.length * 70) {
      return const PtsAdResult(<String>{}, 0, 'PTS 判定超安全帽，已整体放弃');
    }
    // BYTERANGE 片（spec 含 '|'）不参与删除：同 URL 多 range 会误伤正片。
    final Set<String> specs = <String>{};
    for (final int i in adIdx) {
      final String s = samples[i].spec;
      if (!s.contains('|')) specs.add(s);
    }
    if (specs.isEmpty) {
      return const PtsAdResult(<String>{}, 0, '候选均为 BYTERANGE 片，已放弃');
    }
    return PtsAdResult(specs, specs.length,
        'PTS 时间线冲突：剥离 ${specs.length} 片 / ${(removedMs / 1000).round()}s');
  }
}
