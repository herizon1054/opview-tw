// UI state — the single source of truth
// ported from openpilot selfdrive/ui/ui_state.py
//
// one ChangeNotifier, fed by telemetry parser.
// data-driven refresh: notifyListeners on modelV2 arrival.

import 'package:opview/services/stop_go_alerts.dart';
import 'package:opview/services/proximity_alert.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:opview/services/tdx/tdx_traffic_core.dart' show tdxDistText, tdxDropAheadM, tdxDropDeltaKph;
import 'package:opview/services/tdx/tdx_voice.dart' show TdxVoiceItem;

// -- constants --

const uiBorderSize = 30;
const setSpeedNA = 255;
const msToKph = 3.6;

// -- radarState LeadData --
// 有沒有前車：dragonpilot（dplcc / dp0111pre，舊 cereal）欄位叫 status，
// sunnypilot / openpilot 新版 cereal 改名為 present（同一個欄位編號 @11）。兩個都認。
bool leadPresent(Map<String, dynamic>? lead) =>
    lead != null && (lead['status'] == true || lead['present'] == true);

/// leadTwo 是否和 leadOne 是不同目標（opview 只在不同時畫紅色箭頭；與 model_renderer 的判斷相同）。
/// openpilot 的 leadTwo 不是「第二台車」，而是模型「2 秒後的前車」預測（modelV2.leadsV3[1]）
/// 配對到的目標，大多數時間就是 leadOne 那台車；只有切入、變換車道、前車離開等情況才會不同。
bool leadTwoSeparate(Map<String, dynamic>? one, Map<String, dynamic>? two) {
  if (!leadPresent(two)) return false;
  if (!leadPresent(one)) return true;
  final d1 = (one!['dRel'] as num?)?.toDouble(), y1 = (one['yRel'] as num?)?.toDouble();
  final d2 = (two!['dRel'] as num?)?.toDouble(), y2 = (two['yRel'] as num?)?.toDouble();
  if (d1 == null || y1 == null || d2 == null || y2 == null) return true;
  return (d2 - d1).abs() >= 3 || (y2 - y1).abs() >= 1.5;
}

/// modelV2.leadsV3 的一個目標（t=0 的位置；x 為相機前方距離 m、y 為模型座標右正 m）。
/// leadsV3 有三筆（0 / 2 / 4 秒後會成為前車的目標），多數時間是同一台車，切入時才會不同。
class VisionLead {
  final double x, y, prob;
  /// 在 modelV2.leadsV3 裡的索引（專業除錯模式的前車目標標示「lead[i]」用）
  final int index;
  const VisionLead(this.x, this.y, this.prob, {this.index = 0});
}

/// comma 動態 E2E（OSM）的一個前方目標。kind：signal / junction / rail / camera / curve；e2e = comma 正因為它切 E2E
typedef OsmTarget = ({String kind, int distM, bool e2e});

/// 雷達點（comma 端 webrtcd 附在 radarState 的 opviewTracks，v2.0.9）：
/// d = 前方距離（m，同 dRel）、y = 橫向（m，**右正**；已把雷達 yRel 的左正取負號）、v = 相對速度（m/s）
class RadarPoint {
  final int id;
  final double d, y, v;
  const RadarPoint(this.id, this.d, this.y, this.v);
}

/// selfdriveState.personality（LongitudinalPersonality：aggressive @0、standard @1、relaxed @2）
const _personalityNames = ['aggressive', 'standard', 'relaxed'];

// -- engagement status (matches ui_state.py UIStatus) --

enum UIStatus { disengaged, engaged, override_ }

// -- state --

class UIState extends ChangeNotifier {
  // engagement
  UIStatus status = UIStatus.disengaged;
  bool started = false;

  // Phone-only presentation state. Never sent back to comma.
  bool modernOverlay = true;
  bool rainbowPath = false; // 彩虹模式（顯示設定；只影響儀表介面的路徑）
  bool hideHudCard = false; // 儀表介面不顯示儀表卡片（顯示設定「顯示儀表卡片」）
  DateTime? lastModelAt;
  DateTime? lastRadarAt;
  /// 最新一筆資料比「最順時」多晚到（ms，由 ConnectionManager 依 logMonoTime 計算）。
  /// 超過 [dataLagLimitMs] 時畫面上的速度、路徑已是好幾秒前的狀態，改顯示「資料延遲」。
  int dataLagMs = 0;
  static const dataLagLimitMs = 1500;
  bool get dataLagging => isConnected && dataLagMs > dataLagLimitMs;
  double? get leadDistance {
    if (!leadPresent(leadOne)) return null;
    if (lastRadarAt != null && DateTime.now().difference(lastRadarAt!).inMilliseconds > 2000) return null;
    final value = leadOne?['dRel'];
    if (value is! num || !value.isFinite || value <= 0) return null;
    return value.toDouble();
  }
  // Time headway, NOT time to collision. Undefined at walking speed/stopped.
  double? get leadHeadway => leadDistance != null && vEgo.isFinite && vEgo > 1.0
      ? leadDistance! / vEgo : null;

  double? steeringAngleDeg;
  double? aEgo;

  // ── 本車轉向角速度（v2.0.13，3D 道路畫面：追蹤目標的速度扣掉本車轉向、連續車頭角度）──
  /// modelV2.orientationRate.z[0]（rad/s，右轉為正；openpilot 模型座標 z 向下）。comma 端 webrtcd 精簡 modelV2
  /// 有帶 orientationRate 才有（2026-11-23 起），舊版為 null
  double? modelYawRate;
  DateTime? modelYawRateAt;
  /// 本車轉向角速度（rad/s，右轉為正）：模型的 orientationRate 優先（0.5 秒內），沒有時用方向盤角度推算
  /// （前輪轉角 = 方向盤角度 ÷ 15、軸距 2.7 m：ω = v·tan(δ) / L）。兩者都沒有回傳 null
  double? get egoYawRate {
    final at = modelYawRateAt;
    if (modelYawRate != null && at != null && DateTime.now().difference(at).inMilliseconds <= 500) return modelYawRate;
    return yawRateFromSteering(steeringAngleDeg, vEgo);
  }
  /// 目前 [egoYawRate] 的來源（log 用）：model / steering / none
  String get egoYawRateSource {
    final at = modelYawRateAt;
    if (modelYawRate != null && at != null && DateTime.now().difference(at).inMilliseconds <= 500) return 'model';
    return steeringAngleDeg != null ? 'steering' : 'none';
  }
  bool leftBlinker = false, rightBlinker = false;
  bool leftBlindspot = false, rightBlindspot = false;

