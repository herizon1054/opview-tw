// 慣性導航（2026-12-17，依使用者「訂閱後加入candy的慣性導航」「注意延遲補正」）
//
// 移植自 Candy0707/openpilot（Candy-OSM / master-dev-osm / master-dev 分支）
//   openpilot/selfdrive/locationd/gps_ins_fuser.py（comma 端常駐程式，發 gpsLocationIns 給 Candy0707/osm_mapd 判斷高架 / 平面）。
//   Candy 的 update 分支沒有這支（只有 sunnypilot 的 2D gps_fuser）。這裡用 Dart 重寫同樣的濾波器，在手機上跑。
//
// 做法（和 Candy 相同的部分）：
//   9 狀態誤差狀態卡爾曼濾波（ESKF），局部 ENU 座標（WGS84 ↔ ECEF ↔ ENU 精確橢球換算，原點 = 第一筆 GPS）：
//     [E 東, N 北, U 上（m）, 航向 yaw（rad，正北 0、順時針）, 俯仰 pitch（rad，抬頭為正）,
//      偏航角速度零偏, 俯仰角速度零偏（rad/s）, 車速比例 s, 車速偏移 b（m/s）]
//   預測（每筆 comma 姿態，20 Hz）：角速度 = calib_from_device · angularVelocityDevice（z = 偏航率、y = 俯仰率），
//     實際車速 = s · v + b，中點積分 E += v·cosp·sin(yaw)·dt、N += v·cosp·cos(yaw)·dt、U += v·sin(p)·dt
//   靜止：只更新兩個角速度零偏（ZARU），位置不動
//   輔助觀測：comma 姿態的俯仰（換到車身座標）R = 1.2°
//   GPS 更新：位置（R = 精度²，馬氏距離 9.21 且 > 8 m 才拒收）、高度（R = (1.5·垂直精度)²）、航向（> 5 m/s）、
//     車速比例（直線等速 ≥ 10 m/s）；偏差 > 100 m 或連續拒收 5 次 → 直接重設到 GPS
//   延遲：GPS 套用在「量測時間」那一刻的歷史狀態，再用之後保存的推算步驟重播到現在（環形緩衝，見 [ringSize]）
//   輸出：位置、高度、俯仰、坡度 %、15 秒高度變化（d15）、GPS 斷訊秒數、定位殘差
//
// 和 Candy 不同的地方（手機上拿不到 / 用不同來源）：
//   車速：opview 的 carState 只有 vEgo（comma 端精簡欄位，沒有四輪輪速）→ 等同 Candy 的「退回 vEgo」
//   沒有 cameraOdometry（不多訂，省頻寬）、沒有 vehicleParameters（低速轉向角觀測不做）
//   延遲：Candy 用 comma 端 GPS 的 logMonoTime 再減自學延遲；這裡 GPS 在手機上，
//     量測時間 = 收到時間（換成 comma 時間）− 定位時間戳延遲 − opview 學到的額外延遲（osm_learn.dart，和 opview EKF 同一個值）。
//     Candy 的延遲自學（加減速 / 轉彎波形對齊）照樣跑，但只記錄（lat_learn），不套用
//   高度 / 位置凍住：手機 GPS 高度常 20～120 秒不變（12/16 實車 log），凍住的高度、行進中不變的位置不拿來更新（由呼叫端判斷）
//   2026-12-17：GPS 高度預設不用（ins_service.dart useGpsAlt，依使用者「Gps高度就不要拿來用了」），高度只靠俯仰 × 車速
//   2026-12-17：15 秒高度變化（d15）拿來投上下重疊選層的票（ins_service.dart heightD15 → osm_ground.dart ④），其他照舊只記錄
//   位置、航向等其他輸出只記錄、顯示，不參與選層判斷
import 'dart:math' as math;

const _n = 9;
const iE = 0, iN = 1, iU = 2, iYaw = 3, iPitch = 4, iBgZ = 5, iBgY = 6, iScale = 7, iOffset = 8;

const _wgsA = 6378137.0;
const _wgsF = 1.0 / 298.257223563;
const _wgsE2 = 2.0 * _wgsF - _wgsF * _wgsF;

double wrapAngle(double a) {
  final r = (a + math.pi) % (2 * math.pi);
  return (r < 0 ? r + 2 * math.pi : r) - math.pi;
}

double _clip(double v, double lo, double hi) => v < lo ? lo : (v > hi ? hi : v);

/// R = Rz(yaw)·Ry(pitch)·Rx(roll)（同 openpilot rot_from_euler），3×3 列優先
List<double> rotFromEuler(double roll, double pitch, double yaw) {
  final cr = math.cos(roll), sr = math.sin(roll), cp = math.cos(pitch), sp = math.sin(pitch);
  final cy = math.cos(yaw), sy = math.sin(yaw);
  return [
    cy * cp, cy * sp * sr - sy * cr, cy * sp * cr + sy * sr,
    sy * cp, sy * sp * sr + cy * cr, sy * sp * cr - cy * sr,
    -sp, cp * sr, cp * cr,
  ];
}

