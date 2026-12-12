// 手機 GPS × comma 車速 / 轉向角速度 融合（2D EKF）— 2026-12-12 第一步：影子模式
//
// 依「APK GPS 與 openpilot 感測器融合開發規格」實作，語言改用 Dart（OSM 判定、vEgo、egoYawRate、手機 GPS 都在 Dart 端，
// 寫 Kotlin 反而要多一道通道）。第一步只在 osm_exp_service.dart 旁邊算、寫進 osm_logs 比對，**不影響 E2E 判斷**。
//
// 狀態 [x, y, θ]：x 東、y 北（公尺，局部平面，以第一筆有效定位為原點，離原點 10 km 自動換原點）；
//   θ 航向（弧度，正北 0、順時針為正，與 GPS bearing 同方向）
// 預測（每 0.1 秒，osm_exp_service 的計時器）：x += v·sinθ·dt、y += v·cosθ·dt、θ += ω·dt
//   v = comma vEgo（沒連上用 GPS 車速）；ω = UIState.egoYawRate（模型 orientationRate，沒有時用方向盤角度推算；右轉為正 = 順時針為正）
//   dt 用單調時鐘（Stopwatch），上限 0.5 秒
// 更新（每筆手機 GPS）：
//   位置：R = max(accuracy, 3 m)²；與預測差 > 30 m 且 accuracy > 10 m → 略過，連續 3 筆略過 → 重設
//   航向：車速 > 3 m/s 且 GPS 有 bearing 才更新（角度環繞處理）；第一次直接採用
//   定位延遲（和規格不同，依 2026-12-10 實車 log 的定位延遲統計加上）：GPS 套用在「收到時間 − 延遲」那個時間點的狀態，
//     再用之後的車速 / 角速度重新推算到現在（保留最近 2.5 秒的推算步驟）。延遲 = 收到時間 − 定位時間戳（0～2 秒），
//     另可加 [EkfParams.extraLagSec]。實車 log 的定位延遲中位數只有 0.0～0.1 秒，但那是 Android 定位時間戳算的，
//     可能偏低；影子模式另外用 [estimateGpsLag] 比對 comma vEgo 與 GPS 車速的時間序列，反推真正的延遲
//     （等速直線時 GPS 延遲和位置偏移分不開，看「沿航向差」反推不出來；加減速時車速曲線才看得出落後幾秒）
// 靜止（v < 0.3 m/s）：位置與航向都不推算；位置已收斂（標準差 < 5 m）時也不採用 GPS 位置（停等紅燈時 GPS 飄移不會讓位置亂跑、車頭亂轉）
// GPS 斷訊：只靠推算，P 有上限（位置標準差 100 m、航向 180°），不會發散
// 執行緒：Dart 單一 isolate，GPS callback 與計時器不會同時執行，不需要規格裡的鎖（和規格不同）
import 'dart:math' as math;

/// 融合後的位置
class FusedLocation {
  const FusedLocation(this.lat, this.lon, this.bearingDeg, this.speedMs, this.timestampMs,
      {required this.posStdM, required this.headingStdDeg, required this.headingValid});
  final double lat, lon;
  /// 航向（度，0～360，正北 0、順時針）
  final double bearingDeg;
  final double speedMs;
  /// 單調時鐘（毫秒）
  final int timestampMs;
  /// 位置標準差（m，x / y 較大的那個）
  final double posStdM;
  final double headingStdDeg;
  /// 航向已經用 GPS bearing 校正過（之前只是 0，沒有意義）
  final bool headingValid;
}

/// WGS84 ↔ 局部平面（公尺；x 東、y 北）
class GeoConverter {
  GeoConverter(this.lat0, this.lon0)
      : ky = _r * math.pi / 180,
        kx = _r * math.pi / 180 * math.cos(lat0 * math.pi / 180);
  static const _r = 6378137.0;
  final double lat0, lon0;
  /// 每度的公尺數
  final double kx, ky;
  (double, double) toXY(double lat, double lon) => ((lon - lon0) * kx, (lat - lat0) * ky);
  (double, double) toLatLon(double x, double y) => (lat0 + y / ky, lon0 + x / kx);
}

