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
//
// 2026-12-18（依使用者「依照你建議的去修改程式並推ci」，見 opview慣導記錄分析_20261218.md 第 3.4、5.3 節）：
//   3. GPS 延遲再加三個安全條件。12/17 晚、12/18 早的記錄：上匝道加速 / 長下坡時車速接近一條斜線，互相關平移任何 τ 都約 1.0，
//      估到 1.0～2.0 秒（夾到 1.0）也照樣套用，結果 along 殘差中位數從約 1.1 m 變成 1.95 m（12/17 晚 4.2 m），反而補過頭；
//      08:45:43 一次從 1.03 秒跳到 0.35 秒，26 m/s 下位置跳 18 m，觸發閘門與重設。
//      a. 估到搜尋上限（lagSec ≥ maxLag − step）→ 不可信（why = edge），中斷連續計數。
//      b. 額外延遲（扣掉時間戳延遲、夾之前）≥ [LagLearner.lagRejectS]（0.8 秒）→ 不可信（why = too_big），中斷連續計數；
//         保存的值 ≥ 0.8 秒也不再讀回（舊版夾到 1.0 秒存下來的值）。
//      c. 每次套用最多改 [LagLearner.maxStepS]（0.1 秒），還沒到目標就下一次再走一步（why = slew）。
//      峰值尖不尖（GpsLagEstimate.sharp）只記錄（log 的 lag_sharp），2 Hz 記錄回放分不出門檻，先不拿來判斷。
//   4. comma 俯仰偏差（PitchBiasLearner）：慣導 15 秒高度變化（InsService.heightD15）在平面路上平均多出 +3.4～3.6 m，
//      換算俯仰偏差約 +1.05°（10 分鐘分段 0.74°～1.42°），高速時原始 |d15| > 3.5 m 佔 94～100%，④ 一觸發多半投錯成高架。
//      在可信的平面路（level 0、不是橋 / 隧道、沒有上下重疊、車速 > 8 m/s、姿態可用、15 秒窗內地面高都有）上
//      每筆定位算一個樣本：atan((d15 − 地面高 15 秒變化) / 15 秒行駛距離)（度，|樣本| > [PitchBiasLearner.maxAbsDeg] 不收），
//      這趟樣本 ≥ [PitchBiasLearner.minN] 筆用中位數，不夠時用保存的值（60 天有效）。修正後的 d15 = d15 − 距離 × tan(偏差) − 地面高變化，
//      回放兩份記錄誤觸發從 94～100% 降到 0.7～2.1%，匝道（彰化系統、埔鹽系統、埔鹽交流道下坡）都還抓得到。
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
  /// 額外延遲（夾之前）≥ 這個值就不可信（2026-12-18；斜坡平移不確定時常估到 1～2 秒）
  static const lagRejectS = 0.8;
  /// 每次套用最多改這麼多（秒；2026-12-18，避免一次跳 0.7 秒讓位置跳十幾公尺）
  static const maxStepS = 0.1;
  static const lagNeed = 3;
  static const lagMinCorr = 0.9;
  static const lagMinN = 15;
  static const lagMaxSpread = 0.3;
  static const minChange = 0.05;

  /// 目前套用的額外延遲（秒）
  double applied = 0;
  final chain = <double>[];
  /// 最近一次估計的結果（log 用）：trusted / untrusted / edge / too_big / none / applied / slew / spread / same
  String lastWhy = '';
  double? lastExtra;
  /// 最近一次估計的峰值尖不尖（log 用；GpsLagEstimate.sharp）
  double? lastSharp;

  /// 一次估計（[est] null = 車速沒變化估不出來，不算中斷）；[ageMedS] = 這段時間定位時間戳延遲的中位數。
  /// 套用值改變時回傳新的值，否則 null
  double? onEstimate(GpsLagEstimate? est, double ageMedS) {
    lastExtra = null;
    lastSharp = null;
    if (est == null) {
      lastWhy = 'none';
      return null;
    }
    lastSharp = est.sharp;
    final age = ageMedS.isFinite ? ageMedS : 0.0;
    if (est.corr < lagMinCorr || est.n < lagMinN || !est.lagSec.isFinite) {
      chain.clear();
      lastWhy = 'untrusted';
      return null;
    }
    final raw = est.lagSec - age;
    lastExtra = raw;
    // 2026-12-18：估到搜尋上限 / 額外延遲太大 → 不可信（中斷連續計數）
    if (est.atEdge) {
      chain.clear();
      lastWhy = 'edge';
      return null;
    }
    if (raw >= lagRejectS) {
      chain.clear();
      lastWhy = 'too_big';
      return null;
    }
    final extra = raw.clamp(0.0, lagMaxS).toDouble();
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
    final target = s[s.length ~/ 2];
    if ((target - applied).abs() < minChange) {
      lastWhy = 'same';
      return null;
    }
    // 2026-12-18：限幅，每次最多改 [maxStepS]
    final step = (target - applied).clamp(-maxStepS, maxStepS).toDouble();
    final v = ((applied + step) * 1000).roundToDouble() / 1000;
    lastWhy = (target - v).abs() < 1e-9 ? 'applied' : 'slew';
    applied = v;
    return v;
  }
}