List<double> _m3Tr(List<double> a) => [a[0], a[3], a[6], a[1], a[4], a[7], a[2], a[5], a[8]];

List<double> _m3Mul(List<double> a, List<double> b) => [
  for (var i = 0; i < 3; i++)
    for (var j = 0; j < 3; j++) a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j],
];

(double, double, double) _m3Vec(List<double> a, double x, double y, double z) =>
    (a[0] * x + a[1] * y + a[2] * z, a[3] * x + a[4] * y + a[5] * z, a[6] * x + a[7] * y + a[8] * z);

/// 局部 ENU 座標（WGS84 橢球精確換算）
class EnuFrame {
  EnuFrame(this.lat0, this.lon0, this.alt0) {
    _ecef0 = toEcef(lat0, lon0, alt0);
    final la = lat0 * math.pi / 180, lo = lon0 * math.pi / 180;
    final slat = math.sin(la), clat = math.cos(la), slon = math.sin(lo), clon = math.cos(lo);
    _r = [-slon, clon, 0, -slat * clon, -slat * slon, clat, clat * clon, clat * slon, slat];
  }
  final double lat0, lon0, alt0;
  late final (double, double, double) _ecef0;
  late final List<double> _r;

  static (double, double, double) toEcef(double latDeg, double lonDeg, double alt) {
    final la = latDeg * math.pi / 180, lo = lonDeg * math.pi / 180;
    final slat = math.sin(la), clat = math.cos(la);
    final nv = _wgsA / math.sqrt(1 - _wgsE2 * slat * slat);
    return ((nv + alt) * clat * math.cos(lo), (nv + alt) * clat * math.sin(lo), (nv * (1 - _wgsE2) + alt) * slat);
  }

  static (double, double, double) toGeodetic(double x, double y, double z) {
    final lon = math.atan2(y, x);
    final p = math.sqrt(x * x + y * y);
    var lat = math.atan2(z, p * (1 - _wgsE2));
    for (var i = 0; i < 6; i++) {
      final s = math.sin(lat);
      final nv = _wgsA / math.sqrt(1 - _wgsE2 * s * s);
      final alt = p / math.max(math.cos(lat), 1e-12) - nv;
      final nl = math.atan2(z, p * (1 - _wgsE2 * nv / math.max(nv + alt, 1e-12)));
      if ((nl - lat).abs() < 1e-12) {
        lat = nl;
        break;
      }
      lat = nl;
    }
    final s = math.sin(lat);
    final nv = _wgsA / math.sqrt(1 - _wgsE2 * s * s);
    final alt = math.cos(lat).abs() > 1e-9 ? p / math.cos(lat) - nv : z.abs() / math.max(s.abs(), 1e-9) - nv * (1 - _wgsE2);
    return (lat * 180 / math.pi, lon * 180 / math.pi, alt);
  }

  (double, double, double) toEnu(double lat, double lon, double alt) {
    final e = toEcef(lat, lon, alt);
    return _m3Vec(_r, e.$1 - _ecef0.$1, e.$2 - _ecef0.$2, e.$3 - _ecef0.$3);
  }

  (double, double, double) toGeo(double e, double n, double u) {
    final d = _m3Vec(_m3Tr(_r), e, n, u);
    return toGeodetic(_ecef0.$1 + d.$1, _ecef0.$2 + d.$2, _ecef0.$3 + d.$3);
  }
}

/// Candy 的 GPS 延遲自學（1 維卡爾曼）；這裡只記錄
class InsLatencyLearner {
  static const initS = 0.20, initStd = 0.35, minS = 0.0, maxS = 1.5, maxStep = 0.80;
  double latency = initS;
  double variance = initStd * initStd;
  int samples = 0;

  bool update(double meas, double measVar) {
    if (!meas.isFinite || !measVar.isFinite || measVar <= 0) return false;
    final m = _clip(meas, minS, maxS);
    if ((m - latency).abs() > maxStep && samples >= 10) return false;
    final pp = math.min(variance + 1e-5, initStd * initStd);
    final k = pp / (pp + measVar);
    latency = _clip(latency + k * (m - latency), minS, maxS);
    variance = math.max((1 - k) * pp, 0.005 * 0.005);
    samples++;
    return true;
  }
}

/// 一筆 carState（只用到 vEgo / aEgo / standstill / 倒車）
class InsCar {
  const InsCar({required this.vEgo, this.aEgo = 0, this.standstill = false, this.reverse = false});
  final double vEgo, aEgo;
  final bool standstill, reverse;
}

