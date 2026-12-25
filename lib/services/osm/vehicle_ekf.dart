// 手機 GPS × comma 車速 / 轉向角速度 融合（2D EKF）— 2026-12-12 第一步：影子模式
//
// 2026-12-13 修正（實車 12/12 三趟 exp.jsonl）：EKF 位置固定落後 GPS 3～8 m（國道 12～19 m），
//   而且自己回報的位置標準差只有 2～3 m（過度自信）。原因：vEgo 比 GPS 車速少約 1～3%，原本沒有估車速比例，
//   推算雜訊又很小、GPS 的 R 用 accuracy²（Android 幾乎都回報 9.9 m → R≈100 m²），GPS 拉回的力道每秒只有約 1.5%，
//   於是固定的車速偏差變成固定的位置落後（偏差 ÷ 增益 ≈ 0.15 m/s ÷ 0.015 ≈ 10 m）。
//   改成 4 個狀態 [x, y, θ, s]：s = 車速比例（實際車速 = s × vEgo），由 GPS 位置與 GPS 車速（等速時）一起估；
//   GPS 位置的 R 改用 accuracy ÷ 1.5（Android accuracy 是 68% 圓半徑，不是每軸標準差）
//
// 2026-12-13 轉彎修正：直線時 EKF 與 GPS 航向只差約 1°，轉彎時差到 5～8°（最多十幾度），
//   手機 GPS bearing 在轉彎時延遲、跳動，原本 5～10° 的標準差讓它把航向往錯的方向拉。
//   改成轉彎時航向標準差放大 3 倍、低於 5 m/s 不用 GPS 航向（參考 openpilot 端 OSM 用 GPS 融合的做法，
//   獨立實作，沒有沿用其程式碼）。航向標準差跟位置精度連動的做法也實作了，但重播結果變差，預設關（見 EkfParams）
//
// 依「APK GPS 與 openpilot 感測器融合開發規格」實作，語言改用 Dart（OSM 判定、vEgo、egoYawRate、手機 GPS 都在 Dart 端，
// 寫 Kotlin 反而要多一道通道）。第一步只在 osm_exp_service.dart 旁邊算、寫進 osm_logs 比對，**不影響 E2E 判斷**。
//
// 狀態 [x, y, θ, s]：x 東、y 北（公尺，局部平面，以第一筆有效定位為原點，離原點 10 km 自動換原點）；
//   θ 航向（弧度，正北 0、順時針為正，與 GPS bearing 同方向）；s 車速比例（初始 1，限制 0.85～1.15）
// 預測（每 0.1 秒，osm_exp_service 的計時器）：x += s·v·sinθ·dt、y += s·v·cosθ·dt、θ += ω·dt
//   v = comma vEgo（沒連上用 GPS 車速）；ω = UIState.egoYawRate（模型 orientationRate，沒有時用方向盤角度推算；右轉為正 = 順時針為正）
//   dt 用單調時鐘（Stopwatch），上限 0.5 秒
// 更新（每筆手機 GPS）：
//   位置：R = max(accuracy ÷ 1.5, 3 m)²；與預測差 > 30 m 且 accuracy > 10 m → 略過，連續 3 筆略過 → 重設（保留已估的 s）
//     2026-12-14（v2.1.1）：另加馬氏距離把關，不管回報精度——行進中差 > 15 m 且 (ix²/(Pxx+R) + iy²/(Pyy+R)) > 4² → 也略過
//     （Android 精度常回報 9.9 m，原本 10 m 以下的跳點一律採用）；定位時間戳比收到時間舊超過 2 秒 → 不套用（原本當成 2 秒）
//   車速：vEgo > 5 m/s、最近 2 秒 vEgo 變化 < 0.5 m/s（等速，GPS 車速延遲不影響）→ GPS 車速 = s × vEgo，R = 0.3 m/s²
//   低速（vEgo ≤ 5 m/s）時 GPS 位置 / 航向更新不改 s（停車場、巷弄 GPS 飄移會把 s 拉歪）
//   航向：車速 > 5 m/s 且 GPS 有 bearing 才更新（角度環繞處理）；第一次直接採用
//     標準差 = headingAccuracy（下限 5°，沒有時 10°）；轉彎（定位前 1 秒內 |角速度| > 0.1 rad/s）時 × 3
//     （2026-12-13 轉彎修正，見下；另有跟位置精度連動的選項，預設關）
//   定位延遲（和規格不同，依 2026-12-10 實車 log 的定位延遲統計加上）：GPS 套用在「收到時間 − 延遲」那個時間點的狀態，
//     再用之後的車速 / 角速度重新推算到現在（保留最近 2.5 秒的推算步驟）。延遲 = 收到時間 − 定位時間戳（0～2 秒），
//     另可加 [EkfParams.extraLagSec]。實車 log 的定位延遲中位數只有 0.0～0.1 秒，但那是 Android 定位時間戳算的，
//     可能偏低；影子模式另外用 [estimateGpsLag] 比對 comma vEgo 與 GPS 車速的時間序列，反推真正的延遲
//     （等速直線時 GPS 延遲和位置偏移分不開，看「沿航向差」反推不出來；加減速時車速曲線才看得出落後幾秒）
//     2026-12-16：學習補償（osm_learn.dart）——連續 3 次可信估計才把額外延遲套到 [VehicleEkf.extraLagSec]（上限 1 秒），
//     推算紀錄保留時間 2.5 → 3.5 秒（定位延遲上限 2 秒 ＋ 額外 1 秒）；車速比例可以從上一趟保存的值開始（[VehicleEkf.initScale]）
// 靜止（v < 0.3 m/s）：位置與航向都不推算；位置已收斂（標準差 < 5 m）時也不採用 GPS 位置（停等紅燈時 GPS 飄移不會讓位置亂跑、車頭亂轉）
// GPS 斷訊：只靠推算，P 有上限（位置標準差 100 m、航向 180°），不會發散
// 執行緒：Dart 單一 isolate，GPS callback 與計時器不會同時執行，不需要規格裡的鎖（和規格不同）
import 'dart:math' as math;

