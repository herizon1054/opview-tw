// 彎道建議車速與急彎前切 E2E（2026-12-17，移植 Candy0707/osm_mapd internal/matcher/upcoming.go）
//
// 曲率（和 osm_mapd 相同）：
//   沿比對到的道路往前展開路徑（接路規則照 opview [OsmRoads.walkAhead]：同名 < 60°、其他 < 45°，最多接 12 條路；
//   osm_mapd 是 < 75° 加路名 / 道路等級加權，見下方刻意分歧），每 1 m 線性內插取點（算到 550 m），
//   每點用前後各 10 m（跨距 20 m）三點算有號 Menger 曲率 k = 2 × 外積 / (a·b·c)（正 = 左彎，夾在 ±0.2；
//   任一邊 < 0.5 m 當 0；osm_mapd resampledCurvature / geo.SignedMengerCurvature）。
//   目前曲率 = 第 10 m 那點；500 m 內 |k| 最大的點 → 建議過彎車速 √(2.0 / |k|)（|k| > 0.0025、半徑 < 400 m 才算；
//   上限 min(道路速限, 144 km/h)；osm_mapd computeCurvatureAndTurnSpeed，側向加速度預設 2.0 m/s²）。
//
// 急彎前切 E2E（opview 自己的判斷，osm_mapd 只把建議車速交給 sunnypilot 的速度控制、不切模式）：見 [CurveDecider]
import 'dart:math' as math;

import 'osm_roads.dart';

class OsmCurve {
  /// 重取樣間距、弦長（m）（osm_mapd curvResampleM / curvChordM）
  static const resampleM = 1.0;
  static const chordM = 10.0;
  /// 曲率算到多遠（m）、找最急彎到多遠（m）
  static const calcM = 550.0;
  static const profileM = 500.0;
  /// 顯著彎道門檻（|k|，半徑 400 m）
  static const sigK = 0.0025;
  /// 目標側向加速度（m/s²）、建議車速上限（m/s，144 km/h）
  static const latAccel = 2.0;
  static const capMps = 40.0;
  /// 最多接幾條路（osm_mapd traceUpcomingPath 12 段）
  static const maxHops = 12;
  /// 地球半徑（m，osm_mapd geo.EarthRadiusM）
  static const earthR = 6371008.8;

  /// 有號 Menger 曲率（1/m；正 = 左彎 / 逆時針；osm_mapd geo.SignedMengerCurvature，以 P2 為原點的局部平面座標）
  static double signedMenger(double lat1, double lon1, double lat2, double lon2, double lat3, double lon3) {
    final c2 = math.cos(lat2 * math.pi / 180);
    double x(double lon) => (lon - lon2) * math.pi / 180 * earthR * c2;
    double y(double lat) => (lat - lat2) * math.pi / 180 * earthR;
    final x1 = x(lon1), y1 = y(lat1), x3 = x(lon3), y3 = y(lat3);
    final a = math.sqrt(x1 * x1 + y1 * y1);
    final b = math.sqrt(x3 * x3 + y3 * y3);
    final c = math.sqrt((x3 - x1) * (x3 - x1) + (y3 - y1) * (y3 - y1));
    if (a < .5 || b < .5 || c < .5) return 0;
    final cross = (-x1) * y3 - (-y1) * x3;
    return (2 * cross / (a * b * c)).clamp(-.2, .2).toDouble();
  }

  /// 建議過彎車速（m/s；osm_mapd geo.CurveTargetSpeedMPS）
  static double turnSpeed(double absK, {double cap = capMps}) {
    if (absK < 1e-4) return cap;
    return math.min(math.sqrt(latAccel / absK), cap);
  }

  /// 從 [m] 沿路往前的路徑點（緯度, 經度, 距離 m）；第一點是 [m] 本身（距離 0）
  static List<(double, double, double)> samplePath(OsmRoads roads, RoadMatch m, {double maxM = calcM + 10}) {
    final (la0, lo0, _) = roads.positionOf(m);
    final out = <(double, double, double)>[(la0, lo0, 0)];
    roads.walkAhead(m, maxM, maxHops, (w, seg, dr, d0, len) {
      final end = dr > 0 ? seg + 1 : seg;
      final d = d0 + len;
      if (d > out.last.$3 + .2) out.add((roads.ptLat(end), roads.ptLon(end), d));
      return d >= maxM;
    });
    return out;
  }