/// 一筆手機 GPS。[t] = 收到時間（comma 時間，秒），[latency] = 量測時間比收到時間早多少（秒）
class InsGps {
  const InsGps({required this.t, required this.latency, required this.lat, required this.lon, this.alt,
      required this.hAcc, this.vAcc, this.bearingDeg, this.bearingAcc, this.speed, this.speedAcc, this.usePosition = true});
  final double t, latency, lat, lon, hAcc;
  /// null = 不用高度（凍住或沒有）
  final double? alt, vAcc, bearingDeg, bearingAcc, speed, speedAcc;
  /// false = 位置凍住（行進中和上一筆完全一樣）：不更新位置（高度、航向照常）
  final bool usePosition;
}

class _Hist {
  _Hist(this.t, this.x, this.p, this.dt, this.vWheel, this.vEst, this.a, this.yawRate, this.yawRateCorr, this.pitchRate,
      this.standstill, this.reverse, this.dmPitch);
  final double t, dt, vWheel, vEst, a, yawRate, yawRateCorr, pitchRate;
  List<double> x, p;
  final bool standstill, reverse;
  final double? dmPitch;
}

/// 輸出（推算到要的時間）
class InsState {
  const InsState({required this.valid, required this.lat, required this.lon, required this.alt, required this.u,
      required this.speed, required this.headingDeg, required this.pitchDeg, required this.hStd, required this.vStd,
      required this.headingStdDeg, required this.gradePct, required this.d15, required this.dropoutS, required this.extS});
  final bool valid;
  final double lat, lon, alt, u, speed, headingDeg, pitchDeg, hStd, vStd, headingStdDeg, gradePct;
  /// 15 秒高度變化（m）；歷史不足 12 秒 = null
  final double? d15;
  /// 距離上一筆採用的 GPS 量測（秒）；沒有 = infinity
  final double dropoutS;
  /// 從最後一筆姿態往後推算了多久（秒，延遲補正）
  final double extS;
}

class InsFuser {
  InsFuser({this.ringSize = 80}) {
    reset();
  }
  /// 歷史推算步驟（20 Hz × 4 秒：涵蓋定位時間戳延遲上限 2 秒 + 額外延遲 1 秒 + 餘裕）
  final int ringSize;

  static const maxDt = 1.0, minDt = 1e-4, altWindowS = 15.0, resetDistM = 100.0, maxRejects = 5;
  static const gate2d = 9.21, gpsTimeoutS = 2.0, maxValidPosStd = 50.0;
  static const scaleMin = 0.90, scaleMax = 1.10, offsetMin = -0.5, offsetMax = 0.5;

  List<double> calib = [1, 0, 0, 0, 1, 0, 0, 0, 1]; // calib_from_device
  EnuFrame? frame;
  late List<double> x;
  late List<double> p;
  bool initialized = false, headingInit = false;
  double? lastPredictT, lastGpsT;
  /// 最後一次姿態不可用（valid = false）的推算時間：15 秒窗內有 → 這段高度變化不拿來選層
  double? lastInvalidT;
  int rejects = 0;
  final hist = <_Hist>[];
  final altHist = <(double, double)>[];
  final latLearn = InsLatencyLearner();
  double lastSpeed = 0, lastYawRateCorr = 0, lastA = 0, lastVWheel = 0;
  bool lastStandstill = false, lastReverse = false;
  double posErr = double.nan;
  int offsetSamples = 0;

  void reset() {
    frame = null;
    x = List.filled(_n, 0.0)..[iScale] = 1.0;
    p = List.filled(_n * _n, 0.0);
    const d = [1e4, 1e4, 1e4, math.pi * math.pi, 0.01, 0.0004, 0.0004, 0.0009, 0.01];
    for (var i = 0; i < _n; i++) {
      p[i * _n + i] = d[i];
    }
    initialized = headingInit = false;
    lastPredictT = lastGpsT = lastInvalidT = null;
    rejects = 0;
    hist.clear();
    altHist.clear();
    lastSpeed = lastYawRateCorr = lastA = lastVWheel = 0;
    lastStandstill = lastReverse = false;
    posErr = double.nan;
  }

  /// liveCalibration / extrinsicsCalibration 的 rpyCalib
  void setCalib(double roll, double pitch, double yaw) {
    if (![roll, pitch, yaw].every((v) => v.isFinite)) return;
    calib = _m3Tr(rotFromEuler(roll, pitch, yaw));
  }

  /// 裝置姿態（orientationNED）→ 車身俯仰（rad）
  double carPitch(double roll, double pitch, double yaw) {
    final r = _m3Mul(rotFromEuler(roll, pitch, yaw), _m3Tr(calib));
    return -math.asin(_clip(r[6], -1, 1));
  }

