// GPS 自動學習補償（2026-12-16，依使用者「可以加入gps自動學習補償嗎?」選 2：三項都做）
//
// 跨行程保存在手機（SharedPreferences 'osm_learn_v1'，JSON），每次開始動態E2E-OSM 時讀回來：
//   1. 高度偏差（ElevBiasCells）：手機 GPS 高度 − DTM 地面高，依 0.1° 格子（約 11 × 10 km）保存。
//      台灣大地起伏（橢球高 − 正高）在 +18～+25 m 之間緩慢變化，加上接收機偏差 → 同一區域每趟都差不多。
//      這趟剛開始、平面路段的樣本還不夠（< 10 筆）時，用這個格子（沒有就用相鄰 8 格平均）的值當偏差，
//      但門檻放寬為「偏差過期」那組（高架 > 8 m、平面 < 2 m），等這趟自己的樣本夠了就改用這趟的。
//      寫入：這趟的偏差可用（夠多、不散、沒過期）時每 60 秒寫一次目前所在格子，和舊值加權平均（新值權重 1/(n+1)，至少 0.2）。
//      超過 [elevMaxAgeDays] 天沒更新的格子不用。
//   2. 車速比例（EKF 的 s，實際車速 ≈ s × vEgo）：輪胎尺寸 / 胎壓 / 車速表誤差，同一台車很穩定。
//      EKF 收斂（標準差 < 0.01）時保存；下一趟 EKF 從這個值開始（初始標準差 0.015，原本 1.0 / 0.03），一樣繼續估。
//      只接受 0.90～1.10；超過 [scaleMaxAgeDays] 天沒更新就從 1.0 開始。換車會在幾分鐘內重新學到。
//   3. GPS 延遲（EKF 額外延遲 extraLagSec）：estimateGpsLag（comma vEgo 與 GPS 車速曲線比對）每 30 秒估一次，
//      額外延遲 = 估到的延遲 − 定位時間戳已經補的延遲（中位數），夾在 0～[lagMaxS]（1 秒）。
//      安全條件：連續 [lagNeed]（3）次「可信」估計（相關 ≥ [lagMinCorr] 0.9、至少 15 筆、車速有變化），
//      而且三次最大最小差 ≤ [lagMaxSpread]（0.3 秒）才套用（取三次中位數）；中間只要有一次不可信就重新數。
//      估不出來（車速沒變化）不算中斷。和目前套用的值差 < 0.05 秒不改。套用的值保存，下一趟一開始就用。
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:opview/services/osm/vehicle_ekf.dart' show GpsLagEstimate;

const learnPrefsKey = 'osm_learn_v1';

int learnDay(DateTime t) => t.millisecondsSinceEpoch ~/ 86400000;

/// 高度偏差格子（0.1°）
class ElevBiasCells {
  static const elevMaxAgeDays = 180;
  /// 寫入的權重下限、筆數上限
  static const minWeight = 0.2;
  static const maxN = 20;
  /// 相鄰格子和自己差太多（> 這個值）就不平均（大地起伏不會在 10 km 內差這麼多，多半是哪一格學錯）
  static const neighborMaxSpread = 4.0;

  /// key → (偏差 m, 寫入次數, 日期)
  final Map<String, (double, int, int)> cells = {};

  static (int, int) cellOf(double lat, double lon) => ((lat * 10).floor(), (lon * 10).floor());
  static String keyOf(int a, int b) => '${a}_$b';

  /// 這個位置的學習偏差；自己這格沒有就用相鄰 8 格的平均（差距太大不用）
  double? get(double lat, double lon, int today) {
    final (a, b) = cellOf(lat, lon);
    final own = _fresh(keyOf(a, b), today);
    if (own != null) return own;
    final ns = <double>[];
    for (var i = -1; i <= 1; i++) {
      for (var j = -1; j <= 1; j++) {
        if (i == 0 && j == 0) continue;
        final v = _fresh(keyOf(a + i, b + j), today);
        if (v != null) ns.add(v);
      }
    }
    if (ns.isEmpty) return null;
    if (ns.reduce(math.max) - ns.reduce(math.min) > neighborMaxSpread) return null;
    return ns.reduce((x, y) => x + y) / ns.length;
  }

  double? _fresh(String k, int today) {
    final c = cells[k];
    if (c == null || today - c.$3 > elevMaxAgeDays) return null;
    return c.$1;
  }

  /// 寫入一個偏差值；回傳寫入後的值
  double put(double lat, double lon, double bias, int today) {
    final (a, b) = cellOf(lat, lon);
    final k = keyOf(a, b);
    final old = cells[k];
    if (old == null || today - old.$3 > elevMaxAgeDays) {
      cells[k] = (bias, 1, today);
      return bias;
    }
    final w = math.max(1 / (old.$2 + 1), minWeight);
    final v = old.$1 + (bias - old.$1) * w;
    cells[k] = (v, math.min(old.$2 + 1, maxN), today);
    return v;
  }
}

/// GPS 延遲學習：連續 3 次可信估計才套用
class LagLearner {
  static const lagMaxS = 1.0;
  static const lagNeed = 3;
  static const lagMinCorr = 0.9;
  static const lagMinN = 15;
  static const lagMaxSpread = 0.3;
  static const minChange = 0.05;

