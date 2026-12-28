// 動態E2E模式-OSM判定：路口、急彎前請 comma 切到 E2E（實驗模式），過了交回
//   移植自 opview-tw newmain（d2bca3b，2026-12-28）。這個功能只會要求 comma 切 E2E，不控制油門、煞車、方向盤。
//
//   1. 手機 GPS（bestForNavigation、1 秒一次、精度 25 m 內）＋航向，和 comma 車速 / 角速度融合（vehicle_ekf.dart），
//      比對 OSM 道路資料（road_tiles.dart 依位置讀一格）→ 在哪一條路、往哪個方向
//   2. 沿這條路往前 300 m 找號誌（路口號誌、行人穿越號誌、平交道）或沒標號誌的路口（高速公路上的匯入點不算）
//   3. 每 0.1 秒用車速（comma 的 vEgo；沒連上用 GPS 車速）累計里程，推算現在的距離（兩次定位之間也會更新）
//   4. 判斷（ExpDecider，osm_roads.dart）：距離 <= 進入距離 → 要 E2E，維持到通過 10 m；
//      車速 >= 80 km/h 不要求（國道 / 省道等級道路上的號誌、平交道 90 km/h）；
//      進入要連續 0.25 s、解除要連續 0.5 s
//   5. 指令：
//        "blended"：路口 / 號誌前、急彎前 → comma 用 E2E
//        null     ：其他時候（遠離路口、通過 10 m 後、手機不確定在哪一條路）→ 不介入，comma 照自己的判斷
//      每 0.5 秒（改變時立即）POST 給 comma :5088 /api/opview/exp_command：
//        {"seq", "mode", "ttl_ms": 1500, "reason", "sig_m", "center_m", "kind", "road", "src", "jn_m", "curve_m", "curve_kph"}
//      comma 1.5 秒沒收到新指令 → 回到自己的判斷。沒有這個端點（404）→ 狀態顯示「分支不支援」，30 秒後再試
//   彎道（osm_curve.dart，設定「彎道提前 E2E 距離」，預設關閉）：沿道路往前看 700 m，急彎而且照目前車速過彎側向加速度會超過 0.35 g
//      → 提前切 E2E，通過最急處 10 m 交回。號誌 > 彎道，任一個要 E2E 就送 blended（只有彎道時 reason 是 curve）
//   上下重疊（高架在上、一般道路在下）分不出哪一層，或旁邊有相鄰平行道路：照 OSM 距離切換，
//      但車速 >= 70 km/h 時要相機確認過前方路口才切。相機不單獨決定（OSM 沒有路口就不切）
//   路口號誌切換三選一（osm_signal_mode.dart）：關閉 / 號誌、平交道、路口偵測（預設）/ 全部路口
//   相機：沒標號誌的路口、重疊 / 相鄰道路，前方約 200 m 起在背景偵測號誌（object_detection.dart signalOnly），
//      兩次看到號誌 → 當成有號誌的路口；過路口 10 m 或 90 秒後恢復掃描，離開後 30 秒停止
//   定位中斷：隧道（OSM tunnel=*）沿道路推算（tunnel_dr.dart）；其他用 EKF 推算最多 40 秒；都不行 → 目標保留 8 秒後放掉
//   連續路口：預先找好下一個目標，過了目前的馬上接上；一筆定位比對不到道路時目標保留最多 8 秒
//   地圖的車輛位置（ensureMap / mapPose）：opview 連線、地圖有顯示就跑，只跑定位（1、定位中斷的推算），
//      不判斷路口與彎道、不開相機、不送指令、不寫行車記錄。E2E 有開時共用同一個 EKF 與 GPS；開關 E2E 會重新開始
//   記錄：osm_logs/<時間>/<時間>.jsonl（保留 3 天，osm_exp_log.dart）
//
// 和 newmain 不同（刻意）：
//   ・拿掉測速照相、TDX 路名提示、地面高程 / 氣壓 / comma 俯仰選層、只記錄用的慣導與姿態、沒有道路資料時的直線投影法。
//     上下重疊時 newmain 可用地面高程加氣壓計選出一層，這裡分不出來就照「重疊」處理（>= 70 km/h 要相機確認，比較保守）；
//     彎道在分不出哪一層時不判斷（和 newmain 相同，但 newmain 有高度可以選層，這裡這種地方會比較多）
//   ・車速上限 90 km/h 只看 OSM 道路等級（newmain 有開 TDX 時看 TDX）
//   ・道路資料是一格一格讀，換格子時保留目標（_onTile）；急彎點記的是里程，換格子不受影響。
//     新的一格還沒讀好時，急彎點和路口目標一樣最多保留 [targetKeep]，之後不再判斷
//   ・送給 comma 的內容少了測速欄位（cam_*）；其他欄位、間隔、期限相同
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import 'package:opview/common/i18n.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/comma_models_api.dart' show commaSettingsPort;
import 'package:opview/services/detector_perf.dart' show detectorModelLabel;
import 'package:opview/services/object_detection.dart';
import 'package:opview/services/osm/osm_curve.dart';
import 'package:opview/services/osm/osm_learn.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/osm/road_tiles.dart';
import 'package:opview/services/osm/tunnel_dr.dart';
import 'package:opview/services/osm/osm_signal_mode.dart';
import 'package:opview/services/osm/osm_exp_log.dart';
import 'package:opview/services/osm/vehicle_ekf.dart';
import 'package:opview/services/osm/exp_position.dart';

/// 手機定位設定：Android 不指定間隔時預設 5 秒一次，路口判斷要 1 秒一次（和離線地圖的設定相同）
LocationSettings phoneLocationSettings() => defaultTargetPlatform == TargetPlatform.android
    ? AndroidSettings(accuracy: LocationAccuracy.bestForNavigation, distanceFilter: 0, intervalDuration: const Duration(seconds: 1))
    : const LocationSettings(accuracy: LocationAccuracy.bestForNavigation);

class OsmExpState {
  const OsmExpState({this.running = false, this.sigM, this.centerM, this.kind, this.road = '', this.mode,
      this.status = '', this.commaOk, this.cmdSrc, this.curveM, this.curveKph, this.curveR, this.curveHold = false});
  final bool running;
  /// 前方號誌距離（m，推算到現在）；null = 沒有
  final double? sigM;
  /// 到路口中心距離；null = 沒有對應的路口中心
  final double? centerM;
  /// 'signal' / 'crossing' / 'junction'
  final String? kind;
  /// 目前比對到的道路
  final String road;
  /// 送給 comma 的指令：'blended'（E2E）/ null（不介入）
  final String? mode;
  final String status;
  /// comma 最近一次有沒有收下（null = 還沒送過）
  final bool? commaOk;
  /// 這次要 E2E 是誰要的：signal / curve / null（左側標籤哪一個加橘框）
  final String? cmdSrc;
  /// 前方急彎（左側「彎道」標籤）：距離（m，推算到現在）、建議過彎車速（km/h）、半徑（m）；
  /// [curveHold] = 已經在彎道 E2E 維持中、前面沒有新的急彎點（距離是維持到哪裡）
  final double? curveM, curveKph, curveR;
  final bool curveHold;
  /// 目前要 comma 切實驗模式（E2E）：送 'blended' 且 comma 沒有拒收（右上角實驗模式符號用，2026-12-18）
  bool get wantsE2E => running && mode == 'blended' && commaOk != false;
}

/// 地圖用的車輛位置（現在的位置，已補 GPS 延遲）
class MapPose {
  const MapPose(this.lat, this.lon, this.heading, this.speed, {this.yawRate = 0, this.predicted = false, this.onRoad = false});
  final double lat, lon;
  /// 車頭方向（度）
  final double heading;
  /// 車速（m/s）；倒車為負
  final double speed;
  /// 轉向角速度（rad/s，右轉為正）
  final double yawRate;
  /// 定位中斷，靠車速與轉向推算（隧道、EKF）
  final bool predicted;
  /// 位置已經在路上（隧道推算，路口資料）
  final bool onRoad;
}

/// 前方目標（號誌 / 路口）
class _Target {
  _Target(this.id, this.d, this.centerD, this.kind, this.road, this.src, this.odo);
  /// 同一個路口的識別：有路口中心用中心，否則用號誌點
  final String id;
  /// 定位當下的距離；推算現在 = d − (里程 − odo)
  final double d;
  final double? centerD;
  final int kind;
  final String road, src;
  final double odo;
}

class OsmExpService {
  OsmExpService._();
  static final instance = OsmExpService._();

  final state = ValueNotifier<OsmExpState>(const OsmExpState());

  static const tick = Duration(milliseconds: 100);
  static const sendEvery = Duration(milliseconds: 500);
  static const cmdTtlMs = 1500;
  static const gpsMaxAcc = 25.0;
  static const fixStale = Duration(seconds: 3);
  /// 2026-12-09：定位舊了（> fixStale）也先保留目前目標，用 comma 車速推算距離，超過這個才放掉。
  /// 實車記錄（12-09）：定位約 5 秒才來一次時，3 秒就丟目標 → 指令每 2.5 秒跳一次。
  static const targetKeep = Duration(seconds: 8);
  /// GPS 統計寫進文字 log 的間隔
  static const gpsStatsEvery = Duration(seconds: 30);
  static const headingMinSpeed = 2.0;
  static const retryAfter404 = Duration(seconds: 30);
  /// 換目標時，舊目標距離在這之內就保留到通過
  static const holdWithinM = 25.0;

  bool _want = false;
  /// 顯示中的地圖（直向 / 橫向切換時新舊畫面會短暫同時存在，所以記是誰要的）
  final _mapUsers = <Object>{};
  bool _running = false;
  /// 這次執行有沒有 E2E；false = 只給地圖位置
  bool _e2e = false;
  int _gen = 0;
  String? _host;
  /// 含沒有號誌標記的路口（收集資料：全部都要有）
  bool junctions = true;
  /// 一律記錄（收集資料）
  bool log = true;
  UIState? _ui;

