// OSM 號誌 → 動態實驗模式（2026-12-08 第二版：運算與資料都在手機，comma 只照指令切換）
//
//   1. 手機 GPS（bestForNavigation，精度 25 m 內）＋航向＋TDX 目前路段（有開 TDX 時，當提示），
//      比對 OSM 道路資料（tw_roads.bin.gz，osm_roads.dart）→ 在哪一條路、往哪個方向
//   2. 沿這條路往前找號誌（路口號誌、行人穿越號誌；設定可加「沒有號誌標記的路口」）→ 到號誌 / 到路口中心距離
//      沒有道路資料或比對不到道路時，退回直線投影法（tw_signals.bin，osm_signals.dart；前方 250 m、左右 20 m）
//   3. 每 0.1 秒用車速（comma 的 vEgo；沒連上用 GPS 車速）累計里程，推算現在到號誌的距離（兩次定位之間也會更新）
//      通過號誌時：新目標若是同一個路口中心就延續；否則舊目標保留到通過 15 m
//   4. 判斷（ExpDecider，同 AEM「接近停止線」）：距離 <= clamp(車速 × 8 s, 60, 160) m → 要實驗模式；
//      車速 <= 60 km/h（>= 70 關閉）、方向盤 > 20° 取消；都要連續 0.5 s
//   5. 指令（2026-12-08 依使用者：手機雙向控制）：
//        "blended"：接近號誌 → comma 切實驗模式（E2E）
//        "acc"    ：確定在哪一條路、前方沒有要處理的號誌（遠離路口、已通過、車速太快、方向盤轉太多）→ comma 切回 ACC（MPC）
//        null     ：手機不確定（沒有定位 / 還沒有航向 / 比對不到道路 / 上下重疊分不出在哪一層）→ 不介入，comma 照自己的設定
//      已經在實驗模式、正通過路口時（保留中的目標），比對暫時不確定也維持 "blended"，直到通過 15 m
//      每 0.5 秒（改變時立即）POST 給 comma :5088 /api/opview/exp_command：
//        {"seq", "mode", "ttl_ms": 1500, "reason", "sig_m", "center_m", "kind", "road", "src"}
//      comma 1.5 秒沒收到新指令 → 回到自己的設定（實驗模式開關 / AEM）
//   上下重疊（高架 / 國道在上、一般道路在下）：先靠連續性（osm_roads.dart）；還是分不出哪一層時（2026-12-08 依使用者）：
//      任一層前方有號誌在進入距離內且車速 < 80 km/h，或相機看到前方號誌（3D 道路畫面的號誌框，ObjectDetectionService
//      .signalAhead：連續兩張看到、看到後開 50 m 內有效）→ "blended"；都沒有 → "acc"。
//      相機（2026-12-08）：不需要開啟「3D 道路畫面」——上下重疊時由道路畫面在背景啟動同一個辨識，只偵測號誌框
//      （固定寬畫幅：左右兩塊、每張推論 2 次；先用 Lite1，太慢退 Lite0，Lite0 也太慢就停止背景偵測），
//      離開重疊路段 60 秒後停止（省電）；3D 道路畫面本來就開著時直接共用（用使用者的模型與辨識性能設定）。
// comma 分支沒有這個端點（404）：狀態顯示「分支不支援」，30 秒後再試。
// 只收集資料（2026-12-08 依使用者，設定「只收集資料」預設開啟）：
//   照常比對道路、找號誌、算出「會送的指令」（記成 cmd，comma 收不到），但不 POST 給 comma（不切換實驗模式）；一律記錄。
//   前方 [cameraAheadM] m 內有號誌（路口號誌 / 行人穿越號誌，不限上下重疊）就開相機偵測（3D 道路畫面沒開時在背景只偵測號誌框），
//   每張辨識結果記成 type = cam（號誌框座標、分數、是否在前方、當時到號誌的距離）——評估相機能在多遠看到號誌。
// 記錄（設定「記錄判斷資料」，或「只收集資料」開啟時一律）：osm_logs/<時間>/exp.jsonl（osm_exp_log.dart）
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/comma_models_api.dart' show commaSettingsPort;
import 'package:opview/services/detector_perf.dart' show detectorModelLabel;
import 'package:opview/services/object_detection.dart';
import 'package:opview/services/tdx/tdx_traffic_service.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/osm/osm_signals.dart';
import 'package:opview/services/osm/osm_update.dart';
import 'package:opview/services/osm/osm_exp_log.dart';