  /// 目前套用的額外延遲（秒）
  double applied = 0;
  final chain = <double>[];
  /// 最近一次估計的結果（log 用）：trusted / untrusted / none / applied / spread
  String lastWhy = '';
  double? lastExtra;

  /// 一次估計（[est] null = 車速沒變化估不出來，不算中斷）；[ageMedS] = 這段時間定位時間戳延遲的中位數。
  /// 套用值改變時回傳新的值，否則 null
  double? onEstimate(GpsLagEstimate? est, double ageMedS) {
    lastExtra = null;
    if (est == null) {
      lastWhy = 'none';
      return null;
    }
    final age = ageMedS.isFinite ? ageMedS : 0.0;
    if (est.corr < lagMinCorr || est.n < lagMinN || !est.lagSec.isFinite) {
      chain.clear();
      lastWhy = 'untrusted';
      return null;
    }
    final extra = (est.lagSec - age).clamp(0.0, lagMaxS).toDouble();
    lastExtra = extra;
    chain.add(extra);
    while (chain.length > lagNeed) {
      chain.removeAt(0);
    }
    if (chain.length < lagNeed) {
      lastWhy = 'trusted';
      return null;
    }
    final s = List.of(chain)..sort();
    if (s.last - s.first > lagMaxSpread) {
      lastWhy = 'spread';
      return null;
    }
    final v = s[s.length ~/ 2];
    if ((v - applied).abs() < minChange) {
      lastWhy = 'same';
      return null;
    }
    applied = v;
    lastWhy = 'applied';
    return v;
  }
}

/// 全部學習資料（讀寫 SharedPreferences）
class OsmLearned {
  static const scaleMaxAgeDays = 60;
  static const lagMaxAgeDays = 60;
  static const scaleMin = 0.90, scaleMax = 1.10;
  /// EKF 車速比例收斂才保存
  static const scaleSaveMaxStd = 0.01;

  final elev = ElevBiasCells();
  /// (值, 日期)
  (double, int)? scale;
  (double, int)? lag;
  bool dirty = false;

  double? scaleFor(int today) {
    final s = scale;
    if (s == null || today - s.$2 > scaleMaxAgeDays) return null;
    return s.$1.clamp(scaleMin, scaleMax).toDouble();
  }

  double? lagFor(int today) {
    final l = lag;
    if (l == null || today - l.$2 > lagMaxAgeDays) return null;
    return l.$1.clamp(0.0, LagLearner.lagMaxS).toDouble();
  }

  /// 保存車速比例（只收 [scaleMin]～[scaleMax]、標準差夠小）；有保存回傳 true
  bool putScale(double s, double std, int today) {
    if (!s.isFinite || !std.isFinite || std >= scaleSaveMaxStd || s < scaleMin || s > scaleMax) return false;
    scale = (s, today);
    dirty = true;
    return true;
  }

  void putLag(double v, int today) {
    lag = (v.clamp(0.0, LagLearner.lagMaxS).toDouble(), today);
    dirty = true;
  }

  double putElev(double lat, double lon, double bias, int today) {
    dirty = true;
    return elev.put(lat, lon, bias, today);
  }

  Map<String, Object?> toJson() => {
        'v': 1,
        'elev': {for (final e in elev.cells.entries) e.key: [_r2(e.value.$1), e.value.$2, e.value.$3]},
        if (scale != null) 'scale': [_r4(scale!.$1), scale!.$2],
        if (lag != null) 'lag': [_r2(lag!.$1), lag!.$2],
      };

  static OsmLearned fromJson(Object? j) {
    final o = OsmLearned();
    if (j is! Map) return o;
    final e = j['elev'];
    if (e is Map) {
      for (final kv in e.entries) {
        final v = kv.value;
        if (kv.key is String && v is List && v.length >= 3 && v[0] is num && v[1] is num && v[2] is num) {
          final b = (v[0] as num).toDouble();
          if (b.isFinite && b.abs() < 200) o.elev.cells[kv.key as String] = (b, (v[1] as num).toInt(), (v[2] as num).toInt());
        }
      }
    }
    (double, int)? pair(Object? x) =>
        x is List && x.length >= 2 && x[0] is num && x[1] is num ? ((x[0] as num).toDouble(), (x[1] as num).toInt()) : null;
    o.scale = pair(j['scale']);
    o.lag = pair(j['lag']);
    return o;
  }

  static double _r2(double x) => (x * 100).roundToDouble() / 100;
  static double _r4(double x) => (x * 10000).roundToDouble() / 10000;

  static Future<OsmLearned> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString(learnPrefsKey);
      if (s == null) return OsmLearned();
      return fromJson(jsonDecode(s));
    } catch (e) {
      debugPrint('[opview] 學習補償讀取失敗：$e');
      return OsmLearned();
    }
  }

  Future<void> save() async {
    if (!dirty) return;
    dirty = false;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(learnPrefsKey, jsonEncode(toJson()));
    } catch (e) {
      debugPrint('[opview] 學習補償保存失敗：$e');
    }
  }
}