  OsmRoads? _roads;
  final _tiles = RoadTiles.instance;
  /// 目前位置那一格的狀態（畫面顯示用）
  RoadTileStatus _tileStatus = RoadTileStatus.noData;
  // 學習補償（osm_learn.dart）：車速比例、GPS 延遲
  OsmLearned _learned = OsmLearned();
  final _lagLearn = LagLearner();
  DateTime? _learnSaveAt;
  static const learnSaveEvery = Duration(seconds: 60);
  /// 學習到的車速比例當 EKF 起始值時的標準差（原本 0.03）
  static const learnedScaleStd = 0.015;
  StreamSubscription<Position>? _gpsSub;
  Position? _fix;
  DateTime? _fixAt;
  double? _heading;
  RoadMatch? _match;
  /// 最近一次可信（非 ambiguous）的比對，與時間：GPS 短暫中斷 / 漂掉時，連續性還能用
  RoadMatch? _trusted;
  DateTime? _trustedAt;
  /// [_trusted] 對應的里程（隧道推算從這裡開始算走了多遠）
  double _trustOdo = 0;
  /// 隧道推算（2026-12-14）
  final _tun = TunnelDeadReckoner();
  DateTime? _tunAt;
  /// 這次斷訊已經推算過、結束了：等下一筆定位前不再開始
  bool _tunDone = false;
  /// 最後一次可信比對多久內才能開始隧道推算
  static const tunnelTrustMax = Duration(seconds: 10);
  /// 斷訊時 EKF 推算（2026-12-14）：位置標準差上限（m）與最長時間
  static const ekfDrMaxStd = 15.0;
  static const ekfDrMaxAge = Duration(seconds: 40);
  bool _ekfDr = false, _ekfDrDone = false;
  DateTime? _ekfDrAt;
  /// 推算位置（lat, lon, 里程）：收到定位時和它比
  (double, double, double)? _drPos;
  final _exitGate = DrExitGate();
  /// 目前推算模式：tunnel / ekf / null
  String? get _dr => _tun.active ? 'tunnel' : _ekfDr ? 'ekf' : null;
  static const trustKeep = Duration(seconds: 6);
  /// 手機確定在哪一條路
  bool _known = false;
  String _unknownWhy = '';
  /// 上下重疊分不出哪一層：改用「任一層有號誌＋車速 < 80，或相機看到號誌」
  bool _stacked = false;
  bool _camera = false;
  /// 相機判定前方路口（不論是否上下重疊；收集資料記錄用）
  bool _camSeen = false;
  /// 背景相機辨識：上下重疊時要，離開後保留 [cameraLinger]（避免路段進出反覆載入模型）
  DateTime? _camWantUntil;
  static const cameraLinger = Duration(seconds: 30);
  /// 前方號誌在這個距離內就開相機（2026-12-08 收集資料）
  static const cameraAheadM = 200.0;
  /// 2026-12-09：相機確認時，目標路口最遠要在這個距離內（號誌框在 720p 約 80–130 m 才認得到；
  /// 實車 17:23:59 在 200 m 外就「確認」，看到的其實是別的號誌）
  static const camConfirmMaxM = 130.0;
  /// 2026-12-22（依使用者「路口偵測號誌提早開啟偵測 加入網路與模型辨識延遲時間」、
  /// 「還是維持路口相機偵測距離拉長 不直接放行」）：沒標號誌的路口照舊要相機確認，偵測距離依車速和辨識延遲拉長。
  /// 開始掃描 = 進入距離 ＋ 車速 ×（確認延遲 ＋ [camStartS]），至少 [cameraAheadM]、最多 300 m
  /// [camStartS]：相機從開始到第一張結果（載入模型、第一張比較慢；估計值）
  static const camStartS = 2.0;
  /// 相機確認距離上限 = 進入距離 ＋ 車速 × 確認延遲，至少 [camConfirmMaxM]、最多這個（再遠容易認錯別的號誌，見上）
  static const camConfirmMaxLongM = 160.0;
  /// 確認延遲（秒）= 2 ×（最近 10 張每張的處理時間中位數）：連續兩張才算看到，第一張擷取到第二張出結果
  final _camCycleRecent = <double>[];
  double get _camLatS {
    if (_camCycleRecent.length < 3) return 1.2;
    final m = _median(_camCycleRecent) / 1000;
    return (2 * m).clamp(.6, 3.0).toDouble();
  }
  double _camScanM(double v) => camScanM(v, latS: _camLatS, profile: _decider.profile, rttS: _rttS);
  double _camConfM(double v) => camConfM(v, latS: _camLatS, profile: _decider.profile, rttS: _rttS);
  @visibleForTesting
  static double camScanM(double v, {required double latS, String profile = ExpDecider.defaultProfile, double? rttS}) =>
      (ExpDecider.enterM(v, profile: profile, rttS: rttS) + v * (latS + camStartS)).clamp(cameraAheadM, 300.0).toDouble();
  @visibleForTesting
  static double camConfM(double v, {required double latS, String profile = ExpDecider.defaultProfile, double? rttS}) =>
      (ExpDecider.enterM(v, profile: profile, rttS: rttS) + v * latS).clamp(camConfirmMaxM, camConfirmMaxLongM).toDouble();
  /// 觸發相機的號誌（上下重疊 / 相鄰平行道路時，各候選道路前方最近的號誌；沒有 = null）
  _Target? _camTarget;
  // 2026-12-22：前方最近「沒標號誌」的路口（不論相機設定），只送給 comma 的 jn_m（dp1.0_crazy 紅綠燈停等的路口先驗），不影響 E2E 切換
  _Target? _jn;
  /// 2026-12-09：相機確認過的前方路口（重疊 / 相鄰道路兩次看到號誌）。確認後暫停掃描，過路口 10 m 或逾時才解除、恢復掃描
  _Target? _camConf;
  DateTime? _camConfAt;
  static const camConfMax = Duration(seconds: 90);
  int _adjacent = 0;
  /// 里程記錄（最近 5 秒，每 0.1 秒）：相機結果換算「擷取當下」的距離
  final _odoHist = <(int, double)>[];
  /// 道路畫面讀：要不要在背景跑辨識（3D 道路畫面沒開時）
  bool get wantsCamera => _running && _e2e && _camWantUntil != null && DateTime.now().isBefore(_camWantUntil!);
  _Target? _cur, _hold;
  /// 2026-12-24：預先找好的下一個目標 / 下一個沒標號誌的路口（同一筆比對、同一個里程基準）。
  /// 目前的過了 [ExpDecider.passM]、新的定位還沒來換目標時直接接上，不讓 E2E 在連續路口之間斷掉、
  /// 也不送出沒有路口距離的指令（comma 端 traffic stop 會把它當成「前方沒有路口」擋掉停止線）
  _Target? _next, _jnNext;
  /// 2026-12-24：最近一次比對到道路（有結果）的時間。比對失敗時，在 [targetKeep] 內保留目前目標，不清掉
  DateTime? _matchOkAt;
  /// 比對失敗保留目標的次數（記錄用，每筆 exp 送出後歸零）
  int _keepN = 0;
  /// 接上預先找好的下一個目標的次數（記錄用，每筆 exp 送出後歸零）
  int _nextN = 0;
  /// 2026-12-25：目前目標的停止線距離（ExpDecider.stopMFor；記錄 exp.stop_m）
  double _stopM = ExpDecider.stopLineM;
  double _odo = 0;
  DateTime? _lastTick;
  // GPS 融合 EKF（影子模式）
  final _ekf = VehicleEkf();
  final _ekfClock = Stopwatch()..start();
  double _mono() => _ekfClock.elapsedMicroseconds / 1e6;
  /// EKF 位置比對到的道路（每 0.5 秒記錄用；判斷用的是 [_match]）
  RoadMatch? _ekfMatch;
  /// 道路比對用 EKF 還是 GPS（自動切換）
  final _pos = ExpPositionPicker(fixStaleSec: fixStale.inMilliseconds / 1000);
  EkfSourceSelector get _src => _pos.selector;
  int _srcEkfN = 0, _srcGpsN = 0, _ekfStale = 0, _ekfGated = 0;
  // EKF 統計（每 gpsStatsEvery 一行）
  int _ekfUpd = 0, _ekfRej = 0, _ekfReset = 0, _ekfSpd = 0;
  /// 最近一次推算用的角速度（rad/s；記到 ekf_upd 看轉彎）
  double? _lastYawForLog;
  final _ekfAlong = <double>[];   // 車速 > 8 m/s：GPS − 推算（沿航向，m；負 = GPS 落後）
  final _ekfLag = <double>[];     // 同上 ÷ 車速（秒）= 還沒補到的延遲
  final _ekfCross = <double>[];   // 橫向差絕對值（m）
  // 延遲估計（estimateGpsLag）：最近 90 秒 comma vEgo（每 0.1 秒）和 GPS 車速（收到時間），都用 _mono() 時間
  final _lagEgo = <(double, double)>[];
  final _lagGps = <(double, double)>[];
  static const _lagWindowSec = 90.0;
  // GPS 統計（每 gpsStatsEvery 寫一行到文字 log）
  DateTime? _gpsStatsAt;
  DateTime? _gpsLastArrive;
  int _gpsN = 0;
  int _gpsBadAcc = 0;
  final _gpsGaps = <double>[];
  final _gpsAges = <double>[];
  // 背景號誌偵測延遲統計（每 camStatsEvery 寫一行到文字 log；只算背景偵測，3D 道路畫面的不算）
  static const camStatsEvery = Duration(seconds: 30);
  DateTime? _camStatsAt;
  DateTime? _camLastAt;
  final _camCycle = <double>[];
  final _camInfer = <double>[];
  final _camNative = <double>[];
  final _camCapture = <double>[];
  final _camGap = <double>[];
  String _camModel = '';
  final _decider = ExpDecider();
  // 彎道（osm_curve.dart）
  final _curveDecider = CurveDecider();
  String _curveDist = curveDistDefault;
  CurveInfo? _curve;
  double _curveOdo = 0;
  List<CurvePt> _curvePts = const [];
  /// 不判斷彎道的原因（null = 照常）：no_road / no_data / stacked / gps
  String? _curveBlock = 'no_road';
  String? _cmdSrc;
  String? _lastCmd;
  DateTime? _lastSend;
  Timer? _timer;
  int _seq = 0;
  bool _sending = false;
  /// 2026-12-19：上一個指令還在送（_sending）時被略過的那次；送完馬上補送（原本要等下一次 0.5 秒定時送，指令改變最多晚 0.5 秒）
  Future<void> Function()? _resend;
  /// 送指令到 comma 的來回時間（秒，最近 [rttKeep] 筆成功的），彎道提前距離的延遲用
  final _rtts = <double>[];
  static const rttKeep = 20;
  double? _lastRttMs;
  double? get _rttS => _rtts.isEmpty ? null : _median(_rtts);
  DateTime? _skipUntil;
  String? _problem;
  String _commaStatus = '';
  bool? _commaOk;
  int _logN = 0;
  bool _logOpen = false;
  http.Client? _client;

  /// 道路畫面每次 build 呼叫；啟停延到下一個 microtask（不在 build 中改 ValueNotifier）
  void ensure(bool want, {String? host, UIState? ui, bool? junctions, bool? log, String? enterProfile, OsmSignalMode? signalMode, String? curveDist}) {
    _host = host;
    if (curveDist != null && curveDistOptions.contains(curveDist)) _curveDist = curveDist; // 彎道提前 E2E 距離
    if (signalMode != null && signalMode != _sigMode) _setSignalMode(signalMode); // 路口號誌 E2E 切換（2026-12-23）
    if (enterProfile != null) _decider.profile = enterProfile; // 路口號誌 E2E 切換距離（短 / 中 / 長）
    if (ui != null) _ui = ui;
    if (junctions != null) this.junctions = junctions;
    if (log != null) this.log = log;
    if (want == _want) return;
    _want = want;
    _sync();
  }

  /// 地圖要不要 EKF 位置（連線、地圖顯示中 = true）
  void ensureMap(Object user, bool want, {UIState? ui}) {
    if (ui != null) _ui = ui;
    if (want ? _mapUsers.add(user) : _mapUsers.remove(user)) _sync();
  }

  void _sync() => scheduleMicrotask(() {
    final on = _want || _mapUsers.isNotEmpty;
    if (_running && (!on || _e2e != _want)) _stop(); // E2E 開關時整個重來：E2E 從頭開始，和沒有地圖時完全一樣
    if (on && !_running) unawaited(_start());
  });

  /// 最近一筆定位時 EKF 可不可靠（斷訊時 [EkfSourceSelector] 會先退回 GPS，這裡記住斷訊前的結果）
  bool _mapEkfOk = false;
  /// EKF 最近一次採用 GPS 的時間（精度 25 m 以上的定位不給道路比對用，但 EKF 會依精度採用）
  DateTime? _ekfAt;