class OsmExpState {
  const OsmExpState({this.running = false, this.sigM, this.centerM, this.kind, this.road = '', this.mode,
      this.status = '', this.commaOk});
  final bool running;
  /// 前方號誌距離（m，推算到現在）；null = 沒有
  final double? sigM;
  /// 到路口中心距離；null = 沒有對應的路口中心
  final double? centerM;
  /// 'signal' / 'crossing' / 'junction'
  final String? kind;
  /// 目前比對到的道路
  final String road;
  /// 送給 comma 的指令：'blended' / 'acc' / null（不介入）
  final String? mode;
  final String status;
  /// comma 最近一次有沒有收下（null = 還沒送過）
  final bool? commaOk;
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
  static const headingMinSpeed = 2.0;
  static const retryAfter404 = Duration(seconds: 30);
  /// 換目標時，舊目標距離在這之內就保留到通過
  static const holdWithinM = 25.0;

  bool _want = false;
  bool _running = false;
  int _gen = 0;
  String? _host;
  bool junctions = false;
  bool log = false;
  bool collectOnly = true;
  String _osmRepo = tlOsmRepoDefault;
  UIState? _ui;

  OsmRoads? _roads;
  OsmSignals? _signals;
  bool _dataTried = false;
  StreamSubscription<Position>? _gpsSub;
  Position? _fix;
  DateTime? _fixAt;
  double? _heading;
  RoadMatch? _match;
  /// 最近一次可信（非 ambiguous）的比對，與時間：GPS 短暫中斷 / 漂掉時，連續性還能用
  RoadMatch? _trusted;
  DateTime? _trustedAt;
  static const trustKeep = Duration(seconds: 6);
  /// 手機確定在哪一條路（可以下 'acc'）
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
  /// 道路畫面讀：要不要在背景跑辨識（3D 道路畫面沒開時）
  bool get wantsCamera => _running && _camWantUntil != null && DateTime.now().isBefore(_camWantUntil!);
  _Target? _cur, _hold;
  double _odo = 0;
  DateTime? _lastTick;
  final _decider = ExpDecider();
  String? _lastCmd;
  DateTime? _lastSend;
  Timer? _timer;
  int _seq = 0;
  bool _sending = false;
  DateTime? _skipUntil;
  String? _problem;
  String _commaStatus = '';
  bool? _commaOk;
  int _logN = 0;
  bool _logOpen = false;
  http.Client? _client;

  /// 道路畫面每次 build 呼叫；啟停延到下一個 microtask（不在 build 中改 ValueNotifier）
  void ensure(bool want, {String? host, UIState? ui, bool? junctions, bool? log, bool? collectOnly, String? osmRepo}) {
    if (collectOnly != null) this.collectOnly = collectOnly;
    _host = host;
    if (ui != null) _ui = ui;
    if (junctions != null) this.junctions = junctions;
    if (log != null) this.log = log;
    if (osmRepo != null) _osmRepo = osmRepo;
    if (want == _want) return;
    _want = want;
    scheduleMicrotask(() {
      if (_want && !_running) {
        unawaited(_start());
      } else if (!_want && _running) {
        _stop();
      }
    });
  }

