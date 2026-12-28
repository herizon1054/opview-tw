// 整條流程（實際時間跑）：假的手機定位 → 比對道路 → 往前找號誌 → 真的 HTTP 送到假的 comma :5088
//   1. 72 km/h 開向號誌，途中跨過資料格線：不介入 → E2E（中間不斷掉）→ 過號誌 10 m 交回
//   2. 沒標號誌的路口：預設要相機確認（不送 E2E、要求開背景相機）；「全部路口」直接切；「關閉」不切
//   3. 85 km/h（一般道路）不切；comma 沒有這個端點（404）→ 狀態寫分支不支援
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
// ignore: depend_on_referenced_packages
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/offline_map.dart';
import 'package:opview/services/osm/osm_exp_service.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/osm/osm_signal_mode.dart';
import 'package:opview/services/osm/road_tiles.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'road_map_builder.dart';

const _lon = 116.3, _edge = 40.0;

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
    final ways = [TestWay('學院路', northLine(_edge - 1000 / kyM, _lon, 2000, flags: {22: roadKindSignal, 30: roadKindJunction}))];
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
      {OsmSignalMode mode = OsmSignalMode.signal, void Function()? eachFix}) async {
    got.clear();
    final v = kph / 3.6;
    final ui = UIState()..isConnected = true..vEgo = v;
    svc.ensure(true, host: '127.0.0.1', ui: ui, enterProfile: 'mid', signalMode: mode);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final sw = Stopwatch()..start();
    var next = 0;
    while (true) {
      final s = sw.elapsedMilliseconds / 1000, n = from + v * s;
      here = n;
      if (n >= to) break;
      if (s >= next) {
        next++;
        geo.ctl.add(Position(latitude: _edge + n / kyM, longitude: _lon, timestamp: DateTime.now(), accuracy: 5, altitude: 0,
            altitudeAccuracy: 0, heading: 0, headingAccuracy: 1, speed: v, speedAccuracy: 0));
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
    expect(first.keys.any((k) => k.startsWith('cam_') || k.startsWith('curve_')), isFalse);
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
