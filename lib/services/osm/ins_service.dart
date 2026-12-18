// 慣性導航服務（2026-12-17，依使用者「訂閱後加入candy的慣性導航」「注意延遲補正」「處理排序問題」）
//
// 把 comma 姿態（pose.dart）、carState（cereal_adapter）、外參（liveCalibration）、手機 GPS（osm_exp_service）
// 餵給 InsFuser（ins_fuser.dart，移植自 Candy 的 gps_ins_fuser.py），只記錄（exp.ins）和顯示，不參與選層判斷。
//
// 時間軸：全部用 comma 的 logMonoTime（秒）。
//   姿態、carState 本身就有 logMonoTime。
//   手機 GPS 沒有 → 收到時間換成 comma 時間（PoseService.commaNowS：手機單調時鐘 − 最小時鐘差），
//   量測時間 = 換算後的收到時間 − 定位時間戳延遲（收到時間 − Position.timestamp，0～2 秒）− opview 學到的額外延遲
//   （osm_learn.dart LagLearner，和 opview 的 GPS 融合 EKF 用同一個值）。
//   輸出時再從最後一筆姿態往後推算到「現在的 comma 時間」（姿態傳到手機的延遲，最多 1 秒）。
// 排序：carState 同姿態，用 MonoGate 丟掉重複 / 亂序；姿態時間點的車速取前後兩筆 carState 內插（最多沿用 1 秒前的）。
//   carState 斷超過 1 秒：這段不推算，恢復時當作中斷（放大位置不確定度、清歷史）。
// GPS 凍住（12/16 實車 log：高度常 20～120 秒不變）：高度和上一筆完全一樣 → 不用高度；
//   行進中（> 2 m/s）經緯度和上一筆完全一樣 → 不用位置。兩個都凍住 → 整筆不用，慣導自己推算。
// 2026-12-17（依使用者「Gps高度就不要拿來用了」）：預設完全不用 GPS 高度（[useGpsAlt] = false，和 Candy 不同）。
//   高度只靠 comma 俯仰 × 車速推算，u / d15 / grade 是相對高度變化（不是海拔）；凍住偵測照樣記錄。
// 2026-12-17（依使用者「照做並推送跑 ci」）：[heightD15] 給上下重疊選層投票（osm_ground.dart ④），姿態斷了 / 重置 / 不可用不給。
import 'dart:math' as math;

import 'package:opview/services/osm/ins_fuser.dart';
import 'package:opview/services/osm/pose.dart';

class InsService {
  InsService._();
  static final instance = InsService._();

  final fuser = InsFuser();
  /// GPS 高度要不要拿來修正慣導高度（2026-12-17 起不用）
  bool useGpsAlt = false;
  /// carState 的順序檢查（送出頻率不固定，不估算掉幾筆）
  final carGate = MonoGate();
  final _cars = <(int, InsCar)>[];
  /// 姿態到了但沒有可用的 carState（次數）
  int noCar = 0;
  int? _noCarFromNs;
  int predicts = 0;

  // GPS 統計
  int gpsN = 0, gpsInit = 0, gpsOk = 0, gpsRej = 0, gpsReset = 0, gpsBad = 0, gpsStale = 0, gpsNoClock = 0;
  int altFrozenN = 0, posFrozenN = 0, bothFrozenN = 0;
  bool altFrozen = false, posFrozen = false;
  double? _lastAlt, _lastLat, _lastLon;
  /// 最近一筆 GPS 套用的延遲（秒）
  double? latencyUsed;
  String? lastResult;

  void reset() {
    fuser.reset();
    carGate.reset();
    _cars.clear();
    noCar = predicts = 0;
    _noCarFromNs = null;
    gpsN = gpsInit = gpsOk = gpsRej = gpsReset = gpsBad = gpsStale = gpsNoClock = 0;
    altFrozenN = posFrozenN = bothFrozenN = 0;
    altFrozen = posFrozen = false;
    _lastAlt = _lastLat = _lastLon = latencyUsed = null;
    lastResult = null;
  }

  /// 姿態那邊整段重來（換 comma / comma 重開機）：濾波器重來，GPS 統計保留
  void onPoseReset() {
    fuser.reset();
    carGate.reset();
    _cars.clear();
    _noCarFromNs = null;
  }

  void onPoseGap(double gapS) {
    fuser.onGap(gapS);
    _noCarFromNs = null;
  }

  static double? _d(dynamic v) => v is num && v.isFinite ? v.toDouble() : null;