/// comma 俯仰偏差學習（2026-12-18，見檔頭 4.）：慣導 15 秒高度變化在平面路上的多出量換算成偏差角（度，正 = 慣導以為在爬坡）
class PitchBiasLearner {
  /// 單一樣本超過這個值不收（度；真的坡道或 DTM 錯）
  static const maxAbsDeg = 4.0;
  /// 這趟樣本至少這麼多筆才用這趟的中位數（每筆定位一筆，約 1 Hz；15 秒窗重疊，約 4 段獨立的平面路）
  static const minN = 60;
  /// 最多留這麼多筆（約 10 分鐘，偏差會隨時間慢慢變）
  static const maxN = 600;
  /// 15 秒行駛距離至少這麼長（m）才收
  static const minDistM = 120.0;

  final samples = <double>[];
  /// 保存的值（上一趟學的；這趟樣本不夠時用）
  double? saved;
  /// 最近一次樣本 / 沒收的原因（log 用）
  double? lastSample;
  String lastWhy = '';

  void reset() {
    samples.clear();
    lastSample = null;
    lastWhy = '';
  }

  /// 這趟樣本夠了沒
  bool get tripReady => samples.length >= minN;

  /// 目前用的偏差（度）：這趟樣本夠用中位數，不夠用保存的值，都沒有 = null
  double? get bias => tripReady ? _median(samples) : saved;

  /// 偏差來源（log 用）：trip / saved / null
  String? get src => tripReady ? 'trip' : saved != null ? 'saved' : null;

  /// 加一個樣本：[d15] 慣導 15 秒高度變化（m），[dGnd] 同一段時間的地面高變化（m），[distM] 這段時間行駛距離（m）。有收回傳 true
  bool add(double d15, double dGnd, double distM) {
    lastSample = null;
    if (!d15.isFinite || !dGnd.isFinite || !distM.isFinite) {
      lastWhy = 'nan';
      return false;
    }
    if (distM < minDistM) {
      lastWhy = 'short';
      return false;
    }
    final deg = math.atan((d15 - dGnd) / distM) * 180 / math.pi;
    lastSample = deg;
    if (deg.abs() > maxAbsDeg) {
      lastWhy = 'big';
      return false;
    }
    samples.add(deg);
    while (samples.length > maxN) {
      samples.removeAt(0);
    }
    lastWhy = 'ok';
    return true;
  }

  /// 修正後的 15 秒高度變化（m）：d15 − 距離 × tan(偏差) − 地面高變化（[dGnd] null = 地面高不知道，只扣偏差）。偏差還沒有 = null
  double? correct(double d15, double distM, double? dGnd) {
    final b = bias;
    if (b == null || !d15.isFinite || !distM.isFinite) return null;
    return d15 - distM * math.tan(b * math.pi / 180) - (dGnd ?? 0.0);
  }

  static double _median(List<double> x) {
    final s = List.of(x)..sort();
    final n = s.length;
    return n.isOdd ? s[n ~/ 2] : (s[n ~/ 2 - 1] + s[n ~/ 2]) / 2;
  }
}

/// 全部學習資料（讀寫 SharedPreferences）
class OsmLearned {
  static const scaleMaxAgeDays = 60;
  static const lagMaxAgeDays = 60;
  static const pitchMaxAgeDays = 60;
  static const scaleMin = 0.90, scaleMax = 1.10;
  /// EKF 車速比例收斂才保存
  static const scaleSaveMaxStd = 0.01;

  final elev = ElevBiasCells();
  /// (值, 日期)
  (double, int)? scale;
  (double, int)? lag;
  /// comma 俯仰偏差（度, 日期；2026-12-18）
  (double, int)? pitch;
  bool dirty = false;

  double? scaleFor(int today) {
    final s = scale;
    if (s == null || today - s.$2 > scaleMaxAgeDays) return null;
    return s.$1.clamp(scaleMin, scaleMax).toDouble();
  }

  double? lagFor(int today) {
    final l = lag;
    if (l == null || today - l.$2 > lagMaxAgeDays) return null;
    // 2026-12-18：≥ 0.8 秒的舊值多半是斜坡估錯夾到上限存下來的，不再讀回（從 0 重新學）
    if (!l.$1.isFinite || l.$1 >= LagLearner.lagRejectS) return null;
    return l.$1.clamp(0.0, LagLearner.lagMaxS).toDouble();
  }

  double? pitchFor(int today) {
    final p = pitch;
    if (p == null || today - p.$2 > pitchMaxAgeDays || !p.$1.isFinite || p.$1.abs() > PitchBiasLearner.maxAbsDeg) return null;
    return p.$1;
  }

  /// 保存俯仰偏差（這趟樣本夠了才存）
  bool putPitch(double deg, int today) {
    if (!deg.isFinite || deg.abs() > PitchBiasLearner.maxAbsDeg) return false;
    pitch = (deg, today);
    dirty = true;
    return true;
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
        if (pitch != null) 'pitch': [_r3(pitch!.$1), pitch!.$2],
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
    o.pitch = pair(j['pitch']);
    return o;
  }

  static double _r2(double x) => (x * 100).roundToDouble() / 100;
  static double _r3(double x) => (x * 1000).roundToDouble() / 1000;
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