  /// 每 [resampleM] 一點的曲率（osm_mapd resampledCurvature）；路徑不到 3 m → 空
  static List<double> resampled(List<(double, double, double)> s) {
    if (s.length < 2) return const [];
    final total = math.min(s.last.$3, calcM);
    final n = (total / resampleM).floor() + 1;
    if (n < 3) return const [];
    final lat = List<double>.filled(n, 0), lon = List<double>.filled(n, 0);
    var j = 0;
    for (var i = 0; i < n; i++) {
      final d = i * resampleM;
      while (j < s.length - 2 && s[j + 1].$3 < d) {
        j++;
      }
      final a = s[j], b = s[j + 1];
      final t = b.$3 > a.$3 ? ((d - a.$3) / (b.$3 - a.$3)).clamp(0.0, 1.0).toDouble() : 0.0;
      lat[i] = a.$1 + (b.$1 - a.$1) * t;
      lon[i] = a.$2 + (b.$2 - a.$2) * t;
    }
    final h = (chordM / resampleM).round();
    return [
      for (var i = 0; i < n; i++)
        i >= h && i < n - h ? signedMenger(lat[i - h], lon[i - h], lat[i], lon[i], lat[i + h], lon[i + h]) : 0.0,
    ];
  }

  /// 前方曲率與建議過彎車速；比對不到 / 路太短 → null
  static CurveInfo? analyze(OsmRoads roads, RoadMatch m) {
    final path = samplePath(roads, m);
    final k = resampled(path);
    if (k.isEmpty) return null;
    final h = (chordM / resampleM).round();
    final cur = k.length > h ? k[h] : 0.0;
    var maxAbs = 0.0, maxSigned = 0.0, maxD = 0.0;
    for (var i = 0; i < k.length; i++) {
      final d = i * resampleM;
      if (d <= profileM && k[i].abs() > maxAbs) {
        maxAbs = k[i].abs();
        maxSigned = k[i];
        maxD = d;
      }
    }
    final lim = roads.wayMaxspeed(m.way);
    double? tsl;
    if (maxAbs > sigK) {
      final cap = lim > 0 && lim / 3.6 < capMps ? lim / 3.6 : capMps;
      tsl = turnSpeed(maxAbs, cap: cap);
    }
    return CurveInfo(curK: cur, maxK: maxSigned, maxD: maxD, tslMps: tsl, pathM: path.last.$3, k: k, limitKph: lim);
  }
}

class CurveInfo {
  const CurveInfo({required this.curK, required this.maxK, required this.maxD, required this.tslMps,
      required this.pathM, required this.k, this.limitKph = 0});
  /// 目前曲率（第 10 m；1/m，正 = 左彎）
  final double curK;
  /// 500 m 內最急的曲率（有號）與距離（m）
  final double maxK, maxD;
  /// 建議過彎車速（m/s；|k| <= 0.0025 = null）
  final double? tslMps;
  /// 展開的路徑長（m）
  final double pathM;
  /// 每 1 m 的曲率（第 i 個 = 前方 i m）
  final List<double> k;
  /// 目前道路速限（km/h；0 = 不知道）
  final int limitKph;
}

/// 急彎點（[CurveDecider] 用）：在里程 [odo]（m）、曲率 [k]、建議車速 [vt]（m/s，不受速限限制）
class CurvePt {
  const CurvePt(this.odo, this.k, this.vt);
  final double odo, k, vt;
}

/// 急彎前切 E2E（2026-12-17，opview 自己的判斷）
///   急彎：前方 500 m 內半徑 <= [sharpR]（200 m，|k| >= 0.005），而且連續 [sustainM]（15 m）以上都這麼彎
///     （單一節點的小折角不算：±10 m 弦長下 3° 折角的尖峰就有 |k| ≈ 0.005，只有 1～2 m 寬）
///   進入：車速比該點建議車速 √(2.0 / |k|) 高 [marginKph]（5 km/h）以上，而且距離 <= 進入距離
///     進入距離 = 車速 × [latencyS] 2 s ＋ (v² − vt²) / (2 × [decelMps2] 0.8)，上限 [capM] 400 m（和測速照相同一套算法，沒有緩衝秒數）
///   維持：進入後維持到通過「符合條件的最遠那點」[passM]（10 m）；中途減速也不解除；彎道還沒過、車速還高 → 一路延長
///   解除：通過、設定關、上下重疊分不出哪一層（[block]）→ 交回 comma
///   防彈跳：進入 / 解除都要連續 [confirmS]（0.5 s）
/// 設定「彎道提前 E2E 距離」（2026-12-17 第二版）：off 關閉（預設）、short 短、mid 中（第一版的算法）、long 長
const curveDistOptions = ['off', 'short', 'mid', 'long'];
const curveDistDefault = 'off';

