// 隧道推算（2026-12-14，v2.1.2，依使用者）：定位超過 3 秒沒更新時，用 OSM（tunnel=*）與 TDX（路段名稱有「隧道」）
// 確認是不是隧道；是的話把位置吸附在最後一次可信比對到的道路上，照車速（comma vEgo × EKF 車速比例）沿道路往前推，
// 繼續往前找號誌。不碰 GPS 串流 / 計時器，可以單獨測試。
// - 開始：最後一次可信比對（不是上下重疊分不出層）往前「已走距離 + 200 m」內有 OSM 隧道 → src osm；
//   沒有但最近 60 秒 TDX 路段名稱有「隧道」→ src tdx
// - 每 0.5 秒：從上一次推算位置沿道路再往前（這段時間走的距離），岔路照 OsmRoads.ahead 的接路規則（同名道路、轉角小的優先）
// - 結束：收到精度合格的定位（gps）、沿路走到盡頭接不上（road_end）、離開隧道 300 m 還沒有定位（left_tunnel；
//   只靠 TDX 判斷的最多推算 2 km）、推算超過 20 km（max）
// - 2026-12-14 補（依使用者）：岔路看轉向——每一步把 EKF 航向（comma 角速度推算）和吸附道路的方向比，
//   差 > 25° 連續 50 m（走錯岔路）→ 在 EKF 位置（加上最近一次方向吻合時的位置差）重新比對道路、改接那條；
//   比對不到 / 方向還是不合 → 停止（heading）。方向差 < 8° 時更新位置差與航向差，所以只累積最近一段的誤差
// - DrExitGate：推算中收到第一筆定位，離推算位置 > 30 m（加上兩者里程差）先不採用，等下一筆和它一致（兩筆距離
//   和里程差相差 ≤ 15 m、間隔 ≤ 5 秒）才採用，避免出隧道頭一兩筆跳點把位置帶走
import 'dart:math' as math;

import 'osm_roads.dart';

/// EKF 推算的位置與航向（度）
typedef DrEkf = ({double lat, double lon, double hd});

double _wrap180(double a) => ((a + 180) % 360 + 360) % 360 - 180;

/// 兩點距離（m，近距離平面近似）
double drDistM(double lat1, double lon1, double lat2, double lon2) {
  final dn = (lat2 - lat1) * 110540.0;
  final de = (lon2 - lon1) * 111320.0 * math.cos((lat1 + lat2) / 2 * math.pi / 180);
  return math.sqrt(dn * dn + de * de);
}

class TunnelDeadReckoner {
  TunnelDeadReckoner({this.lookM = 200, this.tailM = 300, this.tdxOnlyM = 2000, this.maxM = 20000,
      this.headingMismatchDeg = 25, this.headingAgreeDeg = 8, this.mismatchM = 50});
  /// 開始時往前多看多遠找隧道（定位常在隧道口前就斷）
  final double lookM;
  /// 離開隧道多遠還沒有定位就停止推算
  final double tailM;
  /// 只有 TDX 判斷是隧道（OSM 沒標）時最多推算多遠
  final double tdxOnlyM;
  /// 推算上限
  final double maxM;
  /// EKF 航向和道路方向差超過這個（度）、連續 [mismatchM] 公尺 → 走錯岔路
  final double headingMismatchDeg, mismatchM;
  /// 差小於這個（度）→ 方向吻合，更新位置差與航向差
  final double headingAgreeDeg;

  RoadMatch? _cur;
  double _odo0 = 0, _scale = 1, _d = 0, _dCur = 0, _lastNear = 0;
  String _src = '';
  String? _tdxName;
  // 航向檢查：道路方向 − EKF 航向、吸附位置 − EKF 位置（m），方向吻合時更新
  double? _hdOff;
  double _offN = 0, _offE = 0, _misM = 0;
  /// 走錯岔路、重新比對改接的次數
  int reanchors = 0;
  /// 最近一步的 EKF 航向和道路方向差（度；沒有 EKF = null）
  double? headingDiff;
  /// 最近一次結束的原因（gps / road_end / left_tunnel / max）
  String? exitWhy;

  bool get active => _cur != null;
  /// 目前推算位置
  RoadMatch? get current => _cur;
  /// 從最後一次可信比對算起，沿道路已推算的距離（m）
  double get distance => _d;
  /// osm / tdx
  String get source => _src;
  String? get tdxName => _tdxName;

  /// 定位逾時時呼叫。[last] = 最後一次可信比對，[lastOdo] = 那次比對對應的里程，[odo] = 現在里程，
  /// [scale] = 車速比例（EKF；里程是 vEgo 積分），[tdxHint] = TDX 路段名稱（有「隧道」才傳）。回傳 true = 開始推算
  bool tryStart(OsmRoads roads, RoadMatch last, double lastOdo, double odo, {double scale = 1, String? tdxHint}) {
    if (active) return true;
    final s = scale.isFinite && scale > 0.5 && scale < 1.5 ? scale : 1.0;
    final dist = ((odo - lastOdo) * s).clamp(0.0, maxM).toDouble();
    final td = roads.tunnelAhead(last, dist + lookM);
    if (td == null && tdxHint == null) return false;
    final m = roads.advance(last, dist);
    if (m == null) return false;
    _cur = m;
    _odo0 = lastOdo;
    _scale = s;
    _d = _dCur = dist;
    _src = td != null ? 'osm' : 'tdx';
    _tdxName = tdxHint;
    final lt = td == null ? null : roads.lastTunnelWithin(last, dist + lookM);
    _lastNear = lt != null ? (lt > dist ? lt : dist) : dist + tdxOnlyM - tailM;
    exitWhy = null;
    _hdOff = null;
    _misM = 0;
    reanchors = 0;
    headingDiff = null;
    return true;
  }