/// 融合後的位置
class FusedLocation {
  const FusedLocation(this.lat, this.lon, this.bearingDeg, this.speedMs, this.timestampMs,
      {required this.posStdM, required this.headingStdDeg, required this.headingValid, this.speedScale = 1.0});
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
  /// 車速比例（實際車速 ≈ speedScale × vEgo）
  final double speedScale;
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
    this.speedScaleStd = 0.005,
    this.speedNoise = 0.1,
    this.lateralNoise = 0.3,
    this.yawRateStd = 0.02,
    this.yawRateRelStd = 0.10,
    this.noYawRateStd = 0.15,
    this.gpsMinSigma = 3.0,
    this.gpsAccToSigma = 1.5,
    this.headingMinSigmaDeg = 5.0,
    this.headingDefaultSigmaDeg = 10.0,
    this.headingMinSpeed = 5.0,
    this.headingAccBaseDeg = 0.0,
    this.headingAccPerM = 0.0,
    this.turnYawRate = 0.1,
    this.turnSigmaMult = 3.0,
    this.turnLookbackSec = 1.0,
    this.zuptSpeed = 0.3,
    this.reverseHdStdDeg = 30.0,
    this.outlierDistM = 30.0,
    this.outlierAccM = 10.0,
    this.outlierGateSigma = 4.0,
    this.outlierGateMinM = 15.0,
    this.resetAfterRejects = 3,
    this.maxDt = 0.5,
    this.maxPosStdM = 100.0,
    this.originResetM = 10000.0,
    this.historySec = 3.5,
    this.maxGpsAgeSec = 2.0,
    this.extraLagSec = 0.0,
    this.estimateScale = true,
    this.scaleInitStd = 0.03,
    this.scaleWalk = 0.003,
    this.scaleMin = 0.85,
    this.scaleMax = 1.15,
    this.gpsSpeedSigma = 0.3,
    this.gpsSpeedMinV = 5.0,
    this.gpsSpeedSteadySec = 2.0,
    this.gpsSpeedSteadyDv = 0.5,
  });
  /// 車速比例誤差（已由狀態 s 估計；這裡只剩估不到的短時間變化）→ 沿行進方向的推算雜訊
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
  /// GPS 位置標準差 = accuracy ÷ 這個（Android accuracy 是 68% 圓半徑 ≈ 1.5 倍每軸標準差）
  final double gpsAccToSigma;
  /// GPS 航向標準差（度）：有 headingAccuracy 時取 max(它, 下限)，沒有時用預設
  final double headingMinSigmaDeg, headingDefaultSigmaDeg;
  /// GPS 航向只在車速超過這個才採用（m/s）；低速時 GPS bearing 很跳
  final double headingMinSpeed;
  /// GPS 航向標準差也跟位置精度連動：[headingAccBaseDeg] + [headingAccPerM] × accuracy（度），和上面取大的。
  /// 預設關（0）：12/12 三趟重播設 5.7 + 1.15（accuracy 9.9 m 時 ≈ 17°），直線橫向偏移 p90 反而從 6.5 m 變 9.3 m；
  /// 但那批紀錄的角速度只記到 0.1 rad/s，小角速度都變 0，不公平。角速度改記到 0.001 後再用新紀錄重播決定要不要開
  final double headingAccBaseDeg, headingAccPerM;
  /// 轉彎：定位當下往前 [turnLookbackSec] 秒內 |角速度| 最大值超過 [turnYawRate]（rad/s）→ 航向標準差 × [turnSigmaMult]
  /// （轉彎時手機 GPS bearing 會延遲、跳動，會把 EKF 航向往錯的方向拉；這時主要靠角速度推算）
  final double turnYawRate, turnSigmaMult, turnLookbackSec;
  /// 靜止判斷（m/s）
  final double zuptSpeed;
  /// 倒車時航向標準差至少這麼大（度，2026-12-25）：停車場來回挪車後航向實測偏 40～50°，標準差卻只有 3°，
  /// 而 5 m/s 以下又不用 GPS 航向 → 拉不回來。放大後前進時靠 GPS 位置修正，收斂前來源切換會先退回 GPS（hd_std）
  final double reverseHdStdDeg;
  /// 異常值：和預測差距超過 [outlierDistM] 且 accuracy 超過 [outlierAccM] → 略過
  final double outlierDistM, outlierAccM;
  /// 異常值（馬氏距離，不看回報精度）：和預測差距超過 [outlierGateMinM] 且
  /// ix²/(Pxx+R) + iy²/(Pyy+R) > [outlierGateSigma]² → 略過（2026-12-14；0 = 關）
  final double outlierGateSigma, outlierGateMinM;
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
  /// 估車速比例 s（false = s 固定 1、比例雜訊回到 3%，等於修正前的 3 狀態；R 仍用 accuracy ÷ [gpsAccToSigma]）
  final bool estimateScale;
  /// s 的初始標準差、隨機漫步（1/√s）、上下限
  final double scaleInitStd, scaleWalk, scaleMin, scaleMax;
  /// GPS 車速量測：標準差（m/s）、最低車速、等速判斷（最近幾秒 vEgo 最大最小差 < 多少 m/s）
  final double gpsSpeedSigma, gpsSpeedMinV, gpsSpeedSteadySec, gpsSpeedSteadyDv;
}