/// 各距離選項的提前距離參數：提前距離 = 車速 × [latencyS] ＋ 以 [decelMps2] 減到建議車速的距離，最多 [capM]
typedef CurveDistParams = ({double latencyS, double decelMps2, double capM});
const curveDistParams = <String, CurveDistParams>{
  'short': (latencyS: 1.0, decelMps2: 1.2, capM: 250.0),
  'mid': (latencyS: 2.0, decelMps2: .8, capM: 400.0),
  'long': (latencyS: 3.0, decelMps2: .6, capM: 500.0),
};

class CurveDecider {
  static const sharpR = 200.0;
  static const sharpK = 1 / sharpR;
  static const sustainM = 15.0;
  static const marginKph = 5.0;
  /// 「中」的參數（第一版的固定值）
  static const latencyS = 2.0;
  static const decelMps2 = .8;
  static const capM = 400.0;
  static const passM = 10.0;
  static const confirmS = .5;

  bool active = false;
  bool _pending = false;
  double _pendingT = 0;
  /// 維持到這個里程 ＋ [passM]
  double? holdOdo;
  /// log：over（要切）/ hold（維持中）/ far（還沒到進入距離）/ under（車速不夠快）/ none（前方沒有急彎）/ off / stacked 等
  String why = 'none';
  /// 這次判斷最急迫的點（log、送 comma 用）
  CurvePt? crit;

  /// 提前距離（m）：[v] 車速、[vt] 建議過彎車速（m/s）；[dist] 距離選項（short / mid / long，其他當 mid）
  static double enterM(double v, double vt, {String dist = 'mid'}) {
    final pr = curveDistParams[dist] ?? curveDistParams['mid']!;
    final vv = math.max(v, 0.0);
    final d = vv * pr.latencyS + math.max(0.0, vv * vv - vt * vt) / (2 * pr.decelMps2);
    return math.min(d, pr.capM);
  }

  void reset() {
    active = _pending = false;
    _pendingT = 0;
    holdOdo = null;
    crit = null;
    why = 'none';
  }

  /// 從曲率陣列挑出急彎點（連續 [sustainM] 以上 |k| >= [sharpK]、同號）；[odo0] = 陣列第 0 點的里程
  static List<CurvePt> sharpPoints(CurveInfo info, double odo0) {
    final k = info.k;
    final out = <CurvePt>[];
    final need = (sustainM / OsmCurve.resampleM).round();
    var i = 0;
    while (i < k.length) {
      if (k[i].abs() < sharpK || i * OsmCurve.resampleM > OsmCurve.profileM) {
        i++;
        continue;
      }
      var j = i;
      while (j + 1 < k.length && k[j + 1].abs() >= sharpK && k[j + 1].sign == k[i].sign) {
        j++;
      }
      if (j - i + 1 >= need) {
        for (var p = i; p <= j; p++) {
          if (p * OsmCurve.resampleM > OsmCurve.profileM) break;
          out.add(CurvePt(odo0 + p * OsmCurve.resampleM, k[p], OsmCurve.turnSpeed(k[p].abs())));
        }
      }
      i = j + 1;
    }
    return out;
  }

  /// [odo]：現在里程；[v]：m/s；[pts]：急彎點（[sharpPoints]）；[dist]：距離選項（off = 關閉）；[block]：不判斷的原因（null = 照常）
  void update(double dt, double odo, double v, List<CurvePt> pts, {String dist = 'mid', String? block}) {
    var cand = false;
    crit = null;
    if (dist == 'off' || !curveDistParams.containsKey(dist)) {
      why = 'off';
    } else if (block != null) {
      why = block;
    } else {
      CurvePt? best;
      var bestNeed = -double.infinity;
      double? far;
      var anyFast = false;
      for (final p in pts) {
        final r = p.odo - odo;
        if (r < -passM) continue;
        if (v * 3.6 <= p.vt * 3.6 + marginKph) continue;
        anyFast = true;
        final need = enterM(v, p.vt, dist: dist) - r;
        if (need >= 0) {
          cand = true;
          if (far == null || p.odo > far) far = p.odo;
        }
        if (need > bestNeed) {
          bestNeed = need;
          best = p;
        }
      }
      crit = best;
      if (cand) {
        why = 'over';
        holdOdo = holdOdo == null ? far : math.max(holdOdo!, far!);
      } else if (active && holdOdo != null && odo <= holdOdo! + passM) {
        cand = true;
        why = 'hold';
      } else {
        why = pts.isEmpty ? 'none' : anyFast ? 'far' : 'under';
      }
    }
    if (cand == _pending) {
      _pendingT += dt;
    } else {
      _pending = cand;
      _pendingT = 0;
    }
    if (_pending != active && _pendingT >= confirmS - 1e-6) active = _pending;
    if (!active && !cand) holdOdo = null;
  }

  String? get command => active ? 'blended' : null;
}