/// 調校參數（說明見 OSM_EXP_MODE_zh-TW.md「GPS 融合（EKF）」）
class EkfParams {
  const EkfParams({
    this.speedScaleStd = 0.03,
    this.speedNoise = 0.1,
    this.lateralNoise = 0.3,
    this.yawRateStd = 0.02,
    this.yawRateRelStd = 0.10,
    this.noYawRateStd = 0.15,
    this.gpsMinSigma = 3.0,
    this.headingMinSigmaDeg = 5.0,
    this.headingDefaultSigmaDeg = 10.0,
    this.headingMinSpeed = 3.0,
    this.zuptSpeed = 0.3,
    this.outlierDistM = 30.0,
    this.outlierAccM = 10.0,
    this.resetAfterRejects = 3,
    this.maxDt = 0.5,
    this.maxPosStdM = 100.0,
    this.originResetM = 10000.0,
    this.historySec = 2.5,
    this.maxGpsAgeSec = 2.0,
    this.extraLagSec = 0.0,
  });
  /// 車速比例誤差（輪速推算的 vEgo 通常差 1～3%）→ 沿行進方向的推算雜訊
  final double speedScaleStd;
  /// 車速固定雜訊（m/s）
  final double speedNoise;
  /// 橫向雜訊（m/√s；車道內左右飄）
  final double lateralNoise;
  /// 角速度雜訊（rad/s）＋與角速度成比例的部分
  final double yawRateStd, yawRateRelStd;
  /// 沒有角速度來源（沒連 comma）時的角速度雜訊（rad/s）
  final double noYawRateStd;
  /// GPS 位置標準差下限（m）
  final double gpsMinSigma;
  /// GPS 航向標準差（度）：有 headingAccuracy 時取 max(它, 下限)，沒有時用預設
  final double headingMinSigmaDeg, headingDefaultSigmaDeg;
  /// GPS 航向只在車速超過這個才採用（m/s）
  final double headingMinSpeed;
  /// 靜止判斷（m/s）
  final double zuptSpeed;
  /// 異常值：和預測差距超過 [outlierDistM] 且 accuracy 超過 [outlierAccM] → 略過
  final double outlierDistM, outlierAccM;
  /// 連續略過幾筆 → 重設到 GPS
  final int resetAfterRejects;
  final double maxDt;
  /// 位置標準差上限（GPS 斷訊時不發散）
  final double maxPosStdM;
  final double originResetM;
  /// 保留多久的推算步驟（延遲補償用）
  final double historySec;
  /// GPS 延遲上限（秒）
  final double maxGpsAgeSec;
  /// 額外延遲（秒）：影子模式反推出真正的延遲後填這裡
  final double extraLagSec;
}

/// 一筆 GPS 更新的結果（影子模式記錄 / 反推延遲用）
class EkfGpsResult {
  const EkfGpsResult({required this.accepted, required this.reset, required this.init,
      this.along = double.nan, this.cross = double.nan, this.dist = double.nan, this.headingUsed = false,
      this.lagSec = 0});
  /// 位置有沒有採用（異常值 = false）
  final bool accepted;
  /// 連續異常 → 重設
  final bool reset;
  /// 第一筆（初始化）
  final bool init;
  /// GPS − 預測（m）：沿航向（正 = GPS 在前面）/ 橫向（正 = GPS 在右邊）/ 距離
  final double along, cross, dist;
  final bool headingUsed;
  /// 實際套用的延遲（秒）
  final double lagSec;
}

class _Step {
  _Step(this.t, this.dt, this.v, this.w, this.x, this.y, this.th, this.p);
  final double t, dt, v;
  final double? w;
  double x, y, th;
  List<double> p;
}

class VehicleEkf {
  VehicleEkf({this.params = const EkfParams()});
  final EkfParams params;

  GeoConverter? _geo;
  double _x = 0, _y = 0, _th = 0;
  /// 共變異數 3×3（列優先）
  List<double> _p = List.filled(9, 0);
  bool _init = false;
  bool _headingValid = false;
  double? _lastT;
  double _lastV = 0;
  int _rejects = 0;
  final _hist = <_Step>[];

