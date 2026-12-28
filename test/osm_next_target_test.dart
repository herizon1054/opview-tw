// 2026-12-24：預先找下一個號誌（OsmRoads.aheadList、pickNextE2eTarget）
// 地圖和 osm_roads_test.dart 相同（tools/osm_signals/gen_test_osm.py 合成地圖）
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/osm/osm_signal_mode.dart';

import 'osm_roads_test.dart' show testRoadsGz;

const _lat0 = 25.05, _lon0 = 121.50;
final _kx = 111320 * math.cos(_lat0 * math.pi / 180);
(double, double) ll(double x, double y) => (_lat0 + y / 110540, _lon0 + x / _kx);

void main() {
  final r = OsmRoads.parse(base64Decode(testRoadsGz))!;

  RoadMatch at(double x, double y, double hd, double v) {
    final (la, lo) = ll(x, y);
    return r.match(la, lo, hd, v)!;
  }

  List<List<Object?>> sum(List<RoadAhead> l) => [for (final a in l) [a.d.round(), a.centerD?.round(), a.kind]];

  test('aheadList 第一個和 ahead 相同，之後依距離排列', () {
    for (final (x, y, hd, v, j) in [
      (150.0, 2.0, 90.0, 12.0, false),
      (100.0, -2.0, 90.0, 12.0, true),
      (650.0, 0.0, 270.0, 12.0, false),
      (1300.0, -8.0, 90.0, 12.0, false),
      (1508.0, -300.0, 0.0, 12.0, true),
    ]) {
      final m = at(x, y, hd, v);
      final a = r.ahead(m, junctions: j);
      final l = r.aheadList(m, junctions: j, maxM: OsmRoads.maxAheadM);
      expect(l.isEmpty ? null : l.first.point, a?.point, reason: '($x, $y)');
      final ds = [for (final e in r.aheadList(m, junctions: j, maxM: OsmRoads.nextMaxM)) e.d];
      expect(ds, [...ds]..sort(), reason: '($x, $y)');
    }
  });

  test('aheadList maxN', () {
    final m = at(100, -2, 90, 12);
    expect(r.aheadList(m, junctions: true, maxN: 0), isEmpty);
    expect(r.aheadList(m, junctions: true, maxN: 1).length, lessThanOrEqualTo(1));
    final l = r.aheadList(m, junctions: true, maxM: OsmRoads.nextMaxM);
    expect(l.length, greaterThanOrEqualTo(1));
    expect(sum(l).first, [100, 100, 3]);
  });

  group('pickNextE2eTarget', () {
    RoadAhead a(double d, int kind, int point) => RoadAhead(d, d, kind, '路', point);
    // 同一個路口的兩個號誌點（10 與 11）共用中心 c1
    String idOf(RoadAhead x) => x.point == 10 || x.point == 11 ? 'c1' : 'p${x.point}';
    final first = a(80, roadKindSignal, 10);

    test('跳過同一個路口，取下一個路口最近的號誌', () {
      final c = [first, a(95, roadKindSignal, 11), a(300, roadKindSignal, 30), a(220, roadKindSignal, 20)];
      expect(pickNextE2eTarget(c, first, idOf, mode: OsmSignalMode.signal)?.point, 20);
    });
    test('signal 模式不算沒標號誌的路口；all 模式算（上下重疊時不算）', () {
      final c = [first, a(150, roadKindJunction, 15), a(260, roadKindSignal, 26)];
      expect(pickNextE2eTarget(c, first, idOf, mode: OsmSignalMode.signal)?.point, 26);
      expect(pickNextE2eTarget(c, first, idOf, mode: OsmSignalMode.all)?.point, 15);
      expect(pickNextE2eTarget(c, first, idOf, mode: OsmSignalMode.all, stacked: true)?.point, 26);
    });
    test('關閉、沒有目前目標、後面沒有 → null', () {
      final c = [first, a(260, roadKindSignal, 26)];
      expect(pickNextE2eTarget(c, first, idOf, mode: OsmSignalMode.off), isNull);
      expect(pickNextE2eTarget(c, null, idOf, mode: OsmSignalMode.signal), isNull);
      expect(pickNextE2eTarget([first], first, idOf, mode: OsmSignalMode.signal), isNull);
    });
    test('平交道也算下一個', () {
      final c = [first, a(180, roadKindRail, 18)];
      expect(pickNextE2eTarget(c, first, idOf, mode: OsmSignalMode.signal)?.point, 18);
    });
  });
}