  /// 姿態訊息中斷超過 [maxDt]：歷史不能重播、15 秒高度變化不連續；位置沒推算 → 放大位置不確定度
  void onGap(double gapS) {
    hist.clear();
    altHist.clear();
    lastPredictT = null;
    final g = (math.max(lastSpeed.abs(), 1.0) * gapS);
    for (final i in [iE, iN, iU]) {
      p[i * _n + i] += g * g;
    }
  }

  // ── 矩陣 ──
  static List<double> _mm(List<double> a, List<double> b) {
    final r = List.filled(_n * _n, 0.0);
    for (var i = 0; i < _n; i++) {
      for (var k = 0; k < _n; k++) {
        final v = a[i * _n + k];
        if (v == 0) continue;
        for (var j = 0; j < _n; j++) {
          r[i * _n + j] += v * b[k * _n + j];
        }
      }
    }
    return r;
  }

  static List<double> _tr(List<double> a) => [for (var i = 0; i < _n; i++) for (var j = 0; j < _n; j++) a[j * _n + i]];

  static void _sym(List<double> a) {
    for (var i = 0; i < _n; i++) {
      for (var j = i + 1; j < _n; j++) {
        final v = 0.5 * (a[i * _n + j] + a[j * _n + i]);
        a[i * _n + j] = v;
        a[j * _n + i] = v;
      }
    }
  }

  static void _clampState(List<double> x) {
    x[iYaw] = wrapAngle(x[iYaw]);
    x[iPitch] = _clip(x[iPitch], -0.45, 0.45);
    x[iScale] = _clip(x[iScale], scaleMin, scaleMax);
    x[iOffset] = _clip(x[iOffset], offsetMin, offsetMax);
  }

  /// Joseph 形式更新；[h] 每列長 9，[r] 量測雜訊（對角），m ≤ 2
  static (List<double>, List<double>) joseph(List<double> x, List<double> p, List<List<double>> h, List<double> res, List<double> r) {
    final m = h.length;
    // PHt (9×m)
    final pht = List.generate(_n, (i) => List.generate(m, (k) {
      var s = 0.0;
      for (var j = 0; j < _n; j++) {
        s += p[i * _n + j] * h[k][j];
      }
      return s;
    }));
    // S = H P Ht + R (m×m)
    final s = List.generate(m, (a) => List.generate(m, (b) {
      var v = 0.0;
      for (var j = 0; j < _n; j++) {
        v += h[a][j] * pht[j][b];
      }
      return v + (a == b ? r[a] : 0.0);
    }));
    List<List<double>> si;
    if (m == 1) {
      si = [[1 / s[0][0]]];
    } else {
      final det = s[0][0] * s[1][1] - s[0][1] * s[1][0];
      si = [[s[1][1] / det, -s[0][1] / det], [-s[1][0] / det, s[0][0] / det]];
    }
    final k = List.generate(_n, (i) => List.generate(m, (b) {
      var v = 0.0;
      for (var a = 0; a < m; a++) {
        v += pht[i][a] * si[a][b];
      }
      return v;
    }));
    final xn = List.of(x);
    for (var i = 0; i < _n; i++) {
      for (var a = 0; a < m; a++) {
        xn[i] += k[i][a] * res[a];
      }
    }
    final ikh = List.filled(_n * _n, 0.0);
    for (var i = 0; i < _n; i++) {
      for (var j = 0; j < _n; j++) {
        var v = i == j ? 1.0 : 0.0;
        for (var a = 0; a < m; a++) {
          v -= k[i][a] * h[a][j];
        }
        ikh[i * _n + j] = v;
      }
    }
    final pn = _mm(_mm(ikh, p), _tr(ikh));
    for (var i = 0; i < _n; i++) {
      for (var j = 0; j < _n; j++) {
        var v = 0.0;
        for (var a = 0; a < m; a++) {
          v += k[i][a] * r[a] * k[j][a];
        }
        pn[i * _n + j] += v;
      }
    }
    _sym(pn);
    _clampState(xn);
    return (xn, pn);
  }

  static List<double> _row(int i, [double v = 1]) => List.filled(_n, 0.0)..[i] = v;

