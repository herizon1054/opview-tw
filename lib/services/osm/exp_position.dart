// 動態 E2E 道路比對用的位置（2026-12-14，v2.1.1）：從 osm_exp_service.dart 抽出來的純邏輯，不碰 GPS 串流 / 計時器，可以單獨測試。
// - 定位時間戳要比上一筆新（同一筆重送、時間倒退的舊定位不處理）
// - 每筆精度合格的 GPS：EkfSourceSelector 決定用 EKF 還是 GPS（看 EKF 標準差、和這筆 GPS 差多遠、連續筆數）
//   用 EKF：位置 / 航向 = EKF 現在的輸出（已補延遲），里程基準 = 現在的里程
//   用 GPS：位置 = 這筆 GPS，航向 = 車速 > 2 m/s 時的 GPS 航向，里程基準 = 現在的里程 − 車速 × 定位年齡（最多 5 秒）
// - 每 0.1 秒（osm_exp_service 的計時器）：定位超過 3 秒沒更新 → 來源退回 GPS、原因 stale（斷訊時不比對，紀錄不再停在最後的值）
import 'vehicle_ekf.dart';

/// 道路比對用的位置
class ExpPosition {
  const ExpPosition(this.lat, this.lon, this.headingDeg, this.odoAtFix, this.fromEkf);
  final double lat, lon;
  /// 航向（度；null = 還不知道，不能比對）
  final double? headingDeg;
  /// 這個位置對應的里程（m；目標距離 = d − (現在里程 − odoAtFix)）
  final double odoAtFix;
  final bool fromEkf;
}

class ExpPositionPicker {
  ExpPositionPicker({EkfSourceSelector? selector, this.fixStaleSec = 3.0, this.maxFixAgeSec = 5.0})
      : selector = selector ?? EkfSourceSelector();
  final EkfSourceSelector selector;
  /// 定位超過這麼久沒更新 → 退回 GPS（stale）；和 OsmExpService.fixStale 相同
  final double fixStaleSec;
  /// GPS 來源的定位年齡上限（秒；里程扣掉定位到現在走的距離）
  final double maxFixAgeSec;

  DateTime? _lastTs;
  /// 因為時間戳沒有比上一筆新而跳過的定位數（統計用，呼叫端自己歸零）
  int oldFixes = 0;

  bool get useEkf => selector.useEkf;
  String get why => selector.why;

  /// 定位時間戳 [ts] 比上一筆新才處理（回傳 true）；同一筆重送、時間倒退回傳 false
  bool acceptTimestamp(DateTime ts) {
    final last = _lastTs;
    if (last != null && !ts.isAfter(last)) {
      oldFixes++;
      return false;
    }
    _lastTs = ts;
    return true;
  }

  /// 一筆精度合格的 GPS 定位：決定來源並回傳比對用的位置。
  /// [ekf] = EKF 現在的輸出，[sinceInitSec] = [VehicleEkf.secondsSinceInit]，[gps] = 這筆 GPS 的 EKF 更新結果（沒有 = null），
  /// [gpsHeadingDeg] = 目前可用的 GPS 航向（null = 還沒有），[odo] = 現在的里程，[speedMs] = 現在車速，[fixAgeSec] = 定位年齡
  ExpPosition pick({
    required FusedLocation? ekf,
    required double sinceInitSec,
    EkfGpsResult? gps,
    required double gpsLat,
    required double gpsLon,
    double? gpsHeadingDeg,
    required double odo,
    required double speedMs,
    required double fixAgeSec,
  }) {
    final usable = gps != null && !gps.init && !gps.reset && !gps.stale;
    final useEkf = selector.update(ekf, sinceInitSec,
        gpsDiffM: usable ? gps.dist : null, gpsRejected: usable && !gps.accepted);
    if (useEkf && ekf != null) return ExpPosition(ekf.lat, ekf.lon, ekf.bearingDeg % 360, odo, true);
    final age = fixAgeSec.isFinite ? fixAgeSec.clamp(0.0, maxFixAgeSec).toDouble() : 0.0;
    final v = speedMs.isFinite ? speedMs : 0.0;
    return ExpPosition(gpsLat, gpsLon, gpsHeadingDeg, odo - v * age, false);
  }

  /// 計時器每次呼叫：[sinceFixSec] = 最近一筆精度合格的定位到現在幾秒（還沒有定位 = 無限大）
  void tick(double sinceFixSec) {
    if (!(sinceFixSec <= fixStaleSec) && selector.why != 'stale') selector.markStale();
  }

  void reset() {
    selector.reset();
    _lastTs = null;
    oldFixes = 0;
  }
}
