// 吉米 HUD 車種辨識（2026-11-19，v2.0.9）
//
// 移植自 sunnypilot-carrot-wip 的網頁 viewer 相機物件辨識（selfdrive/carrot/web）：
//   carrot：瀏覽器擷取 webrtc 影像 → MediaPipe EfficientDet-Lite0 → 框底中心投影到地面 → 追蹤 → 與雷達目標融合
//   opview：MediaStreamTrack.captureFrame()（JPEG）→ Android 原生 LiteRT 跑同一個模型（ObjectDetector.kt）
//           → 同樣用框底中心投影到地面 → 追蹤 → 與 radarState.leadOne / leadTwo 融合 → 吉米三線道模型畫面
//
// 和 carrot 不同的地方（刻意，已在文件 OBJECT_DETECTION_zh-TW.md 列出）：
//   ・顯示門檻依日夜動態調整（carrot 固定 0.5；v2.0.9 固定 0.35）：白天（太陽仰角 ≥ 6°）0.5、晚上（≤ −6°，民用曙暮光結束）0.2，
//     清晨與黃昏依太陽仰角線性過渡（dayNightMinScore）。實測夜間路口車輛分數只有 0.34–0.39、v2.0.10 夜間實車常常 0 個框；
//     白天用 0.5 減少誤判。誤判另靠「連續看到 2 次才顯示」與高度修正過濾；原生端只取分數最高的 100 個候選框再合併。
//     位置用手機最後已知定位（已有定位權限時，10 分鐘更新一次；不另外要求權限），沒有時用台灣中部（23.7°N, 121.0°E）
//   ・雷達點雲只送 40 m（+5 m 容錯）內、10 Hz、每點 [id, d, y, v]（carrot 拿完整 liveTracks）；
//     comma 端 webrtcd 未更新時只和 leadOne / leadTwo 融合
//   ・融合距離門檻放寬為 max(2.5, 0.25·距離) m、橫向 1.2 m：單一相機平地投影在 40 m 外誤差可達數公尺，
//     carrot 的 min(2, 0.6+0.03x) 只配得到近距離；也沒有比對速度差（相機追蹤的速度太抖）
//   ・追蹤用貪婪最近鄰（carrot 用匈牙利演算法）：目標數少（≤ 24），結果幾乎相同
//   ・（2026-11-20 準確度修正，車型常認錯）
//     - 影像切成正方形推論，比例不變（carrot / MediaPipe 把整張 16:10 拉伸成正方形，車子被橫向壓扁 1.6 倍，
//       小車常被認成貨車 / 大客車）。辨識性能中：正中央一塊對準消失點（vanishingPointX）；高：左右兩塊。見 ObjectDetector.kt
//     - 小車 / 貨車 / 大客車跨類別合併、騎士不另外當行人（ObjectDetector.kt）
//     - 追蹤配對只要求同一組類別（carrot 要求完全相同），車種用累積分數決定（CameraObject.vote）
//     - 用估計的實際高度修正車種（correctClassByHeight）
//   ・雷達點雲（opviewTracks，comma 端 10 Hz、45 m 內）：相機車輛目標配到雷達點就用雷達位置，
//     門檻 |Δd| ≤ max(2, 0.12·d)、|Δy| ≤ 1.0（lane_model_view.dart buildLaneScene）

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaStreamTrack;
import 'package:geolocator/geolocator.dart';
import 'package:opview/common/transformations.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/proximity_alert.dart' show radarToCamera;

/// 車種（EfficientDet COCO 標籤裡車道上會遇到的六類；unknown = 雷達 / 模型目標，相機沒認出來）
enum RoadClass { car, truck, bus, motorcycle, bicycle, person, unknown }

RoadClass roadClassFromName(String? name) => switch (name) {
  'car' => RoadClass.car,
  'truck' => RoadClass.truck,
  'bus' => RoadClass.bus,
  'motorcycle' => RoadClass.motorcycle,
  'bicycle' => RoadClass.bicycle,
  'person' => RoadClass.person,
  _ => RoadClass.unknown,
};

String roadClassLabel(RoadClass c) => switch (c) {
  RoadClass.car => '小車',
  RoadClass.truck => '貨車',
  RoadClass.bus => '大客車',
  RoadClass.motorcycle => '機車',
  RoadClass.bicycle => '單車',
  RoadClass.person => '行人',
  RoadClass.unknown => '',
};