  /// 單步預測（也用在重播）
  (List<double>, List<double>) _step(List<double> x0, List<double> p0, double dt, double vWheel, double yawRate,
      double pitchRate, bool standstill, bool reverse, double? dmPitch) {
    var x = List.of(x0);
    var p = List.of(p0);
    if (standstill) {
      const qz = [1e-8, 1e-8, 1e-8, 1e-8, 1e-8, 1e-7, 1e-7, 1e-10, 1e-10];
      for (var i = 0; i < _n; i++) {
        p[i * _n + i] += qz[i] * dt;
      }
      return joseph(x, p, [_row(iBgZ), _row(iBgY)], [yawRate - x[iBgZ], pitchRate - x[iBgY]], [0.005 * 0.005, 0.005 * 0.005]);
    }
    final yaw0 = x[iYaw], pitch0 = x[iPitch], sv = x[iScale], bv = x[iOffset];
    final vTrue = vWheel.abs() > 0.1 ? sv * vWheel + (reverse ? -bv : bv) : 0.0;
    final dYaw = (yawRate - x[iBgZ]) * dt, dPitch = (pitchRate - x[iBgY]) * dt;
    final yawMid = wrapAngle(yaw0 + 0.5 * dYaw), pitchMid = _clip(pitch0 + 0.5 * dPitch, -0.45, 0.45);
    final cy = math.cos(yawMid), sy = math.sin(yawMid), cp = math.cos(pitchMid), sp = math.sin(pitchMid);
    x[iE] += vTrue * cp * sy * dt;
    x[iN] += vTrue * cp * cy * dt;
    x[iU] += vTrue * sp * dt;
    x[iYaw] = wrapAngle(yaw0 + dYaw);
    x[iPitch] = _clip(pitch0 + dPitch, -0.45, 0.45);

    final f = List.filled(_n * _n, 0.0);
    for (var i = 0; i < _n; i++) {
      f[i * _n + i] = 1;
    }
    f[iE * _n + iYaw] = vTrue * cp * cy * dt;
    f[iN * _n + iYaw] = -vTrue * cp * sy * dt;
    f[iE * _n + iPitch] = -vTrue * sp * sy * dt;
    f[iN * _n + iPitch] = -vTrue * sp * cy * dt;
    f[iU * _n + iPitch] = vTrue * cp * dt;
    if (vWheel.abs() > 0.1) {
      f[iE * _n + iScale] = vWheel * cp * sy * dt;
      f[iN * _n + iScale] = vWheel * cp * cy * dt;
      f[iU * _n + iScale] = vWheel * sp * dt;
      final sb = reverse ? -1.0 : 1.0;
      f[iE * _n + iOffset] = sb * cp * sy * dt;
      f[iN * _n + iOffset] = sb * cp * cy * dt;
      f[iU * _n + iOffset] = sb * sp * dt;
    }
    f[iYaw * _n + iBgZ] = -dt;
    f[iPitch * _n + iBgY] = -dt;

    final dist = vTrue.abs() * dt;
    final qxy = math.pow(0.015 * dist, 2) + math.pow(0.02 * dt, 2);
    final qu = math.pow(0.010 * dist, 2) + math.pow(0.015 * dt, 2);
    final q = [qxy, qxy, qu, 0.008 * 0.008 * dt, 0.006 * 0.006 * dt, 1e-8 * dt, 1e-8 * dt, 4e-10 * dt, 2.5e-9 * dt];
    p = _mm(_mm(f, p), _tr(f));
    for (var i = 0; i < _n; i++) {
      p[i * _n + i] += q[i].toDouble();
    }
    _sym(p);
    if (dmPitch != null && dmPitch.isFinite) {
      final d = 1.2 * math.pi / 180;
      (x, p) = joseph(x, p, [_row(iPitch)], [wrapAngle(dmPitch - x[iPitch])], [d * d]);
    }
    return (x, p);
  }

  /// 20 Hz 預測：[t] comma 時間（秒），角速度 / 姿態為裝置座標（[valid] false = 姿態不可用，只靠零偏）
  void predict(double t, {double? wx, double? wy, double? wz, double? roll, double? pitch, double? yaw, required bool valid, required InsCar car}) {
    final last = lastPredictT;
    lastPredictT = t;
    if (!valid) lastInvalidT = t;
    if (last == null) return;
    final dt = t - last;
    if (!(dt > minDt && dt < maxDt) || !initialized) return;
    double yawRate, pitchRate;
    double? dmPitch;
    if (valid && wx != null && wy != null && wz != null) {
      final w = _m3Vec(calib, wx, wy, wz);
      yawRate = w.$3;
      pitchRate = w.$2;
      dmPitch = roll != null && pitch != null && yaw != null ? carPitch(roll, pitch, yaw) : null;
    } else {
      yawRate = x[iBgZ];
      pitchRate = x[iBgY];
    }
    final vAbs = car.vEgo.isFinite ? car.vEgo.abs() : 0.0;
    final vWheel = car.standstill ? 0.0 : (car.reverse ? -vAbs : vAbs);
    var vEst = x[iScale] * vWheel + (car.reverse ? -x[iOffset] : x[iOffset]);
    if (car.standstill) vEst = 0;
    final st = _step(x, p, dt, vWheel, yawRate, pitchRate, car.standstill, car.reverse, dmPitch);
    x = st.$1;
    p = st.$2;
    final yrc = yawRate - x[iBgZ];
    lastSpeed = vEst;
    lastYawRateCorr = yrc;
    lastA = car.aEgo;
    lastStandstill = car.standstill;
    lastReverse = car.reverse;
    lastVWheel = vWheel.abs();
    hist.add(_Hist(t, List.of(x), List.of(p), dt, vWheel, vEst, car.aEgo, yawRate, yrc, pitchRate, car.standstill, car.reverse, dmPitch));
    while (hist.length > ringSize) {
      hist.removeAt(0);
    }
    altHist.add((t, x[iU]));
    while (altHist.isNotEmpty && t - altHist.first.$1 > altWindowS) {
      altHist.removeAt(0);
    }
  }

