// 整條流程（實際時間跑）：假的手機定位 → 比對道路 → 往前找號誌 → 顯示距離；另開一個假的 comma :5088 確認什麼都沒送
//   1. 72 km/h 開向號誌，途中跨過資料格線：距離一路變小不中斷，過號誌後消失
//   2. 沒標號誌的路口不顯示
//   3. 只有地圖要位置（提示沒開）：EKF 有位置，不顯示狀態；提示一開就完整運作，關掉後地圖位置繼續
//   2026-12-29：手機不再控制 E2E，送指令、相機確認、彎道的流程測試拿掉
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
// ignore: depend_on_referenced_packages
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/offline_map.dart';
import 'package:opview/services/osm/osm_exp_service.dart';
import 'package:opview/services/osm/osm_roads.dart';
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
  final got = <String>[]; // comma 收到的請求（應該一直是空的）

  setUpAll(() async {
    GeolocatorPlatform.instance = geo;
    SharedPreferences.setMockInitialValues({});
    OfflineMap.roads.debugReset(const MapState());
    dir = Directory.systemTemp.createTempSync('opview_run');
    // 格線南 1000 m → 北 1000 m；格線北 100 m 有號誌、北 500 m 有沒標號誌的路口
    final ways = [TestWay('學院路', northLine(_edge - 1000 / kyM, _lon, 2000, flags: {22: roadKindSignal, 30: roadKindJunction})),
    ];
    final p = writePack('${dir.path}/bj.opj', {
      (79, 232): buildTile(ways, lat0: 39.48, lon0: 115.97),
      (80, 232): buildTile([TestWay('別條', northLine(40.01, _lon + .02, 500)), ...ways], lat0: 39.98, lon0: 115.97),
    });
    RoadTiles.instance.filesFactory = () async => [p];
    comma = await HttpServer.bind('127.0.0.1', 5088);
    comma.listen((r) async {
      got.add(r.uri.path);
      await r.response.close();
    });
  });
  tearDownAll(() async {
    await comma.close(force: true);
    dir.deleteSync(recursive: true);
  });

  /// 從格線北 [from] 公尺往北開到 [to]，每秒一筆定位；每 20 ms 回報（目前位置, 狀態）
  Future<List<(double, OsmExpState)>> drive(double from, double to, double kph, {void Function()? eachFix}) async {
    final v = kph / 3.6, out = <(double, OsmExpState)>[];
    final ui = UIState()..isConnected = true..vEgo = v;
    svc.ensure(true, ui: ui);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final sw = Stopwatch()..start();
    var next = 0;
    while (true) {
      final s = sw.elapsedMilliseconds / 1000, n = from + v * s;
      if (n >= to) break;
      if (s >= next) {
        next++;
        geo.ctl.add(Position(latitude: _edge + n / kyM, longitude: _lon, timestamp: DateTime.now(), accuracy: 5, altitude: 0,
            altitudeAccuracy: 0, heading: 0, headingAccuracy: 1, speed: v, speedAccuracy: 0));
        eachFix?.call();
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      out.add((n, svc.state.value));
    }
    svc.ensure(false);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(svc.state.value.running, isFalse);
    return out;
  }

  test('開向號誌、途中換資料格：距離不中斷，過號誌後消失；什麼都沒送給 comma', () async {
    final tiles = <String?>{};
    final l = await drive(-190, 160, 72, eachFix: () => tiles.add(RoadTiles.instance.tileLabel));
    expect(tiles, containsAll(<String>['bj.opj:79_232', 'bj.opj:80_232']));
    // 號誌在北 100 m；測試照真實時間跑（每秒 20 m），容許 25 m
    final near = [for (final (n, s) in l) if (n > -100 && n < 90) (n, s)];
    expect(near.length, greaterThan(100));
    for (final (n, s) in near) {
      expect([s.kind, s.road], ['signal', '學院路']);
      expect(s.sigM, isNotNull, reason: '北 ${n.round()} m 不中斷');
      expect(s.sigM!, closeTo(100 - n, 25));
      expect(s.curveM, isNull);
    }
    expect(l.last.$2.sigM, isNull, reason: '過號誌後，前面只剩沒標號誌的路口');
    expect(got, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('沒標號誌的路口不顯示', () async {
    final l = await drive(330, 420, 50);
    expect({for (final (_, s) in l) s.sigM}, {null});
    expect(l.last.$2.status, contains('沒有號誌'));
    expect(got, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('只有地圖要位置：EKF 照跑，不顯示狀態；提示一開就完整運作', () async {
    final user = Object(), v = 20.0, ui = UIState()..isConnected = true..vEgo = v;
    var shown = false;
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
      shown = shown || !identical(svc.state.value, before);
    }
    expect(off.length, greaterThan(100), reason: '約 3 秒後 EKF 可用');
    off.sort();
    expect(off[off.length ~/ 2], lessThan(20)); // 測試裡的定位沒有延遲，EKF 會往前補約 0.5 秒
    expect(shown, isFalse);
    // 沒連線：不給位置
    ui.isConnected = false;
    expect(svc.mapPose(), isNull);
    ui.isConnected = true;
    // 地圖開著時打開提示：和原本一樣；關掉後地圖位置繼續
    final l = await drive(-60, 60, 50);
    expect(l.last.$2.kind, 'signal');
    expect(got, isEmpty);
    svc.ensureMap(user, false);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(svc.mapPose(), isNull);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