/// 會和雷達前車融合的類別（行人不融合：雷達前車一定是車）
bool roadClassIsVehicle(RoadClass c) =>
    c == RoadClass.car || c == RoadClass.truck || c == RoadClass.bus ||
    c == RoadClass.motorcycle || c == RoadClass.bicycle;

/// 一個辨識框（影像正規化座標 0–1）
class Detection {
  final RoadClass cls;
  final double score, x0, y0, x1, y1;
  const Detection(this.cls, this.score, this.x0, this.y0, this.x1, this.y1);
}

/// 追蹤中的相機目標。d = 前方距離（m，同 radarState.dRel：從雷達 / 車頭算）、y = 橫向（m，右正）
class CameraObject {
  final int id;
  /// 顯示的類別：各類別累積分數（每次衰減 0.85）最高者，要多 20% 才換。同一台車偶爾被認成別的車種不會跟著跳
  RoadClass cls;
  double d, y, score;
  int hits;
  DateTime lastSeen;
  final Map<RoadClass, double> votes;
  CameraObject(this.id, this.cls, this.d, this.y, this.score, this.lastSeen) : hits = 1, votes = {cls: score};
  /// 連續看到 2 次以上才顯示（carrot：confirmed）
  bool get confirmed => hits >= 2;

  void vote(RoadClass c, double s) {
    votes.updateAll((_, v) => v * .85);
    votes[c] = (votes[c] ?? 0) + s;
    var best = cls;
    for (final e in votes.entries) {
      if (e.value > (votes[best] ?? 0)) best = e.key;
    }
    // 要比目前的類別多 20% 才換，避免交替出現時來回跳
    if (best != cls && (votes[best] ?? 0) > (votes[cls] ?? 0) * 1.2) cls = best;
  }
}

/// 太陽仰角（度）：NOAA 簡化公式，誤差約 1° 以內（日出日落時刻約差 1–2 分鐘）
double solarElevationDeg(DateTime t, double lat, double lon) {
  const rad = math.pi / 180;
  final n = t.toUtc().millisecondsSinceEpoch / 86400000.0 + 2440587.5 - 2451545.0; // 距 J2000 的日數
  final l = (280.460 + 0.9856474 * n) % 360;
  final g = ((357.528 + 0.9856003 * n) % 360) * rad;
  final lambda = (l + 1.915 * math.sin(g) + 0.020 * math.sin(2 * g)) * rad;
  final eps = (23.439 - 0.0000004 * n) * rad;
  final dec = math.asin(math.sin(eps) * math.sin(lambda));
  final ra = math.atan2(math.cos(eps) * math.sin(lambda), math.cos(lambda));
  final gmst = (280.46061837 + 360.98564736629 * n) % 360;
  final h = (gmst + lon) * rad - ra; // 時角
  final phi = lat * rad;
  return math.asin(math.sin(phi) * math.sin(dec) + math.cos(phi) * math.cos(dec) * math.cos(h)) / rad;
}

/// 顯示門檻依太陽仰角：≥ 6°（白天）0.5、≤ −6°（晚上，民用曙暮光結束）0.2，中間線性過渡（清晨、黃昏）
const dayMinScore = 0.5, nightMinScore = 0.2;
double dayNightMinScore(double elevationDeg) {
  final t = ((elevationDeg + 6) / 12).clamp(0.0, 1.0);
  return nightMinScore + (dayMinScore - nightMinScore) * t;
}

/// 辨識性能（v2.0.10，四種）。tiles = 每張推論次數（2 = 左右兩塊、1 = 正中央一塊對準消失點）；
/// 間隔 = mult × 每張辨識時間，限制在 250 ms–maxMs；maxMs 也是「太慢」門檻；
/// 目標存活時間 = max(minTtl, 2.5 × 間隔)，漏抓一張不會消失。太慢時依序降一級：最高 → 高 → 中 → 低 → 關閉
typedef DetectorModeParams = ({String label, int tiles, double mult, int maxMs, int minTtlMs, String? next});

DetectorModeParams detectorModeParams(String mode) => switch (mode) {
  'ultra' => (label: '最高', tiles: 2, mult: 1.5, maxMs: 450, minTtlMs: 900, next: 'high'),
  'high' => (label: '高', tiles: 2, mult: 2.0, maxMs: 900, minTtlMs: 1200, next: 'mid'),
  'low' => (label: '低', tiles: 1, mult: 2.0, maxMs: 1500, minTtlMs: 1500, next: null),
  _ => (label: '中', tiles: 1, mult: 2.0, maxMs: 900, minTtlMs: 1200, next: 'low'),
};