  /// 歷史在 [q] 時刻的 (車速, 加速度, 航向, 修正後偏航率, 靜止, 倒車)
  (double, double, double, double, bool, bool)? _interp(double q) {
    if (hist.length < 2 || q < hist.first.t || q > hist.last.t) return null;
    for (var i = hist.length - 1; i > 0; i--) {
      final e0 = hist[i - 1], e1 = hist[i];
      if (e0.t <= q && q <= e1.t) {
        final al = (q - e0.t) / math.max(e1.t - e0.t, 1e-6);
        return (
          e0.vEst + al * (e1.vEst - e0.vEst),
          e0.a + al * (e1.a - e0.a),
          wrapAngle(e0.x[iYaw] + al * wrapAngle(e1.x[iYaw] - e0.x[iYaw])),
          e0.yawRateCorr + al * (e1.yawRateCorr - e0.yawRateCorr),
          e0.standstill || e1.standstill,
          e0.reverse || e1.reverse,
        );
      }
    }
    return null;
  }

  /// Candy 的延遲自學（加減速車速對齊、轉彎航向對齊）；只記錄
  void _learnLatency(InsGps g, double hAcc) {
    if (hAcc > 8.0 || hist.length < 4) return;
    var tau = latLearn.latency;
    final k = _interp(g.t - tau);
    if (k == null || k.$5 || k.$6) return;
    final spd = g.speed, sAcc = g.speedAcc;
    if (spd != null && spd > 3 && sAcc != null && sAcc > 0 && sAcc <= 0.4 && k.$2.abs() >= 0.6) {
      final d = (k.$1 - spd) / k.$2;
      if (d.abs() < InsLatencyLearner.maxStep) {
        final sv = math.max(sAcc, 0.12);
        latLearn.update(tau + d, math.pow(sv / k.$2.abs(), 2) + 0.025 * 0.025);
        tau = latLearn.latency;
      }
    }
    final b = g.bearingDeg, bAcc = g.bearingAcc;
    if (headingInit && b != null && spd != null && spd > 5 && bAcc != null && bAcc > 0 && bAcc < 5 && k.$4.abs() >= 0.08) {
      final k2 = _interp(g.t - tau);
      if (k2 != null && k2.$4.abs() >= 0.08) {
        final d = wrapAngle(k2.$3 - wrapAngle(b * math.pi / 180)) / k2.$4;
        if (d.abs() < InsLatencyLearner.maxStep) {
          final sy = math.max(bAcc, 0.5) * math.pi / 180;
          latLearn.update(tau + d, math.pow(sy / k2.$4.abs(), 2) + 0.025 * 0.025);
        }
      }
    }
  }

