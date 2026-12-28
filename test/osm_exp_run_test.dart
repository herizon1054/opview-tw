// 整條流程（實際時間跑）：假的手機定位 → 比對道路 → 往前找號誌 → 真的 HTTP 送到假的 comma :5088
//   1. 72 km/h 開向號誌，途中跨過資料格線：不介入 → E2E（中間不斷掉）→ 過號誌 10 m 交回
//   2. 沒標號誌的路口：預設要相機確認（不送 E2E、要求開背景相機）；「全部路口」直接切；「關閉」不切
//   3. 急彎：72 km/h 進半徑 60 m 的彎，途中換資料格；E2E 提前切、中間不斷掉、過最急處 10 m 交回；關閉時不切、車速夠慢時不切
//   4. 只有地圖要位置（E2E 沒開）：EKF 有位置，但不送指令、不開相機、不顯示狀態
//   5. 85 km/h（一般道路）不切；comma 沒有這個端點（404）→ 狀態寫分支不支援
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
// ignore: depend_on_referenced_packages
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/offline_map.dart';
import 'package:opview/services/osm/osm_curve.dart';
import 'package:opview/services/osm/osm_exp_service.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/osm/osm_signal_mode.dart';
import 'package:opview/services/osm/road_tiles.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'road_map_builder.dart';

const _lon = 116.3, _edge = 40.0;

// 山路：格線南 1000 m 往北 → 格線北 [_bend] m 起左彎 90°（半徑 [_r]）→ 往西 400 m；里程 = 格線北幾公尺，過了彎道起點照弧長算
const _mLon = 116.36, _bend = 120.0, _r = 60.0, _arc = _r * math.pi / 2;
(double, double, double) _mountain(double s) {
  final kx = 111320.0 * math.cos(_edge * math.pi / 180);
  double n, e, h;
  if (s <= _bend) {
    (n, e, h) = (s, 0, 0);
  } else if (s <= _bend + _arc) {
    final a = (s - _bend) / _r;
    (n, e, h) = (_bend + _r * math.sin(a), -_r + _r * math.cos(a), -a * 180 / math.pi);
  } else {
    (n, e, h) = (_bend + _r, -_r - (s - _bend - _arc), -90);
  }
  return (_edge + n / kyM, _mLon + e / kx, (h + 360) % 360);
}