  // carState.gearShifter（car.capnp enum GearShifter：unknown / park / drive / neutral /
  // reverse / sport / low / brake / eco / manumatic）。pycapnp to_dict 給名稱字串。
  String gearShifter = 'unknown';
  static const _gearNames = ['unknown', 'park', 'drive', 'neutral', 'reverse',
    'sport', 'low', 'brake', 'eco', 'manumatic'];
  bool get inPark => gearShifter == 'park';
  /// 儀表板碼表中間改顯示的擋位字母；D / S / L 等行駛擋回傳 null（照常顯示車速）
  String? get gearLetter => switch (gearShifter) {
    'park' => 'P',
    'reverse' => 'R',
    'neutral' => 'N',
    _ => null,
  };

  // carState
  double vEgo = 0.0;
  double vEgoCluster = 0.0;
  double vCruiseCluster = 0.0;
  bool vEgoClusterSeen = false;

  // selfdriveState
  bool enabled = false;
  // carState.standstill / gasPressed（停等計時、前車 / 綠燈起步偵測）
  bool standstill = false;
  bool gasPressed = false;
  // carState.cruiseState.enabled（webrtcd 有送才有；Auto Hold 按鈕巡航中不顯示）
  bool cruiseEnabled = false;
  // Auto Hold（comma 端豐田自動煞車維持）實際狀態：webrtcd 附在 carState 的 opviewAutoHold
  //   autoHoldAvailable：comma 端功能已啟用且車輛符合（舊版 comma 不送 → false，按鈕不顯示）
  //   autoHoldPaused：已被 opview 暫停；autoHoldHolding：正在保持（煞住車）
  bool autoHoldAvailable = false;
  bool autoHoldPaused = false;
  bool autoHoldHolding = false;
  /// Auto Hold 按鈕顯示條件（不含顯示設定開關與連線狀態）：comma 端可用、車速 60 km/h 以下、openpilot / 巡航未啟用
  bool get autoHoldButtonEligible => autoHoldAvailable && vEgo * 3.6 < 60 && !enabled && !cruiseEnabled;
  bool experimentalMode = false;
  /// comma 的 selfdriveState 有沒有 experimentalMode 欄位（2026-12-05）：
  ///   null = 還沒收到 selfdriveState；false = 新版 upstream（已移除實驗模式，sptest2 等），預測線改照新版畫法。
  bool? selfdriveHasExperimentalField;
  /// comma 動態 E2E（OSM）的前方目標與「正在切 E2E」（2026-12-29）：webrtcd 附在 selfdriveState 的 opviewOsm（5 Hz）。
  /// 舊版 comma、其他分支不送 → 一直是空的。超過 osmTimeout 沒更新就清掉。
  List<OsmTarget> osmTargets = const [];
  bool osmE2E = false;
  static const osmTimeout = Duration(milliseconds: 1500);
  DateTime? _osmAt;
  /// 右上角實驗模式符號要不要亮：只看 OSM 判定（comma 的實驗模式開關已取消，不再依開關顯示）
  bool get e2eBadge => osmE2E;
  /// comma 是否使用 openpilot 縱向控制；null = 不知道（當作有）。新版 upstream 有縱向控制時預測線一律畫加速度漸層，沒有時畫原廠綠色漸層。
  /// 2026-12-10：原本由 GET /api/experimental_mode 的 long_control 填入；實驗模式按鈕與端點移除後已沒有來源，一律為 null。
  bool? commaLongControl;
  /// selfdriveState.engageable（sp HUD 實驗模式鈕：不能啟用時圖示半透明）
  bool engageable = false;
  String alertText1 = '';
  String alertText2 = '';
  int alertSize = 0;     // 0=none, 1=small, 2=mid, 3=full
  int alertStatus = 0;   // 0=normal, 1=userPrompt, 2=critical
  String openpilotState = '';

  // controlsState
  double vCruiseDEPRECATED = 0.0;

  // modelV2 — raw lists from cereal
  List<double> pathX = [];
  List<double> pathY = [];
  List<double> pathZ = [];
  List<List<double>> laneLineX = [[], [], [], []];
  List<List<double>> laneLineY = [[], [], [], []];
  List<List<double>> laneLineZ = [[], [], [], []];
  List<double> laneLineProbs = [0, 0, 0, 0];
  List<List<double>> roadEdgeX = [[], []];
  List<List<double>> roadEdgeY = [[], []];
  List<List<double>> roadEdgeZ = [[], []];
  List<double> roadEdgeStds = [0, 0];
  List<double> accelerationX = [];

  // liveCalibration
  List<double> rpyCalib = [];
  List<double> wideFromDeviceEuler = [];
  String calStatus = '';
  List<double> calibHeight = [];

  // radarState
  /// modelV2.leadsV3[0] 在 t=0 的純視覺前車（近距離警示用）；comma 端沒送 leadsV3 時為 null
  double? visionLeadX, visionLeadY, visionLeadProb;
  bool visionLeadSeen = false; // 曾收到 leadsV3
  bool _leadsV3Warned = false;
  Map<String, dynamic>? leadOne;
  Map<String, dynamic>? leadTwo;
  /// 雷達點雲（前方 45 m 內、measured；comma 端 10 Hz）。舊版 webrtcd 沒有 → radarPointsSeen = false
  List<RadarPoint> radarPoints = const [];
  DateTime? radarPointsAt;
  bool radarPointsSeen = false;
  /// 雷達點資料 0.6 秒內才使用
  List<RadarPoint> get freshRadarPoints => radarPointsAt != null &&
      DateTime.now().difference(radarPointsAt!).inMilliseconds <= 600 ? radarPoints : const [];
  /// modelV2.leadsV3 全部（橫向 HUD 投影標記用；機率篩選在 cluster_hud.dart）
  final List<VisionLead> visionLeads = [];