  bool get initialized => _init;
  bool get headingValid => _headingValid;

  void reset() {
    _geo = null;
    _x = _y = _th = 0;
    _p = List.filled(9, 0);
    _init = false;
    _headingValid = false;
    _lastT = null;
    _lastV = 0;
    _rejects = 0;
    _hist.clear();
  }

  /// 目前的融合位置；還沒有第一筆 GPS 時 null
  FusedLocation? current([double? nowSec]) {
    final g = _geo;
    if (!_init || g == null) return null;
    final (lat, lon) = g.toLatLon(_x, _y);
    final t = nowSec ?? _lastT ?? 0;
    return FusedLocation(lat, lon, _deg(_th), _lastV, (t * 1000).round(),
        posStdM: math.sqrt(math.max(_p[0], _p[4])), headingStdDeg: math.sqrt(_p[8]) * 180 / math.pi,
        headingValid: _headingValid);
  }

  // ------------------------------------------------------------------ 預測
  /// comma 車速 [v]（m/s）、角速度 [yawRate]（rad/s，順時針 = 右轉為正；null = 沒有來源）、單調時鐘 [nowSec]
  FusedLocation? predict(double v, double? yawRate, double nowSec) {
    final last = _lastT;
    _lastT = nowSec;
    _lastV = v.isFinite ? v : 0;
    if (!_init || last == null) return current(nowSec);
    final dt = (nowSec - last).clamp(0.0, params.maxDt).toDouble();
    if (dt <= 0) return current(nowSec);
    final w = yawRate != null && yawRate.isFinite ? yawRate : null;
    _step(dt, _lastV, w);
    _hist.add(_Step(nowSec, dt, _lastV, w, _x, _y, _th, List.of(_p)));
    while (_hist.isNotEmpty && nowSec - _hist.first.t > params.historySec) {
      _hist.removeAt(0);
    }
    return current(nowSec);
  }

  /// 推算一步（改 _x/_y/_th/_p）
  void _step(double dt, double v, double? w) {
    if (v < params.zuptSpeed) return; // 靜止：位置、航向都不推算，P 也不增加
    final s = math.sin(_th), c = math.cos(_th);
    _x += v * s * dt;
    _y += v * c * dt;
    _th = _wrap(_th + (w ?? 0) * dt);
    // F = [[1,0, v·cosθ·dt],[0,1,−v·sinθ·dt],[0,0,1]]
    final a = v * c * dt, b = -v * s * dt;
    final p = _p;
    // F·P·Fᵀ（只有第三欄 / 列有耦合）
    final p00 = p[0] + a * (p[6] + p[2]) + a * a * p[8];
    final p01 = p[1] + a * p[7] + b * p[2] + a * b * p[8];
    final p02 = p[2] + a * p[8];
    final p11 = p[4] + b * (p[7] + p[5]) + b * b * p[8];
    final p12 = p[5] + b * p[8];
    final p22 = p[8];
    // Q：沿航向（車速誤差）＋橫向＋角速度
    final sd = (params.speedScaleStd * v + params.speedNoise) * dt;
    final sl = params.lateralNoise * math.sqrt(dt);
    final qa = sd * sd, ql = sl * sl;
    final qxx = qa * s * s + ql * c * c;
    final qyy = qa * c * c + ql * s * s;
    final qxy = (qa - ql) * s * c;
    final sw = w == null ? params.noYawRateStd : params.yawRateStd + params.yawRateRelStd * w.abs();
    final qth = (sw * dt) * (sw * dt);
    _p = [
      p00 + qxx, p01 + qxy, p02,
      p01 + qxy, p11 + qyy, p12,
      p02, p12, p22 + qth,
    ];
    _capP();
  }

