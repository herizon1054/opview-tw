// comma 的車身姿態（2026-12-17，依使用者「pitch 能用嗎」→「先確認這兩個分支livePose的狀況 可行的話追加訂閱」）
//
// 來源：comma locationd 發的姿態訊息（IMU + 相機，不用 GPS），opview 多訂一個 service：
//   openpilot / dragonpilot 系（例：herizon1054/openpilot dplcc）叫 livePose；
//   upstream 新版改名 deviceMotion（例：Candy0707/openpilot update）。兩者 capnp 結構相同（@129），
//   欄位：orientationNED {x 滾轉, y 俯仰, z 偏航}（rad）、velocityDevice {x 前, y 右, z 下}（m/s，裝置座標）、
//   inputsOK / sensorsOK / posenetOK、每個量的 valid。約 20 Hz。
//   comma 端不認得的 service 會讓整個 /stream 回 500，所以 webrtcd_api.dart 依序試 livePose → deviceMotion → 不訂。
//
// 處理（PoseTrack）：
//   1. 裝置速度轉成往上的速度：v_up = −(R · v_dev).z，R = 姿態（只用滾轉、俯仰；偏航不影響垂直分量）
//      v_up = sinθ·vx − sinφ·cosθ·vy − cosφ·cosθ·vz（θ 俯仰、φ 滾轉；裝置裝歪的角度已包含在姿態裡）
//   2. 積分出相對高度 h（m）：只有 inputsOK、sensorsOK、orientationNED.valid、velocityDevice.valid 都成立才積分；
//      comma 時間（logMonoTime）間隔超過 [gapS] 或倒退 → 換一段（epoch + 1），高度從 0 重來
//   3. 15 秒高度變化 d15（同氣壓計：同一段、15 秒前那一筆前後 3 秒內要有資料）
//   只記錄，不參與選層判斷（等實車資料看雜訊、漂移再決定）。
//
// 排序（2026-12-17，依使用者「訂閱livepose注意頻寬延遲以及處理排序問題」，MonoGate）：
//   webrtc data channel 是可靠、照順序送的，正常不會亂序；但重連、comma 端重送、comma 重開機時 logMonoTime 會重複或倒退。
//   每筆先看 logMonoTime：和上一筆一樣 = 重複（丟掉）；比上一筆舊 = 亂序（丟掉）；倒退超過 5 秒 = comma 重開機（接受，整段重來）；
//   往前跳超過 1 秒 = 中斷（接受，積分換一段、慣導清掉歷史）；20 Hz 的姿態另外用間隔估算掉了幾筆。次數都寫進 log（exp.pose.ord）。
//   carState（慣導用車速）同樣處理（ins_service.dart）。丟掉的訊息不算延遲、不積分、不給慣導。
import 'dart:math' as math;

import 'package:opview/services/osm/ins_service.dart';

/// 依 logMonoTime 檢查順序：重複 / 亂序丟掉，中斷 / comma 重開機接受但要重來（見檔頭「排序」）
class MonoGate {
  MonoGate({this.nominalS, this.gapS = 1.0, this.jumpBackS = 5.0});
  /// 正常間隔（秒；20 Hz = 0.05）；null = 不估算掉了幾筆（carState 送出頻率不固定）
  final double? nominalS;
  final double gapS, jumpBackS;
  int? last;
  int ok = 0, dup = 0, ooo = 0, drop = 0, gap = 0, jump = 0;
  /// 最近一次中斷的長度（秒）
  double lastGapS = 0;

  /// 'first' / 'ok' / 'gap'（中斷後第一筆）/ 'jump'（comma 重開機）→ 接受；'dup' / 'ooo' → 丟掉
  String check(int mono) {
    final l = last;
    if (l == null) {
      last = mono;
      ok++;
      return 'first';
    }
    if (mono == l) {
      dup++;
      return 'dup';
    }
    if (mono < l) {
      if ((l - mono) / 1e9 > jumpBackS) {
        jump++;
        last = mono;
        ok++;
        return 'jump';
      }
      ooo++;
      return 'ooo';
    }
    final dt = (mono - l) / 1e9;
    last = mono;
    ok++;
    if (dt > gapS) {
      gap++;
      lastGapS = dt;
      return 'gap';
    }
    final nom = nominalS;
    if (nom != null) {
      final miss = (dt / nom).round() - 1;
      if (miss > 0) drop += miss;
    }
    return 'ok';
  }

  static bool accepted(String r) => r != 'dup' && r != 'ooo';

  Map<String, int> log() => {'ok': ok, if (dup > 0) 'dup': dup, if (ooo > 0) 'ooo': ooo, if (drop > 0) 'drop': drop,
      if (gap > 0) 'gap': gap, if (jump > 0) 'jump': jump};

  void reset() {
    last = null;
    ok = dup = ooo = drop = gap = jump = 0;
    lastGapS = 0;
  }
}