/// 一筆 GPS 更新的結果（影子模式記錄 / 反推延遲用）
class EkfGpsResult {
  const EkfGpsResult({required this.accepted, required this.reset, required this.init,
      this.along = double.nan, this.cross = double.nan, this.dist = double.nan, this.headingUsed = false,
      this.lagSec = 0, this.speedUsed = false, this.turning = false, this.headingSigmaDeg = double.nan,
      this.stale = false, this.gated = false});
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
  /// GPS 車速有沒有拿來估車速比例
  final bool speedUsed;
  /// 定位當下在轉彎（航向權重已降低）
  final bool turning;
  /// 這筆 GPS 航向用的標準差（度；沒用航向 = NaN）
  final double headingSigmaDeg;
  /// 定位太舊（延遲 > [EkfParams.maxGpsAgeSec]）沒套用，也不算異常值
  final bool stale;
  /// 被馬氏距離把關擋下（[accepted] = false）
  final bool gated;
}

class _Step {
  _Step(this.t, this.dt, this.v, this.w, this.x, this.y, this.th, this.s, this.p);
  final double t, dt, v;
  final double? w;
  double x, y, th, s;
  List<double> p;
}

/// 4×4 共變異數（列優先）的索引：i*4+j
const _n = 4;

class VehicleEkf {
  VehicleEkf({this.params = const EkfParams()});
  final EkfParams params;

  GeoConverter? _geo;
  double _x = 0, _y = 0, _th = 0, _s = 1;
  /// 共變異數 4×4（列優先）：x, y, θ, s
  List<double> _p = List.filled(16, 0);
  bool _init = false;
  bool _headingValid = false;
  double? _lastT;
  double _lastV = 0;
  int _rejects = 0;
  final _hist = <_Step>[];

  bool get initialized => _init;
  double? _initT;
  /// 第一次初始化或上次重設到現在幾秒（[nowSec] 用同一個單調時鐘；還沒初始化 = 無限大）
  double secondsSinceInit(double nowSec) => _init && _initT != null ? nowSec - _initT! : double.infinity;
  bool get headingValid => _headingValid;
  /// 車速比例（實際車速 ≈ s × vEgo）
  double get speedScale => _s;

  // 2026-12-16 學習補償（osm_learn.dart）：跨行程保存的值，執行中可改
  /// 額外 GPS 延遲（秒）；預設 = [EkfParams.extraLagSec]。學習到的值在這裡套用（上限由呼叫端控制）
  late double extraLagSec = params.extraLagSec;
  /// 初始化（第一筆 GPS / reset 後）時車速比例的起始值與標準差；null 標準差 = [EkfParams.scaleInitStd]
  double initScale = 1.0;
  double? initScaleStd;
  double get speedScaleSigma => math.sqrt(_p[15]);

  void reset() {
    _geo = null;
    _x = _y = _th = 0;
    _s = initScale.clamp(params.scaleMin, params.scaleMax).toDouble();
    _p = List.filled(16, 0);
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
    return FusedLocation(lat, lon, _deg(_th), _lastV.abs() * _s, (t * 1000).round(),
        posStdM: math.sqrt(math.max(_p[0], _p[5])), headingStdDeg: math.sqrt(_p[10]) * 180 / math.pi,
        headingValid: _headingValid, speedScale: _s);
  }

  // ------------------------------------------------------------------ 預測
  /// comma 車速 [v]（m/s；倒車傳負值，2026-12-25：位置往車頭反方向推，航向照角速度）、角速度 [yawRate]（rad/s，順時針 = 右轉為正；null = 沒有來源）、單調時鐘 [nowSec]
  FusedLocation? predict(double v, double? yawRate, double nowSec) {
    final last = _lastT;
    _lastT = nowSec;
    _lastV = v.isFinite ? v : 0;
    if (!_init || last == null) return current(nowSec);
    final dt = (nowSec - last).clamp(0.0, params.maxDt).toDouble();
    if (dt <= 0) return current(nowSec);
    final w = yawRate != null && yawRate.isFinite ? yawRate : null;
    _step(dt, _lastV, w);
    _hist.add(_Step(nowSec, dt, _lastV, w, _x, _y, _th, _s, List.of(_p)));
    while (_hist.isNotEmpty && nowSec - _hist.first.t > params.historySec) {
      _hist.removeAt(0);
    }
    return current(nowSec);
  }