  /// liveCalibration（Candy 分支是 extrinsicsCalibration，opview 已經用別名收）的 rpyCalib
  void onCalib(dynamic rpy) {
    if (rpy is! List || rpy.length < 3) return;
    final r = rpy.map(_d).toList();
    if (r.any((v) => v == null)) return;
    fuser.setCalib(r[0]!, r[1]!, r[2]!);
  }

  void onCarState(int? mono, Map<String, dynamic> data) {
    if (mono == null) return;
    final r = carGate.check(mono);
    if (!MonoGate.accepted(r)) return;
    if (r == 'jump') _cars.clear();
    final gear = data['gearShifter'];
    _cars.add((mono, InsCar(
      vEgo: _d(data['vEgo']) ?? 0, aEgo: _d(data['aEgo']) ?? 0, standstill: data['standstill'] == true,
      reverse: gear == 'reverse' || gear == 4)));
    while (_cars.length > 60) {
      _cars.removeAt(0);
    }
  }

  /// [mono] 那一刻的車速：前後兩筆內插；只有更舊的 → 沿用（最多 1 秒）；只有稍新的（≤ 0.1 秒）→ 用它
  InsCar? carAt(int mono) {
    if (_cars.isEmpty) return null;
    (int, InsCar)? before, after;
    for (var i = _cars.length - 1; i >= 0; i--) {
      if (_cars[i].$1 <= mono) {
        before = _cars[i];
        if (i + 1 < _cars.length) after = _cars[i + 1];
        break;
      }
    }
    if (before == null) {
      final f = _cars.first;
      return f.$1 - mono <= 100000000 ? f.$2 : null;
    }
    if (after == null) return mono - before.$1 <= 1000000000 ? before.$2 : null;
    final a = (mono - before.$1) / (after.$1 - before.$1);
    final b = before.$2, c = after.$2;
    return InsCar(vEgo: b.vEgo + a * (c.vEgo - b.vEgo), aEgo: b.aEgo + a * (c.aEgo - b.aEgo),
        standstill: b.standstill && c.standstill, reverse: b.reverse || c.reverse);
  }

  void onPose(int mono, {double? wx, double? wy, double? wz, double? roll, double? pitch, double? yaw, required bool valid}) {
    final car = carAt(mono);
    if (car == null) {
      noCar++;
      _noCarFromNs ??= mono;
      return;
    }
    final from = _noCarFromNs;
    if (from != null) {
      fuser.onGap((mono - from) / 1e9);
      _noCarFromNs = null;
    }
    fuser.predict(mono / 1e9, wx: wx, wy: wy, wz: wz, roll: roll, pitch: pitch, yaw: yaw, valid: valid, car: car);
    predicts++;
  }

  /// 手機 GPS（osm_exp_service 每筆時間戳有前進的定位都給）。[ageS] = 收到時間 − 定位時間戳，[extraLagS] = opview 學到的額外延遲
  String onGps({required double lat, required double lon, double? alt, required double acc, double? altAcc,
      double? heading, double? headingAcc, double? speed, double? speedAcc, required double ageS, double extraLagS = 0, int? arrivalUs}) {
    gpsN++;
    final t = PoseService.instance.commaNowS(atUs: arrivalUs);
    if (t == null) {
      gpsNoClock++;
      return lastResult = 'no_clock';
    }
    if (!ageS.isFinite || ageS > 2.0) {
      gpsStale++;
      return lastResult = 'stale';
    }
    final a = alt != null && alt.isFinite && alt != 0 ? alt : null;
    altFrozen = a != null && a == _lastAlt;
    if (a != null) _lastAlt = a;
    posFrozen = fuser.lastSpeed.abs() > 2.0 && lat == _lastLat && lon == _lastLon;
    _lastLat = lat;
    _lastLon = lon;
    if (altFrozen) altFrozenN++;
    if (posFrozen) posFrozenN++;
    if (posFrozen && (altFrozen || a == null || !useGpsAlt)) {
      bothFrozenN++;
      return lastResult = 'frozen';
    }
    final lat0 = ageS.clamp(0.0, 2.0) + extraLagS;
    latencyUsed = lat0;
    final hOk = heading != null && heading.isFinite && heading >= 0;
    final r = fuser.updateGps(InsGps(
      t: t, latency: lat0, lat: lat, lon: lon, alt: altFrozen || !useGpsAlt ? null : a, hAcc: acc,
      vAcc: altAcc != null && altAcc.isFinite && altAcc > 0 ? altAcc : null,
      bearingDeg: hOk ? heading : null,
      bearingAcc: headingAcc != null && headingAcc.isFinite && headingAcc > 0 ? headingAcc : null,
      speed: speed != null && speed.isFinite && speed >= 0 ? speed : null,
      speedAcc: speedAcc != null && speedAcc.isFinite && speedAcc > 0 ? speedAcc : null,
      usePosition: !posFrozen));
    switch (r) {
      case 'init':
        gpsInit++;
      case 'ok':
        gpsOk++;
      case 'rej':
        gpsRej++;
      case 'reset':
        gpsReset++;
      default:
        gpsBad++;
    }
    return lastResult = r;
  }