class PoseTrack {
  PoseTrack({this.gapS = 1.0, this.d15S = 15.0, this.keepS = 60.0, this.sampleS = 1.0});
  final double gapS, d15S, keepS, sampleS;

  int? _lastMonoNs;
  double? _lastT;
  double _h = 0;
  /// （手機時間, 相對高度）每 [sampleS] 秒一筆
  final _series = <(double, double)>[];
  int epoch = 0;
  /// 收到幾筆 / 其中可用幾筆
  int n = 0, nOk = 0;
  /// 最近一筆（記錄用）：裝置俯仰、滾轉（deg）、往上速度（m/s）、可不可用
  double? pitchDeg, rollDeg, vUp;
  bool lastOk = false;

  void reset() {
    _lastMonoNs = null;
    _lastT = null;
    _h = 0;
    _series.clear();
    epoch = 0;
    n = nOk = 0;
    pitchDeg = rollDeg = vUp = null;
    lastOk = false;
  }

  /// 往上的速度（m/s）：[pitch]、[roll]（rad），裝置座標速度 [vx] 前、[vy] 右、[vz] 下
  static double upVelocity(double pitch, double roll, double vx, double vy, double vz) =>
      math.sin(pitch) * vx - math.sin(roll) * math.cos(pitch) * vy - math.cos(roll) * math.cos(pitch) * vz;

  void _newEpoch() {
    epoch++;
    _h = 0;
    _series.clear();
  }

  /// 一筆姿態：[t] 手機時間（秒），[monoNs] comma 的 logMonoTime（ns；沒有就用手機時間）
  void add({required double t, int? monoNs, double? pitch, double? roll, double? vx, double? vy, double? vz, required bool ok}) {
    n++;
    final fin = [pitch, roll, vx, vy, vz].every((v) => v != null && v.isFinite);
    lastOk = ok && fin;
    if (fin) {
      pitchDeg = pitch! * 180 / math.pi;
      rollDeg = roll! * 180 / math.pi;
      vUp = upVelocity(pitch, roll, vx!, vy!, vz!);
    }
    final mono = monoNs ?? (t * 1e9).round();
    final prev = _lastMonoNs;
    if (!lastOk) return; // 不可用：不積分，也不更新時間（下一筆可用的間隔若超過 gapS 就換一段）
    nOk++;
    if (prev == null) {
      _lastMonoNs = mono;
      _lastT = t;
      if (_series.isEmpty) _series.add((t, _h));
      return;
    }
    final dt = (mono - prev) / 1e9;
    _lastMonoNs = mono;
    if (dt <= 0 || dt > gapS) {
      _newEpoch();
      _lastT = t;
      _series.add((t, _h));
      return;
    }
    _h += vUp! * dt;
    _lastT = t;
    if (_series.isEmpty || t - _series.last.$1 >= sampleS) {
      _series.add((t, _h));
      while (_series.isNotEmpty && t - _series.first.$1 > keepS) {
        _series.removeAt(0);
      }
    }
  }

  /// 有沒有新的可用資料（[maxAgeS] 秒內）
  bool fresh(double now, {double maxAgeS = 2}) => _lastT != null && now - _lastT! <= maxAgeS;

  /// 這一段的相對高度（m）；沒有新資料 = null
  double? h(double now) => fresh(now) ? _h : null;

  /// 15 秒高度變化（m；正 = 上升）。資料不夠 = null
  double? d15(double now) {
    final cur = h(now);
    if (cur == null || _series.isEmpty) return null;
    final target = _lastT! - d15S;
    (double, double)? best;
    for (final e in _series) {
      if ((e.$1 - target).abs() <= 3 && (best == null || (e.$1 - target).abs() < (best.$1 - target).abs())) best = e;
    }
    return best == null ? null : cur - best.$2;
  }
}

/// comma 姿態服務（單例）：cereal_adapter 收到 livePose / deviceMotion 時餵進來
class PoseService {
  PoseService._();
  static final instance = PoseService._();

  final track = PoseTrack();
  /// 姿態訊息的順序檢查（20 Hz）
  final gate = MonoGate(nominalS: 0.05);
  /// 實際收到的 service 名稱（livePose / deviceMotion）；null = 還沒收到（comma 端沒有或沒訂到）
  String? service;
  /// 最近一筆的 inputsOK / sensorsOK / posenetOK（記錄用）
  bool? inputsOK, sensorsOK, posenetOK;

  static double nowS() => DateTime.now().millisecondsSinceEpoch / 1000;

