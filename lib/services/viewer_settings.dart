import 'package:flutter/foundation.dart';
import 'package:opview/services/osm/osm_cameras.dart' show camTolOptions, camTolDefault;
import 'package:opview/services/osm/osm_curve.dart' show curveDistOptions, curveDistDefault;
import 'package:opview/services/osm/osm_signal_mode.dart';
import 'package:opview/services/osm/osm_update.dart' show tlOsmRepoDefault, OsmUpdater;
import 'package:shared_preferences/shared_preferences.dart';
import 'viewer_system.dart' as system;
import 'alert_sound.dart';
import 'package:opview/services/offline_map.dart' show OfflineMap;
import 'package:opview/selfdrive/ui/ui_palette.dart';
import 'package:opview/selfdrive/ui/op_look.dart';

enum ViewerLayout { dashboard, classic, detailed }

/// 橫向 HUD 樣式（2026-11-19）：只在橫向、非子母畫面時套用，直向不受影響。
///   off：照「介面樣式」（儀表 / 原版）；jimmy：吉米（GIF 參考的 9.2 吋 cluster）；
///   bmw：BMW 經典（Live Cockpit 六角錶框）；benz：賓士經典（雙圓錶）；lambo：藍寶堅尼；
///   split：混合（行車畫面與離線地圖並排，2026-12-26 由 herizon1054/opview 移植；只有 Android）。
/// 三種樣式中央都是相機畫面（不畫 3D 視圖），前車 / 視覺目標以投影方式標記。
enum LandscapeHud { off, jimmy, bmw, benz, lambo, split }

String landscapeHudLabel(LandscapeHud h) => switch (h) {
  LandscapeHud.off => '關閉',
  LandscapeHud.jimmy => '吉米',
  LandscapeHud.bmw => 'BMW 經典',
  LandscapeHud.benz => '賓士經典',
  LandscapeHud.lambo => '藍寶堅尼',
  LandscapeHud.split => '混合',
};

/// 側欄按鈕用的短名稱
String landscapeHudShort(LandscapeHud h) => switch (h) {
  LandscapeHud.off => '關',
  LandscapeHud.jimmy => '吉米',
  LandscapeHud.bmw => 'BMW',
  LandscapeHud.benz => '賓士',
  LandscapeHud.lambo => '藍寶',
  LandscapeHud.split => '混合',
};

/// 開發者選項（測試模式、TDX 測試模式）是否顯示：在顯示設定「關於 opview」連點三下切換。
/// 只存在記憶體（重開 App 會再隱藏）；測試模式已開啟時一律顯示開關，方便關閉
final devOptionsUnlocked = ValueNotifier<bool>(false);