  (List<double>, List<double>, bool, bool) _applyGps(List<double> x0, List<double> p0, InsGps g, double hAcc, double vAcc, _Hist? he) {
    var x = x0, p = p0;
    final enu = frame!.toEnu(g.lat, g.lon, g.alt ?? 0);
    if (g.usePosition) {
      final ix = enu.$1 - x[iE], iy = enu.$2 - x[iN];
      final dist = math.sqrt(ix * ix + iy * iy);
      final r = math.pow(math.max(hAcc, 0.05), 2).toDouble();
      final s00 = p[iE * _n + iE] + r, s01 = p[iE * _n + iN], s11 = p[iN * _n + iN] + r;
      final det = s00 * s11 - s01 * s01;
      final maha = (ix * ix * s11 - 2 * ix * iy * s01 + iy * iy * s00) / det;
      if (maha > gate2d && dist > 8.0) return (x0, p0, false, false);
      (x, p) = joseph(x, p, [_row(iE), _row(iN)], [ix, iy], [r, r]);
    }
    if (g.alt != null && g.alt!.isFinite && vAcc > 0 && vAcc < 100) {
      final ru = math.pow(1.5 * math.max(vAcc, 0.2), 2).toDouble();
      final res = enu.$3 - x[iU];
      if (res.abs() < math.max(3 * math.sqrt(p[iU * _n + iU] + ru), 15.0)) {
        (x, p) = joseph(x, p, [_row(iU)], [res], [ru]);
      }
    }
    final wasStill = he?.standstill ?? lastStandstill, wasRev = he?.reverse ?? lastReverse;
    final vRaw = he?.vWheel.abs() ?? lastVWheel, yr = he?.yawRateCorr ?? lastYawRateCorr, a = he?.a ?? lastA;
    final b = g.bearingDeg, bAcc = g.bearingAcc, spd = g.speed;
    if (b != null && spd != null && bAcc != null && spd > 5 && bAcc > 0 && bAcc < 10 && !wasRev) {
      final br = wrapAngle(b * math.pi / 180);
      final hr = math.pow(math.max(bAcc, 0.5) * math.pi / 180, 2).toDouble();
      if (!headingInit) {
        x = List.of(x)..[iYaw] = br;
        p = List.of(p)..[iYaw * _n + iYaw] = hr;
        headingInit = true;
      } else {
        (x, p) = joseph(x, p, [_row(iYaw)], [wrapAngle(br - x[iYaw])], [hr]);
      }
    }
    var off = false;
    final sAcc = g.speedAcc;
    if (spd != null && sAcc != null && sAcc > 0 && sAcc <= 0.5 && hAcc <= 5.0 && !wasStill && !wasRev &&
        vRaw >= 10.0 && yr.abs() <= 0.05 && a.abs() <= 0.5) {
      final pred = x[iScale] * vRaw + x[iOffset];
      final res = spd - pred;
      if (res.abs() < 0.15 * vRaw) {
        final h = List.filled(_n, 0.0)..[iScale] = vRaw..[iOffset] = 1.0;
        (x, p) = joseph(x, p, [h], [res], [math.pow(math.max(sAcc, 0.15) * 2, 2).toDouble()]);
        off = true;
      }
    }
    return (x, p, true, off);
  }

  /// GPS 更新：'init' / 'ok' / 'rej' / 'reset' / 'bad'
  String updateGps(InsGps g) {
    var hAcc = g.hAcc;
    final va = g.vAcc;
    if (!(hAcc.isFinite && hAcc > 0)) {
      if (va != null && va.isFinite && va > 0) {
        hAcc = math.sqrt(3) * va;
      } else {
        return 'bad';
      }
    }
    final vAcc = va != null && va.isFinite && va > 0 ? va : 2 * hAcc;
    if (!(hAcc < 1500) || !g.lat.isFinite || !g.lon.isFinite || g.lat.abs() > 90 || g.lon.abs() > 180) return 'bad';
    final bOk = g.bearingDeg != null && g.speed != null && g.speed! > 5;
    final bAcc0 = g.bearingAcc != null && g.bearingAcc! > 0 ? g.bearingAcc! : 10.0;
    if (!initialized || frame == null) {
      if (!g.usePosition) return 'bad';
      frame = EnuFrame(g.lat, g.lon, g.alt ?? 0);
      x[iE] = x[iN] = x[iU] = 0;
      p[iE * _n + iE] = hAcc * hAcc;
      p[iN * _n + iN] = hAcc * hAcc;
      p[iU * _n + iU] = g.alt == null ? 1e4 : vAcc * vAcc;
      if (bOk) {
        x[iYaw] = wrapAngle(g.bearingDeg! * math.pi / 180);
        p[iYaw * _n + iYaw] = math.pow(bAcc0 * math.pi / 180, 2).toDouble();
        headingInit = true;
      }
      initialized = true;
      lastGpsT = g.t;
      rejects = 0;
      hist.clear();
      altHist.clear();
      return 'init';
    }
    _learnLatency(g, hAcc);
    final target = g.t - g.latency;
    int? mi;
    for (var i = hist.length - 1; i >= 0; i--) {
      if (hist[i].t <= target) {
        mi = i;
        break;
      }
    }
    final he = mi == null ? null : hist[mi];
    var xt = List.of(he?.x ?? x), pt = List.of(he?.p ?? p);
    final enu = frame!.toEnu(g.lat, g.lon, g.alt ?? xt[iU] + frame!.alt0);
    final dist = math.sqrt(math.pow(enu.$1 - xt[iE], 2) + math.pow(enu.$2 - xt[iN], 2));
    if (g.usePosition) posErr = dist;
    String result;
    if (g.usePosition && (dist > resetDistM || rejects >= maxRejects)) {
      var e = enu;
      if (math.sqrt(e.$1 * e.$1 + e.$2 * e.$2) > 50000) {
        frame = EnuFrame(g.lat, g.lon, g.alt ?? xt[iU] + frame!.alt0);
        e = (0.0, 0.0, 0.0);
      }
      xt[iE] = e.$1;
      xt[iN] = e.$2;
      if (g.alt != null) xt[iU] = e.$3;
      pt[iE * _n + iE] = hAcc * hAcc;
      pt[iN * _n + iN] = hAcc * hAcc;
      if (g.alt != null) pt[iU * _n + iU] = vAcc * vAcc;
      if (bOk) {
        xt[iYaw] = wrapAngle(g.bearingDeg! * math.pi / 180);
        pt[iYaw * _n + iYaw] = math.pow(bAcc0 * math.pi / 180, 2).toDouble();
        headingInit = true;
      }
      rejects = 0;
      result = 'reset';
    } else {
      final r = _applyGps(xt, pt, g, hAcc, vAcc, he);
      if (!r.$3) {
        rejects++;
        return 'rej';
      }
      xt = r.$1;
      pt = r.$2;
      if (r.$4) offsetSamples++;
      rejects = 0;
      result = 'ok';
    }
    if (mi != null) {
      hist[mi].x = List.of(xt);
      hist[mi].p = List.of(pt);
      var xc = xt, pc = pt;
      for (var j = mi + 1; j < hist.length; j++) {
        final e = hist[j];
        (xc, pc) = _step(xc, pc, e.dt, e.vWheel, e.yawRate, e.pitchRate, e.standstill, e.reverse, e.dmPitch);
        e.x = List.of(xc);
        e.p = List.of(pc);
      }
      x = xc;
      p = pc;
    } else {
      x = xt;
      p = pt;
    }
    if (g.usePosition) lastGpsT = g.t;
    return result;
  }