  /// 推算一步（改 _x/_y/_th/_p）
  void _step(double dt, double v, double? w) {
    if (v.abs() < params.zuptSpeed) return; // 靜止：位置、航向都不推算，P 也不增加
    final sn = math.sin(_th), c = math.cos(_th);
    final ve = _s * v;
    _x += ve * sn * dt;
    _y += ve * c * dt;
    _th = _wrap(_th + (w ?? 0) * dt);
    // F = I，F[0][2] = ve·cosθ·dt、F[1][2] = −ve·sinθ·dt、F[0][3] = v·sinθ·dt、F[1][3] = v·cosθ·dt
    final f = _eye();
    f[2] = ve * c * dt;
    f[6] = -ve * sn * dt;
    if (params.estimateScale) {
      f[3] = v * sn * dt;
      f[7] = v * c * dt;
    }
    final np = _mul(_mul(f, _p), _t(f));
    // Q：沿航向（車速誤差）＋橫向＋角速度＋車速比例漫步
    // 不估比例（estimateScale = false）時沿用修正前的 3% 比例雜訊
    final sss = params.estimateScale ? params.speedScaleStd : math.max(params.speedScaleStd, 0.03);
    final sd = (sss * ve.abs() + params.speedNoise) * dt;
    final sl = params.lateralNoise * math.sqrt(dt);
    final qa = sd * sd, ql = sl * sl;
    np[0] += qa * sn * sn + ql * c * c;
    np[5] += qa * c * c + ql * sn * sn;
    final qxy = (qa - ql) * sn * c;
    np[1] += qxy;
    np[4] += qxy;
    final sw = w == null ? params.noYawRateStd : params.yawRateStd + params.yawRateRelStd * w.abs();
    np[10] += (sw * dt) * (sw * dt);
    if (v < 0) {
      final sr = params.reverseHdStdDeg * math.pi / 180;
      np[10] = math.max(np[10], sr * sr);
    }
    if (params.estimateScale) np[15] += params.scaleWalk * params.scaleWalk * dt;
    _p = _sym(np);
    _capP();
  }