class _Geo extends GeolocatorPlatform with MockPlatformInterfaceMixin {
  final ctl = StreamController<Position>.broadcast();
  @override
  Future<LocationPermission> checkPermission() async => LocationPermission.whileInUse;
  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) => ctl.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // 要真的連 127.0.0.1
  final svc = OsmExpService.instance;
  final geo = _Geo();
  late Directory dir;
  late HttpServer comma;
  final got = <Map<String, Object?>>[];
  var code = 200;
  double here = 0; // 目前在格線北幾公尺

  setUpAll(() async {
    GeolocatorPlatform.instance = geo;
    SharedPreferences.setMockInitialValues({});
    OfflineMap.roads.debugReset(const MapState());
    dir = Directory.systemTemp.createTempSync('opview_run');
    // 格線南 1000 m → 北 1000 m；格線北 100 m 有號誌、北 500 m 有沒標號誌的路口
    final ways = [TestWay('學院路', northLine(_edge - 1000 / kyM, _lon, 2000, flags: {22: roadKindSignal, 30: roadKindJunction})),
      TestWay('盤山路', [
        for (final s in [for (var s = -1000.0; s <= _bend; s += 40) s, for (var i = 1; i <= 9; i++) _bend + _arc * i / 9,
            for (var i = 1; i <= 8; i++) _bend + _arc + 50 * i])
          (_mountain(s).$1, _mountain(s).$2, 0),
      ])];
    final p = writePack('${dir.path}/bj.opj', {
      (79, 232): buildTile(ways, lat0: 39.48, lon0: 115.97),
      (80, 232): buildTile([TestWay('別條', northLine(40.01, _lon + .02, 500)), ...ways], lat0: 39.98, lon0: 115.97),
    });
    RoadTiles.instance.filesFactory = () async => [p];
    comma = await HttpServer.bind('127.0.0.1', 5088);
    comma.listen((r) async {
      final j = jsonDecode(await utf8.decodeStream(r)) as Map<String, Object?>;
      if (r.uri.path == '/api/opview/exp_command') got.add({...j, 'at': here});
      r.response.statusCode = code;
      await r.response.close();
    });
  });
  tearDownAll(() async {
    await comma.close(force: true);
    dir.deleteSync(recursive: true);
  });

  /// 從格線北 [from] 公尺往北開到 [to]，每秒一筆定位；回傳送到 comma 的指令
  Future<List<Map<String, Object?>>> drive(double from, double to, double kph,
      {OsmSignalMode mode = OsmSignalMode.signal, String curve = 'off', (double, double, double) Function(double)? path,
      void Function()? eachFix, bool stopped = true}) async {
    got.clear();
    final v = kph / 3.6;
    final ui = UIState()..isConnected = true..vEgo = v;
    svc.ensure(true, host: '127.0.0.1', ui: ui, enterProfile: 'mid', signalMode: mode, curveDist: curve);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final sw = Stopwatch()..start();
    var next = 0;
    while (true) {
      final s = sw.elapsedMilliseconds / 1000, n = from + v * s;
      here = n;
      if (n >= to) break;
      if (s >= next) {
        next++;
        final (la, lo, h) = path?.call(n) ?? (_edge + n / kyM, _lon, 0.0);
        geo.ctl.add(Position(latitude: la, longitude: lo, timestamp: DateTime.now(), accuracy: 5, altitude: 0,
            altitudeAccuracy: 0, heading: h, headingAccuracy: 1, speed: v, speedAccuracy: 0));
        eachFix?.call();
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final out = [...got];
    svc.ensure(false);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(svc.state.value.running, isFalse);
    return out;
  }

  test('開向號誌、途中換資料格：切 E2E 不中斷，過號誌 10 m 交回', () async {
    final tiles = <String?>{};
    final cmds = await drive(-190, 160, 72, eachFix: () => tiles.add(RoadTiles.instance.tileLabel));
    expect(tiles, containsAll(<String>['bj.opj:79_232', 'bj.opj:80_232']));
    final modes = [for (final c in cmds) c['mode']];
    final a = modes.indexOf('blended'), b = modes.lastIndexOf('blended');
    expect(a, greaterThan(0), reason: '一開始離 290 m：不介入');
    expect(modes.sublist(a, b + 1).toSet(), {'blended'}, reason: '中間不斷掉');
    expect(modes.last, isNull, reason: '過號誌後交回');
    // 72 km/h、中：表 141.2 m ＋ 延遲 27 m，連續 0.25 s 才送
    final first = cmds[a], v = 20.0;
    expect(first['sig_m'], closeTo(ExpDecider.enterM(v) - v * ExpDecider.enterConfirmS, 6));
    expect([first['kind'], first['road'], first['ttl_ms'], first['src']], ['signal', '學院路', 1500, 'road']);
    // 號誌在北 100 m：過 10 m 起連續 0.5 s 才解除
    expect(cmds[b + 1]['at'] as double, closeTo(100 + ExpDecider.passM + v * ExpDecider.confirmS, 6));
    // 指令間隔不超過有效時間
    expect([for (final c in cmds) c['seq']], orderedEquals([for (var i = 0; i < cmds.length; i++) (cmds.first['seq'] as int) + i]));
    expect(cmds.length, greaterThan(30));
    expect(first.keys.any((k) => k.startsWith('cam_')), isFalse);
    expect([first['reason'], first['curve_m']], ['on', null]);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('沒標號誌的路口：預設等相機確認、全部路口直接切、關閉不切', () async {
    var cam = false;
    var cmds = await drive(330, 420, 50, eachFix: () => cam = cam || svc.wantsCamera);
    expect(cmds, isNotEmpty);
    expect({for (final c in cmds) c['mode']}, {null});
    expect(cam, isTrue, reason: '前方 200 m 內有沒標號誌的路口 → 要求背景相機');
    expect(cmds.last['jn_m'], isNotNull);
    cam = false;
    cmds = await drive(330, 420, 50, mode: OsmSignalMode.all, eachFix: () => cam = cam || svc.wantsCamera);
    expect(cmds.last['mode'], 'blended');
    expect(cmds.last['kind'], 'junction');
    expect(cam, isFalse);
    cmds = await drive(-60, 40, 50, mode: OsmSignalMode.off);
    expect({for (final c in cmds) c['mode']}, {null});
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('急彎：提前切 E2E、換資料格不中斷、過最急處 10 m 交回（路口切換關閉也照樣）', () async {
    final tiles = <String?>{};
    double? shown;
    final cmds = await drive(-230, 330, 72, mode: OsmSignalMode.off, curve: 'mid', path: _mountain,
        eachFix: () {
      tiles.add(RoadTiles.instance.tileLabel);
      if (svc.state.value.mode == 'blended') shown ??= svc.state.value.curveM;
    });
    expect(tiles, containsAll(<String>['bj.opj:79_232', 'bj.opj:80_232']));
    final modes = [for (final c in cmds) c['mode']];
    final a = modes.indexOf('blended'), b = modes.lastIndexOf('blended');
    expect(a, greaterThan(0), reason: '一開始離彎道 350 m：不介入');
    expect(modes.sublist(a, b + 1).toSet(), {'blended'}, reason: '中間不斷掉');
    expect(modes.last, isNull, reason: '過彎後交回');
    final first = cmds[a], v = 20.0, vt = math.sqrt(OsmCurve.latAccel * _r);
    expect(first['reason'], 'curve');
    expect(first['curve_kph'], closeTo(vt * 3.6, 3));
    // 彎道起點前後 10 m 內曲率才到最急；提前距離扣掉連續 0.5 s 的防彈跳。
    // 這個測試照真實時間跑（每秒 20 m），電腦忙時指令會晚到，所以容許 25 m
    expect(_bend - (first['at'] as double), closeTo(CurveDecider.enterM(v, vt) - v * CurveDecider.confirmS, 25));
    expect(shown, isNotNull);
    // 出彎：最後一個急彎點在彎道終點附近，過 10 m 再 0.5 s
    expect(cmds[b + 1]['at'] as double, closeTo(_bend + _arc + CurveDecider.passM + v * CurveDecider.confirmS, 25));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('急彎：設定關閉不切；車速過這個彎夠慢不切', () async {
    var cmds = await drive(0, 130, 72, mode: OsmSignalMode.off, path: _mountain);
    expect({for (final c in cmds) c['mode']}, {null});
    // 半徑 60 m、0.35 g → 約 51.7 km/h 以上才切
    cmds = await drive(60, 130, 45, mode: OsmSignalMode.off, curve: 'long', path: _mountain);
    expect({for (final c in cmds) c['mode']}, {null});
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('只有地圖要位置：EKF 照跑，不送指令、不開相機、不顯示狀態；E2E 一開就完整運作', () async {
    final user = Object(), v = 20.0, ui = UIState()..isConnected = true..vEgo = v;
    got.clear();
    var cam = false, shown = false;
    final before = svc.state.value;
    svc.ensureMap(user, true, ui: ui);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final sw = Stopwatch()..start();
    final off = <double>[];
    for (var next = 0; sw.elapsedMilliseconds < 9000;) {
      final s = sw.elapsedMilliseconds / 1000, n = -190 + v * s; // 穿過號誌（北 100 m）前後
      if (s >= next) {
        next++;
        geo.ctl.add(Position(latitude: _edge + n / kyM, longitude: _lon, timestamp: DateTime.now(), accuracy: 5, altitude: 0,
            altitudeAccuracy: 0, heading: 0, headingAccuracy: 1, speed: v, speedAccuracy: 0));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final p = svc.mapPose();
      if (p != null) {
        off.add(((p.lat - _edge) * kyM - (-190 + v * sw.elapsedMilliseconds / 1000)).abs());
        expect(p.speed, closeTo(v, .1));
        expect((p.heading + 180) % 360 - 180, closeTo(0, 3));
      }
      cam = cam || svc.wantsCamera;
      shown = shown || !identical(svc.state.value, before);
    }
    expect(off.length, greaterThan(100), reason: '約 3 秒後 EKF 可用');
    off.sort();
    expect(off[off.length ~/ 2], lessThan(20)); // 測試裡的定位沒有延遲，EKF 會往前補約 0.5 秒
    expect(got, isEmpty);
    expect([cam, shown], [false, false]);
    // 沒連線：不給位置
    ui.isConnected = false;
    expect(svc.mapPose(), isNull);
    ui.isConnected = true;
    // 地圖開著時打開 E2E：和原本一樣判斷；關掉後地圖位置繼續
    final cmds = await drive(-60, 60, 50, stopped: false);
    expect(cmds.last['mode'], 'blended');
    got.clear();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(got, isEmpty);
    svc.ensureMap(user, false);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(svc.mapPose(), isNull);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('80 km/h 以上不切；comma 分支沒有這個端點', () async {
    var cmds = await drive(-20, 80, 85);
    expect({for (final c in cmds) c['mode']}, {null});
    code = 404;
    String? status;
    cmds = await drive(-20, 40, 50, eachFix: () => status = svc.state.value.status);
    expect(cmds.length, 1, reason: '404 之後 30 秒內不再送');
    expect(status, contains('不支援'));
    expect(svc.state.value.wantsE2E, isFalse);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