  /// 地圖用的車輛位置；null = 不可靠或沒連線（地圖改用手機 GPS），或斷訊太久（地圖停在原地）
  MapPose? mapPose() {
    final ui = _ui;
    if (!_running || ui == null || !ui.isConnected) return null;
    final now = DateTime.now();
    final e = _ekf.current(_mono());
    final v = ui.gearShifter == 'reverse' ? -_speed().abs() : _speed();
    final roads = _roads, dp = _drPos, tm = _tun.current;
    if (tm != null && roads != null && dp != null) {
      // 隧道：沿道路推算的位置，兩次推算之間（0.5 秒）用里程補
      final m = roads.advance(tm, math.max(0, _odo - dp.$3)) ?? tm;
      final (la, lo, h) = roads.positionOf(m);
      return MapPose(la, lo, h, v, predicted: true, onRoad: true);
    }
    if (e == null || !e.headingValid || !_mapEkfOk) return null;
    Duration since(DateTime? t) => t == null ? const Duration(days: 1) : now.difference(t);
    final gap = since(_fixAt) < since(_ekfAt) ? since(_fixAt) : since(_ekfAt);
    if (gap > ekfDrMaxAge || !(e.posStdM <= ekfDrMaxStd)) return null;
    return MapPose(e.lat, e.lon, e.bearingDeg % 360, v, yawRate: _lastYawForLog ?? 0, predicted: gap > fixStale);
  }

  /// 2026-12-23：路口號誌 E2E 切換模式（關閉 / 號誌、平交道、路口偵測 / 全部路口）
  OsmSignalMode _sigMode = OsmSignalMode.defaultMode;
  OsmSignalMode get signalMode => _sigMode;

  /// 執行中換模式：清掉相機狀態；關閉時目前目標也放掉。E2E 目標下一筆定位重算
  void _setSignalMode(OsmSignalMode m) {
    final prev = _sigMode;
    _sigMode = m;
    if (!_running || !_e2e) return;
    if (!m.usesCamera) {
      _camTarget = null;
      _camWantUntil = null;
      if (_camConf != null && _logOpen) OsmExpLog.instance.write('cam_conf', {'on': false, 'target': _camConf!.id, 'why': 'mode'});
      _camConf = _camConfAt = null;
      ObjectDetectionService.instance.signalPaused = false;
    }
    if (!m.enabled) _cur = _hold = null;
    if (_logOpen) OsmExpLog.instance.write('signal_mode', {'mode': m.name, 'prev': prev.name});
    debugPrint('[opview] 動態E2E-OSM：路口號誌 E2E 切換改成「${m.label}」');
  }