  // ------------------------------------------------------------------ 更新
  /// 手機 GPS：[accuracy] m；[bearing] 度（null = 沒有）；[headingAccuracy] 度（null / 0 = 沒有）；
  /// [speedMs] GPS 車速（沒連 comma 時判斷航向能不能用）；[ageSec] 收到時間 − 定位時間戳
  EkfGpsResult onGps(double lat, double lon, double accuracy, double? bearing, double nowSec,
      {double? headingAccuracy, double? speedMs, double ageSec = 0}) {
    if (!lat.isFinite || !lon.isFinite) return const EkfGpsResult(accepted: false, reset: false, init: false);
    final acc = accuracy.isFinite && accuracy > 0 ? accuracy : 50.0;
    final sigma = math.max(acc, params.gpsMinSigma);
    if (!_init) {
      _initAt(lat, lon, sigma, bearing, headingAccuracy, speedMs ?? _lastV, nowSec);
      return const EkfGpsResult(accepted: true, reset: false, init: true);
    }
    final lag = (ageSec.isFinite ? ageSec : 0).clamp(0.0, params.maxGpsAgeSec).toDouble() + params.extraLagSec;
    // 延遲補償：回到「現在 − 延遲」那一步的狀態
    final tm = nowSec - lag;
    var k = _hist.length; // 之後要重新推算的第一步
    for (var i = _hist.length - 1; i >= 0; i--) {
      if (_hist[i].t <= tm) break;
      k = i;
    }
    if (k < _hist.length) {
      if (k == 0) {
        // 比保留的紀錄還舊：從最舊那一步之前的狀態開始（近似：反推第一步）
        final s0 = _hist.first;
        _x = s0.x - s0.v * math.sin(s0.th) * s0.dt;
        _y = s0.y - s0.v * math.cos(s0.th) * s0.dt;
        _th = _wrap(s0.th - (s0.w ?? 0) * s0.dt);
        _p = List.of(s0.p);
      } else {
        final s = _hist[k - 1];
        _x = s.x;
        _y = s.y;
        _th = s.th;
        _p = List.of(s.p);
      }
    }
    final (zx, zy) = _geo!.toXY(lat, lon);
    final ix = zx - _x, iy = zy - _y;
    final dist = math.sqrt(ix * ix + iy * iy);
    final along = ix * math.sin(_th) + iy * math.cos(_th);
    final cross = ix * math.cos(_th) - iy * math.sin(_th);
    // 車速：comma vEgo（最後一次推算用的）優先；沒有（0）時用 GPS 車速
    final v = _lastV > 0 ? _lastV : (speedMs != null && speedMs.isFinite ? speedMs : 0.0);
    var accepted = true;
    var headingUsed = false;
    if (dist > params.outlierDistM && acc > params.outlierAccM) {
      accepted = false;
      _rejects++;
      if (_rejects >= params.resetAfterRejects) {
        _replay(k);
        reset();
        _initAt(lat, lon, sigma, bearing, headingAccuracy, v, nowSec);
        return EkfGpsResult(accepted: true, reset: true, init: false, along: along, cross: cross, dist: dist, lagSec: lag);
      }
    } else {
      _rejects = 0;
      // 靜止且位置已收斂（標準差 < 5 m）：不採用 GPS 位置（停等時 GPS 飄移不讓位置移動，規格的「靜止鎖定」）
      final stillLocked = v < params.zuptSpeed && math.max(_p[0], _p[4]) < 25;
      if (!stillLocked) _updatePos(ix, iy, sigma * sigma);
      if (bearing != null && bearing.isFinite && bearing >= 0 && v > params.headingMinSpeed) {
        final sh = _headingSigma(headingAccuracy);
        if (!_headingValid) {
          _th = _rad(bearing);
          _p[2] = _p[5] = _p[6] = _p[7] = 0;
          _p[8] = sh * sh;
          _headingValid = true;
        } else {
          _updateHeading(_wrap(_rad(bearing) - _th), sh * sh);
        }
        headingUsed = true;
      }
    }
    _replay(k);
    _maybeResetOrigin();
    return EkfGpsResult(accepted: accepted, reset: false, init: false, along: along, cross: cross, dist: dist,
        headingUsed: headingUsed, lagSec: lag);
  }