  // ── 橫向 HUD（吉米 / BMW 經典 / 賓士經典）用：comma 端 webrtcd 更新後才有，舊版為預設值 ──
  /// selfdriveState.personality（aggressive / standard / relaxed），沒收到為空字串
  String personality = '';
  /// deviceState.memoryUsagePercent / cpuUsagePercent（各核心平均）/ maxTempC，沒收到為 null
  int? memoryUsagePercent;
  int? cpuUsagePercent;
  double? maxTempC;
  /// deviceState.opviewEgpu：comma 端回報的 eGPU 狀態（egpuSeen = 曾收到這個欄位）
  bool egpuSeen = false;
  bool egpuPresent = false;  // 偵測到 eGPU
  bool egpuActive = false;   // 模型正在 eGPU 上跑（大模型）
  bool egpuLoading = false;  // 大模型載入中（sunnypilot 系）
  bool egpuCompiled = false; // 大模型已編譯（dragonpilot 系）

  // longitudinalPlan
  bool allowThrottle = true;

  // tdx — TDX 即時路況，由 opview 手機端自己抓（lib/services/tdx/tdx_traffic_service.dart，1Hz 呼叫 applyTdx）。
  // 已不再讀 comma 的 tdx service；資料欄位沿用 custom.Tdx（nextSpeed / congestion / events）。
  // 超過 10 秒沒更新（手機定位中斷、服務停止）視為過期不顯示。
  static const tdxAliveTimeout = Duration(seconds: 10);
  DateTime? lastTdxAt;
  int _tdxNextSpeedRaw = -1;      // km/h，-1 = 無資料
  String tdxCongestion = 'unknown'; // unknown / smooth / slow / congested
  final List<({String description, bool isCurrentSection})> _tdxEvents = [];
  // 國道擴充（2026-11-12）：回堵、各車道車速（tdxReport 的 queue / lanes）
  ({double d, double len, int avg, int min, bool open})? _tdxQueue;
  ({double d, List<int> speeds})? _tdxLanes;

  // 手機端顯示開關（顯示設定的 TDX 開關）；關閉時服務也會停止抓取
  bool tdxEnabled = true;

  bool get _tdxAlive => tdxEnabled && lastTdxAt != null &&
      DateTime.now().difference(lastTdxAt!) < tdxAliveTimeout;

  /// 前方路段車速 (km/h)；與 tici 相同只在 0 < v <= 150 時有效，否則 null
  int? get tdxNextSpeedKph =>
      _tdxAlive && _tdxNextSpeedRaw > 0 && _tdxNextSpeedRaw <= 150 ? _tdxNextSpeedRaw : null;

  /// 前方車速（km/h），無資料為 null
  int? get tdxNextSpeedDisplay => tdxNextSpeedKph;

  /// 事件文字，格式與 tici 相同：「目前: a / b」或「前方: a / b」，無事件為空字串
  String get tdxEventText {
    if (!_tdxAlive || _tdxEvents.isEmpty) return '';
    final loc = _tdxEvents.first.isCurrentSection ? '目前' : '前方';
    return '$loc: ${_tdxEvents.map((e) => e.description).join(' / ')}';
  }

  /// 路況卡（表格式，2026-11-13）用：每個事件拆成 (內容, 距離)。core 的描述格式是「種類 距離 內容」
  /// （例：「施工 3.0公里 外側車道封閉」）；不符合格式的整段當內容、距離空白。
  static final _evRe = RegExp(r'^(\S+) (\d+(?:\.\d+)?)(公尺|公里)(?: (.*))?$');
  List<({String what, String dist})> get tdxEventRows {
    if (!_tdxAlive || !isConnected) return const [];
    return [
      for (final e in _tdxEvents)
        if (_evRe.firstMatch(e.description) case final m?)
          (what: [m.group(1)!, if ((m.group(4) ?? '').isNotEmpty) m.group(4)!].join(' '),
           dist: '${m.group(2)} ${m.group(3) == '公里' ? 'km' : 'm'}')
        else
          (what: e.description, dist: ''),
    ];
  }

  /// 語音播報用的回堵數字（車速固定 km/h，播報稿說「公里」），沒有為 null（v2.0.11）
  ({double d, double len, bool open, int avg, int min})? get tdxQueueKph {
    final q = _tdxAlive ? _tdxQueue : null;
    return q == null ? null : (d: q.d, len: q.len, open: q.open, avg: q.avg, min: q.min);
  }

  /// 路況卡用的回堵數字（車速 km/h），沒有為 null
  ({double d, double len, bool open, int avg, int min})? get tdxQueueInfo => tdxQueueKph;

  /// 近距離警示觸發中（信心度 0.2 以上的目標在 2–3.25 m 內）：事件列顯示「碰撞注意」，優先於 TDX 事件。
  /// 斷線時不顯示。空字串 = 沒有。
  String get collisionText {
    if (!isConnected) return '';
    final t = ProximityAlert.instance.active;
    if (t == null) return '';
    return '碰撞注意  前方 ${(t.dRel < 0 ? 0 : t.dRel).toStringAsFixed(1)} m';
  }

  // ---- 巡航解除提示（2026-11-14）----
  // 行駛中 openpilot 從啟用變成未啟用（selfdriveState.enabled true → false）：滴滴兩聲（app.dart）+ 警示列「巡航解除」。
  // 踩油門介入時 enabled 仍是 true（state = overriding），不會觸發；停車中（vEgo < disengageMinSpeed）解除不提示。
  // 斷線重連後的第一筆 selfdriveState 不算（距離上一筆超過 disengageMaxGap）。

  /// 顯示設定「巡航解除提示」（app.dart 同步）；關閉時不發事件、不顯示
  bool disengageAlert = false;
  static const disengageBannerText = '巡航解除';
  static const disengageShowFor = Duration(seconds: 2);
  static const disengageMinSpeed = 1.0; // m/s（約 3.6 km/h）
  static const disengageMaxGap = Duration(seconds: 2);
  /// 測試用：替換目前時間
  @visibleForTesting
  DateTime Function() clock = DateTime.now;
  final _parkEvents = StreamController<void>.broadcast();
  /// 打 P 檔時發出一次（P 以外的已知檔位 → park；app.dart 記錄停車位置，見 services/parked_car.dart）。
  /// 一開始就在 P（剛連上、檔位還是 unknown）不算。
  Stream<void> get parkEvents => _parkEvents.stream;
  final _disengageEvents = StreamController<void>.broadcast();
  /// 巡航解除時發出一次（app.dart 播滴滴兩聲）
  Stream<void> get disengageEvents => _disengageEvents.stream;
  DateTime? _lastSelfdriveAt;
  DateTime? _disengageUntil;