  // ------------------------------------------------------------------ 更新
  /// 手機 GPS：[accuracy] m；[bearing] 度（null = 沒有）；[headingAccuracy] 度（null / 0 = 沒有）；
  /// [speedMs] GPS 車速（沒連 comma 時判斷航向能不能用；等速時拿來估車速比例）；[ageSec] 收到時間 − 定位時間戳
  EkfGpsResult onGps(double lat, double lon, double accuracy, double? bearing, double nowSec,
      {double? headingAccuracy, double? speedMs, double ageSec = 0}) {
    if (!lat.isFinite || !lon.isFinite) return const EkfGpsResult(accepted: false, reset: false, init: false);
    // 倒車：GPS 航向是移動方向，和車頭相反，不採用
    if (_lastV <= -params.zuptSpeed) bearing = null;
    final acc = accuracy.isFinite && accuracy > 0 ? accuracy : 50.0;
    final sigma = math.max(acc / params.gpsAccToSigma, params.gpsMinSigma);
    // 2026-12-14：太舊的定位不套用（原本延遲只限制到 2 秒，舊定位會被當成 2 秒前的套上去）
    if (ageSec.isFinite && ageSec > params.maxGpsAgeSec) {
      return const EkfGpsResult(accepted: false, reset: false, init: false, stale: true);
    }
    final lag = (ageSec.isFinite ? ageSec : 0).clamp(0.0, params.maxGpsAgeSec).toDouble() + extraLagSec;
    if (!_init) {
      _initAt(lat, lon, sigma, acc, bearing, headingAccuracy, speedMs ?? _lastV, nowSec, lag: lag);
      return const EkfGpsResult(accepted: true, reset: false, init: true);
    }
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
        final ve = s0.v.abs() >= params.zuptSpeed ? s0.s * s0.v : 0.0;
        _x = s0.x - ve * math.sin(s0.th) * s0.dt;
        _y = s0.y - ve * math.cos(s0.th) * s0.dt;
        _th = _wrap(s0.th - (ve != 0 ? (s0.w ?? 0) * s0.dt : 0));
        _s = s0.s;
        _p = List.of(s0.p);
      } else {
        final st = _hist[k - 1];
        _x = st.x;
        _y = st.y;
        _th = st.th;
        _s = st.s;
        _p = List.of(st.p);
      }
    }
    final (zx, zy) = _geo!.toXY(lat, lon);
    final ix = zx - _x, iy = zy - _y;
    final dist = math.sqrt(ix * ix + iy * iy);
    final along = ix * math.sin(_th) + iy * math.cos(_th);
    final cross = ix * math.cos(_th) - iy * math.sin(_th);
    // 車速：comma vEgo（定位當下那一步推算用的）優先；沒有（0）時用 GPS 車速
    final vRef = k > 0 && k <= _hist.length ? _hist[k - 1].v : _lastV;
    final v = _lastV > 0 ? _lastV : _lastV <= -params.zuptSpeed ? -_lastV : (speedMs != null && speedMs.isFinite ? speedMs : 0.0);
    var accepted = true;
    var headingUsed = false;
    var speedUsed = false;
    final turning = _turning(tm);
    var hdSigmaDeg = double.nan;
    // 馬氏距離（每軸用 P + R，不算交叉項）：精度回報得再好，和預測差太多也不採用
    final r2 = sigma * sigma;
    final m2 = ix * ix / (_p[0] + r2) + iy * iy / (_p[5] + r2);
    // 靜止時不把關：GPS 位置本來就不採用（靜止鎖定），停等時 GPS 慢慢飄 15 m 以上不該累積成重設
    final gated = params.outlierGateSigma > 0 && v >= params.zuptSpeed && dist > params.outlierGateMinM &&
        m2 > params.outlierGateSigma * params.outlierGateSigma;
    if ((dist > params.outlierDistM && acc > params.outlierAccM) || gated) {
      accepted = false;
      _rejects++;
      if (_rejects >= params.resetAfterRejects) {
        _replay(k);
        // 重設位置與航向，保留已經估好的車速比例
        final s = _s, ps = _p[15], lv = _lastV;
        final tail = _hist.sublist(k); // 定位當下之後的推算步驟：重設後照樣推回現在
        reset();
        _lastV = lv;
        _initAt(lat, lon, sigma, acc, bearing, headingAccuracy, v, nowSec, lag: lag, tail: tail, scale: s, scaleVar: ps);
        return EkfGpsResult(accepted: true, reset: true, init: false, along: along, cross: cross, dist: dist, lagSec: lag);
      }
    } else {
      _rejects = 0;
      // 靜止且位置已收斂（標準差 < 5 m）：不採用 GPS 位置（停等時 GPS 飄移不讓位置移動，規格的「靜止鎖定」）
      final stillLocked = v < params.zuptSpeed && math.max(_p[0], _p[5]) < 25;
      // 低速（< gpsSpeedMinV）時 GPS 位置的飄移比推算誤差大，不拿來改車速比例（停車場 / 巷弄會把比例拉歪）
      final lowSpeed = vRef <= params.gpsSpeedMinV;
      if (!stillLocked) {
        _update([1, 0, 0, 0, 0, 1, 0, 0], [ix, iy], [sigma * sigma, sigma * sigma], freezeScale: lowSpeed);
      }
      if (bearing != null && bearing.isFinite && bearing >= 0 && v > params.headingMinSpeed) {
        final sh = _headingSigma(headingAccuracy, acc, turning: turning);
        hdSigmaDeg = sh * 180 / math.pi;
        if (!_headingValid) {
          _th = _rad(bearing);
          for (var i = 0; i < _n; i++) {
            _p[2 * _n + i] = 0;
            _p[i * _n + 2] = 0;
          }
          _p[10] = sh * sh;
          _headingValid = true;
        } else {
          _update([0, 0, 1, 0], [_wrap(_rad(bearing) - _th)], [sh * sh], freezeScale: lowSpeed);
        }
        headingUsed = true;
      }
      // GPS 車速 → 車速比例（只在等速時：GPS 車速有延遲，加減速時會被誤認成比例誤差）
      if (params.estimateScale && speedMs != null && speedMs.isFinite && speedMs > 0 &&
          vRef > params.gpsSpeedMinV && _steady(tm)) {
        _update([0, 0, 0, vRef], [speedMs - _s * vRef], [params.gpsSpeedSigma * params.gpsSpeedSigma]);
        speedUsed = true;
      }
      _s = _s.clamp(params.scaleMin, params.scaleMax).toDouble();
    }
    _replay(k);
    _maybeResetOrigin();
    return EkfGpsResult(accepted: accepted, reset: false, init: false, along: along, cross: cross, dist: dist,
        headingUsed: headingUsed, lagSec: lag, speedUsed: speedUsed, turning: turning, headingSigmaDeg: hdSigmaDeg,
        gated: gated);
  }

  /// 定位當下（[tm]）往前 [EkfParams.turnLookbackSec] 秒內有轉彎（|角速度| > [EkfParams.turnYawRate]）
  bool _turning(double tm) {
    for (var i = _hist.length - 1; i >= 0; i--) {
      final st = _hist[i];
      if (st.t > tm + 0.05) continue;
      if (tm - st.t > params.turnLookbackSec) break;
      final w = st.w;
      if (st.v.abs() >= params.zuptSpeed && w != null && w.abs() > params.turnYawRate) return true;
    }
    return false;
  }

  /// 定位當下（[tm]）之前 [EkfParams.gpsSpeedSteadySec] 秒內 vEgo 變化小
  bool _steady(double tm) {
    double? lo, hi;
    var span = 0.0;
    for (var i = _hist.length - 1; i >= 0; i--) {
      final st = _hist[i];
      if (st.t > tm + 0.05) continue;
      if (tm - st.t > params.gpsSpeedSteadySec) break;
      lo = lo == null ? st.v : math.min(lo, st.v);
      hi = hi == null ? st.v : math.max(hi, st.v);
      span = tm - st.t;
    }
    return lo != null && hi != null && span >= params.gpsSpeedSteadySec * 0.8 && hi - lo < params.gpsSpeedSteadyDv;
  }

  /// 2026-12-25：定位是 [lag] 秒前的位置，要先推到「現在」。原本直接當成現在的位置，之後每筆更新卻有補延遲，
  /// 高速上啟動時（0.8 秒 × 96 km/h ≈ 21 m）每筆都被馬氏距離擋掉、每 3 筆重設一次，永遠收斂不了。
  /// [tail] = 定位當下之後的推算步驟（重設時有）；沒有就用目前車速直線推。航向無效（低速）時不推。
  void _initAt(double lat, double lon, double sigma, double acc, double? bearing, double? headingAccuracy, double v,
      double nowSec, {double lag = 0, List<_Step> tail = const [], double? scale, double? scaleVar}) {
    _geo = GeoConverter(lat, lon);
    _x = _y = 0;
    _th = 0;
    _headingValid = false;
    var pth = math.pi * math.pi;
    if (bearing != null && bearing.isFinite && bearing >= 0 && v > params.headingMinSpeed) {
      _th = _rad(bearing);
      final sh = _headingSigma(headingAccuracy, acc);
      pth = sh * sh;
      _headingValid = true;
    }
    _p = List.filled(16, 0);
    _p[0] = _p[5] = sigma * sigma;
    _p[10] = pth;
    final sis = initScaleStd ?? params.scaleInitStd;
    _p[15] = params.estimateScale ? (scaleVar ?? sis * sis) : 0;
    if (scale != null) _s = scale;
    _init = true;
    _rejects = 0;
    _lastT ??= nowSec;
    _initT = nowSec;
    _hist.clear();
    if (!_headingValid || lag <= 0) return;
    if (tail.isNotEmpty) {
      _hist.addAll(tail);
      _replay(0);
    } else {
      _step(lag, _lastV > 0 ? _lastV : v, 0);
    }
  }

  /// 從第 [k] 步開始用記錄的車速 / 角速度重新推算到現在，並更新紀錄
  void _replay(int k) {
    for (var i = k; i < _hist.length; i++) {
      final st = _hist[i];
      _step(st.dt, st.v, st.w);
      st.x = _x;
      st.y = _y;
      st.th = _th;
      st.s = _s;
      st.p = List.of(_p);
    }
  }

  /// 一般的 Kalman 更新：[h] 是 m×4 量測矩陣（列優先），[innov] 量測差（m 個），[r] 各量測的變異數（對角）。
  /// [freezeScale]：這筆量測不改車速比例（低速時 GPS 位置飄移不能拿來估比例；Schmidt 更新，P 用 Joseph 形式）
  void _update(List<double> h, List<double> innov, List<double> r, {bool freezeScale = false}) {
    final m = innov.length;
    final p = _p;
    // PHᵀ（4×m）
    final pht = List<double>.filled(_n * m, 0);
    for (var i = 0; i < _n; i++) {
      for (var j = 0; j < m; j++) {
        var acc = 0.0;
        for (var l = 0; l < _n; l++) {
          acc += p[i * _n + l] * h[j * _n + l];
        }
        pht[i * m + j] = acc;
      }
    }
    // S = H P Hᵀ + R（m×m，m ≤ 2）
    final s = List<double>.filled(m * m, 0);
    for (var i = 0; i < m; i++) {
      for (var j = 0; j < m; j++) {
        var acc = 0.0;
        for (var l = 0; l < _n; l++) {
          acc += h[i * _n + l] * pht[l * m + j];
        }
        s[i * m + j] = acc + (i == j ? r[i] : 0);
      }
    }
    List<double> si;
    if (m == 1) {
      if (s[0].abs() < 1e-12) return;
      si = [1 / s[0]];
    } else {
      final det = s[0] * s[3] - s[1] * s[2];
      if (det.abs() < 1e-12) return;
      si = [s[3] / det, -s[1] / det, -s[2] / det, s[0] / det];
    }
    // K = PHᵀ S⁻¹（4×m）
    final kg = List<double>.filled(_n * m, 0);
    for (var i = 0; i < _n; i++) {
      for (var j = 0; j < m; j++) {
        var acc = 0.0;
        for (var l = 0; l < m; l++) {
          acc += pht[i * m + l] * si[l * m + j];
        }
        kg[i * m + j] = acc;
      }
    }
    if (freezeScale || !params.estimateScale) {
      for (var j = 0; j < m; j++) {
        kg[3 * m + j] = 0;
      }
    }
    final dx = List<double>.filled(_n, 0);
    for (var i = 0; i < _n; i++) {
      for (var j = 0; j < m; j++) {
        dx[i] += kg[i * m + j] * innov[j];
      }
    }
    _x += dx[0];
    _y += dx[1];
    _th = _wrap(_th + dx[2]);
    if (params.estimateScale) _s += dx[3];
    // Joseph 形式：P = (I − KH) P (I − KH)ᵀ + K R Kᵀ（K 有一列被設成 0 時也正確）
    final a = _eye();
    for (var i = 0; i < _n; i++) {
      for (var j = 0; j < _n; j++) {
        var acc = 0.0;
        for (var l = 0; l < m; l++) {
          acc += kg[i * m + l] * h[l * _n + j];
        }
        a[i * _n + j] -= acc;
      }
    }
    final np = _mul(_mul(a, p), _t(a));
    for (var i = 0; i < _n; i++) {
      for (var j = 0; j < _n; j++) {
        var acc = 0.0;
        for (var l = 0; l < m; l++) {
          acc += kg[i * m + l] * r[l] * kg[j * m + l];
        }
        np[i * _n + j] += acc;
      }
    }
    _p = _sym(np);
  }

  /// 離原點太遠：換原點（目前位置當新原點；紀錄裡的位置一起平移）
  void _maybeResetOrigin() {
    final g = _geo;
    if (g == null || math.sqrt(_x * _x + _y * _y) < params.originResetM) return;
    final (lat, lon) = g.toLatLon(_x, _y);
    final ng = GeoConverter(lat, lon);
    for (final st in _hist) {
      final (sl, so) = g.toLatLon(st.x, st.y);
      final (nx, ny) = ng.toXY(sl, so);
      st.x = nx;
      st.y = ny;
    }
    _geo = ng;
    _x = _y = 0;
  }

  /// 把第 [i] 個狀態的標準差限制在 [maxStd]（整列整欄一起縮放，保持正定）
  void _capState(int i, double maxStd) {
    final d = _p[i * _n + i];
    if (d <= maxStd * maxStd) return;
    final f = maxStd / math.sqrt(d);
    for (var j = 0; j < _n; j++) {
      _p[i * _n + j] *= f;
      _p[j * _n + i] *= f;
    }
  }

  void _capP() {
    _capState(0, params.maxPosStdM);
    _capState(1, params.maxPosStdM);
    _capState(2, math.pi);
    if (params.estimateScale) _capState(3, params.scaleInitStd);
  }

  /// GPS 航向標準差（弧度）：max(headingAccuracy 或預設, 基本值 + 每公尺精度)，轉彎時再乘倍數
  double _headingSigma(double? headingAccuracy, double acc, {bool turning = false}) {
    final fromHd = headingAccuracy != null && headingAccuracy.isFinite && headingAccuracy > 0
        ? math.max(headingAccuracy, params.headingMinSigmaDeg)
        : params.headingDefaultSigmaDeg;
    final fromAcc = params.headingAccBaseDeg + params.headingAccPerM * (acc.isFinite ? acc : 0);
    var deg = math.max(fromHd, fromAcc);
    if (turning) deg *= params.turnSigmaMult;
    return _rad(math.min(deg, 90));
  }

  static List<double> _eye() => [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];

  static List<double> _mul(List<double> a, List<double> b) {
    final r = List<double>.filled(16, 0);
    for (var i = 0; i < _n; i++) {
      for (var j = 0; j < _n; j++) {
        var acc = 0.0;
        for (var l = 0; l < _n; l++) {
          acc += a[i * _n + l] * b[l * _n + j];
        }
        r[i * _n + j] = acc;
      }
    }
    return r;
  }

  static List<double> _t(List<double> a) => [
        for (var i = 0; i < _n; i++)
          for (var j = 0; j < _n; j++) a[j * _n + i]
      ];

  /// 對稱化，對角線保持正值
  static List<double> _sym(List<double> p) {
    final r = List<double>.filled(16, 0);
    for (var i = 0; i < _n; i++) {
      for (var j = 0; j < _n; j++) {
        r[i * _n + j] = i == j ? p[i * _n + i] : (p[i * _n + j] + p[j * _n + i]) / 2;
      }
    }
    r[0] = math.max(r[0], 1e-6);
    r[5] = math.max(r[5], 1e-6);
    r[10] = math.max(r[10], 1e-9);
    r[15] = math.max(r[15], 0);
    return r;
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
  const GpsLagEstimate(this.lagSec, this.corr, this.n, this.egoStd, {this.sharp, this.maxLag = 2.0, this.step = 0.05});
  /// GPS 車速比 comma vEgo 落後幾秒（以「收到 GPS 的時間」為準；= 定位整體延遲）
  final double lagSec;
  /// 正規化互相關（0～1，越高越可信；< 0.8 不採用）
  final double corr;
  /// 用了幾筆 GPS
  final int n;
  /// 這段時間 vEgo 的標準差（m/s；車速沒變化時估不出來）
  final double egoStd;
  /// 峰值尖不尖（2026-12-18）：corr(最佳 τ) − max(corr(最佳 τ ± [sharpOffsetS]))；只記錄（log 的 lag_sharp），不拿來判斷。
  /// 車速接近一條斜線（上匝道加速、長下坡滑行）時整條相關曲線都約 1.0，這個值會接近 0。兩邊都超出搜尋範圍 = null
  final double? sharp;
  /// 搜尋範圍上限與間隔（LagLearner 用來判斷「估到邊界」）
  final double maxLag, step;

  static const sharpOffsetS = 0.3;

  /// 最佳 τ 落在搜尋上限（≥ maxLag − step）：真正的延遲可能更大，也可能是相關曲線太平、雜訊把峰值推到邊界
  bool get atEdge => lagSec >= maxLag - step - 1e-9;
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
  // 2026-12-18：每個 τ 的相關值（算峰值尖不尖用）
  final corrs = <(double, double)>[];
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
    corrs.add((tau, c));
    if (c > best) {
      best = c;
      bestTau = tau;
      bestStd = math.sqrt(sxx / ev.length);
    }
  }
  if (best < -1 || bestStd < minEgoStd) return null;
  double? side(double t) {
    if (t < -1e-9 || t > maxLag + 1e-9) return null;
    (double, double)? nb;
    for (final e in corrs) {
      if (nb == null || (e.$1 - t).abs() < (nb.$1 - t).abs()) nb = e;
    }
    return nb == null || (nb.$1 - t).abs() > step ? null : nb.$2;
  }
  final lo = side(bestTau - GpsLagEstimate.sharpOffsetS), hi = side(bestTau + GpsLagEstimate.sharpOffsetS);
  final nbMax = lo == null ? hi : hi == null ? lo : math.max(lo, hi);
  return GpsLagEstimate(bestTau, best, g.length, bestStd,
      sharp: nbMax == null ? null : best - nbMax, maxLag: maxLag, step: step);
}