  Future<void> _start() async {
    _running = true;
    final gen = ++_gen;
    _publish(status: '載入 OSM 道路資料…');
    unawaited(OsmUpdater.instance.refresh().then((_) => OsmUpdater.instance.maybeCheck(_osmRepo)));
    OsmUpdater.instance.onRoadsUpdated = () => _dataTried = false;
    OsmUpdater.instance.onUpdated = () => _dataTried = false;
    if (!_dataTried) {
      _dataTried = true;
      _roads = await OsmRoads.load();
      _signals = await OsmSignals.load();
      debugPrint('[opview] OSM 實驗模式：道路資料 ${_roads == null ? '沒有' : '${_roads!.nWays} 條（${_roads!.info.source}）'}，'
          '號誌資料 ${_signals == null ? '沒有' : '${_signals!.length} 筆'}');
    }
    if (gen != _gen) return;
    if (_roads == null && _signals == null) {
      _publish(status: '沒有 OSM 資料（請在設定更新號誌資料）');
      return;
    }
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (gen != _gen) return;
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        _problem = '未允許位置權限';
      } else {
        _problem = null;
        _gpsSub = Geolocator.getPositionStream(
          locationSettings: const LocationSettings(accuracy: LocationAccuracy.bestForNavigation, distanceFilter: 0),
        ).listen(_onFix, onError: (Object e) => debugPrint('[opview] OSM 實驗模式：GPS 錯誤 $e'));
      }
    } catch (e) {
      _problem = '無法使用手機定位（$e）';
    }
    if (gen != _gen) return;
    _client = http.Client();
    _decider.reset();
    ObjectDetectionService.instance.resetSignalOnly(); // 背景號誌偵測從 Lite1 重試
    ObjectDetectionService.instance.onSignals = _onCamFrame;
    _odo = 0;
    _lastTick = DateTime.now();
    if (log || collectOnly) {
      _logOpen = true;
      unawaited(OsmExpLog.instance.start({
        'feature': 'osm_exp', 'roads': _roads?.nWays, 'roads_osm': _roads?.info.osmAt.toIso8601String(),
        'signals': _signals?.length, 'junctions': junctions, 'collect_only': collectOnly,
      }));
    }
    _timer = Timer.periodic(tick, (_) => _onTick(gen));
    debugPrint('[opview] OSM 號誌 → 動態實驗模式 開始');
  }

  void _stop() {
    _running = false;
    _gen++;
    _timer?.cancel();
    _timer = null;
    _gpsSub?.cancel();
    _gpsSub = null;
    _client?.close();
    _client = null;
    if (ObjectDetectionService.instance.onSignals == _onCamFrame) ObjectDetectionService.instance.onSignals = null;
    _fix = null;
    _fixAt = null;
    _match = null;
    _trusted = null;
    _trustedAt = null;
    _known = false;
    _stacked = false;
    _camera = false;
    _camWantUntil = null;
    _cur = _hold = null;
    _lastCmd = null;
    _commaOk = null;
    if (_logOpen) {
      _logOpen = false;
      unawaited(OsmExpLog.instance.stop({'feature': 'osm_exp', 'sent': _seq}));
    }
    _publish(status: '');
    debugPrint('[opview] OSM 號誌 → 動態實驗模式 停止');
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
    if (!p.accuracy.isFinite || p.accuracy > gpsMaxAcc) return;
    if (p.speed.isFinite && p.speed > headingMinSpeed && p.heading.isFinite && p.heading >= 0) _heading = p.heading % 360;
    final now = DateTime.now();
    _fix = p;
    _fixAt = p.timestamp.isAfter(now) ? now : p.timestamp;
    final h = _heading;
    if (h == null) {
      _known = false;
      _unknownWhy = 'heading';
      return;
    }
    // 定位當下的里程（定位有延遲：扣掉定位到現在走的距離）
    final age = now.difference(_fixAt!).inMicroseconds / 1e6;
    final odoAtFix = _odo - _speed() * age.clamp(0.0, 2.0);
    _Target? t;
    final roads = _roads;
    RoadMatch? m;
    if (roads != null) {
      final hint = TdxTrafficService.instance.matchHint;
      final trusted = _trusted != null && _trustedAt != null && now.difference(_trustedAt!) < trustKeep;
      m = roads.match(p.latitude, p.longitude, h, _speed(), prev: trusted ? _trusted : _match, prevTrusted: trusted,
          tdxAuth: hint?.$1, tdxRoad: hint?.$2);
      _stacked = false;
      if (m == null) {
        _known = false;
        _unknownWhy = 'no_road';
      } else if (m.ambiguous) {
        // 上下重疊分不出哪一層：每一層都往前找，取最近的號誌
        _known = true;
        _stacked = true;
        RoadAhead? best;
        for (final alt in [m, ...m.alts]) {
          final a = roads.ahead(alt, junctions: junctions);
          if (a != null && (best == null || a.d < best.d)) best = a;
        }
        if (best != null) {
          final c = roads.centerOf(best.point);
          t = _Target(c != null ? 'c$c' : 'p${best.point}', best.d, best.centerD, best.kind, best.road, 'stacked', odoAtFix);
        }
      } else {
        _known = true;
        _trusted = m;
        _trustedAt = now;
        final a = roads.ahead(m, junctions: junctions);
        if (a != null) {
          final c = roads.centerOf(a.point);
          t = _Target(c != null ? 'c$c' : 'p${a.point}', a.d, a.centerD, a.kind, a.road, 'road', odoAtFix);
        }
      }
    }
    _match = m;
    final sigs = _signals;
    if (roads == null && sigs != null) {
      // 沒有道路資料：直線投影法（分不出上下重疊與平行道路；只有這時才用）
      _known = true;
      final a = sigs.ahead(p.latitude, p.longitude, h) ?? (junctions ? sigs.ahead(p.latitude, p.longitude, h, junctions: true) : null);
      if (a != null) {
        t = _Target('s${a.index}', a.along, null, switch (a.kind) { 0 => roadKindSignal, 1 => roadKindCrossing, _ => roadKindJunction },
            '', 'geo', odoAtFix);
      }
    }
    _setTarget(t);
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

  void _onTick(int gen) {
    if (gen != _gen) return;
    final now = DateTime.now();
    final dt = (now.difference(_lastTick ?? now).inMicroseconds / 1e6).clamp(0.0, 1.0);
    _lastTick = now;
    final v = _speed();
    _odo += v * dt;
    if (_fixAt == null || now.difference(_fixAt!) > fixStale) {
      _cur = null; // 定位太舊：不再相信新目標（保留中的照里程推算）
      _known = false;
      _unknownWhy = 'gps';
    }
    final hold = _hold;
    if (hold != null && _dNow(hold) < -ExpDecider.passM - 2) _hold = null;
    final t = _hold ?? _cur;
    final d = t == null ? null : _dNow(t);
    _lastD = d;
    _lastT = t;
    // 相機：前方 200 m 內有號誌（不含沒標號誌的路口）、或上下重疊 → 開（離開後保留 30 秒）
    if (_stacked || (t != null && d != null && t.kind != roadKindJunction && d <= cameraAheadM && d >= -ExpDecider.passM)) {
      _camWantUntil = now.add(cameraLinger);
    }
    // 上下重疊時加上相機號誌框（3D 道路畫面開啟才有）
    // signalAhead 每 tick 都要呼叫（累計看到號誌後開過的距離；背景偵測時沒有別人呼叫）
    _camSeen = ObjectDetectionService.instance.signalAhead(v);
    _camera = _stacked && _camSeen;
    _decider.update(dt, d, v, _ui?.isConnected == true ? _ui!.steeringAngleDeg : null, stacked: _stacked && _known, camera: _camera);
    // 實驗模式（含通過路口中保留的目標）優先；否則確定在哪一條路才下 'acc'，不確定不介入
    final cmd = _decider.command ?? (_known ? 'acc' : null);
    final changed = cmd != _lastCmd;
    if (changed) {
      if (_logOpen) {
        OsmExpLog.instance.write('exp_cmd', {'mode': cmd, 'prev': _lastCmd, 'd': _r(d), 'v': _r(v), 'why': _decider.why});
      }
      debugPrint('[opview] OSM 實驗模式指令：${cmd ?? '不要求'}（${d == null ? '-' : '${d.round()} m'}，${(v * 3.6).round()} km/h）');
      _lastCmd = cmd;
    }
    if (changed || _lastSend == null || now.difference(_lastSend!) >= sendEvery) {
      _lastSend = now;
      if (collectOnly) {
        // 只收集資料：不送給 comma，只記錄（cmd = 會送的指令）
        if (_logOpen) _writeLog(cmd, t, d, v, 'collect');
      } else {
        unawaited(_send(gen, cmd, t, d, v));
      }
    }
    _publish(target: t, d: d);
  }

  static double? _r(double? x) => x == null || !x.isFinite ? null : (x * 10).roundToDouble() / 10;
  static String kindName(int k) => switch (k) { roadKindSignal => 'signal', roadKindCrossing => 'crossing', _ => 'junction' };

  Future<void> _send(int gen, String? cmd, _Target? t, double? d, double v) async {
    final host = _host;
    final now = DateTime.now();
    String? result;
    if (host == null || host.isEmpty) {
      _commaStatus = '找不到 comma 的 IP';
      _commaOk = false;
    } else if (_skipUntil != null && now.isBefore(_skipUntil!)) {
      _commaStatus = 'comma 分支不支援（請更新 comma 分支）';
      _commaOk = false;
    } else if (!_sending) {
      _sending = true;
      final body = jsonEncode({
        'seq': ++_seq, 'mode': cmd, 'ttl_ms': cmdTtlMs, 'reason': _decider.command == null && !_known ? _unknownWhy : _decider.why,
        'sig_m': _r(d), 'center_m': t?.centerD == null || d == null ? null : _r(d + (t!.centerD! - t.d)),
        'kind': t == null ? null : kindName(t.kind), 'road': t?.road ?? '', 'src': t?.src,
      });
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
          _commaStatus = 'comma 分支不支援（請更新 comma 分支）';
          _commaOk = false;
        } else if (r.statusCode != 200) {
          _commaStatus = 'comma 回應 ${r.statusCode}';
          _commaOk = false;
        } else {
          _commaStatus = '';
          _commaOk = true;
        }
      } catch (e) {
        if (gen != _gen) return;
        result = 'err';
        _commaStatus = '連不到 comma :$commaSettingsPort';
        _commaOk = false;
      } finally {
        _sending = false;
      }
    }
    if (_logOpen && gen == _gen) _writeLog(cmd, t, d, v, result);
  }

  void _writeLog(String? cmd, _Target? t, double? d, double v, String? result) {
    final f = _fix, m = _match, roads = _roads, ui = _ui;
    final hint = TdxTrafficService.instance.matchHint;
    _logN++;
    OsmExpLog.instance.write('exp', {
      'n': _logN,
      if (f != null) 'gps': {
        'lat': f.latitude, 'lon': f.longitude, 'acc': _r(f.accuracy), 'spd': _r(f.speed), 'hd': _r(f.heading),
        'age_ms': _fixAt == null ? null : DateTime.now().difference(_fixAt!).inMilliseconds,
      },
      'heading': _r(_heading), 'v': _r(v), 'v_src': ui != null && ui.isConnected ? 'vEgo' : 'gps',
      'steer': _r(ui?.steeringAngleDeg), 'odo': _r(_odo),
      if (m != null && roads != null) 'match': {
        'way': m.way, 'name': roads.wayName(m.way), 'cls': roads.wayClass(m.way), 'dir': m.dir,
        'd': _r(m.d), 'score': _r(m.score), 'margin': _r(m.margin), 'n': m.n,
        'level': roads.level(m.way), 'stacked': m.stacked, 'ambiguous': m.ambiguous,
      },
      'known': _known, if (!_known) 'unknown': _unknownWhy,
      'stacked': _stacked, if (_stacked) 'camera': _camera, if (_stacked) 'cam_running': ObjectDetectionService.instance.running,
      'cam_want': wantsCamera, 'cam_seen': _camSeen,
      if (_stacked) 'cam_bg': ObjectDetectionService.instance.signalOnly,
      if (_stacked && ObjectDetectionService.instance.signalOnly) 'cam_model': ObjectDetectionService.instance.signalOnlyModel,
      if (_stacked) 'cam_ms': ObjectDetectionService.instance.lastTotalMs,
      if (hint != null) 'tdx': [hint.$1, hint.$2],
      if (t != null) 'target': {
        'id': t.id, 'd': _r(d), 'center': t.centerD == null || d == null ? null : _r(d + t.centerD! - t.d),
        'kind': kindName(t.kind), 'road': t.road, 'src': t.src, 'hold': identical(t, _hold),
      },
      'enter_m': _r(ExpDecider.enterM(v)), 'cmd': cmd, 'why': _decider.why,
      'active': _decider.active, 'speed_ok': _decider.speedOk, 'steer_cancel': _decider.steerCancel,
      'http': result,
    });
  }

  double? _lastD;
  _Target? _lastT;

  /// 每張相機辨識結果（收集資料）
  void _onCamFrame(List<List<num>> boxes, int ahead, bool active, int totalMs, String model) {
    if (!_running || !_logOpen) return;
    final t = _lastT, f = _fix, m = _match, roads = _roads;
    OsmExpLog.instance.write('cam', {
      'boxes': boxes, 'ahead': ahead, 'active': active, 'ms': totalMs, 'model': model,
      'bg': ObjectDetectionService.instance.signalOnly,
      'd': _r(_lastD), 'target': t?.id, 'kind': t == null ? null : kindName(t.kind), 'src': t?.src,
      'center': t?.centerD == null || _lastD == null ? null : _r(_lastD! + t!.centerD! - t.d),
      'v': _r(_speed()), 'odo': _r(_odo), 'stacked': _stacked,
      if (m != null && roads != null) 'road': roads.wayName(m.way),
      if (f != null) 'lat': f.latitude, if (f != null) 'lon': f.longitude,
    });
  }

  String _cameraNote() {
    final od = ObjectDetectionService.instance;
    if (od.signalOnlyFailReason != null && !od.running) return '（手機效能不足，${od.signalOnlyFailReason}）';
    if (!od.running) return '（啟動中）';
    final m = od.signalOnly ? ' ${detectorModelLabel(od.signalOnlyModel)}' : '';
    return '$m${_camSeen ? '（看到號誌）' : ''}';
  }

  void _publish({_Target? target, double? d, String status = ''}) {
    final roadName = _match != null && _roads != null ? _roads!.wayName(_match!.way) : '';
    final s = status.isNotEmpty ? status
        : _problem ?? (_commaStatus.isNotEmpty && !collectOnly ? _commaStatus
            : _heading == null ? '等待 GPS 航向（開始行駛後）'
            : !_known && _unknownWhy == 'no_road' ? '比對不到道路（不介入）'
            : !_known ? 'GPS 定位太舊（不介入）'
            : d == null ? '前方 ${OsmRoads.maxAheadM.round()} m 內沒有號誌${roadName.isEmpty ? '' : '（$roadName）'}'
            : '前方${target?.kind == roadKindJunction ? '路口' : '號誌'} ${d.round()} m'
              '${collectOnly ? '｜收集資料（不送指令）' : _lastCmd == 'blended' ? '｜實驗模式' : _lastCmd == 'acc' ? '｜ACC' : ''}'
              '${!collectOnly && _commaOk == true ? '｜comma 已收到' : ''}')
        + (_stacked ? '｜上下重疊' : '')
        + (wantsCamera ? '｜相機${_cameraNote()}' : '');
    state.value = OsmExpState(running: _running, sigM: d, centerM: target?.centerD == null || d == null ? null : d + target!.centerD! - target.d,
        kind: target == null ? null : kindName(target.kind), road: roadName, mode: collectOnly ? null : _lastCmd, status: s,
        commaOk: collectOnly ? null : _commaOk);
  }
}