  /// 選層用的 15 秒高度變化（comma 俯仰 × 車速，m）與原因（2026-12-17，依使用者「照做並推送跑 ci」）：
  /// no_pose = 還沒有 comma 時間（沒訂到 livePose / deviceMotion），其他原因見 [InsFuser.voteD15]
  (double?, String) heightD15() {
    final t = PoseService.instance.commaNowS();
    return t == null ? (null, 'no_pose') : fuser.voteD15(t);
  }

  /// [heightD15] 這 15 秒窗實際涵蓋幾秒（2026-12-18，俯仰偏差學習算行駛距離用；歷史不到兩筆 = null）
  double? heightD15SpanS() {
    final h = fuser.altHist;
    return h.length < 2 ? null : h.last.$1 - h.first.$1;
  }

  /// 現在的輸出（推算到現在的 comma 時間）
  InsState? state() {
    final t = PoseService.instance.commaNowS();
    return t == null ? null : fuser.state(t);
  }

  /// 狀態列：慣導正在補 GPS（斷訊超過 2 秒、高度凍住）時才顯示
  String statusNote() {
    final s = state();
    if (s == null || !s.valid) return '';
    if (s.dropoutS > InsFuser.gpsTimeoutS && s.dropoutS.isFinite) return '｜慣導補位 ${s.dropoutS.round()} 秒（±${s.hStd.round()} m）';
    if (altFrozen && useGpsAlt) return '｜慣導補高度（GPS 高度凍住）';
    return '';
  }

  static double? _r(double? v, [int d = 1]) {
    if (v == null || !v.isFinite) return null;
    final m = math.pow(10, d);
    return (v * m).round() / m;
  }

  /// exp.ins（osm_exp_service 每筆 exp log）；[ekfLat] / [ekfLon] = opview EKF 的位置（比對用）
  Map<String, dynamic> log({double? ekfLat, double? ekfLon, double? gpsAlt}) {
    final s = state();
    double? dEkf;
    if (s != null && ekfLat != null && ekfLon != null) {
      final dy = (s.lat - ekfLat) * 111320.0, dx = (s.lon - ekfLon) * 111320.0 * math.cos(ekfLat * math.pi / 180);
      dEkf = math.sqrt(dx * dx + dy * dy);
    }
    final f = fuser;
    return {
      'init': f.initialized,
      if (s != null) ...{
        'ok': s.valid,
        'lat': _r(s.lat, 7), 'lon': _r(s.lon, 7), if (useGpsAlt) 'alt': _r(s.alt, 2), 'u': _r(s.u, 2),
        'hs': _r(s.hStd), 'vs': _r(s.vStd), 'hdg': _r(s.headingDeg), 'hdg_s': _r(s.headingStdDeg),
        'p': _r(s.pitchDeg, 2), 'grade': _r(s.gradePct), 'd15': _r(s.d15, 2), 'v': _r(s.speed, 2),
        'drop': s.dropoutS.isFinite ? _r(s.dropoutS) : null, 'ext_ms': (s.extS * 1000).round(),
        'd_ekf': _r(dEkf), if (gpsAlt != null && useGpsAlt) 'd_alt': _r(s.alt - gpsAlt, 2),
      },
      'gps_alt': useGpsAlt, 'pe': _r(f.posErr), 'scale': _r(f.x[iScale], 4), 'off': _r(f.x[iOffset], 3), 'off_n': f.offsetSamples,
      'bgz': _r(f.x[iBgZ], 5), 'bgy': _r(f.x[iBgY], 5),
      'lat_used': _r(latencyUsed, 3), 'lat_learn': _r(f.latLearn.latency, 3), 'lat_n': f.latLearn.samples,
      'gps': {'n': gpsN, 'init': gpsInit, 'ok': gpsOk, 'rej': gpsRej, 'reset': gpsReset, 'bad': gpsBad,
          'stale': gpsStale, 'no_clock': gpsNoClock, 'last': lastResult},
      'frz': {'alt': altFrozen, 'pos': posFrozen, 'alt_n': altFrozenN, 'pos_n': posFrozenN, 'both_n': bothFrozenN},
      'pred': predicts, 'no_car': noCar, 'car_ord': carGate.log(),
    };
  }
}