  // ── 自動煞車維持提示音 ──
  // comma 回報 Auto Hold 從「未保持」變成「煞車保持中」時發出一次（app.dart 依設定播語音 / 貓叫聲）。
  // 斷線重連後的第一筆不算（避免一連上就播）。不設冷卻時間：comma 端每次進入保持都要先靜止計時
  // 100 次（50 Hz ≈ 2 秒，dp AutoBrakeHold / sp create_auto_brake_hold_messages 相同），不會在短時間內連續觸發。
  final _autoHoldHoldEvents = StreamController<void>.broadcast();
  Stream<void> get autoHoldHoldEvents => _autoHoldHoldEvents.stream;
  DateTime? _lastAutoHoldAt;

  // ── 車款是否支援 Auto Hold（決定顯示設定裡的 Auto Hold 選項）──
  // comma 回報可用 → 立即視為支援；連續 10 秒都回報不可用 → 視為不支援（避開剛 onroad 時 card 還沒寫入的 0）。
  // 舊版 comma 不送 opviewAutoHold → 不判斷，維持上次記住的結果。只在結果改變時發出。
  static const autoHoldUnsupportedAfter = Duration(seconds: 10);
  final _autoHoldSupportEvents = StreamController<bool>.broadcast();
  Stream<bool> get autoHoldSupportEvents => _autoHoldSupportEvents.stream;
  bool? _autoHoldSupport;
  DateTime? _autoHoldUnavailableSince;

  void _checkAutoHoldSupport(bool available) {
    final t = clock();
    bool? decided;
    if (available) {
      _autoHoldUnavailableSince = null;
      decided = true;
    } else {
      final since = _autoHoldUnavailableSince;
      // 資料中斷超過 2 秒（重連）就重新計時
      if (since == null || (_lastAutoHoldAt != null && t.difference(_lastAutoHoldAt!) > disengageMaxGap)) {
        _autoHoldUnavailableSince = t;
      } else if (t.difference(since) >= autoHoldUnsupportedAfter) {
        decided = false;
      }
    }
    if (decided != null && decided != _autoHoldSupport) {
      _autoHoldSupport = decided;
      _autoHoldSupportEvents.add(decided);
    }
  }

  void _checkAutoHoldHold(bool was, bool now) {
    final t = clock();
    final fresh = _lastAutoHoldAt == null || t.difference(_lastAutoHoldAt!) > disengageMaxGap;
    _lastAutoHoldAt = t;
    if (fresh || was || !now) return;
    _autoHoldHoldEvents.add(null);
  }

  void _checkDisengage(bool wasEnabled, bool nowEnabled) {
    final now = clock();
    final fresh = _lastSelfdriveAt == null || now.difference(_lastSelfdriveAt!) > disengageMaxGap;
    _lastSelfdriveAt = now;
    if (fresh || !disengageAlert || !wasEnabled || nowEnabled || vEgo < disengageMinSpeed) return;
    _disengageUntil = now.add(disengageShowFor);
    _disengageEvents.add(null);
  }

  /// 警示列的「巡航解除」（觸發後 disengageShowFor 內），沒有為空字串
  String get disengageText {
    final u = _disengageUntil;
    if (u == null || !disengageAlert || !isConnected || !clock().isBefore(u)) return '';
    return disengageBannerText;
  }

  /// 事件位置要顯示的文字與樣式：碰撞注意（紅）> 巡航解除（藍）> 國道車速驟降（黃）> TDX 事件
  ({String text, bool collision, bool warn, bool disengage, bool hold}) get eventBanner => eventBannerFor(portrait: false);

  /// 儀表介面（直向、橫向）：TDX 事件、車速驟降都在路況卡裡（2026-11-13），道路畫面上方的警示列只剩碰撞注意。
  /// 原版介面沒有路況卡：碰撞注意 > 車速驟降 > TDX 事件都在警示列。[portrait] 保留給呼叫端，目前兩個方向相同。
  /// 巡航解除兩種介面都在警示列（碰撞注意之後）。
  /// Auto Hold 自動煞車維持中（v2.0.9）：所有介面都在警示列（巡航解除之後），儀表介面 / 原版介面 / 四種橫向 HUD 都看得到。
  /// [modern]：道路畫面實際用的介面（橫向「混合」一律原版介面）；不給 = 照「介面樣式」。
  ({String text, bool collision, bool warn, bool disengage, bool hold}) eventBannerFor({required bool portrait, bool? modern}) {
    final c = collisionText;
    if (c.isNotEmpty) return (text: c, collision: true, warn: false, disengage: false, hold: false);
    final off = disengageText;
    if (off.isNotEmpty) return (text: off, collision: false, warn: false, disengage: true, hold: false);
    final h = autoHoldTextFor(portrait: portrait);
    if (h.isNotEmpty) return (text: h, collision: false, warn: false, disengage: false, hold: true);
    if (modern ?? modernOverlay) return (text: '', collision: false, warn: false, disengage: false, hold: false);
    final d = tdxDropText;
    if (d.isNotEmpty) return (text: d, collision: false, warn: true, disengage: false, hold: false);
    return (text: isConnected ? tdxEventText : '', collision: false, warn: false, disengage: false, hold: false);
  }