  double get hStd => math.sqrt(math.max(p[iE * _n + iE] + p[iN * _n + iN], 0) * 0.5);
  double get vStd => math.sqrt(math.max(p[iU * _n + iU], 0));
  bool get valid => initialized && headingInit && hStd < maxValidPosStd;

  /// 最後一筆姿態推算離現在超過這麼久（s）→ 姿態斷了，不給選層用的高度變化（20 Hz，正常 0.05 s）
  static const d15StaleS = 0.5;

  /// 選層用的 15 秒高度變化（m）與原因（2026-12-17）：
  /// ok：可以投；no_init：還沒用 GPS 初始化；stale：姿態超過 [d15StaleS] 沒進來（斷了 / 中斷剛結束）；
  /// short：歷史不到 12 秒（剛開始 / 中斷 / 重置後）；pose_bad：15 秒窗內有姿態不可用的推算——值照給（記錄用），不投
  (double?, String) voteD15(double tNow) {
    if (!initialized) return (null, 'no_init');
    final lp = lastPredictT;
    if (lp == null || tNow - lp > d15StaleS) return (null, 'stale');
    final d = state(tNow)?.d15;
    if (d == null || !d.isFinite) return (null, 'short');
    final inv = lastInvalidT;
    if (inv != null && altHist.isNotEmpty && inv >= altHist.first.$1) return (d, 'pose_bad');
    return (d, 'ok');
  }

  /// 輸出：推算到 [tNow]（comma 時間，秒；延遲補正，最多往後推 1 秒）
  InsState? state(double tNow) {
    final t0 = lastPredictT;
    final fr = frame;
    if (!initialized || fr == null) return null;
    final ext = t0 == null ? 0.0 : _clip(tNow - t0, 0, 1.0);
    final v = lastSpeed, yr = lastYawRateCorr;
    final yawMid = x[iYaw] + 0.5 * yr * ext, pitch = x[iPitch];
    final e = x[iE] + v * math.cos(pitch) * math.sin(yawMid) * ext;
    final n = x[iN] + v * math.cos(pitch) * math.cos(yawMid) * ext;
    final u = x[iU] + v * math.sin(pitch) * ext;
    final g = fr.toGeo(e, n, u);
    final gl = lastGpsT;
    double? d15;
    if (altHist.isNotEmpty && altHist.last.$1 - altHist.first.$1 >= 12.0) d15 = x[iU] - altHist.first.$2;
    final hd = (wrapAngle(x[iYaw] + yr * ext) * 180 / math.pi) % 360;
    return InsState(
      valid: valid, lat: g.$1, lon: g.$2, alt: g.$3, u: u, speed: v,
      headingDeg: hd < 0 ? hd + 360 : hd, pitchDeg: pitch * 180 / math.pi, hStd: hStd, vStd: vStd,
      headingStdDeg: math.sqrt(math.max(p[iYaw * _n + iYaw], 0)) * 180 / math.pi,
      gradePct: math.tan(pitch) * 100, d15: d15,
      dropoutS: gl == null ? double.infinity : math.max(0, (t0 ?? tNow) - gl), extS: ext,
    );
  }
}