/// 道路比對用的位置來源（2026-12-13 第二步，v2.1.0）：平常用 EKF，EKF 不可靠時自動退回手機 GPS，恢復後自動切回。
/// 有遲滯：切到 EKF 的條件比留在 EKF 嚴，避免在門檻附近來回切換。
/// 2026-12-14（v2.1.1，外部審查後）：
/// - 不只看 EKF 自己回報的標準差，也看這筆 GPS 和 EKF 預測差多遠（[update] 的 gpsDiffM）：
///   切到 EKF 要 ≤ max([enterDiffM], 3 × 位置標準差)，在用 EKF 時 > max([leaveDiffM], 3 × 位置標準差) 或 GPS 被當成異常值才算不可靠
/// - 連續 [confirmN] 筆才切：切到 EKF 要連續 N 筆都可靠；標準差或差距超標要連續 N 筆才退回。
///   EKF 沒輸出、剛初始化 / 重設、航向失效、定位逾時（[markStale]）立刻退回，不等
class EkfSourceSelector {
  EkfSourceSelector({
    this.warmupSec = 3.0,
    this.enterPosStdM = 5.0,
    this.enterHdStdDeg = 8.0,
    this.leavePosStdM = 8.0,
    this.leaveHdStdDeg = 12.0,
    this.enterDiffM = 15.0,
    this.leaveDiffM = 25.0,
    this.diffStdMult = 3.0,
    this.confirmN = 2,
  });
  /// 初始化 / 重設後至少這麼久才用 EKF（剛重設時位置、航向都還沒收斂）
  final double warmupSec;
  /// 從 GPS 切到 EKF：位置標準差、航向標準差都要在這之內
  final double enterPosStdM, enterHdStdDeg;
  /// 已經用 EKF：超過這個才退回 GPS
  final double leavePosStdM, leaveHdStdDeg;
  /// GPS 與 EKF 預測的差距（m）：切到 EKF 要 ≤ max([enterDiffM], [diffStdMult] × 位置標準差)，
  /// 在用 EKF 時超過 max([leaveDiffM], [diffStdMult] × 位置標準差) 算不可靠
  final double enterDiffM, leaveDiffM, diffStdMult;
  /// 連續幾筆才切換（只算有 GPS 的判斷）
  final int confirmN;