  /// Auto Hold 煞車保持中（comma 端 OpviewAutoHoldState bit2，且沒有被 opview 暫停）時的警示文字：
  /// 橫向（一般畫面橫向與四種橫向 HUD）「AUTO HOLD 維持中」、直向「AUTO HOLD 自動煞車維持中」。
  /// comma 自己的警示（alertText）已經在講 Auto Hold / 維持時不重複顯示。沒有為空字串。
  /// 2026-12-25：comma 端開始送翻譯好的警示文字（alert_i18n.py），「Press Resume to Exit Brake Hold」會變成
  /// 「按下 Resume 解除煞車保持」，比對加「保持」（英文照舊看 hold）
  String autoHoldTextFor({required bool portrait}) {
    if (!isConnected || !autoHoldHolding || autoHoldPaused) return '';
    final a = '$alertText1 $alertText2'.toLowerCase();
    if (alertSize > 0 && (a.contains('維持') || a.contains('保持') || a.contains('hold'))) return '';
    return portrait ? 'AUTO HOLD 自動煞車維持中' : 'AUTO HOLD 維持中';
  }

  String _spd(int kph) => '$kph';

  /// 國道回堵：「回堵 1.2公里起 3.5公里｜均速 25」/「回堵中 還有 3.5公里以上｜均速 25」，沒有為空字串
  String get tdxQueueText {
    final q = _tdxAlive ? _tdxQueue : null;
    if (q == null) return '';
    final len = '${tdxDistText(q.len)}${q.open ? '以上' : ''}';
    final avg = '均速 ${_spd(q.avg)}';
    return q.d < 50 ? '回堵中 還有 $len｜$avg' : '回堵 ${tdxDistText(q.d)}起 $len｜$avg';
  }

  /// 前方偵測器各車道車速（km/h，依 LaneID 由內而外），沒有為 null
  ({double d, List<int> speeds})? get tdxLanes => _tdxAlive ? _tdxLanes : null;

  /// 國道車速驟降：回堵起點在前方 2 公里內，且本車比回堵最慢路段快 40 km/h 以上。沒有為空字串。
  String get tdxDropText {
    final q = _tdxAlive && isConnected ? _tdxQueue : null;
    if (q == null || q.d > tdxDropAheadM) return '';
    if (vEgo * 3.6 - q.min < tdxDropDeltaKph) return '';
    // 格式（2026-11-13）：「車速驟降 前方1.5公里 降至25km」
    return q.d < 50 ? '車速驟降 已進入回堵 降至${_spd(q.min)}km'
        : '車速驟降 前方${tdxDistText(q.d)} 降至${_spd(q.min)}km';
  }

  /// 車速驟降開始時發出一次（app.dart 播單聲嗶）；同一段回堵 tdxDropBeepCooldown 內不重複
  static const tdxDropBeepCooldown = Duration(minutes: 3);
  final _tdxDropEvents = StreamController<String>.broadcast();
  Stream<String> get tdxDropEvents => _tdxDropEvents.stream;
  bool _tdxDropOn = false;
  DateTime? _tdxDropBeepAt;

  void _checkTdxDrop(DateTime now) {
    final t = tdxDropText;
    final on = t.isNotEmpty;
    if (on && !_tdxDropOn &&
        (_tdxDropBeepAt == null || now.difference(_tdxDropBeepAt!) >= tdxDropBeepCooldown)) {
      _tdxDropBeepAt = now;
      debugPrint('[tdx] $t（本車 ${(vEgo * 3.6).round()} km/h）');
      _tdxDropEvents.add(t);
    }
    _tdxDropOn = on;
  }

  /// TDX 語音播報（v2.0.11）：道路種類（'Freeway' / 'Highway' / 'City'，不在路段上 null）、路徑前方的事件（近的在前）
  String? tdxAuth;
  /// 目前所在 TDX 路段：路段名稱（SectionName，例如「五股交流道-林口交流道」）與道路名稱（RoadName，例如「國道1號」）
  /// （語音助理「現在在哪條路」用，2026-11-24）；不在路段上為空字串
  String tdxSectionName = '', tdxRoadName = '';
  List<TdxVoiceItem> tdxVoiceItems = const [];
  /// 懸浮窗用（2026-12-10）：路徑前方的事件（近的在前），TDX 關閉或過期時為空
  List<TdxVoiceItem> get tdxFloatItems => _tdxAlive ? tdxVoiceItems : const [];
  /// 每次 TDX 更新發出一次（app.dart 的語音播報排程監聽）
  final _tdxUpdates = StreamController<void>.broadcast();
  Stream<void> get tdxUpdates => _tdxUpdates.stream;

  void applyTdx(Map<String, dynamic> data) {
    lastTdxAt = DateTime.now();
    final auth = data['auth'];
    tdxAuth = auth is String ? auth : null;
    tdxSectionName = data['road'] is String ? data['road'] as String : '';
    tdxRoadName = data['roadBase'] is String ? data['roadBase'] as String : '';
    tdxVoiceItems = TdxVoiceItem.listFrom(data['voice']);
    final speed = data['nextSpeed'];
    _tdxNextSpeedRaw = speed is num && speed.isFinite ? speed.toInt() : -1;
    final congestion = data['congestion'];
    // pycapnp to_dict() 把 enum 轉成名稱字串；保險起見也接受序號
    tdxCongestion = congestion is String ? congestion
        : congestion is int && congestion >= 0 && congestion < _tdxCongestionNames.length
            ? _tdxCongestionNames[congestion] : 'unknown';
    _tdxEvents.clear();
    final events = data['events'];
    if (events is List) {
      for (final e in events) {
        if (e is! Map) continue;
        final desc = e['description'];
        if (desc is! String || desc.isEmpty) continue;
        _tdxEvents.add((description: desc, isCurrentSection: e['isCurrentSection'] == true));
      }
    }
    final q = data['queue'];
    _tdxQueue = q is Map && q['d'] is num && q['len'] is num && q['avg'] is num && q['min'] is num
        ? (d: (q['d'] as num).toDouble(), len: (q['len'] as num).toDouble(), avg: (q['avg'] as num).toInt(),
           min: (q['min'] as num).toInt(), open: q['open'] == true)
        : null;
    final l = data['lanes'];
    _tdxLanes = l is Map && l['d'] is num && l['speeds'] is List && (l['speeds'] as List).isNotEmpty
        ? (d: (l['d'] as num).toDouble(), speeds: [for (final v in l['speeds'] as List) if (v is num) v.toInt()])
        : null;
    _checkTdxDrop(lastTdxAt!);
    _tdxUpdates.add(null);
    // no notify — picked up on next modelV2（未連線時畫面本來就不顯示 TDX）
  }