/// 依辨識性能與每張辨識時間算出（辨識間隔, 目標存活時間）
(Duration, Duration) detectorTiming(String mode, int totalMs) {
  final p = detectorModeParams(mode);
  final iv = (totalMs * p.mult).round().clamp(250, p.maxMs).toInt();
  return (Duration(milliseconds: iv), Duration(milliseconds: math.max(p.minTtlMs, iv * 5 ~/ 2)));
}

/// 追蹤配對用的類別組：小車 / 貨車 / 大客車同一組、機車 / 單車同一組、行人自己一組
/// （carrot 要求類別完全相同；opview 放寬，車種靠累積分數決定，見 CameraObject.vote）
int roadClassGroup(RoadClass c) => switch (c) {
  RoadClass.car || RoadClass.truck || RoadClass.bus => 2,
  RoadClass.motorcycle || RoadClass.bicycle => 1,
  _ => 0,
};

/// 用估計的實際高度修正車種（m）：COCO 的「truck」常把休旅車、皮卡、廂型車算進去，
/// 「bus」也常誤判廂型車。框高（像素）÷ 焦距 × 距離 ≈ 實際高度
///   ・貨車 / 大客車 < 2.0 m → 小車；大客車 < 2.4 m → 貨車
///   ・小車 > 2.8 m → 貨車
/// 框上緣貼著畫面頂端（被截斷）時不修正
RoadClass correctClassByHeight(RoadClass c, double heightM, {bool truncated = false}) {
  if (truncated || !heightM.isFinite || heightM <= 0) return c;
  return switch (c) {
    RoadClass.truck when heightM < 2.0 => RoadClass.car,
    RoadClass.bus when heightM < 2.0 => RoadClass.car,
    RoadClass.bus when heightM < 2.4 => RoadClass.truck,
    RoadClass.car when heightM > 2.8 => RoadClass.truck,
    _ => c,
  };
}

// ───────────────────────── 地面投影 ─────────────────────────

/// view_from_calib（道路相機）或 view_from_wide_calib（廣角）；同 augmented_road_view 的計算
List<List<double>> detectionViewFromCalib(UIState s) {
  if (s.rpyCalib.length != 3 || s.calStatus != 'calibrated') return viewFrameFromDeviceFrame;
  final deviceFromCalib = rotFromEuler(s.rpyCalib);
  if (s.streamType == 'wideRoad' && s.wideFromDeviceEuler.length == 3) {
    return matmul3x3(viewFrameFromDeviceFrame, matmul3x3(rotFromEuler(s.wideFromDeviceEuler), deviceFromCalib));
  }
  return matmul3x3(viewFrameFromDeviceFrame, deviceFromCalib);
}

CameraConfig detectionCamera(UIState s) {
  final dev = (s.deviceType.isNotEmpty && s.sensor.isNotEmpty)
      ? deviceCameras[(s.deviceType, s.sensor)] ?? defaultDeviceCamera
      : defaultDeviceCamera;
  return s.streamType == 'wideRoad' ? dev.ecam : dev.fcam;
}

/// 影像正規化座標 (u, v) → 地面點（校正座標：x 前、y 右，m；以相機為原點）。
/// 射線往上（地平線以上）回傳 null。廣角相機是魚眼，這裡和 openpilot UI 一樣當針孔近似。
(double, double)? groundPoint(double u, double v,
    {required CameraConfig cam, required List<List<double>> viewFromCalib, required double height}) {
  final f = cam.focalLength;
  final ray = [(u * cam.width - cam.width / 2) / f, (v * cam.height - cam.height / 2) / f, 1.0];
  // calib = view_from_calib^T @ view（旋轉矩陣的反矩陣 = 轉置）
  final m = viewFromCalib;
  final cx = m[0][0] * ray[0] + m[1][0] * ray[1] + m[2][0] * ray[2];
  final cy = m[0][1] * ray[0] + m[1][1] * ray[1] + m[2][1] * ray[2];
  final cz = m[0][2] * ray[0] + m[1][2] * ray[1] + m[2][2] * ray[2]; // z 向下
  if (cz <= 1e-4) return null;
  final t = height / cz;
  return (cx * t, cy * t);
}