  // ── 延遲（2026-12-17，依使用者「訂閱的時候注意一下延遲問題」）──
  // 同 latency_tracker.dart：手機單調時鐘 − comma logMonoTime = 實際延遲 + 兩台時鐘固定差。取這段連線最小的差當基準，
  // 每筆比基準多出來的就是額外延遲（排隊、Wi-Fi 重傳、comma 忙碌）。兩台時鐘頻率誤差：每 10 秒把基準放寬 1 ms。
  final Stopwatch _clock = Stopwatch()..start();
  int? _minDeltaUs, _minAtUs;
  /// 最新一筆姿態的額外延遲（ms）；[takeMaxLagMs] 取上次之後最大的一筆
  int? lagMs;
  int _maxLagMs = 0;
  /// 兩筆姿態之間最大的到達間隔（ms，手機時鐘）；[takeMaxLagMs] 一併歸零
  int _maxGapMs = 0;
  int? _lastArrivalUs;

  /// 上次呼叫之後最大的額外延遲與最大到達間隔（ms），並歸零
  (int, int) takeMaxLag() {
    final r = (_maxLagMs, _maxGapMs);
    _maxLagMs = 0;
    _maxGapMs = 0;
    return r;
  }

  void _noteLatency(int monoNs, int? arrivalUs) {
    final t = arrivalUs ?? _clock.elapsedMicroseconds;
    final last = _lastArrivalUs;
    if (last != null) {
      final gap = (t - last) ~/ 1000;
      if (gap > _maxGapMs) _maxGapMs = gap;
    }
    _lastArrivalUs = t;
    final delta = t - monoNs ~/ 1000;
    var base = _minDeltaUs;
    if (base != null && _minAtUs != null) base += (t - _minAtUs!) ~/ 10000; // 每 10 秒放寬 1 ms
    if (base == null || delta < base) {
      _minDeltaUs = delta;
      _minAtUs = t;
      base = delta;
    }
    lagMs = (delta - base) ~/ 1000;
    if (lagMs! > _maxLagMs) _maxLagMs = lagMs!;
  }

  /// 現在的 comma 時間（秒，logMonoTime 的時間軸）：手機單調時鐘 − 基準差。還沒收到姿態 = null。
  /// 基準差含最小傳輸延遲（幾 ms），所以會比真正的 comma 時間早這麼多（慣導延遲補正用，誤差可忽略）
  double? commaNowS({int? atUs}) {
    final base = _minDeltaUs, at = _minAtUs;
    if (base == null || at == null) return null;
    final t = atUs ?? _clock.elapsedMicroseconds;
    return (t - (base + (t - at) ~/ 10000)) / 1e6;
  }

  void reset() {
    track.reset();
    gate.reset();
    InsService.instance.onPoseReset();
    service = null;
    inputsOK = sensorsOK = posenetOK = null;
    _minDeltaUs = _minAtUs = lagMs = _lastArrivalUs = null;
    _maxLagMs = _maxGapMs = 0;
  }

  static double? _d(dynamic v) => v is num && v.isFinite ? v.toDouble() : null;

  /// 一筆 cereal 訊息的 data（livePose / deviceMotion 結構相同）
  void apply(String type, Map<String, dynamic> data, {int? logMonoTime, double? now, int? arrivalUs}) {
    if (service != null && service != type) reset(); // 換了一台 comma / 分支
    service = type;
    String order = 'ok';
    if (logMonoTime != null) {
      order = gate.check(logMonoTime);
      if (!MonoGate.accepted(order)) return; // 重複 / 亂序：丟掉
      if (order == 'jump') {
        // comma 重開機：時鐘重來，延遲基準、積分、慣導歷史都要重來
        track.reset();
        _minDeltaUs = _minAtUs = null;
        InsService.instance.onPoseReset();
      }
      _noteLatency(logMonoTime, arrivalUs);
    }
    final o = data['orientationNED'], v = data['velocityDevice'], w = data['angularVelocityDevice'];
    final om = o is Map ? o : const {}, vm = v is Map ? v : const {}, wm = w is Map ? w : const {};
    inputsOK = data['inputsOK'] == true;
    sensorsOK = data['sensorsOK'] == true;
    posenetOK = data['posenetOK'] == true;
    final ok = inputsOK! && sensorsOK! && om['valid'] == true && vm['valid'] == true;
    track.add(t: now ?? nowS(), monoNs: logMonoTime, pitch: _d(om['y']), roll: _d(om['x']),
        vx: _d(vm['x']), vy: _d(vm['y']), vz: _d(vm['z']), ok: ok);
    // 慣導（ins_service.dart）：沒有 logMonoTime 就沒有時間軸，不給
    if (logMonoTime != null) {
      if (order == 'gap') InsService.instance.onPoseGap(gate.lastGapS);
      InsService.instance.onPose(logMonoTime,
          wx: _d(wm['x']), wy: _d(wm['y']), wz: _d(wm['z']),
          roll: _d(om['x']), pitch: _d(om['y']), yaw: _d(om['z']),
          valid: inputsOK! && sensorsOK! && om['valid'] == true && wm['valid'] == true);
    }
  }
}