  bool _useEkf = false;
  int _streak = 0;
  bool get useEkf => _useEkf;
  /// 最近一次判斷的原因：ok（可靠）/ none（EKF 還沒有輸出）/ init（剛初始化或重設）/ hd（航向還沒用 GPS 校正）/
  /// pos_std / hd_std（標準差太大）/ gps_diff（和 GPS 差太遠）/ gps_rej（GPS 被當成異常值）/ stale（定位逾時）。
  /// 和 [useEkf] 分開看：useEkf = false、why = ok 表示已可靠、還在等連續 N 筆；
  /// useEkf = true、why = pos_std 等表示已超標、還在等連續 N 筆才退回
  String why = 'none';

  /// [loc] = EKF 現在的輸出，[sinceInitSec] = [VehicleEkf.secondsSinceInit]，
  /// [gpsDiffM] = 這筆 GPS 和 EKF 預測差多遠（[EkfGpsResult.dist]；null / NaN = 不判斷），
  /// [gpsRejected] = 這筆 GPS 被 EKF 當成異常值。回傳 true = 用 EKF
  bool update(FusedLocation? loc, double sinceInitSec, {double? gpsDiffM, bool gpsRejected = false}) {
    final posMax = _useEkf ? leavePosStdM : enterPosStdM;
    final hdMax = _useEkf ? leaveHdStdDeg : enterHdStdDeg;
    var hard = false;
    if (loc == null) {
      why = 'none';
      hard = true;
    } else if (!(sinceInitSec >= warmupSec)) {
      why = 'init';
      hard = true;
    } else if (!loc.headingValid) {
      why = 'hd';
      hard = true;
    } else if (!(loc.posStdM <= posMax)) {
      why = 'pos_std';
    } else if (!(loc.headingStdDeg <= hdMax)) {
      why = 'hd_std';
    } else if (gpsRejected) {
      why = 'gps_rej';
    } else if (gpsDiffM != null && gpsDiffM.isFinite &&
        !(gpsDiffM <= math.max(_useEkf ? leaveDiffM : enterDiffM, diffStdMult * loc.posStdM))) {
      why = 'gps_diff';
    } else {
      why = 'ok';
    }
    final ok = why == 'ok';
    if (hard) {
      _useEkf = false;
      _streak = 0;
    } else if (ok == _useEkf) {
      _streak = 0;
    } else if (++_streak >= confirmN) {
      _useEkf = ok;
      _streak = 0;
    }
    return _useEkf;
  }

  /// 定位逾時（GPS 斷訊）：立刻退回 GPS，原因記 stale（恢復後要重新連續 N 筆可靠才切回 EKF）
  void markStale() {
    _useEkf = false;
    _streak = 0;
    why = 'stale';
  }

  void reset() {
    _useEkf = false;
    _streak = 0;
    why = 'none';
  }
}
