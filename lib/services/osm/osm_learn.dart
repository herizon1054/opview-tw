// GPS 自動學習補償：跨行程保存在手機（SharedPreferences 'osm_learn_v1'，JSON），每次開始時讀回來
//   移植自 opview-tw newmain（2026-12-28）；只留車速比例與 GPS 延遲（高度偏差、comma 俯仰偏差是高架選層用的，沒有帶過來）
//   1. 車速比例（EKF 的 s，實際車速 ≈ s × vEgo）：輪胎尺寸 / 胎壓 / 車速表誤差，同一台車很穩定。
//      EKF 收斂（標準差 < 0.01）時保存；下一趟 EKF 從這個值開始（初始標準差 0.015，原本 1.0 / 0.03），一樣繼續估。
//      只接受 0.90～1.10；超過 [OsmLearned.scaleMaxAgeDays] 天沒更新就從 1.0 開始。換車會在幾分鐘內重新學到。
//   2. GPS 延遲（EKF 額外延遲 extraLagSec）：estimateGpsLag（comma vEgo 與 GPS 車速曲線比對）每 30 秒估一次，
//      額外延遲 = 估到的延遲 − 定位時間戳已經補的延遲（中位數），夾在 0～[LagLearner.lagMaxS]（1 秒）。
//      連續 3 次可信（相關 ≥ 0.9、至少 15 筆、車速有變化、三次相差 ≤ 0.3 秒）才套用，取三次中位數；每次最多改 0.1 秒。
//      估到搜尋上限、或額外延遲 ≥ 0.8 秒 → 不可信（上匝道加速 / 長下坡時車速接近斜線，平移多少都像）。
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:opview/services/osm/vehicle_ekf.dart' show GpsLagEstimate;

const learnPrefsKey = 'osm_learn_v1';

int learnDay(DateTime t) => t.millisecondsSinceEpoch ~/ 86400000;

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

/// 全部學習資料（讀寫 SharedPreferences）
class OsmLearned {
  static const scaleMaxAgeDays = 60;
  static const lagMaxAgeDays = 60;
  static const scaleMin = 0.90, scaleMax = 1.10;
  /// EKF 車速比例收斂才保存
  static const scaleSaveMaxStd = 0.01;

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
    // 2026-12-18：≥ 0.8 秒的舊值多半是斜坡估錯夾到上限存下來的，不再讀回（從 0 重新學）
    if (!l.$1.isFinite || l.$1 >= LagLearner.lagRejectS) return null;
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

  Map<String, Object?> toJson() => {
        'v': 1,
        if (scale != null) 'scale': [_r4(scale!.$1), scale!.$2],
        if (lag != null) 'lag': [_r2(lag!.$1), lag!.$2],
      };

  static OsmLearned fromJson(Object? j) {
    final o = OsmLearned();
    if (j is! Map) return o;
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