  /// 斷線時清掉，避免重連後顯示上次的路況（對應 tici 熄火時 _reset_tdx）
  void resetTdx() {
    lastTdxAt = null;
    tdxSectionName = '';
    tdxRoadName = '';
    _tdxNextSpeedRaw = -1;
    tdxCongestion = 'unknown';
    _tdxEvents.clear();
    _tdxQueue = null;
    _tdxLanes = null;
    _tdxDropOn = false;
    tdxAuth = null;
    tdxVoiceItems = const [];
  }

  static const _tdxCongestionNames = ['unknown', 'smooth', 'slow', 'congested'];

  // throttle blend — smooth fade between throttle/no-throttle path colors
  // first-order filter: tau=0.25s, updated at modelV2 rate (~20Hz)
  double throttleBlend = 1.0; // 1.0 = full throttle colors, 0.0 = no-throttle

  // deviceState / roadCameraState — for camera intrinsics lookup
  String deviceType = '';
  String sensor = '';

  // active camera: 'road' or 'wideRoad' (switches on experimental mode)
  String streamType = 'road';

  // connection state — drives "Connecting..." overlay + screen wake lock
  bool isConnected = false;

  /// 離線重播（效能測試的離線測試，v2.0.11）：不觸發全域的提醒（停等提醒、近距離警示）與聲音
  bool replay = false;

  // rolling status log shown on the connecting overlay (newest last)
  final List<String> connectionLog = [];
  static const _maxLogLines = 8;

  void addConnectionStatus(String msg) {
    connectionLog.add(msg);
    if (connectionLog.length > _maxLogLines) connectionLog.removeAt(0);
  }

  /// monotonic version counter — incremented on each notify.
  /// used by painters to detect state changes in shouldRepaint.
  int version = 0;

  /// notify listeners and bump version
  void _notify() {
    version++;
    notifyListeners();
  }

  /// force immediate notify (for connection state changes)
  void notifyNow() {
    _notify();
  }

  // -- apply methods: one per cereal service --

  void applyCarState(Map<String, dynamic> data) {
    steeringAngleDeg = _finite(data['steeringAngleDeg']);
    aEgo = _finite(data['aEgo']);
    leftBlinker = data['leftBlinker'] == true;
    rightBlinker = data['rightBlinker'] == true;
    leftBlindspot = data['leftBlindspot'] == true;
    rightBlindspot = data['rightBlindspot'] == true;
    final prevGear = gearShifter;
    final gear = data['gearShifter'];
    gearShifter = gear is String ? gear
        : gear is int && gear >= 0 && gear < _gearNames.length ? _gearNames[gear] : 'unknown';
    if (gearShifter == 'park' && prevGear != 'park' && prevGear != 'unknown') _parkEvents.add(null);
    vEgo = (data['vEgo'] as num?)?.toDouble() ?? 0.0;
    standstill = data['standstill'] == true;
    gasPressed = data['gasPressed'] == true;
    final cruise = data['cruiseState'];
    cruiseEnabled = cruise is Map && cruise['enabled'] == true;
    final hold = data['opviewAutoHold'];
    autoHoldAvailable = hold is Map && hold['available'] == true;
    if (hold is Map) _checkAutoHoldSupport(autoHoldAvailable);
    autoHoldPaused = autoHoldAvailable && hold['paused'] == true;
    final wasHolding = autoHoldHolding && !autoHoldPaused;
    autoHoldHolding = autoHoldAvailable && hold['holding'] == true;
    _checkAutoHoldHold(wasHolding, autoHoldHolding && !autoHoldPaused);
    vEgoCluster = (data['vEgoCluster'] as num?)?.toDouble() ?? 0.0;
    vCruiseCluster = (data['vCruiseCluster'] as num?)?.toDouble() ?? 0.0;
    if (!vEgoClusterSeen && vEgoCluster != 0.0) vEgoClusterSeen = true;
    // no notify — picked up on next modelV2
  }

  void applySelfdriveState(Map<String, dynamic> data) {
    final wasEnabled = enabled;
    enabled = data['enabled'] as bool? ?? false;
    _checkDisengage(wasEnabled, enabled);
    selfdriveHasExperimentalField = data.containsKey('experimentalMode');
    experimentalMode = data['experimentalMode'] as bool? ?? false;
    engageable = data['engageable'] as bool? ?? false;
    alertText1 = data['alertText1'] as String? ?? '';
    alertText2 = data['alertText2'] as String? ?? '';
    alertSize = _alertSizeFromString(data['alertSize']);
    alertStatus = _alertStatusFromString(data['alertStatus']);
    openpilotState = data['state'] as String? ?? '';
    final p = data['personality'];
    personality = p is String ? p
        : p is int && p >= 0 && p < _personalityNames.length ? _personalityNames[p] : personality;
    _applyOsm(data['opviewOsm']);

    // update engagement status
    started = true;
    if (openpilotState == 'preEnabled' || openpilotState == 'overriding') {
      status = UIStatus.override_;
    } else {
      status = enabled ? UIStatus.engaged : UIStatus.disengaged;
    }
    // no notify — picked up on next modelV2
  }

  void _applyOsm(dynamic osm) {
    if (osm is Map) {
      final items = osm['items'];
      osmTargets = [
        if (items is List)
          for (final t in items)
            if (t is List && t.length >= 3 && t[0] is String && t[1] is num && (t[1] as num).isFinite)
              (kind: t[0] as String, distM: (t[1] as num).round(), e2e: t[2] == true),
      ];
      osmE2E = osm['e2e'] == true;
      _osmAt = clock();
    } else if (_osmAt != null && clock().difference(_osmAt!) > osmTimeout) {
      // 換到沒有這個功能的 comma
      osmTargets = const [];
      osmE2E = false;
      _osmAt = null;
    }
  }

  void applyControlsState(Map<String, dynamic> data) {
    vCruiseDEPRECATED = (data['vCruiseDEPRECATED'] as num?)?.toDouble() ?? 0.0;
    // no notify — picked up on next modelV2
  }