/// carrot 的範圍：相機前方 1–75 m、橫向 ±20 m
const detMinRange = 1.0, detMaxRange = 75.0, detMaxLateral = 20.0;

// ───────────────────────── 追蹤 ─────────────────────────

class ObjectTracker {
  /// carrot：目標 1.2 秒沒再看到就移除
  static const defaultTtl = Duration(milliseconds: 1200);
  /// 目前的存活時間：服務依辨識間隔調整為 max(1.2 秒, 2.5 × 間隔)，漏抓一張不會消失
  /// （2026-11-20：辨識間隔 0.6–0.9 秒時，固定 1.2 秒等於漏抓一次就移除，車輛很少確認、出現機率低）
  Duration ttl = defaultTtl;
  final List<CameraObject> tracks = [];
  int _nextId = 1;

  /// [points]：(類別, 分數, 前方距離 d, 橫向 y)
  void update(List<(RoadClass, double, double, double)> points, DateTime now) {
    tracks.removeWhere((t) => now.difference(t.lastSeen) > ttl);
    final used = <CameraObject>{};
    // 分數高的先配
    final sorted = [...points]..sort((a, b) => b.$2.compareTo(a.$2));
    for (final (cls, score, d, y) in sorted) {
      CameraObject? best;
      var bestCost = double.infinity;
      for (final t in tracks) {
        if (used.contains(t) || roadClassGroup(t.cls) != roadClassGroup(cls)) continue; // 同一組類別才配對
        // 橫向門檻隨距離放寬（遠處框底抖動與距離誤差會放大橫向位置）
        final gx = math.max(3.0, 0.15 * d), gy = math.max(1.5, 0.05 * d);
        final dx = (t.d - d).abs(), dy = (t.y - y).abs();
        if (dx > gx || dy > gy) continue;
        final cost = dx / gx + dy / gy;
        if (cost < bestCost) { bestCost = cost; best = t; }
      }
      if (best != null) {
        used.add(best);
        best.d = best.d * .5 + d * .5;
        best.y = best.y * .5 + y * .5;
        best.score = math.max(score, best.score * .8);
        best.vote(cls, score);
        best.hits++;
        best.lastSeen = now;
      } else {
        final t = CameraObject(_nextId++, cls, d, y, score, now);
        tracks.add(t);
        used.add(t);
      }
    }
  }

  List<CameraObject> alive(DateTime now) =>
      tracks.where((t) => t.confirmed && now.difference(t.lastSeen) <= ttl).toList();

  void clear() => tracks.clear();
}

// ───────────────────────── 服務 ─────────────────────────

/// 擷取 → 辨識 → 投影 → 追蹤。只在「吉米 + 三線道模型 + 車種辨識」時執行（augmented_road_view 控制）。
class ObjectDetectionService {
  ObjectDetectionService._();
  static final instance = ObjectDetectionService._();

  static const _channel = MethodChannel('org.dragonpilot.opview/detector');
  /// 顯示門檻：依日夜動態（[dayNightMinScore]，見檔頭）；這一張用的值
  double minScore = dayMinScore;
  double _lat = 23.7, _lon = 121.0;
  bool _hasFix = false;
  DateTime? _locAt;

  /// 手機最後已知定位（已有權限才讀，不跳權限視窗）；10 分鐘更新一次
  Future<void> _refreshLocation() async {
    final now = DateTime.now();
    if (_locAt != null && now.difference(_locAt!) < const Duration(minutes: 10)) return;
    _locAt = now;
    try {
      final perm = await Geolocator.checkPermission();
      if (perm != LocationPermission.always && perm != LocationPermission.whileInUse) return;
      final p = await Geolocator.getLastKnownPosition();
      if (p != null) {
        _lat = p.latitude;
        _lon = p.longitude;
        _hasFix = true;
      }
    } catch (_) {}
  }

  /// 依目前時間與位置更新 [minScore]
  void _updateMinScore() {
    unawaited(_refreshLocation());
    minScore = dayNightMinScore(solarElevationDeg(DateTime.now(), _lat, _lon));
  }