class ViewerSettings extends ChangeNotifier {
  ViewerLayout layout = ViewerLayout.dashboard;
  LandscapeHud landscapeHud = LandscapeHud.off; // 橫向 HUD 樣式（預設關閉 = 改版前畫面）
  /// 「3D 道路畫面」（v2.0.9，預設關閉）：開啟後所有道路畫面（一般畫面、吉米、BMW、賓士）改成
  /// 三線道 3D 模型，並在手機上辨識車型（EfficientDet-Lite0；辨識只有 Android）
  bool objectDetection = false;
  String detectorAccel = 'auto'; // 辨識硬體：auto（NPU / GPU / CPU 比速選最佳配置，v2.0.11）、npu、gpu、cpu
  /// 辨識模型（v2.0.13）：lite0（EfficientDet-Lite0，預設）、lite1；見 detectorModelLabel
  String detectorModel = 'lite0';
  /// 辨識性能（v2.0.10）：ultra 最高 / high 高（左右兩塊，推論 2 次）、mid 中 / low 低（正中央一塊，推論 1 次）；見 detectorModeParams
  String detectorMode = 'mid';
  /// 動態E2E模式-OSM判定（2026-12-08，預設關閉；lib/services/osm/）：手機 GPS＋OSM 道路資料比對在哪一條路、
  /// 沿路找前方號誌，依車速決定「E2E / ACC」並送指令給 comma（一律記錄、含沒標號誌的路口）；見 OsmExpService
  bool osmExp = false;
  /// OSM 資料更新來源：GitHub 帳號/repo（Release 有 tw_signals.json / .bin、tw_roads.bin.gz）；空白 = 不自動更新
  String osmRepo = tlOsmRepoDefault;
  /// 路口號誌 E2E 切換距離（2026-12-09）：short 短、mid 中（預設）、long 長；見 ExpDecider.enterProfiles / longM
  /// （2026-12-21 起短 = 40 km/h 40 m ～ 90 km/h 160 m、中 = 50 ～ 170 m、長 = 依車速計算）
  String osmEnterDist = 'mid';
  /// 路口號誌 E2E 切換（2026-12-23，osm_signal_mode.dart）：off 關閉 / signal 號誌、平交道、路口偵測（預設，原本的行為）/
  /// all 全部路口（不用相機）。只管號誌 / 平交道 / 路口；測速照相、彎道照各自的設定
  OsmSignalMode osmSignalMode = OsmSignalMode.defaultMode;
  /// 測速照相提前 E2E（2026-12-16）：off 關、fast 只在國道 / 快速道路（預設）、all 所有道路；見 osm_cameras.dart
  String osmCamera = 'fast';
  /// 測速照相超速容許值（km/h，2026-12-16）：觸發速度 = 測速點速限 ＋ 這個值
  /// 2026-12-17：改成 −5 / 0（預設）/ +5 / +10 / +15，另加 [camTolTest]（測試模式：不管車速都語音提示，不切換 e2e）；
  /// 舊的 −10 讀進來當 −5；見 osm_cameras.dart camTolOptions
  int osmCameraTol = 0;
  /// 測速照相超速語音（2026-12-16 第六版，依使用者「語音部分要可選靜音」）：true 播（預設）、false 靜音（E2E 照切）
  bool osmCameraVoice = true;
  /// 彎道提前 E2E 距離（2026-12-17，移植 osm_mapd 彎道建議車速）：off 關閉（預設）/ short 短 / mid 中 / long 長；
  /// 見 osm_curve.dart curveDistParams。舊版開關 viewer_osm_curve：開過 true → mid、false → off、沒存過 → off
  String osmCurveDist = curveDistDefault;
  bool pictureInPicture = false;
  bool tdx = true; // TDX 路況顯示（opview 手機內建抓取：前方車速 + 事件跑馬燈）
  bool autoFullscreen = false; // 連線後自動收起側欄
  bool autoEnterOpview = false; // 打開 App 直接進入 opview 畫面（跳過主畫面）
  // 停等與起步提醒（移植自 sunnypilot：LeadDepartAlert / GreenLightAlert / StandstillTimer）
  bool leadDepartAlert = false;
  bool greenLightAlert = false;
  bool standstillTimer = false;
  AlertSoundMode alertSound = AlertSoundMode.mute; // 預設靜音
  bool backgroundRun = true; // 背景執行：離開 App 時保留連線與所有語音 / 提示音（見 backgroundSoundWanted、app.dart _wantBackground）
  // 懸浮窗（狙擊鏡，2026-12-10）：離開 opview 時在其他 App 上層顯示前車鎖定 / 車距 / 停等與起步 / TDX 事件
  // （lib/services/float_window.dart、android OpviewFloatWindow.kt）。開啟時離開 App 也保持連線
  bool floatWindow = false;
  /// 大小：0 小、1 中（預設）、2 大
  int floatSize = 1;
  /// 不透明度 0.3–1.0
  double floatOpacity = .9;
  /// 狙擊鏡旁顯示停等計時與起步圖示
  bool floatStopGo = true;
  /// 車距下方顯示 TDX 事件標題
  bool floatTdx = true;
  /// 瞄準鏡中間的圖示：car 原本小車（預設）/ peppa 小豬佩奇 / minion 小小兵 / nailong 奶龍（2026-12-14 自用）
  String floatIcon = 'car';
  bool lineNotify = false; // 直向下方顯示 LINE 通知（需通知存取權）
  bool rainbowPath = false; // 彩虹模式：儀表介面的行駛路徑改為流動彩虹色
  bool hideHudCard = false; // 儀表介面不顯示儀表卡片（直向空間讓給 LINE / 停車）
  /// 直向：下方空間顯示離線地圖（2026-12-26，offline_map_view.dart）。沒存過設定時 [load] 會設成開啟
  bool mapEnabled = false;
  /// 直向：顯示停車查詢按鈕（2026-12-26）。只管按鈕；停車功能本身（語音查詢、場地下載）看 ParkingConfig.enabled
  bool parkingButton = true;
  bool splitSwapped = false; // 橫向混合：true = 左地圖、右行車畫面
  bool mapHeadingUp = true; // 離線地圖：車頭朝上（false = 北方朝上）
  bool tdxDropBeep = true; // 國道車速驟降提醒（TDX：前方 2 公里內回堵，且比本車慢 40 km/h 以上）
  bool tdxVoice = false; // TDX 語音播報（v2.0.11）：路況事件、回堵；開啟時車速驟降也改用語音
  bool disengageAlert = false; // 巡航解除提示（預設關閉，2026-11-14）：行駛中 openpilot 從啟用變成未啟用 → 滴滴兩聲 + 警示列「巡航解除」2 秒
  String palette = 'teal'; // 介面配色（lib/selfdrive/ui/ui_palette.dart 的 id；預設青綠 = 改版前配色）
  String uiStyle = 'quality'; // 介面樣式（主畫面「版面設定」）：quality 質感樣式 / simple 簡約樣式（op_look.dart OpStyle）
  bool autoHoldButton = false; // 直向道路畫面下方顯示 Auto Hold 暫停 / 恢復按鈕（預設關閉）
  AutoHoldSoundMode autoHoldSound = AutoHoldSoundMode.mute; // 進入「煞車保持中」時的提示音（預設靜音）
  bool autoHoldSupported = false; // comma 曾回報此車支援 Auto Hold（記住；不支援的車款不顯示 Auto Hold 設定）
  bool testMode = false;          // 測試模式：設定裡顯示全部選項（含不支援車款、未偵測到的功能）
  /// 專業模式（2026-11-27，顯示設定「專業模式」大項）：另開除錯通道，畫面疊加頻寬 / 延遲 / 0–120 m 雷達點雲（services/debug_link.dart）
  bool debugMode = false;
  /// 專業模式各區塊（預設全部開啟；只在專業模式開啟時有作用）
  bool proAccel = true;     // 道路畫面下方：加速度趨勢圖
  bool proRadar = true;     // 道路畫面：雷達點
  bool proLeads = true;     // 道路畫面：前車目標（leadsV3）
  bool proSignals = true;   // 道路畫面：方向燈 / 盲點
  bool proLateral = true;   // 道路畫面：轉向角 / 橫向加速度
  bool proEvents = true;    // 道路畫面：onroadEvents 警示框
  bool proDevice = true;    // 下方：裝置狀態
  bool proDebugBlock = true; // 下方：除錯區塊（只有直向）
  /// 雷達點顯示哪些：all 全部、moving 只動態、static 只靜態（見 radarPointMoving）
  String proRadarFilter = 'all';
  bool proximityAlert = false; // 近距離警示：20–70 km/h、信心度 0.2 以上的目標（2026-11-25 拿掉 < 0.5 上限）在路徑 ±0.9 m、車頭 2 m（20 km/h）～3.25 m（70 km/h）內、連續 5 幀、30 秒內只嗶一次 → 箭頭 + 嗶一聲
  double? brightness;
  int hudEvery = 4; // HUD ~5 Hz when modelV2 is 20 Hz; path and alerts unchanged.
  SharedPreferences? _prefs;
  bool _disposed = false;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;
    _prefs = prefs;
    final name = prefs.getString('viewer_layout');
    layout = ViewerLayout.values.firstWhere((e) => e.name == name, orElse: () => ViewerLayout.dashboard);
    final hud = prefs.getString('viewer_landscape_hud');
    landscapeHud = LandscapeHud.values.firstWhere((e) => e.name == hud, orElse: () => LandscapeHud.off);
    objectDetection = prefs.getBool('viewer_object_detection') ?? false;
    final accel = prefs.getString('viewer_detector_accel');
    detectorAccel = const ['auto', 'npu', 'gpu', 'cpu'].contains(accel) ? accel! : 'auto';
    final dm = prefs.getString('viewer_detector_model');
    detectorModel = const ['lite0', 'lite1'].contains(dm) ? dm! : 'lite0';
    final mode = prefs.getString('viewer_detector_mode');
    detectorMode = const ['ultra', 'high', 'mid', 'low'].contains(mode) ? mode! : 'mid';
    osmExp = prefs.getBool('viewer_osm_exp') ?? false;
    osmSignalMode = OsmSignalMode.parse(prefs.getString('viewer_osm_signal_mode')); // 沒存過 = 號誌、平交道、路口偵測
    osmRepo = prefs.getString('viewer_osm_repo') ?? tlOsmRepoDefault;
    osmEnterDist = prefs.getString('viewer_osm_enter_dist') ?? 'mid';
    if (!const {'short', 'mid', 'long'}.contains(osmEnterDist)) osmEnterDist = 'mid';
    osmCamera = prefs.getString('viewer_osm_camera') ?? 'fast';
    if (!const {'off', 'fast', 'all'}.contains(osmCamera)) osmCamera = 'fast';
    osmCameraTol = prefs.getInt('viewer_osm_camera_tol') ?? camTolDefault;
    if (osmCameraTol == -10) osmCameraTol = -5; // 2026-12-17：選項改成 −5 起
    if (!camTolOptions.contains(osmCameraTol)) osmCameraTol = camTolDefault;
    osmCameraVoice = prefs.getBool('viewer_osm_camera_voice') ?? true;
    final curveOld = prefs.getBool('viewer_osm_curve'); // 第一版開關
    osmCurveDist = prefs.getString('viewer_osm_curve_dist') ?? (curveOld == true ? 'mid' : curveDistDefault);
    if (!curveDistOptions.contains(osmCurveDist)) osmCurveDist = curveDistDefault;
    prefs.remove('viewer_metric'); // 舊版的單位設定（mph）不再使用
    // v23：取消子母畫面（PiP）功能，一律關閉（舊設定忽略）
    pictureInPicture = false;
    tdx = prefs.getBool('viewer_tdx') ?? true;
    autoFullscreen = prefs.getBool('viewer_auto_fullscreen') ?? false;
    autoEnterOpview = prefs.getBool('viewer_auto_enter_opview') ?? false;
    leadDepartAlert = prefs.getBool('viewer_lead_depart_alert') ?? false;
    greenLightAlert = prefs.getBool('viewer_green_light_alert') ?? false;
    standstillTimer = prefs.getBool('viewer_standstill_timer') ?? false;
    final snd = prefs.getString('viewer_alert_sound');
    alertSound = AlertSoundMode.values.firstWhere((e) => e.name == snd, orElse: () => AlertSoundMode.mute);
    backgroundRun = prefs.getBool('viewer_background_run') ?? true;
    floatWindow = prefs.getBool('viewer_float_window') ?? false;
    floatSize = (prefs.getInt('viewer_float_size') ?? 1).clamp(0, 2);
    floatOpacity = (prefs.getDouble('viewer_float_opacity') ?? .9).clamp(.3, 1.0).toDouble();
    floatStopGo = prefs.getBool('viewer_float_stop_go') ?? true;
    floatTdx = prefs.getBool('viewer_float_tdx') ?? true;
    floatIcon = _floatIconOf(prefs.getString('viewer_float_icon'));
    lineNotify = prefs.getBool('viewer_line_notify') ?? false;
    rainbowPath = prefs.getBool('viewer_rainbow_path') ?? false;
    hideHudCard = prefs.getBool('viewer_hide_hud_card') ?? false;
    mapEnabled = prefs.getBool('viewer_map') ?? true;
    parkingButton = prefs.getBool('viewer_parking_button') ?? true;
    mapHeadingUp = prefs.getBool('viewer_map_heading_up') ?? true;
    splitSwapped = prefs.getBool('viewer_split_swapped') ?? false;
    proximityAlert = prefs.getBool('viewer_proximity_alert') ?? false;
    autoHoldButton = prefs.getBool('viewer_auto_hold_button') ?? false;
    final ahs = prefs.getString('viewer_auto_hold_sound');
    autoHoldSound = autoHoldSoundFromName(ahs);
    autoHoldSupported = prefs.getBool('viewer_auto_hold_supported') ?? false;
    testMode = prefs.getBool('viewer_test_mode') ?? false;
    debugMode = prefs.getBool('viewer_debug_mode') ?? false;
    proAccel = prefs.getBool('viewer_pro_accel') ?? true;
    proRadar = prefs.getBool('viewer_pro_radar') ?? true;
    proLeads = prefs.getBool('viewer_pro_leads') ?? true;
    proSignals = prefs.getBool('viewer_pro_signals') ?? true;
    proLateral = prefs.getBool('viewer_pro_lateral') ?? true;
    proEvents = prefs.getBool('viewer_pro_events') ?? true;
    proDevice = prefs.getBool('viewer_pro_device') ?? true;
    proDebugBlock = prefs.getBool('viewer_pro_debug_block') ?? true;
    final rf = prefs.getString('viewer_pro_radar_filter');
    proRadarFilter = const ['all', 'moving', 'static'].contains(rf) ? rf! : 'all';
    palette = opPaletteById(prefs.getString('viewer_palette')).id;
    UiPalette.apply(palette);
    uiStyle = OpStyle.byId(prefs.getString('viewer_ui_style')).id;
    OpStyle.apply(uiStyle);
    tdxDropBeep = prefs.getBool('viewer_tdx_drop_beep') ?? true;
    tdxVoice = prefs.getBool('viewer_tdx_voice') ?? false;
    disengageAlert = prefs.getBool('viewer_disengage_alert') ?? false;
    final b = prefs.getDouble('viewer_brightness');
    brightness = b != null && b.isFinite && b >= 0 ? b.clamp(.05, 1.0).toDouble() : null;
    hudEvery = prefs.getInt('viewer_hud_every') == 1 ? 1 : 4;
    await system.setAppBrightness(brightness);
    if (!_disposed) notifyListeners();
  }
  void setLayout(ViewerLayout value) {
    layout = value; _prefs?.setString('viewer_layout', value.name); notifyListeners();
  }
  void setLandscapeHud(LandscapeHud value) {
    landscapeHud = value; _prefs?.setString('viewer_landscape_hud', value.name); notifyListeners();
  }
  void setDetectorMode(String value) {
    detectorMode = value; _prefs?.setString('viewer_detector_mode', value); notifyListeners();
  }

  void setDetectorAccel(String value) {
    detectorAccel = value; _prefs?.setString('viewer_detector_accel', value); notifyListeners();
  }
  void setOsmSignalMode(OsmSignalMode value) {
    if (value == osmSignalMode) return;
    osmSignalMode = value; _prefs?.setString('viewer_osm_signal_mode', value.name); notifyListeners();
  }
  void setOsmExp(bool value) {
    osmExp = value; _prefs?.setBool('viewer_osm_exp', value); notifyListeners();
  }
  void setOsmRepo(String value) {
    osmRepo = value.trim(); _prefs?.setString('viewer_osm_repo', osmRepo); notifyListeners();
  }
  void setOsmEnterDist(String value) {
    if (value == osmEnterDist) return;
    osmEnterDist = value; _prefs?.setString('viewer_osm_enter_dist', value); notifyListeners();
  }
  void setOsmCamera(String value) {
    if (value == osmCamera) return;
    osmCamera = value; _prefs?.setString('viewer_osm_camera', value); notifyListeners();
    OsmUpdater.instance.camerasWanted = value != 'off';
  }
  void setOsmCameraTol(int value) {
    if (value == osmCameraTol || !camTolOptions.contains(value)) return;
    osmCameraTol = value; _prefs?.setInt('viewer_osm_camera_tol', value); notifyListeners();
  }
  void setOsmCameraVoice(bool value) {
    if (value == osmCameraVoice) return;
    osmCameraVoice = value; _prefs?.setBool('viewer_osm_camera_voice', value); notifyListeners();
  }
  void setOsmCurveDist(String value) {
    if (value == osmCurveDist || !curveDistOptions.contains(value)) return;
    osmCurveDist = value;
    _prefs?.setString('viewer_osm_curve_dist', value);
    _prefs?.remove('viewer_osm_curve');
    notifyListeners();
  }
  void setDetectorModel(String value) {
    detectorModel = value; _prefs?.setString('viewer_detector_model', value); notifyListeners();
  }
  void setObjectDetection(bool value) {
    objectDetection = value; _prefs?.setBool('viewer_object_detection', value); notifyListeners();
  }
  /// 側欄「HUD」按鈕 / 雙擊 HUD：關閉 → 吉米 → BMW 經典 → 賓士經典 → 藍寶堅尼 → 混合 → 關閉
  LandscapeHud cycleLandscapeHud() {
    var next = LandscapeHud.values[(landscapeHud.index + 1) % LandscapeHud.values.length];
    if (next == LandscapeHud.split && !OfflineMap.supported) next = LandscapeHud.off;
    setLandscapeHud(next);
    return next;
  }
  void setTdx(bool value) {
    tdx = value; _prefs?.setBool('viewer_tdx', value); notifyListeners();
  }
  void setAutoFullscreen(bool value) {
    autoFullscreen = value; _prefs?.setBool('viewer_auto_fullscreen', value); notifyListeners();
  }
  void setAutoEnterOpview(bool value) {
    autoEnterOpview = value; _prefs?.setBool('viewer_auto_enter_opview', value); notifyListeners();
  }
  void setHideHudCard(bool value) {
    hideHudCard = value; _prefs?.setBool('viewer_hide_hud_card', value); notifyListeners();
  }
  void setParkingButton(bool value) {
    parkingButton = value; _prefs?.setBool('viewer_parking_button', value); notifyListeners();
  }
  void setMapEnabled(bool value) {
    mapEnabled = value; _prefs?.setBool('viewer_map', value); notifyListeners();
  }
  void setSplitSwapped(bool value) {
    splitSwapped = value; _prefs?.setBool('viewer_split_swapped', value); notifyListeners();
  }
  void setMapHeadingUp(bool value) {
    mapHeadingUp = value; _prefs?.setBool('viewer_map_heading_up', value); notifyListeners();
  }
  void setTdxDropBeep(bool value) {
    tdxDropBeep = value; _prefs?.setBool('viewer_tdx_drop_beep', value); notifyListeners();
  }
  void setTdxVoice(bool value) {
    tdxVoice = value; _prefs?.setBool('viewer_tdx_voice', value); notifyListeners();
  }
  void setDisengageAlert(bool value) {
    disengageAlert = value; _prefs?.setBool('viewer_disengage_alert', value); notifyListeners();
  }
  void setProximityAlert(bool value) {
    proximityAlert = value; _prefs?.setBool('viewer_proximity_alert', value); notifyListeners();
  }
  void setPalette(String id) {
    palette = opPaletteById(id).id; UiPalette.apply(palette);
    _prefs?.setString('viewer_palette', palette); notifyListeners();
  }
  void setUiStyle(String id) {
    uiStyle = OpStyle.byId(id).id; OpStyle.apply(uiStyle);
    _prefs?.setString('viewer_ui_style', uiStyle); notifyListeners();
  }
  void setAutoHoldButton(bool value) {
    autoHoldButton = value; _prefs?.setBool('viewer_auto_hold_button', value); notifyListeners();
  }
  void setAutoHoldSupported(bool value) {
    if (value == autoHoldSupported) return;
    autoHoldSupported = value; _prefs?.setBool('viewer_auto_hold_supported', value); notifyListeners();
  }
  void setTestMode(bool value) {
    testMode = value; _prefs?.setBool('viewer_test_mode', value); notifyListeners();
  }
  void setDebugMode(bool value) {
    debugMode = value; _prefs?.setBool('viewer_debug_mode', value); notifyListeners();
  }
  /// 專業模式各區塊開關（key：accel / radar / leads / signals / lateral / events / device / debug_block）
  void setPro(String key, bool value) {
    switch (key) {
      case 'accel': proAccel = value;
      case 'radar': proRadar = value;
      case 'leads': proLeads = value;
      case 'signals': proSignals = value;
      case 'lateral': proLateral = value;
      case 'events': proEvents = value;
      case 'device': proDevice = value;
      case 'debug_block': proDebugBlock = value;
      default: return;
    }
    _prefs?.setBool('viewer_pro_$key', value);
    notifyListeners();
  }
  void setProRadarFilter(String value) {
    if (!const ['all', 'moving', 'static'].contains(value)) return;
    proRadarFilter = value; _prefs?.setString('viewer_pro_radar_filter', value); notifyListeners();
  }
  void setAutoHoldSound(AutoHoldSoundMode value) {
    autoHoldSound = value; _prefs?.setString('viewer_auto_hold_sound', value.name); notifyListeners();
  }
  void setRainbowPath(bool value) {
    rainbowPath = value; _prefs?.setBool('viewer_rainbow_path', value); notifyListeners();
  }
  void setLineNotify(bool value) {
    lineNotify = value; _prefs?.setBool('viewer_line_notify', value); notifyListeners();
  }
  void setLeadDepartAlert(bool value) {
    leadDepartAlert = value; _prefs?.setBool('viewer_lead_depart_alert', value); notifyListeners();
  }
  void setGreenLightAlert(bool value) {
    greenLightAlert = value; _prefs?.setBool('viewer_green_light_alert', value); notifyListeners();
  }
  void setStandstillTimer(bool value) {
    standstillTimer = value; _prefs?.setBool('viewer_standstill_timer', value); notifyListeners();
  }
  void setAlertSound(AlertSoundMode value) {
    alertSound = value; _prefs?.setString('viewer_alert_sound', value.name); notifyListeners();
  }
  void setBackgroundRun(bool value) {
    backgroundRun = value; _prefs?.setBool('viewer_background_run', value); notifyListeners();
  }
  void setFloatWindow(bool value) {
    floatWindow = value; _prefs?.setBool('viewer_float_window', value); notifyListeners();
  }
  void setFloatSize(int value) {
    floatSize = value.clamp(0, 2); _prefs?.setInt('viewer_float_size', floatSize); notifyListeners();
  }
  void setFloatOpacity(double value) {
    floatOpacity = value.clamp(.3, 1.0).toDouble(); _prefs?.setDouble('viewer_float_opacity', floatOpacity); notifyListeners();
  }
  void setFloatStopGo(bool value) {
    floatStopGo = value; _prefs?.setBool('viewer_float_stop_go', value); notifyListeners();
  }
  void setFloatTdx(bool value) {
    floatTdx = value; _prefs?.setBool('viewer_float_tdx', value); notifyListeners();
  }
  void setFloatIcon(String value) {
    floatIcon = _floatIconOf(value); _prefs?.setString('viewer_float_icon', floatIcon); notifyListeners();
  }
  static String _floatIconOf(String? v) => const ['car', 'peppa', 'minion', 'nailong'].contains(v) ? v! : 'car';
  void setPip(bool value) {
    pictureInPicture = value; _prefs?.setBool('viewer_pip', value); notifyListeners();
  }
  void setBrightness(double? value) {
    brightness = value == null || !value.isFinite ? null : value.clamp(.05, 1.0).toDouble();
    system.setAppBrightness(brightness);
    _prefs?.setDouble('viewer_brightness', brightness ?? -1);
    notifyListeners();
  }
  void setHudEvery(int value) {
    hudEvery = value == 1 ? 1 : 4;
    _prefs?.setInt('viewer_hud_every', hudEvery); notifyListeners();
  }
  @override
  void dispose() { _disposed = true; super.dispose(); }
}

/// 背景執行時要保留的聲音（v2.0.14）：每一項會發出聲音、且目前開啟的提醒。
/// 有任何一項就保持連線（前景服務），離開 App、關閉螢幕都照常播放
List<String> backgroundSoundList(ViewerSettings s) => [
  if ((s.greenLightAlert || s.leadDepartAlert) && s.alertSound != AlertSoundMode.mute) '起步提醒',
  if (s.tdx && s.tdxVoice) 'TDX 語音播報',
  if (s.tdx && s.tdxDropBeep) '國道車速驟降',
  if (s.proximityAlert) '近距離警示',
  if (s.disengageAlert) '巡航解除',
  if (s.autoHoldSound != AutoHoldSoundMode.mute) '煞車保持提示音',
];

bool backgroundSoundWanted(ViewerSettings s) => backgroundSoundList(s).isNotEmpty;