  void applyModelV2(Map<String, dynamic> data) {
    lastModelAt = DateTime.now();
    _fillDoubles(pathX, data['position']?['x']);
    _fillDoubles(pathY, data['position']?['y']);
    _fillDoubles(pathZ, data['position']?['z']);

    final lanes = data['laneLines'] as List? ?? [];
    for (int i = 0; i < 4 && i < lanes.length; i++) {
      _fillDoubles(laneLineX[i], lanes[i]['x']);
      _fillDoubles(laneLineY[i], lanes[i]['y']);
      _fillDoubles(laneLineZ[i], lanes[i]['z']);
    }
    _fillDoublesFixed(laneLineProbs, data['laneLineProbs'], 4);

    final edges = data['roadEdges'] as List? ?? [];
    for (int i = 0; i < 2 && i < edges.length; i++) {
      _fillDoubles(roadEdgeX[i], edges[i]['x']);
      _fillDoubles(roadEdgeY[i], edges[i]['y']);
      _fillDoubles(roadEdgeZ[i], edges[i]['z']);
    }
    _fillDoublesFixed(roadEdgeStds, data['roadEdgeStds'], 2);
    _fillDoubles(accelerationX, data['acceleration']?['x']);
    // 本車轉向角速度：orientationRate.z 的第一點（t = 0）
    final orz = data['orientationRate'] is Map ? (data['orientationRate'] as Map)['z'] : null;
    final yr = orz is List && orz.isNotEmpty && orz.first is num ? (orz.first as num).toDouble() : null;
    if (yr != null && yr.isFinite) {
      modelYawRate = yr.clamp(-1.5, 1.5).toDouble();
      modelYawRateAt = lastModelAt;
    }

    // smooth throttle blend: first-order filter (tau=0.25s at ~20Hz → k≈0.167)
    const k = 0.167; // dt / (tau + dt) = 0.05 / (0.25 + 0.05)
    final target = allowThrottle ? 1.0 : 0.0;
    throttleBlend = throttleBlend + k * (target - throttleBlend);

    // 純視覺前車（modelV2.leadsV3[0]，t=0）：comma 端精簡 modelV2 有帶 leadsV3 才有
    final leads = data['leadsV3'];
    final l0 = leads is List && leads.isNotEmpty && leads.first is Map ? leads.first as Map : null;
    double? first(Object? v) => v is List && v.isNotEmpty && v.first is num ? (v.first as num).toDouble() : null;
    visionLeadX = l0 == null ? null : first(l0['x']);
    visionLeadY = l0 == null ? null : first(l0['y']);
    visionLeadProb = l0 == null ? null : (l0['prob'] as num?)?.toDouble();
    visionLeads.clear();
    if (leads is List) {
      for (var i = 0; i < leads.length; i++) {
        final l = leads[i];
        if (l is! Map) continue;
        final x = first(l['x']), y = first(l['y']);
        final prob = l['prob'];
        if (x == null || y == null || prob is! num || !x.isFinite || !y.isFinite) continue;
        visionLeads.add(VisionLead(x, y, prob.toDouble(), index: i));
      }
    }
    if (l0 != null) visionLeadSeen = true;
    if (l0 == null && !visionLeadSeen && !_leadsV3Warned && ProximityAlert.instance.enabled) {
      _leadsV3Warned = true;
      debugPrint('[opview] 近距離警示：comma 端 modelV2 沒有 leadsV3（webrtcd 未更新），警示不會觸發');
    }

    if (!replay) {
      StopGoAlerts.instance.update(this); // 前車起步 / 綠燈起步 / 停等計時（20 Hz）
      ProximityAlert.instance.update(ProximityInput(
        vEgo: vEgo, leadX: visionLeadX, leadY: visionLeadY, leadProb: visionLeadProb,
        pathX: pathX, pathY: pathY,
      ));
    }
    _notify();  // data-driven: render on modelV2 arrival
  }

  void applyLiveCalibration(Map<String, dynamic> data) {
    _fillDoubles(rpyCalib, data['rpyCalib']);
    _fillDoubles(wideFromDeviceEuler, data['wideFromDeviceEuler']);
    calStatus = data['calStatus'] as String? ?? '';
    _fillDoubles(calibHeight, data['height']);
    // no notify — picked up on next modelV2
  }

  // log：每 60 秒記錄一次前車資料統計，確認 leadOne / leadTwo 有沒有資料、leadTwo 多常和 leadOne 不同
  int _leadMsgs = 0, _leadOneCount = 0, _leadTwoCount = 0, _leadTwoSeparateCount = 0;
  // 雷達點診斷（2026-11-20）：60 秒內收到幾次點清單、點數總和 / 最多、空清單次數，以及 comma 端最近一次的來源資訊
  int _trkLists = 0, _trkPoints = 0, _trkMax = 0, _trkEmpty = 0;
  Map<String, dynamic>? _trkSrc;
  String _leadField = '-';
  DateTime? _leadStatsSince;