  // ── 性能不足 → 切回道路畫面（v2.0.9）──
  // 判定（任一成立）：
  //   ・模型無法載入（原生端回傳 load 錯誤：記憶體不足、不支援的指令集等）
  //   ・辨識逾時連續 2 次（每次 8 秒）
  //   ・辨識太慢：第 2 張起最近 5 張的中位數 > 該辨識性能的門檻（最高 450、高 / 中 900、低 1500 ms；carrot 1200 ms）。
  //     先自動降一級（最高 → 高 → 中 → 低，[downgrade] 通知畫面改設定），「低」仍太慢才關閉
  //   ・3D 畫面太重：每 90 格的平均 build + raster > 50 ms（< 20 fps），連續 3 次（約 15 秒）
  //   ・非 Android（無法執行模型）
  // 成立時停止辨識、通知 augmented_road_view（關閉「車型 3D 辨識」、恢復相機畫面、提示原因）
  static const slowFrameMs = 50.0;
  /// 每次判定性能不足就 +1（augmented_road_view 監聽）
  final fallback = ValueNotifier<int>(0);
  /// 辨識性能「高」太慢、自動降到「中」時 +1（augmented_road_view 監聽：改設定並提示）
  final downgrade = ValueNotifier<int>(0);
  /// 最近一次自動降級的原因
  String? downgradeReason;
  /// 自動降級後、設定還沒跟上時的目標辨識性能：設定傳來別的值先忽略（避免被改回去）
  String? _forcedMode;
  /// 最近一次自動關閉的原因（設定頁顯示；重新開啟時清除）
  String? fallbackReason;
  bool _failed = false;
  bool get failed => _failed;
  final _recentTotals = <int>[];
  int _detectTimeouts = 0;
  /// 還沒成功辨識過（第一張要載入模型並比 GPU / CPU 速度，可能超過 8 秒）
  bool _needLoad = true;
  bool _timingsOn = false;
  int _frameCount = 0;
  double _frameSum = 0;
  int _slowWindows = 0;

  final tracker = ObjectTracker();
  UIState? _state;
  MediaStreamTrack? Function()? _track;
  bool _running = false;
  /// 推論硬體：auto / gpu / cpu（顯示設定「車種辨識硬體」）
  String accel = 'auto';
  /// 辨識性能：mid（正中央一塊）/ high（左右兩塊）（顯示設定「辨識性能」）
  String mode = 'mid';
  int _gen = 0;
  Timer? _timer;
  int _errors = 0;

  /// 狀態（設定說明 / log 用）
  /// 實際使用的硬體（GPU / CPU）、GPU 沒用上的原因、自動模式的比速結果
  String backend = '';
  String gpuNote = '';
  String bench = '';
  int lastInferMs = 0;
  int lastTotalMs = 0;
  int frames = 0;
  String? lastError;
  DateTime? lastResultAt;

  bool get running => _running;
  static bool get supported => !kIsWeb && Platform.isAndroid;

  /// 目前要顯示的相機目標（已確認、未過期）
  List<CameraObject> objects([DateTime? now]) => _running ? tracker.alive(now ?? DateTime.now()) : const [];

  /// [want]：現在要不要辨識（設定開啟且有畫面）；[enabled]：設定「車型 3D 辨識」是否開啟
  void ensure(bool want, {bool? enabled, UIState? state, MediaStreamTrack? Function()? track, String? accel,
      String? mode}) {
    if (accel != null && accel != this.accel) _needLoad = true; // 改了會在下一張由原生端重新載入
    if (accel != null) this.accel = accel;
    if (mode != null && (_forcedMode == null || mode == _forcedMode)) { // 下一張生效
      this.mode = mode;
      _forcedMode = null; // 設定已跟上
    }
    if (enabled == false) _failed = false; // 設定已關閉（含自動關閉之後）→ 下次開啟重新判定
    if ((enabled ?? want) && !supported) {
      _fail('此裝置不支援車型 3D 辨識（只支援 Android）');
      return;
    }
    if (want && supported && !_failed) {
      _state = state ?? _state;
      _track = track ?? _track;
      if (!_running) start();
    } else if (_running) {
      stop();
    }
  }

  void start() {
    if (_running) return;
    _running = true;
    _errors = 0;
    fallbackReason = null;
    _recentTotals.clear();
    _detectTimeouts = 0;
    _needLoad = true;
    final gen = ++_gen;
    debugPrint('[opview] 車型 3D 辨識開始');
    _schedule(gen, const Duration(milliseconds: 500));
  }

  void stop() {
    if (!_running) return;
    _running = false;
    _gen++;
    _timer?.cancel();
    _timer = null;
    tracker.clear();
    debugPrint('[opview] 車型 3D 辨識停止（$frames 張，推論 ${lastInferMs}ms）');
    _channel.invokeMethod('release').catchError((_) => null);
  }