  Future<void> _start() async {
    _running = true;
    final e2e = _e2e = _want;
    final gen = ++_gen;
    _publish(status: tr('載入道路資料…', 'Loading road data…'));
    await _tiles.start(); // 只讀各檔的目錄；道路資料依位置一格一格讀（_onFix）
    if (gen != _gen) return;
    _tiles.onChanged = _onTile;
    _roads = _tiles.roads;
    _tileStatus = _tiles.status;
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied && e2e) perm = await Geolocator.requestPermission(); // 地圖自己會問
      if (gen != _gen) return;
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        _problem = tr('未允許位置權限', 'Location permission not granted');
      } else {
        _problem = null;
        // 2026-12-08 修正：Android 不指定 intervalDuration 時預設 5 秒一次（實車記錄：定位每 5 秒才更新，
        // 「定位太舊」占 43% 時間、指令一直在 ACC / 不介入之間跳）→ 指定 1 秒
        _gpsSub = Geolocator.getPositionStream(locationSettings: phoneLocationSettings()).listen(_onFix, onError: (Object e) => debugPrint('[opview] 動態E2E-OSM：GPS 錯誤 $e'));
      }
    } catch (e) {
      _problem = tr('無法使用手機定位（$e）', 'Phone location unavailable ($e)');
    }
    // 學習補償（跨行程）：每次開始都重讀，車速比例 / GPS 延遲在 EKF 重設前設定
    _learned = await OsmLearned.load();
    if (gen != _gen) return;
    if (e2e) _client = http.Client();
    _decider.reset();
    _curveReset('no_road');
    _curveDecider.reset();
    if (e2e) {
      ObjectDetectionService.instance.resetSignalOnly(); // 背景號誌偵測從 Lite1 重試
      ObjectDetectionService.instance.onSignals = _onCamFrame;
    }
    _odo = 0;
    _lastTick = DateTime.now();
    final today = learnDay(DateTime.now());
    final ls = _learned.scaleFor(today), ll = _learned.lagFor(today);
    _ekf.initScale = ls ?? 1.0;
    _ekf.initScaleStd = ls == null ? null : learnedScaleStd;
    _ekf.extraLagSec = ll ?? 0.0;
    _lagLearn.applied = ll ?? 0.0;
    _lagLearn.chain.clear();
    _learnSaveAt = null;
    _ekf.reset();
    _ekfMatch = null;
    _pos.reset();
    _srcEkfN = _srcGpsN = _ekfStale = _ekfGated = 0;
    _lagEgo.clear();
    _lagGps.clear();
    if (log && e2e) {
      _logOpen = true;
      unawaited(OsmExpLog.instance.start({
        'feature': 'osm_exp', 'roads': _roads?.nWays, 'roads_osm': _roads?.info.osmAt.toIso8601String(),
        'tiles': _tiles.tileCount, 'packs': [for (final p in _tiles.packs) p.name], 'junctions': junctions, 'signal_mode': _sigMode.name,
        'learn': {'scale': ls, 'lag': ll},
      }));
    }
    _timer = Timer.periodic(tick, (_) => _onTick(gen));
    debugPrint('[opview] ${e2e ? '動態E2E模式-OSM判定' : '地圖車輛位置（EKF）'} 開始'
        '（學習補償：車速比例 ${ls?.toStringAsFixed(3) ?? '-'}、GPS 額外延遲 ${ll?.toStringAsFixed(2) ?? '-'} 秒）');
  }

  void _stop() {
    final e2e = _e2e;
    _running = _e2e = false;
    _mapEkfOk = false;
    _ekfAt = null;
    _gen++;
    _tiles.stop();
    _roads = null;
    // 2026-12-20：停止時還在送的那筆回來會直接 return，留下的補送是舊的（舊 gen、舊指令）；
    // 不清掉的話，下次開始送完第一筆會把舊指令（可能是 blended）補送出去
    _resend = null;
    _timer?.cancel();
    _timer = null;
    _gpsSub?.cancel();
    _gpsSub = null;
    _client?.close();
    _client = null;
    if (ObjectDetectionService.instance.onSignals == _onCamFrame) ObjectDetectionService.instance.onSignals = null;
    _flushCamStats(DateTime.now()); // 不滿 30 秒的也寫出來
    _camStatsAt = _camLastAt = null;
    _fix = null;
    _fixAt = null;
    _match = null;
    _trusted = null;
    _trustedAt = null;
    _tun.reset();
    _tunAt = null;
    _tunDone = false;
    _ekfDr = _ekfDrDone = false;
    _ekfDrAt = null;
    _drPos = null;
    _exitGate.reset();
    _known = false;
    _stacked = false;
    _camera = false;
    _camWantUntil = null;
    _camTarget = null;
    _curveReset('no_road');
    _curveDecider.reset();
    _jn = null;
    _camConf = _camConfAt = null;
    if (e2e) { // 學習值只在 E2E 執行時記，地圖只拿來用
      _learnScale();
      unawaited(_learned.save());
    }
    ObjectDetectionService.instance.signalPaused = false;
    _adjacent = 0;
    _odoHist.clear();
    _gpsStatsAt = _gpsLastArrive = null;
    _gpsN = _gpsBadAcc = 0;
    _gpsGaps.clear();
    _gpsAges.clear();
    _cur = _hold = null;
    _next = _jnNext = null;
    _matchOkAt = null;
    _keepN = _nextN = 0;
    _lastCmd = null;
    _commaOk = null;
    if (_logOpen) {
      _logOpen = false;
      unawaited(OsmExpLog.instance.stop({'feature': 'osm_exp', 'sent': _seq}));
    }
    _publish(status: '');
    debugPrint('[opview] ${e2e ? '動態E2E模式-OSM判定' : '地圖車輛位置（EKF）'} 停止');
  }

  /// 車速：連上 comma 用 vEgo，否則 GPS 車速
  double _speed() {
    final ui = _ui;
    if (ui != null && ui.isConnected && ui.vEgo.isFinite) return ui.vEgo;
    final f = _fix;
    return f != null && f.speed.isFinite && f.speed > 0 ? f.speed : 0.0;
  }

  void _onFix(Position p) {
    if (!p.latitude.isFinite || !p.longitude.isFinite || (p.latitude == 0 && p.longitude == 0)) return;
    final arrive = DateTime.now();
    if (_gpsLastArrive != null) _gpsGaps.add(arrive.difference(_gpsLastArrive!).inMilliseconds / 1000);
    _gpsLastArrive = arrive;
    _gpsN++;
    // 2026-12-14：時間戳沒有比上一筆新（同一筆重送、時間倒退）→ 整筆跳過，EKF 也不更新
    if (!_pos.acceptTimestamp(p.timestamp)) return;
    _gpsAges.add(arrive.difference(p.timestamp).inMilliseconds / 1000);
    final gr = _ekfGps(p, arrive);
    if (!p.accuracy.isFinite || p.accuracy > gpsMaxAcc) {
      _gpsBadAcc++;
      return;
    }
    if (p.speed.isFinite && p.speed > headingMinSpeed && p.heading.isFinite && p.heading >= 0) _heading = p.heading % 360;
    final now = DateTime.now();
    // 2026-12-14：推算中（隧道 / EKF）收到定位：離推算位置太遠先不採用，等下一筆和它一致（出隧道頭一兩筆常跳）
    final dp = _drPos;
    if (_dr != null && dp != null) {
      final fixOdo = _odoAt(p.timestamp.millisecondsSinceEpoch);
      if (!_exitGate.check(p.latitude, p.longitude, fixOdo, p.timestamp.millisecondsSinceEpoch / 1000, dp.$1, dp.$2, dp.$3)) {
        debugPrint('[opview] 動態E2E-OSM：推算中收到定位，離推算位置 ${_exitGate.lastDistM.round()} m，先不採用');
        if (_logOpen) {
          OsmExpLog.instance.write('dr_wait', {'mode': _dr, 'dist': _r(_exitGate.lastDistM), 'acc': _r(p.accuracy)});
        }
        return;
      }
    }
    _fix = p;
    _fixAt = p.timestamp.isAfter(now) ? now : p.timestamp;
    _tunDone = false;
    _ekfDrDone = false;
    if (_tun.active) {
      _tunnelEnd('gps');
    }
    if (_ekfDr) _ekfDrEnd('gps');
    _drPos = null;
    _exitGate.reset();
    // 位置來源（v2.1.0；v2.1.1 抽到 ExpPositionPicker）：EKF 可靠就用 EKF 的位置與航向（現在的位置，里程基準 = 現在），
    // 否則退回 GPS（里程扣掉定位到現在走的距離）
    final tm = _mono();
    final pos = _pos.pick(
        ekf: _ekf.current(tm), sinceInitSec: _ekf.secondsSinceInit(tm), gps: gr,
        gpsLat: p.latitude, gpsLon: p.longitude, gpsHeadingDeg: _heading,
        odo: _odo, speedMs: _speed(), fixAgeSec: now.difference(_fixAt!).inMicroseconds / 1e6);
    _mapEkfOk = pos.fromEkf || _mapEkfOk && _src.why == 'ok'; // 斷訊恢復後不用再等連續 2 筆
    if (pos.fromEkf) {
      _srcEkfN++;
    } else {
      _srcGpsN++;
    }
    final lat = pos.lat, lon = pos.lon, odoAtFix = pos.odoAtFix;
    _tiles.moveTo(lat, lon);
    final h = pos.headingDeg;
    if (h == null) {
      _known = false;
      _unknownWhy = 'heading';
      return;
    }
    _matchAt(lat, lon, h, odoAtFix, now);
  }

  /// 比對道路、往前找號誌、設定目標。[fromFix] = 來自定位（false = 斷訊時 EKF 推算，不更新「最後一次可信比對」）
  void _matchAt(double lat, double lon, double h, double odoAtFix, DateTime now, {bool fromFix = true}) {
    _Target? t, tNext;
    var keep = false;
    final roads = _roads;
    RoadMatch? m;
    if (roads != null) {
      final trusted = _trusted != null && _trustedAt != null && now.difference(_trustedAt!) < trustKeep;
      m = roads.match(lat, lon, h, _speed(), prev: trusted ? _trusted : _match, prevTrusted: trusted);
      if (!_e2e) { // 只給地圖位置：記住在哪一條路（隧道推算用），不找號誌與彎道
        _match = m;
        if (m != null && !m.ambiguous && fromFix) {
          _trusted = m;
          _trustedAt = now;
          _trustOdo = odoAtFix;
        }
        return;
      }
      _stacked = false;
      _camTarget = null;
      final prevJn = _jn, prevJnNext = _jnNext;
      _jn = null;
      _jnNext = null;
      _adjacent = m?.adjacent.length ?? 0;
      // 2026-12-23：只有「號誌、平交道、路口偵測」模式找相機目標（關閉 / 全部路口不開相機）
      if (_sigMode.usesCamera && m != null && (m.ambiguous || m.adjacent.isNotEmpty)) {
        // 上下重疊 / 相鄰平行道路：各候選道路往前找路口或號誌（2026-12-09：含沒標號誌的路口；國道上的不算），
        // 最近的那個在 [cameraAheadM] 內才開相機
        RoadAhead? near;
        for (final c in [m, ...m.alts, ...m.adjacent]) {
          final a = roads.ahead(c, junctions: junctions && !_motorway(roads, c));
          if (a != null && a.kind != roadKindRail && (near == null || a.d < near.d)) near = a; // 平交道不開相機
        }
        if (near != null) {
          _camTarget = _Target(roads.idOf(near), near.d, near.centerD, near.kind, near.road,
              m.ambiguous ? 'stacked' : 'adjacent', odoAtFix);
        }
      }
      if (m == null) {
        _known = false;
        _unknownWhy = 'no_road';
        // 2026-12-24：比對失敗（一筆定位跳掉、路口中央）不清掉目標：最近 [targetKeep] 內比對過，
        // 目標、下一個目標、jn 都保留，照 comma 里程推算距離（和精度差、沒航向的定位一樣處理）；
        // 原本直接清掉，E2E 斷 1～1.5 秒，而且送給 comma 的 kind / sig_m / jn_m 變 null
        final ok = _matchOkAt;
        if (ok != null && now.difference(ok) <= targetKeep && (_cur != null || _hold != null || prevJn != null)) {
          _jn = prevJn;
          _jnNext = prevJnNext;
          _keepN++;
          keep = true;
        }
      } else {
        _matchOkAt = now;
        // 2026-12-09：E2E 目標只算有號誌的（路口號誌 / 行人穿越號誌 / 平交道）；
        // 沒標號誌的路口不直接切 E2E，改成開號誌偵測（相機兩次看到號誌 → 當成有號誌的路口，照距離切換）
        _known = true;
        final layers = m.ambiguous ? [m, ...m.alts] : [m];
        final src = m.ambiguous ? 'stacked' : 'road';
        if (m.ambiguous) {
          _stacked = true; // 上下重疊分不出哪一層：每一層都往前找，取最近的
        } else {
          if (fromFix) {
            _trusted = m;
            _trustedAt = now;
            _trustOdo = odoAtFix;
          }
        }
        RoadAhead? sig, jn, jnAny;
        for (final c in layers) {
          final a = roads.ahead(c);
          if (a != null && (sig == null || a.d < sig.d)) sig = a;
          // 2026-12-22：給 comma 的 jn_m（不看 junctions 設定；國道交流道匯入點不算）
          if (!_motorway(roads, c)) {
            final b = roads.ahead(c, junctions: true);
            if (b != null && b.kind == roadKindJunction && (jnAny == null || b.d < jnAny.d)) jnAny = b;
          }
          // 國道（motorway / motorway_link）沒有平面路口：交流道匯入點不算無號誌路口
          if (junctions && !_motorway(roads, c)) {
            final b = roads.ahead(c, junctions: true);
            if (b != null && b.kind == roadKindJunction && (jn == null || b.d < jn.d)) jn = b;
          }
        }
        // 2026-12-23：依模式選 E2E 目標——關閉沒有；全部路口：沒標號誌的路口比號誌近就用它（上下重疊時不算）
        final e2e = pickE2eTarget(sig, jn, mode: _sigMode, stacked: m.ambiguous);
        if (e2e != null) {
          t = _Target(roads.idOf(e2e), e2e.d, e2e.centerD, e2e.kind, e2e.road, src, odoAtFix);
        }
        if (jnAny != null) {
          _jn = _Target(roads.idOf(jnAny), jnAny.d, jnAny.centerD, jnAny.kind, jnAny.road, 'junction', odoAtFix);
        }
        // 2026-12-24：預先找好下一個目標與下一個沒標號誌的路口（往前到 [OsmRoads.nextMaxM]）
        final idOf = roads.idOf;
        final allJn = _sigMode.allJunctions && junctions && !m.ambiguous;
        final cands = <RoadAhead>[], jnCands = <RoadAhead>[];
        for (final c in layers) {
          final noMw = !_motorway(roads, c);
          cands.addAll(roads.aheadList(c, junctions: allJn && noMw, maxM: OsmRoads.nextMaxM));
          if (noMw) {
            jnCands.addAll(roads.aheadList(c, junctions: true, maxM: OsmRoads.nextMaxM)
                .where((a) => a.kind == roadKindJunction));
          }
        }
        final nx = pickNextE2eTarget(cands, e2e, idOf, mode: _sigMode, stacked: m.ambiguous);
        if (nx != null) tNext = _Target(idOf(nx), nx.d, nx.centerD, nx.kind, nx.road, src, odoAtFix);
        final jx = jnAny == null ? null : pickNextE2eTarget(jnCands, jnAny, idOf, mode: OsmSignalMode.all);
        if (jx != null) _jnNext = _Target(idOf(jx), jx.d, jx.centerD, jx.kind, jx.road, 'junction', odoAtFix);
        // 一般道路：前方沒標號誌的路口比有號誌的近 → 這個路口開相機（重疊 / 相鄰道路上面已經選好相機目標）；
        // 只有「號誌、平交道、路口偵測」模式
        if (_camTarget == null && jn != null && junctionNeedsCamera(sig, jn, mode: _sigMode)) {
          _camTarget = _Target(roads.idOf(jn), jn.d, jn.centerD, jn.kind, jn.road, 'junction', odoAtFix);
        }
      }
      _curveFind(roads, m, odoAtFix);
    }
    _match = m;
    if (roads == null) {
      _known = false;
      _unknownWhy = 'no_data';
      // 這一格還在讀（例如剛開始、換格子）：有目標就照里程推算，和比對失敗一樣最多保留 [targetKeep]
      final ok = _matchOkAt;
      keep = ok != null && now.difference(ok) <= targetKeep && (_cur != null || _hold != null || _jn != null);
      if (keep) _keepN++;
      if (ok == null || now.difference(ok) > targetKeep) _curveReset('no_data');
    }
    if (keep) return;
    _next = tNext;
    _setTarget(t);
  }

  void _curveReset(String why) {
    _curve = null;
    _curvePts = const [];
    _curveBlock = why;
  }

  /// 前方曲率與急彎點（每次比對道路後）
  void _curveFind(OsmRoads roads, RoadMatch? m, double odo) {
    if (m == null || m.ambiguous) {
      _curveReset(m == null ? 'no_road' : 'stacked');
      return;
    }
    final c = OsmCurve.analyze(roads, m, chord: OsmCurve.chordFor(_speed()));
    _curve = c;
    _curveOdo = odo;
    _curvePts = c == null ? const [] : CurveDecider.sharpPoints(c, odo);
    _curveBlock = null;
  }

  /// EKF 更新（影子）：每筆 GPS 都給（精度差的由 R 決定採信程度，不在這裡丟掉）
  EkfGpsResult _ekfGps(Position p, DateTime arrive) {
    final age = arrive.difference(p.timestamp).inMicroseconds / 1e6;
    final hasBearing = p.speed.isFinite && p.speed > headingMinSpeed && p.heading.isFinite && p.heading >= 0;
    final r = _ekf.onGps(p.latitude, p.longitude, p.accuracy, hasBearing ? p.heading : null, _mono(),
        headingAccuracy: p.headingAccuracy, speedMs: p.speed.isFinite ? p.speed : null, ageSec: age);
    if (p.speed.isFinite && p.speed >= 0) {
      final t = _mono();
      _lagGps.add((t, p.speed));
      while (_lagGps.isNotEmpty && t - _lagGps.first.$1 > _lagWindowSec) {
        _lagGps.removeAt(0);
      }
    }
    if (r.init) return r;
    if (r.stale) {
      _ekfStale++;
      return r;
    }
    _ekfUpd++;
    if (r.accepted) _ekfAt = arrive;
    if (r.reset) _ekfReset++;
    if (!r.accepted) _ekfRej++;
    if (r.gated) _ekfGated++;
    if (r.speedUsed) _ekfSpd++;
    final v = _speed();
    if (r.accepted && !r.reset && v > 8 && r.along.isFinite) {
      _ekfAlong.add(r.along);
      _ekfLag.add(-r.along / v);
      _ekfCross.add(r.cross.abs());
    }
    if (_logOpen) {
      OsmExpLog.instance.write('ekf_upd', {
        'acc': _r(p.accuracy), 'age': _r(age), 'lag': _r(r.lagSec), 'v': _r(v), 'gps_spd': _r(p.speed),
        'hd': hasBearing ? _r(p.heading) : null, 'hd_acc': _r(p.headingAccuracy),
        'along': _r(r.along), 'cross': _r(r.cross), 'dist': _r(r.dist),
        'ok': r.accepted, if (r.reset) 'reset': true, if (r.gated) 'gated': true, 'hd_used': r.headingUsed, 'spd_used': r.speedUsed,
        'turn': r.turning, 'hd_sig': _r(r.headingSigmaDeg.isFinite ? r.headingSigmaDeg : null),
        'yaw': _r3(_lastYawForLog),
      });
    }
    return r;
  }

  /// 每 30 秒一行 EKF 統計（和 GPS 統計同一時間）
  void _ekfStats(int secs, {double ageMed = double.nan}) {
    String f(double v) => v.isFinite ? v.toStringAsFixed(1) : '-';
    final along = _median(_ekfAlong), lag = _median(_ekfLag), cross = _median(_ekfCross);
    final loc = _ekf.current(_mono());
    // GPS 延遲（車速曲線比對）：只在這段時間有加減速時估得出來
    final est = estimateGpsLag(_lagEgo, _lagGps);
    // 2026-12-16 學習補償：連續 3 次可信估計才套用額外延遲（osm_learn.dart LagLearner）
    final newLag = _lagLearn.onEstimate(est, ageMed);
    if (newLag != null) {
      _ekf.extraLagSec = newLag;
      _learned.putLag(newLag, learnDay(DateTime.now()));
      debugPrint('[opview] 動態E2E-OSM 學習補償：GPS 額外延遲改為 ${newLag.toStringAsFixed(2)} 秒');
      if (_logOpen) OsmExpLog.instance.write('learn_upd', {'kind': 'lag', 'v': _r(newLag)});
    }
    final estTxt = est == null
        ? '車速變化不夠，估不出 GPS 延遲'
        : 'GPS 延遲估計 ${est.lagSec.toStringAsFixed(2)} 秒（相關 ${est.corr.toStringAsFixed(2)}、${est.n} 筆'
            '${est.corr < 0.8 ? '，不可信' : ''}）';
    debugPrint('[opview] 動態E2E-OSM EKF（$secs 秒）：更新 $_ekfUpd 筆、略過 $_ekfRej 筆、重設 $_ekfReset 次；'
        '車速 > 8 m/s 時 GPS 比推算位置 ${along.isFinite && along < 0 ? '落後' : '超前'} ${f(along.abs())} m'
        '（約 ${f(lag)} 秒，${_ekfAlong.length} 筆），橫向差中位數 ${f(cross)} m；'
        '位置標準差 ${loc == null ? '-' : f(loc.posStdM)} m、航向標準差 ${loc == null ? '-' : f(loc.headingStdDeg)}°'
        '${loc != null && !loc.headingValid ? '（航向未校正）' : ''}；'
        '車速比例 ${loc == null ? '-' : loc.speedScale.toStringAsFixed(3)}（GPS 車速採用 $_ekfSpd 筆）；'
        '道路比對用 EKF $_srcEkfN 次、GPS $_srcGpsN 次（目前 ${_src.useEkf ? 'EKF' : 'GPS，${_src.why}'}）；'
        '馬氏距離擋下 $_ekfGated 筆、太舊沒套用 $_ekfStale 筆、時間戳沒更新跳過 ${_pos.oldFixes} 筆；$estTxt');
    if (_logOpen) {
      OsmExpLog.instance.write('ekf_stats', {'s': secs, 'n': _ekfUpd, 'rej': _ekfRej, 'reset': _ekfReset,
        'along_med': _r(along), 'lag_med': _r(lag), 'cross_med': _r(cross), 'samples': _ekfAlong.length,
        'pos_std': _r(loc?.posStdM), 'hd_std': _r(loc?.headingStdDeg), 'hd_ok': loc?.headingValid,
        'lag_est': _r(est?.lagSec), 'lag_corr': _r(est?.corr), 'lag_n': est?.n, 'lag_ego_std': _r(est?.egoStd),
        'scale': _r3(loc?.speedScale), 'scale_std': _r3(_ekf.initialized ? _ekf.speedScaleSigma : null), 'spd_n': _ekfSpd,
        'src_ekf': _srcEkfN, 'src_gps': _srcGpsN, 'gated': _ekfGated, 'stale_fix': _ekfStale,
        'old_fix': _pos.oldFixes,
        'lag_applied': _r(_ekf.extraLagSec), 'lag_why': _lagLearn.lastWhy, 'lag_extra': _r(_lagLearn.lastExtra), 'lag_sharp': _r3(_lagLearn.lastSharp),
        'lag_chain': _lagLearn.chain.length, 'age_med': _r(ageMed.isFinite ? ageMed : null)});
    }
    _ekfUpd = _ekfRej = _ekfReset = _ekfSpd = 0;
    _srcEkfN = _srcGpsN = _ekfStale = _ekfGated = 0;
    _pos.oldFixes = 0;
    _ekfAlong.clear();
    _ekfLag.clear();
    _ekfCross.clear();
  }

  /// 學習補償（每 30 秒，和 GPS 統計同時）：車速比例、保存（每 60 秒）
  void _learnTick(DateTime now) {
    if (!_e2e) return;
    _learnScale();
    if (_learned.dirty && (_learnSaveAt == null || now.difference(_learnSaveAt!) >= learnSaveEvery)) {
      _learnSaveAt = now;
      unawaited(_learned.save());
    }
  }

  /// EKF 車速比例收斂（標準差 < 0.01）就記下來
  void _learnScale() {
    if (!_ekf.initialized) return;
    _learned.putScale(_ekf.speedScale, _ekf.speedScaleSigma, learnDay(DateTime.now()));
  }

  static bool _motorway(OsmRoads roads, RoadMatch m) {
    final c = roads.wayClass(m.way);
    return c == 0 || c == 8;
  }

  /// 換到另一格道路資料（RoadTiles 讀好時）：道路編號整批換掉，用坐標找回同一條路；目標的識別是路口坐標，不用改。
  /// 找不回來的就放掉，下一筆定位照一般規則重新比對
  void _onTile() {
    final old = _roads, now = _tiles.roads;
    _tileStatus = _tiles.status;
    if (identical(old, now)) return;
    _roads = now;
    RoadMatch? move(RoadMatch? m) => m == null || old == null || now == null ? null : now.remap(old, m);
    _match = move(_match);
    _trusted = move(_trusted);
    _ekfMatch = move(_ekfMatch);
    if (_tun.active) {
      final m = move(_tun.current);
      if (m != null) {
        _tun.rebase(m);
      } else {
        _tunnelEnd('tile');
      }
    }
    if (_logOpen) OsmExpLog.instance.write('tile', {'to': _tiles.tileLabel, 'st': _tileStatus.name, 'ways': now?.nWays, 'kept': _match != null});
  }

  void _setTarget(_Target? t) {
    final cur = _cur;
    if (cur != null && t?.id != cur.id && _dNow(cur) < holdWithinM) {
      // 換目標了，但舊目標就在眼前（通過中）：保留到通過 15 m
      if (_hold == null || _hold!.id != cur.id) _hold = cur;
    }
    if (t != null && _hold != null && t.id == _hold!.id) _hold = null; // 同一個路口：延續
    _cur = t;
  }

  double _dNow(_Target t) => t.d - (_odo - t.odo);

  static double _median(List<double> x) {
    if (x.isEmpty) return double.nan;
    final s = [...x]..sort();
    return s[s.length ~/ 2];
  }

  /// 每 30 秒一行：GPS 收到幾筆、精度太差捨棄幾筆、到達間隔、定位時間到收到的延遲
  void _gpsStats(DateTime now) {
    _gpsStatsAt ??= now;
    if (now.difference(_gpsStatsAt!) < gpsStatsEvery) return;
    final secs = now.difference(_gpsStatsAt!).inSeconds;
    String f(double v) => v.isFinite ? v.toStringAsFixed(1) : '-';
    final maxGap = _gpsGaps.isEmpty ? double.nan : _gpsGaps.reduce(math.max);
    final noFix = _gpsLastArrive == null ? '從未收到' : '${f(now.difference(_gpsLastArrive!).inMilliseconds / 1000)} 秒前';
    debugPrint('[opview] 動態E2E-OSM GPS（$secs 秒）：收到 $_gpsN 筆、精度超過 ${gpsMaxAcc.round()} m 捨棄 $_gpsBadAcc 筆，'
        '間隔中位數 ${f(_median(_gpsGaps))} 秒 / 最長 ${f(maxGap)} 秒，定位延遲中位數 ${f(_median(_gpsAges))} 秒，最後一筆 $noFix');
    if (_logOpen) {
      OsmExpLog.instance.write('gps_stats', {'s': secs, 'n': _gpsN, 'bad_acc': _gpsBadAcc,
        'gap_med': _r(_median(_gpsGaps)), 'gap_max': _r(maxGap), 'age_med': _r(_median(_gpsAges))});
    }
    _ekfStats(secs, ageMed: _median(_gpsAges));
    _learnTick(now);
    _gpsStatsAt = now;
    _gpsN = _gpsBadAcc = 0;
    _gpsGaps.clear();
    _gpsAges.clear();
  }

  void _onTick(int gen) {
    if (gen != _gen) return;
    final now = DateTime.now();
    final dt = (now.difference(_lastTick ?? now).inMicroseconds / 1e6).clamp(0.0, 1.0);
    _lastTick = now;
    final v = _speed();
    _odo += v * dt;
    // EKF 推算（影子）：comma 角速度（模型 orientationRate，沒有時方向盤推算；右轉為正 = 順時針）
    final ui = _ui;
    final tm = _mono();
    // 2026-12-25：comma 的 vEgo 倒車時也是正值 → R 檔時給 EKF 負車速（原本往車頭方向推，停車場倒車會差到約 20 m）。
    // 模型角速度是車身實際轉動，倒車不用變號；方向盤推算的（v·tanδ／L）要跟著車速變號
    final rev = ui != null && ui.isConnected && ui.gearShifter == 'reverse';
    var yawNow = ui != null && ui.isConnected ? ui.egoYawRate : null;
    if (rev && yawNow != null && ui.egoYawRateSource == 'steering') yawNow = -yawNow;
    _lastYawForLog = yawNow;
    _ekf.predict(rev ? -v.abs() : v, yawNow, tm);
    if (ui != null && ui.isConnected && ui.vEgo.isFinite) { // 只收 comma vEgo（GPS 車速自己比自己沒意義）
      _lagEgo.add((tm, v));
      while (_lagEgo.isNotEmpty && tm - _lagEgo.first.$1 > _lagWindowSec + 3) {
        _lagEgo.removeAt(0);
      }
    }
    _odoHist.add((now.millisecondsSinceEpoch, _odo));
    while (_odoHist.length > 60) {
      _odoHist.removeAt(0);
    }
    // 2026-12-14：定位逾時 → 來源退回 GPS、原因 stale（斷訊時本來就不比對；這是讓狀態與紀錄不停在最後的值）
    _pos.tick(_fixAt == null ? double.infinity : now.difference(_fixAt!).inMicroseconds / 1e6);
    final stale = _fixAt == null || now.difference(_fixAt!) > fixStale;
    if (stale && !_tunnelTick(now) && !_ekfDrTick(now)) {
      // 定位太舊：狀態顯示「定位太舊」；目前目標先照 comma 車速推算，超過 targetKeep 才放掉
      if (_fixAt == null || now.difference(_fixAt!) > targetKeep) {
        _cur = null;
        _next = null;
        // 彎道：切了就照 comma 里程推算到通過；還沒切 → 不再判斷新的
        if (!_curveDecider.active) _curveReset('gps');
      }
      _known = false;
      _unknownWhy = 'gps';
    }
    _gpsStats(now);
    if (!_e2e) return; // 只給地圖位置：不判斷、不送指令
    // 2026-12-24：舊目標保留到和 ExpDecider 同一個距離（過 passM）就放，同一個 tick 換到新目標。
    // 原本 −12 m 才放、ExpDecider 在 −10 m 就不算，中間 2 m 沒有候選，低速時超過 0.5 秒防彈跳就送出 null
    final hold = _hold;
    if (hold != null && _dNow(hold) < -ExpDecider.passM) _hold = null;
    // 2026-12-24：目前目標過了 passM、新的定位還沒來換目標 → 直接接上預先找好的下一個（距離照里程推算）；
    // 下一個還在 [OsmRoads.maxAheadM] 外就先不接（下一筆定位照樣找不到它，接了反而跳一下）
    final cur0 = _cur, nx = _next;
    if (_hold == null && cur0 != null && _dNow(cur0) < -ExpDecider.passM && nx != null && nx.id != cur0.id &&
        _dNow(nx) >= -ExpDecider.passM && _dNow(nx) <= OsmRoads.maxAheadM) {
      _cur = nx;
      _next = null;
      _nextN++;
      if (_logOpen) OsmExpLog.instance.write('tgt_next', {'from': cur0.id, 'to': nx.id, 'd': _r(_dNow(nx)), 'v': _r(v)});
    }
    final jn0 = _jn, jx = _jnNext;
    if (jn0 != null && _dNow(jn0) < -ExpDecider.passM && jx != null && jx.id != jn0.id) {
      _jn = jx;
      _jnNext = null;
    }
    // 2026-12-09：相機確認過的路口（沒標號誌、但看到號誌）也是 E2E 目標；比目前目標近就用它
    var t = _hold ?? _cur;
    final cf = _camConf;
    if (cf != null && _dNow(cf) >= -ExpDecider.passM && (t == null || _dNow(cf) < _dNow(t))) t = cf;
    final d = t == null ? null : _dNow(t);
    _lastT = t;
    // 相機：上下重疊 / 相鄰平行道路，而且任一條候選道路前方 200 m 內有號誌 → 開（離開後保留 30 秒）
    final ct = _camTarget;
    final cd = ct == null ? null : _dNow(ct);
    // 2026-12-09：車速上限（一般 80；省道上的號誌 / 平交道 90）以上不偵測（也不切換）：不延長相機需求（30 秒後停止）
    // 2026-12-09：相機用「相機目標」的上限——沒標號誌的路口 80 km/h（實車 17:08 台76：E2E 目標是省道號誌、上限 90，
    // 相機在 80–87 km/h 還在掃、還確認了交流道匯入點）。先算相機的，再算 E2E 目標的（_limitKph 會記 limit_by 給 log）
    final camLimit = ct == null ? null : _limitKph(ct);
    final limit = _limitKph(t);
    final fast = v * 3.6 >= limit;
    final camFast = fast || (camLimit != null && v * 3.6 >= camLimit);
    // 2026-12-22：相機依車速和辨識延遲提早開始掃描、確認距離也加上延遲（所有相機目標：沒標號誌的路口、上下層、相鄰道路）
    final scanM = _camScanM(v);
    if (!camFast && _fixAt != null && now.difference(_fixAt!) <= fixStale && cd != null && cd <= scanM && cd >= -ExpDecider.passM) {
      _camWantUntil = now.add(cameraLinger);
    }
    // signalAhead 每 tick 都要呼叫（累計看到號誌後開過的距離；背景偵測時沒有別人呼叫）
    final od = ObjectDetectionService.instance;
    _camSeen = od.signalAhead(v);
    // 2026-12-09：重疊 / 相鄰道路——相機兩次看到號誌（前方 200 m 內有候選號誌時）→ 確認前方路口、暫停掃描；
    // 過路口 10 m 或逾時 → 解除、恢復掃描。確認只讓 >= 70 km/h 也能照 OSM 距離切換（相機不單獨決定）
    final conf = _camConf;
    if (conf != null && (_dNow(conf) < -ExpDecider.passM || now.difference(_camConfAt!) > camConfMax)) {
      debugPrint('[opview] 背景號誌偵測：路口確認解除（${_dNow(conf) < -ExpDecider.passM ? '已過路口' : '逾時'}），恢復掃描');
      if (_logOpen) OsmExpLog.instance.write('cam_conf', {'on': false, 'target': conf.id, 'd': _r(_dNow(conf))});
      _camConf = _camConfAt = null;
    } else if (conf == null && !camFast && _camSeen && ct != null && cd != null && cd <= _camConfM(v) &&
        cd > 0) { // 2026-12-21：已經過的路口不確認（原本 >= −10 m，路口中央 / 剛過才確認也會切 E2E）
      _camConf = ct;
      _camConfAt = now;
      od.intersection.clear();
      _camLastAt = null; // 暫停期間不算進「兩張間隔」
      debugPrint('[opview] 背景號誌偵測：兩次看到號誌，確認前方路口（${cd.round()} m，${ct.src}，${(v * 3.6).round()} km/h），暫停掃描');
      if (_logOpen) OsmExpLog.instance.write('cam_conf', {'on': true, 'target': ct.id, 'd': _r(cd), 'src': ct.src, 'v': _r(v)});
    }
    _camera = _camConf != null;
    // 暫停掃描：已確認路口，或車速 >= 相機目標的上限（模型不釋放）
    od.signalPaused = _camConf != null || camFast;
    // 重疊 / 相鄰道路：照 OSM 距離，>= 70 km/h 要相機確認過（ExpDecider.stackedOsmKph）
    // 2026-12-25：號誌點畫在路口中心 → 最小距離多算停止線 10 m（ExpDecider.stopMFor）
    _stopM = ExpDecider.stopMFor(t?.d, t?.centerD);
    _decider.update(dt, d, v, targetId: t?.id, stacked: (_stacked || _adjacent > 0) && _known, camera: _camera, limitKph: limit,
        rttS: _rttS, stopM: _stopM);
    // 2026-12-08 第三版：只送 E2E（'blended'）或不介入（null）——遠離路口交回 comma 的 long_blend.py / AEM 判斷
    // 彎道（急彎前、照目前車速過彎側向加速度太大 → E2E；osm_curve.dart CurveDecider）。號誌、彎道任一個要 E2E 就送 'blended'
    _curveDecider.update(dt, _odo, v, _curvePts, dist: _curveDist, block: _curveBlock, rttS: _rttS);
    final cc = _curveDecider.crit;
    final cmd = _decider.command ?? _curveDecider.command;
    _cmdSrc = _decider.command != null ? 'signal' : _curveDecider.command != null ? 'curve' : null;
    final changed = cmd != _lastCmd;
    if (changed) {
      if (_logOpen) {
        OsmExpLog.instance.write('exp_cmd', {'mode': cmd, 'prev': _lastCmd, 'd': _r(d), 'v': _r(v), 'why': _decider.why,
          'target': t?.id, 'kind': t == null ? null : kindName(t.kind), 'src': _cmdSrc,
          'curve_d': cc == null ? null : _r(cc.odo - _odo), 'curve_kph': cc == null ? null : _r(cc.vt * 3.6),
          'curve_why': _curveDecider.why});
      }
      debugPrint('[opview] 動態E2E-OSM指令：${cmd ?? '不要求'}（${_cmdSrc == 'curve' && cc != null ? '彎道 建議 ${(cc.vt * 3.6).round()} km/h '
          '${(cc.odo - _odo).round()} m' : d == null ? '-' : '${d.round()} m'}，${(v * 3.6).round()} km/h）');
      _lastCmd = cmd;
    }
    if (changed || _lastSend == null || now.difference(_lastSend!) >= sendEvery) {
      _lastSend = now;
      unawaited(_send(gen, cmd, t, d, v));
    }
    _publish(target: t, d: d);
  }

  /// 隧道推算（2026-12-14）：定位太舊時每 tick 呼叫；回傳 true = 正在推算（位置吸附在道路上，目標照常更新）
  bool _tunnelTick(DateTime now) {
    final roads = _roads;
    if (roads == null) return false;
    if (!_tun.active) {
      final tr = _trusted, at = _trustedAt;
      if (_tunDone || tr == null || at == null || now.difference(at) > tunnelTrustMax) return false;
      if (_tunAt != null && now.difference(_tunAt!) < sendEvery) return false;
      _tunAt = now;
      if (!_tun.tryStart(roads, tr, _trustOdo, _odo, scale: _ekf.current(_mono())?.speedScale ?? 1)) return false;
      final m = _tun.current!;
      debugPrint('[opview] 動態E2E-OSM：定位中斷、判斷是隧道，'
          '吸附 ${roads.wayName(m.way)}，從最後定位處沿路推算 ${_tun.distance.round()} m');
      if (_logOpen) {
        OsmExpLog.instance.write('tunnel', {'on': true, 'd': _r(_tun.distance),
          'way': m.way, 'name': roads.wayName(m.way), 'in': roads.isTunnel(m.way)});
      }
      if (_ekfDr) _ekfDrEnd('tunnel');
      _tunApply(roads, m);
      return true;
    }
    if (_tunAt != null && now.difference(_tunAt!) < sendEvery) return true; // 兩次推算之間：目標照里程推算
    _tunAt = now;
    final e = _ekf.current(_mono());
    final m = _tun.step(roads, _odo, speed: _speed(),
        ekf: e != null && e.headingValid ? (lat: e.lat, lon: e.lon, hd: e.bearingDeg) : null);
    if (m == null) {
      _tunnelEnd(_tun.exitWhy ?? 'end');
      return false;
    }
    _tunApply(roads, m);
    return true;
  }

  void _tunApply(OsmRoads roads, RoadMatch m) {
    final (la, lo, _) = roads.positionOf(m);
    _drPos = (la, lo, _odo);
    _match = m;
    if (!_e2e) return;
    _known = true;
    _stacked = false;
    _adjacent = 0;
    _camTarget = null;
    _jn = null;
    // 2026-12-23：關閉 → 沒有目標；全部路口 → 含沒標號誌的路口（國道除外）
    final aj = _sigMode.allJunctions && junctions && !_motorway(roads, m);
    final a = !_sigMode.enabled ? null : roads.ahead(m, junctions: aj);
    _Target? t;
    if (a != null) {
      t = _Target(roads.idOf(a), a.d, a.centerD, a.kind, a.road, 'tunnel', _odo);
    }
    // 2026-12-24：隧道推算每 0.5 秒才重找，一樣預先找好下一個
    final idOf = roads.idOf;
    final nx = pickNextE2eTarget(roads.aheadList(m, junctions: aj, maxM: OsmRoads.nextMaxM), a, idOf, mode: _sigMode);
    _next = nx == null ? null : _Target(idOf(nx), nx.d, nx.centerD, nx.kind, nx.road, 'tunnel', _odo);
    _jnNext = null;
    _setTarget(t);
  }

  void _tunnelEnd(String why) {
    final d = _tun.distance;
    _tun.stop(why);
    _tunDone = why != 'gps';
    final why2 = switch (why) {
      'gps' => '收到定位', 'road_end' => '道路走到盡頭', 'left_tunnel' => '出隧道還沒有定位', 'max' => '推算超過上限',
      'heading' => '轉向和道路不合、重新比對不到', _ => why };
    debugPrint('[opview] 動態E2E-OSM：隧道推算結束（$why2，推算 ${d.round()} m，改接岔路 ${_tun.reanchors} 次）');
    if (_logOpen) {
      OsmExpLog.instance.write('tunnel', {'on': false, 'why': why, 'd': _r(d), 'reanchors': _tun.reanchors,
        if (why == 'gps') 'gate': _exitGate.why});
    }
  }

  /// 斷訊時 EKF 推算（2026-12-14）：不是隧道（或隧道推算結束）時，用 EKF（角速度＋車速）的位置與航向每 0.5 秒比對道路。
  /// 回傳 true = 正在推算
  bool _ekfDrTick(DateTime now) {
    final roads = _roads;
    if (roads == null || _ekfDrDone) return false;
    final e = _ekf.current(_mono());
    final String? stop;
    if (_fixAt == null) {
      stop = 'no_fix';
    } else if (now.difference(_fixAt!) > ekfDrMaxAge) {
      stop = 'time';
    } else if (e == null || !e.headingValid) {
      stop = 'no_ekf';
    } else if (!(e.posStdM <= ekfDrMaxStd)) {
      stop = 'std';
    } else {
      stop = null;
    }
    if (stop != null) {
      if (_ekfDr) {
        _ekfDrEnd(stop);
      } else if (_fixAt != null) {
        _ekfDrDone = true; // 這次斷訊不能推算（EKF 不可靠）：等下一筆定位
      }
      return false;
    }
    if (_ekfDr && _ekfDrAt != null && now.difference(_ekfDrAt!) < sendEvery) return true;
    _ekfDrAt = now;
    if (!_ekfDr) {
      _ekfDr = true;
      debugPrint('[opview] 動態E2E-OSM：定位中斷，改用 EKF 推算（角速度＋車速）比對道路（位置標準差 ${e!.posStdM.toStringAsFixed(1)} m）');
      if (_logOpen) OsmExpLog.instance.write('ekf_dr', {'on': true, 'pos_std': _r(e.posStdM), 'hd_std': _r(e.headingStdDeg)});
    }
    _drPos = (e!.lat, e.lon, _odo);
    _matchAt(e.lat, e.lon, e.bearingDeg, _odo, now, fromFix: false);
    return true;
  }

  void _ekfDrEnd(String why) {
    if (!_ekfDr) return;
    _ekfDr = false;
    _ekfDrDone = why != 'gps';
    final e = _ekf.current(_mono());
    final why2 = switch (why) {
      'gps' => '收到定位', 'time' => '斷訊太久', 'std' => 'EKF 位置不確定度太大', 'no_ekf' => 'EKF 航向失效', 'tunnel' => '改用隧道推算',
      _ => why };
    debugPrint('[opview] 動態E2E-OSM：EKF 推算結束（$why2）');
    if (_logOpen) {
      OsmExpLog.instance.write('ekf_dr', {'on': false, 'why': why, 'pos_std': _r(e?.posStdM),
        if (why == 'gps') 'gate': _exitGate.why});
    }
  }

  static double? _r(double? x) => x == null || !x.isFinite ? null : (x * 10).roundToDouble() / 10;
  static double? _r3(double? x) => x == null || !x.isFinite ? null : (x * 1000).roundToDouble() / 1000;
  static String kindName(int k) =>
      switch (k) { roadKindSignal => 'signal', roadKindCrossing => 'crossing', roadKindRail => 'rail', _ => 'junction' };

  /// 車速上限（2026-12-09）：目標是號誌 / 行人穿越號誌 / 平交道，而且在省道上 → 90 km/h；其他 80 km/h。
  /// 省道：看 OSM 道路等級（trunk / primary，含 _link；中國大陸的國道、省道多半標成這兩級）
  double _limitKph(_Target? t) {
    _highLimitWhy = null;
    if (t == null || t.kind == roadKindJunction) return ExpDecider.maxKph;
    final m = _match, roads = _roads;
    if (m != null && roads != null) {
      final c = roads.wayClass(m.way);
      if (c == 1 || c == 2 || c == 9 || c == 10) {
        _highLimitWhy = 'osm';
        return ExpDecider.maxKphHigh;
      }
    }
    return ExpDecider.maxKph;
  }
  String? _highLimitWhy;

  Future<void> _send(int gen, String? cmd, _Target? t, double? d, double v) async {
    if (gen != _gen) return; // 2026-12-20：已停止 / 重新開始的舊指令不送
    final host = _host;
    final now = DateTime.now();
    String? result;
    if (host == null || host.isEmpty) {
      _commaStatus = tr('找不到 comma 的 IP', 'comma IP not found');
      _commaOk = false;
    } else if (_skipUntil != null && now.isBefore(_skipUntil!)) {
      _commaStatus = tr('comma 分支不支援（請更新 comma 分支）', 'Not supported by the comma branch (update it)');
      _commaOk = false;
    } else if (_sending) {
      // 2026-12-19：上一筆還沒回來 → 記下最新這筆，送完補送（不寫 log，補送那次會寫）
      _resend = () => _send(gen, cmd, t, d, v);
      return;
    } else {
      _sending = true;
      final body = jsonEncode({
        'seq': ++_seq, 'mode': cmd, 'ttl_ms': cmdTtlMs,
        'reason': _cmdSrc == 'curve' ? 'curve' : _decider.command == null && !_known ? _unknownWhy : _decider.why,
        'curve_m': _curveDecider.crit == null ? null : _r(_curveDecider.crit!.odo - _odo),
        'curve_kph': _curveDecider.crit == null ? null : _r(_curveDecider.crit!.vt * 3.6),
        'sig_m': _r(d), 'center_m': t?.centerD == null || d == null ? null : _r(d + (t!.centerD! - t.d)),
        'kind': t == null ? null : kindName(t.kind), 'road': t?.road ?? '', 'src': t?.src,
        'jn_m': _jn == null ? null : _r(_dNow(_jn!)),
      });
      final sw = Stopwatch()..start();
      try {
        final h = host.contains(':') && !host.startsWith('[') ? '[$host]' : host;
        final r = await (_client ?? http.Client())
            .post(Uri.parse('http://$h:$commaSettingsPort/api/opview/exp_command'),
                headers: {'Content-Type': 'application/json'}, body: body)
            .timeout(const Duration(seconds: 1));
        if (gen != _gen) return;
        result = '${r.statusCode}';
        if (r.statusCode == 404) {
          _skipUntil = DateTime.now().add(retryAfter404);
          _commaStatus = tr('comma 分支不支援（請更新 comma 分支）', 'Not supported by the comma branch (update it)');
          _commaOk = false;
        } else if (r.statusCode != 200) {
          _commaStatus = tr('comma 回應 ${r.statusCode}', 'comma replied ${r.statusCode}');
          _commaOk = false;
        } else {
          _commaStatus = '';
          _commaOk = true;
          final rtt = sw.elapsedMicroseconds / 1e6;
          _lastRttMs = rtt * 1000;
          _rtts.add(rtt);
          while (_rtts.length > rttKeep) {
            _rtts.removeAt(0);
          }
        }
      } catch (e) {
        if (gen != _gen) return;
        result = 'err';
        _commaStatus = tr('連不到 comma :$commaSettingsPort', 'Can\'t reach comma :$commaSettingsPort');
        _commaOk = false;
      } finally {
        _sending = false;
      }
    }
    if (_logOpen && gen == _gen) _writeLog(cmd, t, d, v, result);
    final again = _resend;
    _resend = null;
    if (again != null && gen == _gen) unawaited(again());
  }

  /// 記錄：前方曲率、建議過彎車速（osm_mapd 同樣的算法）、急彎判斷（設定關也照記）
  Map<String, Object?> _curveLog(double v) {
    final c = _curve, cc = _curveDecider.crit;
    double? r1(double? x) => x == null || !x.isFinite ? null : (x * 10).roundToDouble() / 10;
    double? k6(double x) => (x * 1e6).roundToDouble() / 1e6;
    return {
      'on': _curveDist, 'why': _curveDecider.why, 'active': _curveDecider.active,
      if (_curveBlock != null) 'block': _curveBlock,
      if (c != null) ...{
        'cur_k': k6(c.curK), 'max_k': k6(c.maxK), 'max_d': r1(c.maxD - (_odo - _curveOdo)),
        'r': c.maxK == 0 ? null : r1(1 / c.maxK.abs()), 'sign': c.maxK > 0 ? 1 : c.maxK < 0 ? -1 : 0,
        'tsl_kph': c.tslMps == null ? null : r1(c.tslMps! * 3.6), 'lim': c.limitKph, 'path_m': r1(c.pathM),
        'sharp_n': _curvePts.length, 'chord_m': c.chordM,
      },
      if (cc != null) ...{
        'crit_d': r1(cc.odo - _odo), 'crit_r': r1(1 / cc.k.abs()), 'crit_kph': r1(cc.vt * 3.6),
        'enter_m': r1(CurveDecider.enterM(v, cc.vt, dist: _curveDist, rttS: _rttS)),
        'lead_m': r1(CurveDecider.leadM(v, cc.vt)), // 2026-12-19：預留距離（乘比例前）
        'lat': (CurveDecider.latAccel(v, cc.k) * 100).round() / 100, // 預估側向加速度 m/s²（第三版）
      },
      'lat_max': (CurveDecider.latAccelMax * 100).round() / 100, 'lat_max_g': CurveDecider.latAccelMaxG,
      if (_curveDecider.holdOdo != null) 'hold_d': r1(_curveDecider.holdOdo! - _odo),
      // 2026-12-19：提前距離裡的延遲（秒）與送指令來回時間中位數（ms，null = 還沒量到、用預設 150 ms）
      'delay_s': (CurveDecider.delayS(rttS: _rttS) * 100).round() / 100,
      'rtt_ms': _rttS == null ? null : (_rttS! * 1000).round(),
    };
  }

  void _writeLog(String? cmd, _Target? t, double? d, double v, String? result) {
    final f = _fix, m = _match, roads = _roads, ui = _ui;
    _logN++;
    // EKF：用融合位置與航向另外比對一次道路、往前找號誌，和目前的結果並排記錄（v2.1.0 起判斷用的 [_match] 平常也是 EKF；
    // 這裡是每 0.5 秒的即時結果，退回 GPS 時可以對照）
    final ekf = _ekf.current(_mono());
    RoadMatch? em;
    RoadAhead? ea;
    if (ekf != null && ekf.headingValid && roads != null) {
      final prev = _ekfMatch;
      em = roads.match(ekf.lat, ekf.lon, ekf.bearingDeg, v, prev: prev, prevTrusted: prev != null && !prev.ambiguous);
      _ekfMatch = em;
      if (em != null) ea = roads.ahead(em);
    }
    OsmExpLog.instance.write('exp', {
      'n': _logN,
      if (f != null) 'gps': {
        'lat': f.latitude, 'lon': f.longitude, 'acc': _r(f.accuracy), 'spd': _r(f.speed), 'hd': _r(f.heading),
        'age_ms': _fixAt == null ? null : DateTime.now().difference(_fixAt!).inMilliseconds,
      },
      'pos_src': _tun.active ? 'tunnel' : _ekfDr ? 'ekf_dr' : _src.useEkf ? 'ekf' : 'gps', 'pos_why': _src.why,
      'heading': _r(_heading), 'v': _r(v), if (ui?.gearShifter == 'reverse') 'rev': true, 'v_src': ui != null && ui.isConnected ? 'vEgo' : 'gps',
      if (ekf != null) 'ekf': {
        'lat': ekf.lat, 'lon': ekf.lon, 'hd': _r(ekf.bearingDeg), 'hd_ok': ekf.headingValid,
        'pos_std': _r(ekf.posStdM), 'hd_std': _r(ekf.headingStdDeg), 'scale': _r3(ekf.speedScale),
        'yaw': _r3(ui?.egoYawRate), 'yaw_src': ui?.egoYawRateSource,
        if (em != null) 'way': em.way, if (em != null) 'same_way': em.way == m?.way,
        if (em != null) 'ambiguous': em.ambiguous,
        if (ea != null) 'sig_d': _r(ea.d), if (ea != null) 'sig_kind': kindName(ea.kind),
      },
      'steer': _r(ui?.steeringAngleDeg), 'odo': _r(_odo),
      if (m != null && roads != null) 'match': {
        'way': m.way, 'name': roads.wayName(m.way), 'cls': roads.wayClass(m.way), 'dir': m.dir,
        'd': _r(m.d), 'score': _r(m.score), 'margin': _r(m.margin), 'n': m.n,
        'level': roads.level(m.way), 'stacked': m.stacked, 'ambiguous': m.ambiguous,
      },
      'tile': _tiles.tileLabel, 'tile_st': _tileStatus.name,
      if (_tun.active && roads != null) 'tunnel': () {
        final (la, lo, _) = roads.positionOf(_tun.current!);
        return {'d': _r(_tun.distance), 'way': _tun.current!.way, 'in': roads.isTunnel(_tun.current!.way),
          'lat': (la * 1e6).roundToDouble() / 1e6, 'lon': (lo * 1e6).roundToDouble() / 1e6,
          if (_tun.headingDiff != null) 'hd_diff': _r(_tun.headingDiff), 'reanchors': _tun.reanchors};
      }(),
      'known': _known, if (!_known) 'unknown': _unknownWhy,
      'stacked': _stacked, 'adjacent': _adjacent, 'camera': _camera, if (_camConf != null) 'cam_conf': _camConf!.id,
      if (_camTarget != null) 'cam_target': {'id': _camTarget!.id, 'd': _r(_dNow(_camTarget!)), 'src': _camTarget!.src}, if (_stacked) 'cam_running': ObjectDetectionService.instance.running,
      'cam_want': wantsCamera, 'cam_seen': _camSeen, 'limit': _limitKph(_lastT), if (_highLimitWhy != null) 'limit_by': _highLimitWhy,
      if (_stacked) 'cam_bg': ObjectDetectionService.instance.signalOnly,
      // 2026-12-22：相機提早偵測——確認延遲（秒）、開始掃描 / 確認距離上限（m）
      if (_camTarget != null) 'cam_early': {'lat': _r(_camLatS), 'scan_m': _r(_camScanM(v)), 'conf_m': _r(_camConfM(v))},
      if (_stacked && ObjectDetectionService.instance.signalOnly) 'cam_model': ObjectDetectionService.instance.signalOnlyModel,
      if (_stacked) 'cam_ms': ObjectDetectionService.instance.lastTotalMs,
      if (t != null) 'target': {
        'id': t.id, 'd': _r(d), 'center': t.centerD == null || d == null ? null : _r(d + t.centerD! - t.d),
        'kind': kindName(t.kind), 'road': t.road, 'src': t.src, 'hold': identical(t, _hold),
      },
      // 2026-12-24：預先找好的下一個目標；keep = 這段時間比對失敗保留目標幾次、next = 接上下一個幾次
      if (_next != null) 'next': {'id': _next!.id, 'd': _r(_dNow(_next!)), 'kind': kindName(_next!.kind)},
      if (_keepN > 0) 'tgt_keep': _keepN,
      if (_nextN > 0) 'tgt_next': _nextN,
      'enter_m': _r(ExpDecider.enterM(v, profile: _decider.profile, rttS: _rttS, stopM: _stopM)), 'stop_m': _stopM,
      'enter_profile': _decider.profile, 'cmd': cmd, 'why': _decider.why,
      'signal_mode': _sigMode.name,
      'active': _decider.active, 'active_id': _decider.activeId, 'speed_ok': _decider.speedOk,
      'cmd_src': _cmdSrc,
      'curve': _curveLog(v),
      'http': result, 'http_ms': _lastRttMs?.round(),
    });
    _keepN = _nextN = 0;
  }

  _Target? _lastT;

  /// 某個時間點（epoch ms）的里程（線性內插；超出記錄範圍用最近的）
  double _odoAt(int ms) {
    final h = _odoHist;
    if (h.isEmpty) return _odo;
    if (ms <= h.first.$1) return h.first.$2;
    for (var i = 1; i < h.length; i++) {
      if (h[i].$1 >= ms) {
        final (t0, o0) = h[i - 1];
        final (t1, o1) = h[i];
        return t1 == t0 ? o1 : o0 + (o1 - o0) * (ms - t0) / (t1 - t0);
      }
    }
    return h.last.$2;
  }

  /// 每張相機辨識結果（收集資料）
  void _onCamFrame(List<List<num>> boxes, int ahead, bool active, Map<String, Object?> info) {
    if (!_running) return;
    _camStats(info);
    if (!_logOpen) return;
    final t = _lastT, ct = _camTarget, f = _fix, m = _match, roads = _roads;
    // 距離換算到「擷取當下」（結果回來時車子已經多開了一段）
    final capAt = info['capture_at'] as int?;
    final back = capAt == null ? 0.0 : _odo - _odoAt(capAt);
    double? atCap(_Target? x) => x == null ? null : _dNow(x) + back;
    final d = atCap(t), cd = atCap(ct);
    OsmExpLog.instance.write('cam', {
      'boxes': boxes, 'ahead': ahead, 'active': active, ...info,
      'bg': ObjectDetectionService.instance.signalOnly,
      'd': _r(d), 'target': t?.id, 'kind': t == null ? null : kindName(t.kind), 'src': t?.src,
      'center': t?.centerD == null || d == null ? null : _r(d + t!.centerD! - t.d),
      'cam_d': _r(cd), 'cam_target': ct?.id, 'cam_src': ct?.src,
      'back_m': _r(back),
      'v': _r(_speed()), 'odo': _r(_odo), 'stacked': _stacked, 'adjacent': _adjacent,
      if (m != null && roads != null) 'road': roads.wayName(m.way),
      if (f != null) 'lat': f.latitude, if (f != null) 'lon': f.longitude,
    });
  }

  /// 背景號誌偵測延遲：每張累計，每 30 秒寫一行（擷取→結果、推論、原生整張、擷取畫面、兩張結果間隔）
  void _camStats(Map<String, Object?> info) {
    if (!ObjectDetectionService.instance.signalOnly) return;
    final now = DateTime.now();
    double? n(String k) => (info[k] as num?)?.toDouble();
    void add(List<double> l, String k) {
      final v = n(k);
      if (v != null && v.isFinite) l.add(v);
    }
    add(_camCycle, 'cycle_ms');
    final cyc = n('cycle_ms');
    if (cyc != null && cyc.isFinite) {
      _camCycleRecent.add(cyc);
      if (_camCycleRecent.length > 10) _camCycleRecent.removeAt(0);
    }
    add(_camInfer, 'infer_ms');
    add(_camNative, 'native_ms');
    add(_camCapture, 'capture_ms');
    if (_camLastAt != null) {
      final g = now.difference(_camLastAt!).inMilliseconds.toDouble();
      if (g < 10000) _camGap.add(g);
    }
    _camLastAt = now;
    _camModel = '${info['model'] ?? ''} ${info['backend'] ?? ''}'.trim();
    _camStatsAt ??= now;
    if (now.difference(_camStatsAt!) >= camStatsEvery) _flushCamStats(now);
  }

  void _flushCamStats(DateTime now) {
    final at = _camStatsAt;
    if (at != null && _camCycle.isNotEmpty) {
      String q(List<double> l) {
        if (l.isEmpty) return '-';
        final s = [...l]..sort();
        return '${s[s.length ~/ 2].round()} / ${s.last.round()}';
      }
      final secs = now.difference(at).inSeconds;
      debugPrint('[opview] 背景號誌偵測延遲（$secs 秒，${_camCycle.length} 張，$_camModel）中位數 / 最長 ms：'
          '擷取→結果 ${q(_camCycle)}，推論 ${q(_camInfer)}，原生整張 ${q(_camNative)}，擷取畫面 ${q(_camCapture)}，'
          '兩張間隔 ${q(_camGap)}');
      if (_logOpen) {
        double? med(List<double> l) => l.isEmpty ? null : _median(l);
        OsmExpLog.instance.write('cam_stats', {'s': secs, 'n': _camCycle.length, 'model': _camModel,
          'cycle_med': med(_camCycle), 'infer_med': med(_camInfer), 'native_med': med(_camNative),
          'capture_med': med(_camCapture), 'gap_med': med(_camGap)});
      }
    }
    _camStatsAt = now;
    _camCycle.clear();
    _camInfer.clear();
    _camNative.clear();
    _camCapture.clear();
    _camGap.clear();
  }

  String _cameraNote() {
    final od = ObjectDetectionService.instance;
    if (od.signalOnlyFailReason != null && !od.running) return tr('（手機效能不足，${od.signalOnlyFailReason}）', ' (phone too slow: ${od.signalOnlyFailReason})');
    if (!od.running) return tr('（啟動中）', ' (starting)');
    final m = od.signalOnly ? ' ${detectorModelLabel(od.signalOnlyModel)}' : '';
    return '$m${_camSeen ? tr('（看到號誌）', ' (signal seen)') : ''}';
  }

  void _publish({_Target? target, double? d, String status = ''}) {
    if (_running && !_e2e) return;
    final roadName = _match != null && _roads != null ? _roads!.wayName(_match!.way) : '';
    final on = roadName.isEmpty ? '' : tr('（$roadName）', ' ($roadName)');
    final what = switch (target?.kind) {
      roadKindJunction => tr('路口', 'Junction'), roadKindRail => tr('平交道', 'Rail crossing'), _ => tr('號誌', 'Signal') };
    final s = status.isNotEmpty ? status
        : _problem ?? (_commaStatus.isNotEmpty ? _commaStatus
            : _fix == null ? tr('等待手機定位', 'Waiting for phone location')
            : _roads == null ? switch (_tileStatus) {
                RoadTileStatus.noData => tr('手機裡沒有路口資料，請先下載地區', 'No junction data on this phone, download a region'),
                RoadTileStatus.outside => tr('這裡沒有路口資料（不介入）', 'No junction data here (not active)'),
                RoadTileStatus.error => tr('路口資料讀取失敗，請重新下載', 'Junction data can\'t be read, download it again'),
                _ => tr('載入道路資料…', 'Loading road data…'),
              }
            : _heading == null ? tr('等待 GPS 航向（開始行駛後）', 'Waiting for GPS heading (after driving off)')
            : !_known && _unknownWhy == 'no_road' ? tr('比對不到道路（不介入）', 'No matching road (not active)')
            : !_known ? tr('GPS 定位太舊（不介入）', 'GPS fix too old (not active)')
            : d == null ? (!_sigMode.enabled ? tr('路口號誌切換關閉', 'Junction switching is off')
                : _sigMode.allJunctions
                    ? tr('前方 ${OsmRoads.maxAheadM.round()} m 內沒有號誌或路口', 'No signal or junction within ${OsmRoads.maxAheadM.round()} m')
                    : tr('前方 ${OsmRoads.maxAheadM.round()} m 內沒有號誌', 'No signal within ${OsmRoads.maxAheadM.round()} m')) + on
            : tr('前方$what ${d.round()} m', '$what in ${d.round()} m')
              + (_lastCmd == 'blended' ? tr('｜E2E', ' | E2E') : '')
              + (_commaOk == true ? tr('｜comma 已收到', ' | received by comma') : ''))
        + (_stacked ? tr('｜上下重疊', ' | Stacked roads') : _adjacent > 0 ? tr('｜相鄰平行道路', ' | Parallel road nearby') : '')
        + (wantsCamera ? tr('｜相機${_cameraNote()}', ' | Camera${_cameraNote()}') : '');
    final cc = _curveDecider.crit;
    final hold = cc == null && _curveDecider.active ? _curveDecider.holdOdo : null;
    state.value = OsmExpState(running: _running, sigM: d, centerM: target?.centerD == null || d == null ? null : d + target!.centerD! - target.d,
        kind: target == null ? null : kindName(target.kind), road: roadName, mode: _lastCmd, status: s,
        commaOk: _commaOk, cmdSrc: _lastCmd == null ? null : _cmdSrc,
        curveM: cc != null ? cc.odo - _odo : hold == null ? null : hold - _odo, curveHold: hold != null,
        curveKph: cc == null ? null : cc.vt * 3.6, curveR: cc == null ? null : 1 / cc.k.abs());
  }
}