  void _initAt(double lat, double lon, double sigma, double? bearing, double? headingAccuracy, double v, double nowSec) {
    _geo = GeoConverter(lat, lon);
    _x = _y = 0;
    _th = 0;
    _headingValid = false;
    var pth = math.pi * math.pi;
    if (bearing != null && bearing.isFinite && bearing >= 0 && v > params.headingMinSpeed) {
      _th = _rad(bearing);
      final sh = _headingSigma(headingAccuracy);
      pth = sh * sh;
      _headingValid = true;
    }
    _p = [sigma * sigma, 0, 0, 0, sigma * sigma, 0, 0, 0, pth];
    _init = true;
    _rejects = 0;
    _lastT ??= nowSec;
    _hist.clear();
  }

  /// 從第 [k] 步開始用記錄的車速 / 角速度重新推算到現在，並更新紀錄
  void _replay(int k) {
    for (var i = k; i < _hist.length; i++) {
      final s = _hist[i];
      _step(s.dt, s.v, s.w);
      s.x = _x;
      s.y = _y;
      s.th = _th;
      s.p = List.of(_p);
    }
  }

  void _updatePos(double ix, double iy, double r) {
    final p = _p;
    // S = HPHᵀ + R（2×2）
    final s00 = p[0] + r, s01 = p[1], s11 = p[4] + r;
    final det = s00 * s11 - s01 * s01;
    if (det.abs() < 1e-12) return;
    final i00 = s11 / det, i01 = -s01 / det, i11 = s00 / det;
    // K = P Hᵀ S⁻¹（3×2）
    final k = <double>[];
    for (var row = 0; row < 3; row++) {
      final a = p[row * 3], b = p[row * 3 + 1];
      k..add(a * i00 + b * i01)..add(a * i01 + b * i11);
    }
    _x += k[0] * ix + k[1] * iy;
    _y += k[2] * ix + k[3] * iy;
    _th = _wrap(_th + k[4] * ix + k[5] * iy);
    // P = P − K (H P)
    final n = List<double>.filled(9, 0);
    for (var r0 = 0; r0 < 3; r0++) {
      for (var c0 = 0; c0 < 3; c0++) {
        n[r0 * 3 + c0] = p[r0 * 3 + c0] - (k[r0 * 2] * p[c0] + k[r0 * 2 + 1] * p[3 + c0]);
      }
    }
    _p = _sym(n);
  }

  void _updateHeading(double innov, double r) {
    final p = _p;
    final s = p[8] + r;
    if (s <= 0) return;
    final k0 = p[2] / s, k1 = p[5] / s, k2 = p[8] / s;
    _x += k0 * innov;
    _y += k1 * innov;
    _th = _wrap(_th + k2 * innov);
    final n = List<double>.filled(9, 0);
    final kk = [k0, k1, k2];
    for (var r0 = 0; r0 < 3; r0++) {
      for (var c0 = 0; c0 < 3; c0++) {
        n[r0 * 3 + c0] = p[r0 * 3 + c0] - kk[r0] * p[6 + c0];
      }
    }
    _p = _sym(n);
  }

  /// 離原點太遠：換原點（目前位置當新原點；紀錄裡的位置一起平移）
  void _maybeResetOrigin() {
    final g = _geo;
    if (g == null || math.sqrt(_x * _x + _y * _y) < params.originResetM) return;
    final (lat, lon) = g.toLatLon(_x, _y);
    final ng = GeoConverter(lat, lon);
    for (final s in _hist) {
      final (sl, so) = g.toLatLon(s.x, s.y);
      final (nx, ny) = ng.toXY(sl, so);
      s.x = nx;
      s.y = ny;
    }
    _geo = ng;
    _x = _y = 0;
  }

  void _capP() {
    final maxPos = params.maxPosStdM * params.maxPosStdM;
    for (final i in [0, 1]) {
      final d = _p[i * 4];
      if (d > maxPos) {
        final f = math.sqrt(maxPos / d);
        for (var j = 0; j < 3; j++) {
          _p[i * 3 + j] *= f;
          _p[j * 3 + i] *= f;
        }
      }
    }
    if (_p[8] > math.pi * math.pi) {
      final f = math.pi / math.sqrt(_p[8]);
      for (var j = 0; j < 3; j++) {
        _p[6 + j] *= f;
        _p[j * 3 + 2] *= f;
      }
    }
  }