  void _schedule(int gen, Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, () => _tick(gen));
  }

  /// 辨識間隔與目標存活時間依辨識性能（[detectorTiming]；carrot：3 × 推論時間、上限 1200 ms、存活 1.2 秒）

  Future<void> _tick(int gen) async {
    if (gen != _gen || !_running) return;
    final st = _state;
    final track = _track?.call();
    if (st == null || track == null || !st.isConnected) {
      _schedule(gen, const Duration(seconds: 1));
      return;
    }
    var detecting = false;
    try {
      final buf = await track.captureFrame().timeout(const Duration(seconds: 2));
      if (gen != _gen) return;
      detecting = true;
      _updateMinScore();
      final res = await _channel.invokeMapMethod<String, dynamic>('detect', {
        'jpeg': buf.asUint8List(),
        'minScore': minScore,
        'accel': accel,
        'mode': mode,
        'centerX': vanishingPointX(st),
        'sensorAspect': detectionCamera(st).width / detectionCamera(st).height,
        // 載入模型＋比速的那一張給 30 秒（2026-11-20：實機第一張常超過 8 秒，連兩次逾時就被誤判性能不足）
      }).timeout(Duration(seconds: _needLoad ? 30 : 8));
      if (gen != _gen || res == null) return;
      _needLoad = false;
      lastInferMs = (res['inferMs'] as num?)?.toInt() ?? 0;
      lastTotalMs = (res['totalMs'] as num?)?.toInt() ?? 0;
      final newBackend = res['backend'] as String? ?? '';
      if (newBackend != backend) {
        debugPrint('[opview] 車型 3D 辨識硬體：$newBackend（設定 $accel）'
            '${(res['bench'] as String?)?.isNotEmpty == true ? '，${res['bench']}' : ''}'
            '${(res['gpuNote'] as String?)?.isNotEmpty == true ? '，${res['gpuNote']}' : ''}');
      }
      backend = newBackend;
      gpuNote = res['gpuNote'] as String? ?? '';
      bench = res['bench'] as String? ?? '';
      final dets = <Detection>[
        for (final o in (res['objects'] as List? ?? const []))
          if (o is Map)
            Detection(roadClassFromName(o['cls'] as String?), (o['score'] as num).toDouble(),
                (o['x0'] as num).toDouble(), (o['y0'] as num).toDouble(),
                (o['x1'] as num).toDouble(), (o['y1'] as num).toDouble()),
      ];
      final now = DateTime.now();
      tracker.update(projectDetections(dets, st), now);
      frames++;
      lastResultAt = now;
      _errors = 0;
      _detectTimeouts = 0;
      lastError = null;
      // 太慢判定（第 1 張含載入模型與 GPU / CPU 比速，不算）
      if (frames > 1) {
        _recentTotals.add(lastTotalMs);
        if (_recentTotals.length > 5) _recentTotals.removeAt(0);
        if (_recentTotals.length >= 3) {
          final sorted = [..._recentTotals]..sort();
          final median = sorted[sorted.length ~/ 2];
          final p = detectorModeParams(mode);
          if (median > p.maxMs) {
            final next = p.next;
            if (next != null) {
              // 先降一級，重新取樣
              mode = next;
              _forcedMode = next;
              _recentTotals.clear();
              downgradeReason = '辨識每張約 $median 毫秒';
              debugPrint('[opview] 車型 3D 辨識太慢（$median ms），辨識性能由「${p.label}」改為「${detectorModeParams(next).label}」');
              Future.microtask(() => downgrade.value++);
            } else {
              _fail('裝置性能不足（辨識每張約 $median 毫秒）');
              return;
            }
          }
        }
      }
      if (frames == 1 || frames % 300 == 0) {
        debugPrint('[opview] 車型 3D 辨識：第 $frames 張，$backend 推論 ${lastInferMs}ms / 全部 ${lastTotalMs}ms，'
            '${dets.length} 個框、追蹤 ${tracker.alive(now).length} 個，雷達點 '
            '${st.radarPointsSeen ? '${st.freshRadarPoints.length} 個' : '無（comma 端 webrtcd 未更新）'}，'
            '分數門檻 ${minScore.toStringAsFixed(2)}（太陽仰角 ${solarElevationDeg(DateTime.now(), _lat, _lon).toStringAsFixed(1)}°，'
            '${_hasFix ? '手機定位' : '預設台灣中部'}）');
      }
      final (iv, ttl) = detectorTiming(mode, lastTotalMs);
      tracker.ttl = ttl;
      _schedule(gen, iv);
    } on PlatformException catch (e) {
      if (gen != _gen) return;
      if (e.code == 'load') {
        _fail('裝置性能不足或不支援，模型無法載入');
        return;
      }
      _onError(gen, e);
    } on TimeoutException catch (e) {
      if (gen != _gen) return;
      if (detecting && ++_detectTimeouts >= 2) {
        _fail('裝置性能不足（辨識逾時）');
        return;
      }
      _onError(gen, e);
    } catch (e) {
      if (gen != _gen) return;
      _onError(gen, e);
    }
  }

  void _onError(int gen, Object e) {
    _errors++;
    lastError = e.toString();
    if (_errors == 1 || _errors % 20 == 0) debugPrint('[opview] 車型 3D 辨識失敗（$_errors）：$e');
    // 其他錯誤（擷取失敗等）一直重試沒有意義：連續 3 次以上改成每 10 秒試一次
    _schedule(gen, _errors >= 3 ? const Duration(seconds: 10) : const Duration(seconds: 1));
  }

  /// 判定性能不足：停止辨識、記錄原因、通知畫面（microtask：避免在 build 中改設定）
  void _fail(String reason) {
    if (_failed) return;
    _failed = true;
    fallbackReason = reason;
    debugPrint('[opview] 車型 3D 辨識自動關閉：$reason');
    stop();
    monitor3d(false);
    Future.microtask(() => fallback.value++);
  }

  /// 3D 畫面是否顯示中：顯示時監看每格 build + raster 時間
  void monitor3d(bool on) {
    if (on == _timingsOn) return;
    _timingsOn = on;
    _frameCount = 0;
    _frameSum = 0;
    _slowWindows = 0;
    if (on) {
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
    } else {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    }
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      _frameSum += (t.buildDuration + t.rasterDuration).inMicroseconds / 1000;
      _frameCount++;
    }
    if (_frameCount < 90) return;
    final avg = _frameSum / _frameCount;
    _frameCount = 0;
    _frameSum = 0;
    if (avg > slowFrameMs) {
      if (++_slowWindows >= 3) _fail('裝置性能不足（3D 畫面每格約 ${avg.round()} 毫秒）');
    } else {
      _slowWindows = 0;
    }
  }
}