  /// 每 0.5 秒呼叫：[odo] = 現在里程，[ekf] = EKF 推算的位置與航向（航向還沒校正 = null，不做岔路檢查），
  /// [speed] = 車速（重新比對用）。回傳推算位置；null = 已結束（原因在 [exitWhy]）
  RoadMatch? step(OsmRoads roads, double odo, {DrEkf? ekf, double speed = 0}) {
    final cur = _cur;
    if (cur == null) return null;
    final d = (odo - _odo0) * _scale;
    if (d > maxM) {
      stop('max');
      return null;
    }
    final m = d > _dCur ? roads.advance(cur, d - _dCur) : cur;
    // 這一步走過的路段＋前方 [lookM]：最後一段隧道的結束處（一次跨過整條隧道也算到）
    final lt = m == null ? null : roads.lastTunnelWithin(cur, math.max(0.0, d - _dCur) + lookM);
    final dBase = _dCur;
    if (m == null) {
      stop('road_end');
      return null;
    }
    final moved = d - _d;
    _d = d;
    if (d > _dCur) _dCur = d;
    var mm = m;
    if (ekf != null) {
      final r = _checkHeading(roads, mm, ekf, moved, speed);
      if (r == null) {
        stop('heading');
        return null;
      }
      mm = r;
    }
    if (lt != null && dBase + lt > _lastNear) _lastNear = dBase + lt;
    if (d > _lastNear + tailM) {
      stop('left_tunnel');
      return null;
    }
    _cur = mm;
    return mm;
  }

  /// 岔路檢查：方向吻合 → 更新差值；連續不合 [mismatchM] → 重新比對（回傳新的吸附位置），比對不到 → null
  RoadMatch? _checkHeading(OsmRoads roads, RoadMatch m, DrEkf ekf, double moved, double speed) {
    final (la, lo, rh) = roads.positionOf(m);
    final off = _hdOff;
    if (off == null) {
      _setOffsets(la, lo, rh, ekf);
      headingDiff = 0;
      return m;
    }
    final diff = _wrap180(rh - (ekf.hd + off)).abs();
    headingDiff = diff;
    if (diff < headingAgreeDeg) {
      _setOffsets(la, lo, rh, ekf);
      _misM = 0;
      return m;
    }
    if (diff <= headingMismatchDeg) return m;
    _misM += moved > 0 ? moved : 0;
    if (_misM < mismatchM) return m;
    // 走錯岔路：EKF 位置加上最近一次吻合時的位置差，重新比對
    final cl = math.cos(ekf.lat * math.pi / 180);
    final lat = ekf.lat + _offN / 110540.0, lon = ekf.lon + _offE / (111320.0 * cl);
    final hd = (ekf.hd + off) % 360;
    final r = roads.match(lat, lon, hd, speed);
    if (r == null || r.ambiguous) return null;
    final (rla, rlo, rrh) = roads.positionOf(r);
    if (_wrap180(rrh - hd).abs() > headingMismatchDeg) return null;
    reanchors++;
    _misM = 0;
    _setOffsets(rla, rlo, rrh, ekf);
    return RoadMatch(r.way, r.seg, r.t, r.dir, 0, 0, null, 1);
  }

  void _setOffsets(double la, double lo, double rh, DrEkf ekf) {
    _hdOff = _wrap180(rh - ekf.hd);
    _offN = (la - ekf.lat) * 110540.0;
    _offE = (lo - ekf.lon) * 111320.0 * math.cos(ekf.lat * math.pi / 180);
  }

  void stop(String why) {
    if (_cur == null) return;
    _cur = null;
    exitWhy = why;
  }

  void reset() {
    _cur = null;
    exitWhy = null;
    _d = _dCur = 0;
  }
}

/// 推算中收到定位：離推算位置太遠先不採用，等下一筆和它一致才採用（出隧道頭一兩筆常跳）
class DrExitGate {
  DrExitGate({this.agreeM = 30, this.pairTolM = 15, this.pairMaxSec = 5});
  /// 定位離推算位置在這個（m，加上兩者里程差）內 → 直接採用
  final double agreeM;
  /// 連續兩筆：兩筆距離和里程差相差在這個（m）內 → 採用
  final double pairTolM;
  /// 連續兩筆最多間隔（秒）
  final double pairMaxSec;
  (double, double, double, double)? _pend;
  /// 最近一次判斷：agree（離推算位置夠近）/ pair（和上一筆一致）/ wait（先不採用）
  String why = '';
  /// 最近一筆離推算位置多遠（m）
  double lastDistM = double.nan;

  /// [fixOdo] = 定位當時的里程，[drOdo] = 推算位置的里程，[tSec] = 定位時間（秒）。回傳 true = 採用（結束推算）
  bool check(double fixLat, double fixLon, double fixOdo, double tSec, double drLat, double drLon, double drOdo) {
    final dist = drDistM(fixLat, fixLon, drLat, drLon);
    lastDistM = dist;
    if (dist <= agreeM + (fixOdo - drOdo).abs()) {
      _pend = null;
      why = 'agree';
      return true;
    }
    final p = _pend;
    _pend = (fixLat, fixLon, fixOdo, tSec);
    if (p != null && tSec - p.$4 > 0 && tSec - p.$4 <= pairMaxSec &&
        (drDistM(p.$1, p.$2, fixLat, fixLon) - (fixOdo - p.$3).abs()).abs() <= pairTolM) {
      _pend = null;
      why = 'pair';
      return true;
    }
    why = 'wait';
    return false;
  }

  void reset() {
    _pend = null;
    why = '';
  }
}