  void applyRadarState(Map<String, dynamic> data) {
    final now = DateTime.now();
    lastRadarAt = now;
    leadOne = data['leadOne'] as Map<String, dynamic>?;
    leadTwo = data['leadTwo'] as Map<String, dynamic>?;
    final tracks = data['opviewTracks'];
    if (tracks is List) { // 只有隔一筆附一次（10 Hz），沒附的那筆保留上一次的點
      radarPointsSeen = true;
      radarPointsAt = now;
      radarPoints = [
        for (final t in tracks)
          if (t is List && t.length >= 4 && t[1] is num && t[2] is num && t[3] is num)
            RadarPoint((t[0] as num?)?.toInt() ?? 0, (t[1] as num).toDouble(), -(t[2] as num).toDouble(),
                (t[3] as num).toDouble()),
      ];
      _trkLists++;
      _trkPoints += radarPoints.length;
      if (radarPoints.length > _trkMax) _trkMax = radarPoints.length;
      if (radarPoints.isEmpty) _trkEmpty++;
    }
    final src = data['opviewTracksSrc'];
    if (src is Map) _trkSrc = src.cast<String, dynamic>();
    _leadStatsSince ??= now;
    _leadMsgs++;
    if (leadPresent(leadOne)) _leadOneCount++;
    if (leadPresent(leadTwo)) _leadTwoCount++;
    if (leadTwoSeparate(leadOne, leadTwo)) _leadTwoSeparateCount++;
    if (_leadField == '-' && leadOne != null) {
      _leadField = leadOne!.containsKey('present') ? 'present'
          : leadOne!.containsKey('status') ? 'status' : '無（看不出有沒有前車）';
    }
    if (now.difference(_leadStatsSince!).inSeconds >= 60) {
      debugPrint('[opview] 前車資料（60 秒）：radarState $_leadMsgs 筆，有 leadOne $_leadOneCount、'
          '有 leadTwo $_leadTwoCount（其中與 leadOne 不同、會畫紅色箭頭 $_leadTwoSeparateCount），欄位 $_leadField');
      debugPrint('[opview] 雷達點（60 秒）：${_trkLists == 0 ? '沒收到（comma 端 webrtcd 未更新）' : '收到 $_trkLists 次，'
          '平均 ${(_trkPoints / _trkLists).toStringAsFixed(1)} 點、最多 $_trkMax 點、空的 $_trkEmpty 次'}'
          '${_trkSrc == null ? '' : '｜comma 端：來源 ${_trkSrc!['src'] == '' ? '無（找不到 radarTracks / liveTracks）' : _trkSrc!['src']}、'
              '每秒收到 ${_trkSrc!['rx']} 筆、最近一筆 ${_trkSrc!['raw']} 點（measured ${_trkSrc!['meas']}）、'
              '距上次收到 ${_trkSrc!['age']} 秒${_trkSrc!['err'] != null ? '、錯誤 ${_trkSrc!['err']}' : ''}'}');
      _trkLists = _trkPoints = _trkMax = _trkEmpty = 0;
      _leadMsgs = _leadOneCount = _leadTwoCount = _leadTwoSeparateCount = 0;
      _leadStatsSince = now;
    }
    // no notify — picked up on next modelV2
  }

  void applyLongitudinalPlan(Map<String, dynamic> data) {
    allowThrottle = data['allowThrottle'] as bool? ?? true;
    // no notify — picked up on next modelV2
  }

  void applyDeviceState(Map<String, dynamic> data) {
    deviceType = data['deviceType'] as String? ?? '';
    started = data['started'] as bool? ?? started;
    final mem = data['memoryUsagePercent'];
    memoryUsagePercent = mem is num ? mem.toInt() : null;
    final cpu = data['cpuUsagePercent'];
    if (cpu is List && cpu.isNotEmpty) {
      final cores = [for (final c in cpu) if (c is num) c.toDouble()];
      cpuUsagePercent = cores.isEmpty ? null : (cores.reduce((a, b) => a + b) / cores.length).round();
    } else {
      cpuUsagePercent = cpu is num ? cpu.toInt() : null;
    }
    final temp = data['maxTempC'];
    maxTempC = temp is num && temp.isFinite && temp > 0 ? temp.toDouble() : null;
    final egpu = data['opviewEgpu'];
    egpuSeen = egpu is Map;
    egpuPresent = egpu is Map && egpu['present'] == true;
    egpuActive = egpu is Map && egpu['active'] == true;
    egpuLoading = egpu is Map && egpu['loading'] == true;
    egpuCompiled = egpu is Map && egpu['compiled'] == true;
    // no notify — picked up on next modelV2
  }

  void applyRoadCameraState(Map<String, dynamic> data) {
    sensor = data['sensor'] as String? ?? '';
    // no notify — picked up on next modelV2
  }

  // -- derived values --

  /// display speed（km/h；2026-12-17 起英制 mph 移除，單位固定公制）
  double get displaySpeed {
    final v = vEgoClusterSeen ? vEgoCluster : vEgo;
    final s = v * msToKph;
    return s > 0 ? s : 0;
  }

  /// raw cruise speed in kph (before unit conversion)
  double get _rawSetSpeed => vCruiseCluster != 0.0 ? vCruiseCluster : vCruiseDEPRECATED;

  /// is cruise actively set
  bool get isCruiseSet => _rawSetSpeed > 0 && _rawSetSpeed < setSpeedNA;

  /// cruise set speed（km/h）
  double get setSpeed => _rawSetSpeed;

  /// is cruise available (not -1)
  bool get isCruiseAvailable => _rawSetSpeed != -1;

  double? _finite(dynamic value) => value is num && value.isFinite ? value.toDouble() : null;

  // -- helpers --

  /// Clear [target] and refill from [source] — reuses the existing list.
  void _fillDoubles(List<double> target, dynamic source) {
    target.clear();
    if (source is List) {
      for (final e in source) {
        target.add((e as num?)?.toDouble() ?? 0.0);
      }
    }
  }

  /// Clear [target] and refill from [source], ensuring exactly [n] elements.
  void _fillDoublesFixed(List<double> target, dynamic source, int n) {
    target.clear();
    if (source is List) {
      for (int i = 0; i < n && i < source.length; i++) {
        target.add((source[i] as num?)?.toDouble() ?? 0.0);
      }
    }
    while (target.length < n) {
      target.add(0.0);
    }
  }

  int _alertSizeFromString(dynamic v) {
    if (v is int) return v;
    if (v is String) {
      switch (v) {
        case 'none': return 0;
        case 'small': return 1;
        case 'mid': return 2;
        case 'full': return 3;
      }
    }
    return 0;
  }

  int _alertStatusFromString(dynamic v) {
    if (v is int) return v;
    if (v is String) {
      switch (v) {
        case 'normal': return 0;
        case 'userPrompt': return 1;
        case 'critical': return 2;
      }
    }
    return 0;
  }

}

/// 方向盤角度 → 本車轉向角速度（rad/s，右轉為正；openpilot steeringAngleDeg 左正）。
/// 前輪轉角 = 方向盤 ÷ 15（opview 沒有 carParams，同 lane_model_view.dart egoSteerRatio）、軸距 2.7 m、限制 ±35°
double? yawRateFromSteering(double? steeringDeg, double vEgo) {
  if (steeringDeg == null || !steeringDeg.isFinite || !vEgo.isFinite) return null;
  final wheel = (-steeringDeg / 15.0).clamp(-35.0, 35.0).toDouble() * math.pi / 180;
  return vEgo * math.tan(wheel) / 2.7;
}