/// 消失點（正前方無限遠）在畫面上的水平位置（0–1）：「辨識性能：中」的正方形中心對準這裡，
/// comma 裝歪或偏一邊時照樣對準道路正前方（同 openpilot 模型 warp 的概念）。沒有校正資料時 0.5
double vanishingPointX(UIState s) {
  final cam = detectionCamera(s);
  final m = detectionViewFromCalib(s);
  // 校正座標的正前方 [1, 0, 0] → view：第 0 欄
  final vx = m[0][0], vz = m[2][0];
  if (vz <= 1e-3) return .5;
  final u = (cam.focalLength * vx / vz + cam.width / 2) / cam.width;
  return u.isFinite ? u.clamp(0.0, 1.0).toDouble() : .5;
}

/// 辨識框 → 地面點（框底中心；carrot groundPoint），轉成 (類別, 分數, d, y)
List<(RoadClass, double, double, double)> projectDetections(List<Detection> dets, UIState s) {
  final cam = detectionCamera(s);
  final view = detectionViewFromCalib(s);
  final h = s.calibHeight.isNotEmpty && s.calibHeight.first > 0.5 ? s.calibHeight.first : heightInit;
  final out = <(RoadClass, double, double, double)>[];
  for (final d in dets) {
    if (d.cls == RoadClass.unknown) continue;
    final g = groundPoint((d.x0 + d.x1) / 2, d.y1, cam: cam, viewFromCalib: view, height: h);
    if (g == null) continue;
    final (x, y) = g;
    if (x < detMinRange || x > detMaxRange || y.abs() > detMaxLateral) continue;
    // 估計實際高度修正車種
    final heightM = (d.y1 - d.y0) * cam.height / cam.focalLength * x;
    final cls = correctClassByHeight(d.cls, heightM, truncated: d.y0 < .01);
    // 框底是車尾的地面接觸點；d 換成 radarState.dRel 的基準（雷達在相機前 1.52 m）
    out.add((cls, d.score, x - radarToCamera, y));
  }
  return out;
}