  double _headingSigma(double? headingAccuracy) {
    final deg = headingAccuracy != null && headingAccuracy.isFinite && headingAccuracy > 0
        ? math.max(headingAccuracy, params.headingMinSigmaDeg)
        : params.headingDefaultSigmaDeg;
    return _rad(deg);
  }

  static List<double> _sym(List<double> p) {
    final a = (p[1] + p[3]) / 2, b = (p[2] + p[6]) / 2, c = (p[5] + p[7]) / 2;
    return [math.max(p[0], 1e-6), a, b, a, math.max(p[4], 1e-6), c, b, c, math.max(p[8], 1e-9)];
  }

  static double _rad(double deg) => deg * math.pi / 180;
  static double _deg(double rad) => (rad * 180 / math.pi) % 360;
  /// 角度正規化到 [−π, π]
  static double _wrap(double a) {
    var r = a % (2 * math.pi);
    if (r > math.pi) r -= 2 * math.pi;
    if (r < -math.pi) r += 2 * math.pi;
    return r;
  }
}

/// GPS 延遲估計結果
class GpsLagEstimate {
  const GpsLagEstimate(this.lagSec, this.corr, this.n, this.egoStd);
  /// GPS 車速比 comma vEgo 落後幾秒（以「收到 GPS 的時間」為準；= 定位整體延遲）
  final double lagSec;
  /// 正規化互相關（0～1，越高越可信；< 0.8 不採用）
  final double corr;
  /// 用了幾筆 GPS
  final int n;
  /// 這段時間 vEgo 的標準差（m/s；車速沒變化時估不出來）
  final double egoStd;
}

/// 用 comma vEgo（[ego]：單調時間秒, m/s，每 0.1 秒）和 GPS 車速（[gps]：收到時間, m/s）估 GPS 延遲：
/// 找 τ（0～[maxLag] 秒，間隔 [step]）讓 gps(t) 和 vEgo(t − τ) 最吻合（正規化互相關，車速比例差不影響）。
/// 車速沒什麼變化（vEgo 標準差 < [minEgoStd]）或 GPS 太少時回傳 null
GpsLagEstimate? estimateGpsLag(List<(double, double)> ego, List<(double, double)> gps,
    {double maxLag = 2.0, double step = 0.05, double minEgoStd = 1.0, int minN = 15}) {
  if (ego.length < 10 || gps.length < minN) return null;
  double egoAt(double t) {
    if (t <= ego.first.$1) return ego.first.$2;
    if (t >= ego.last.$1) return ego.last.$2;
    var lo = 0, hi = ego.length - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (ego[mid].$1 <= t) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final (t0, v0) = ego[lo];
    final (t1, v1) = ego[hi];
    return t1 == t0 ? v1 : v0 + (v1 - v0) * (t - t0) / (t1 - t0);
  }
  // 只用 vEgo 涵蓋得到的 GPS（t − maxLag 之後才有 vEgo）
  final g = gps.where((e) => e.$1 - maxLag >= ego.first.$1 && e.$1 <= ego.last.$1 && e.$2.isFinite).toList();
  if (g.length < minN) return null;
  double mean(Iterable<double> x) => x.reduce((a, b) => a + b) / x.length;
  final gv = g.map((e) => e.$2).toList();
  final gm = mean(gv);
  final gd = gv.map((x) => x - gm).toList();
  final gss = gd.fold(0.0, (a, b) => a + b * b);
  var best = -2.0, bestTau = 0.0, bestStd = 0.0;
  for (var tau = 0.0; tau <= maxLag + 1e-9; tau += step) {
    final ev = [for (final e in g) egoAt(e.$1 - tau)];
    final em = mean(ev);
    var sxy = 0.0, sxx = 0.0;
    for (var i = 0; i < ev.length; i++) {
      final d = ev[i] - em;
      sxy += d * gd[i];
      sxx += d * d;
    }
    if (sxx <= 0 || gss <= 0) continue;
    final c = sxy / math.sqrt(sxx * gss);
    if (c > best) {
      best = c;
      bestTau = tau;
      bestStd = math.sqrt(sxx / ev.length);
    }
  }
  if (best < -1 || bestStd < minEgoStd) return null;
  return GpsLagEstimate(bestTau, best, g.length, bestStd);
}
