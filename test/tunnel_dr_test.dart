// 隧道推算（v2.1.2）：OsmRoads.advance / tunnelAhead / positionOf 與 TunnelDeadReckoner。
// 地圖在測試裡直接組（tw_roads.bin 格式，見 osm_roads.dart parseRaw）：
//   W0 北宜路 0–400 m（往北）→ W1 北宜路（隧道）400–1200 m → W2 北宜路 1200–1800 m（1500 m 有號誌，1800 m 是盡頭）
//   W3 岔路：從 1200 m 往北偏東 40°（不同路名，接路時同名的 W2 優先；EKF 轉向顯示走岔路時改接）
//   W4 死巷（隧道）：另外一條 300 m、不接任何路；W5 一般路：另外一條 1000 m、不是隧道
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/osm/tunnel_dr.dart';

const _lat0 = 24.0, _lon0 = 121.5, _ky = 110540.0;
final _kxAt = 111320.0 * math.cos(_lat0 * math.pi / 180);
final _kxGrid = 111320.0 * math.cos(23.5 * math.pi / 180);

class _W {
  _W(this.name, this.flags, this.pts);
  final String name;
  final int flags;
  /// (北 m, 東 m, 點旗標)
  final List<(double, double, int)> pts;
}

List<(double, double, int)> _line(double n0, double e0, double bearingDeg, double len, {double step = 100, Map<int, int> flags = const {}}) {
  final b = bearingDeg * math.pi / 180;
  final n = (len / step).round();
  return [for (var k = 0; k <= n; k++) (n0 + k * step * math.cos(b), e0 + k * step * math.sin(b), flags[k] ?? 0)];
}

OsmRoads _build(List<_W> ways) {
  final names = <String>[for (final w in ways) w.name];
  final strBytes = [for (final s in names) utf8.encode(s)];
  final nsb = strBytes.fold<int>(0, (a, s) => a + s.length);
  final pts = <(int, int, int)>[];
  final firsts = <int>[];
  for (final w in ways) {
    firsts.add(pts.length);
    for (final (n, e, f) in w.pts) {
      pts.add((((_lat0 + n / _ky) * 1e7).round(), ((_lon0 + e / _kxAt) * 1e7).round(), f));
    }
  }
  // 格網：每條線段每 10 m 取樣，所在格子都登記
  final grid = <(int, int)>{};
  for (var wi = 0; wi < ways.length; wi++) {
    for (var i = firsts[wi]; i < firsts[wi] + ways[wi].pts.length - 1; i++) {
      final a = pts[i], b = pts[i + 1];
      for (var k = 0; k <= 20; k++) {
        final la = (a.$1 + (b.$1 - a.$1) * k / 20) / 1e7, lo = (a.$2 + (b.$2 - a.$2) * k / 20) / 1e7;
        final cx = ((lo - 119.0) * _kxGrid / 100).floor(), cy = ((la - 21.5) * _ky / 100).floor();
        grid.add((cy * 8192 + cx, i));
      }
    }
  }
  final g = grid.toList()..sort((x, y) => x.$1 != y.$1 ? x.$1.compareTo(y.$1) : x.$2.compareTo(y.$2));
  final size = 44 + ways.length * 20 + pts.length * 9 + (names.length + 1) * 4 + nsb + g.length * 8;
  final bd = ByteData(size);
  final b = bd.buffer.asUint8List();
  b.setAll(0, 'TWRD'.codeUnits);
  bd.setUint16(4, 1, Endian.little);
  for (final (o, v) in [(8, ways.length), (12, pts.length), (16, names.length), (20, nsb), (24, g.length), (28, 0), (32, 0),
      (36, 1765000000), (40, 1765000000)]) {
    bd.setUint32(o, v, Endian.little);
  }
  var o = 44;
  for (var wi = 0; wi < ways.length; wi++) {
    bd.setUint32(o, firsts[wi], Endian.little);
    bd.setUint16(o + 4, ways[wi].pts.length, Endian.little);
    b[o + 6] = 4; // tertiary
    b[o + 7] = ways[wi].flags;
    bd.setUint32(o + 12, wi, Endian.little);
    bd.setUint32(o + 16, 0xFFFFFFFF, Endian.little);
    o += 20;
  }
  for (final (la, lo, f) in pts) {
    bd.setInt32(o, la, Endian.little);
    bd.setInt32(o + 4, lo, Endian.little);
    b[o + 8] = f;
    o += 9;
  }
  var so = 0;
  for (var i = 0; i <= names.length; i++) {
    bd.setUint32(o, so, Endian.little);
    o += 4;
    if (i < names.length) so += strBytes[i].length;
  }
  for (final s in strBytes) {
    b.setAll(o, s);
    o += s.length;
  }
  for (final (c, s) in g) {
    bd.setUint32(o, c, Endian.little);
    bd.setUint32(o + 4, s, Endian.little);
    o += 8;
  }
  if (o != size) throw StateError("size $o != $size");
  return OsmRoads.parseRaw(b)!;
}

const _tunnel = 8;

OsmRoads _map() => _build([
      _W('北宜路', 0, _line(0, 0, 0, 400)),
      _W('北宜路', _tunnel, _line(400, 0, 0, 800)),
      _W('北宜路', 0, _line(1200, 0, 0, 600, flags: {3: roadKindSignal})),
      _W('岔路', 0, _line(1200, 0, 40, 400)),
      _W('死巷', _tunnel, _line(0, 5000, 0, 300)),
      _W('一般路', 0, _line(0, 10000, 0, 1000)),
    ]);

/// 某條路起點、往北
RoadMatch _at(OsmRoads r, int way) => RoadMatch(way, r.wayFirst(way), 0, 1, 0, 0, null, 1);

double _north(OsmRoads r, RoadMatch m) => (r.positionOf(m).$1 - _lat0) * _ky;

void main() {
  final r = _map();

  group('OsmRoads 隧道推算用', () {
    test('isTunnel / tunnelAhead', () {
      expect(r.isTunnel(1), isTrue);
      expect(r.isTunnel(0), isFalse);
      expect(r.tunnelAhead(_at(r, 0), 300), isNull);
      expect(r.tunnelAhead(_at(r, 0), 500), closeTo(400, 1));
      expect(r.tunnelAhead(_at(r, 1), 100), 0);
      expect(r.tunnelAhead(_at(r, 5), 2000), isNull);
    });

    test('advance 沿路往前、跨路、同名優先、盡頭 null', () {
      final a = r.advance(_at(r, 0), 250)!;
      expect(a.way, 0);
      expect(_north(r, a), closeTo(250, 1));
      final b = r.advance(_at(r, 0), 650)!;
      expect(b.way, 1);
      expect(_north(r, b), closeTo(650, 1));
      final c = r.advance(_at(r, 0), 1600)!;
      expect(c.way, 2, reason: '岔口接同名的北宜路，不接岔路');
      expect(_north(r, c), closeTo(1600, 1));
      expect(r.advance(_at(r, 0), 1900), isNull);
      expect(r.positionOf(c).$3, closeTo(0, 1));
    });

    test('advance 後 ahead 找得到前方號誌', () {
      final m = r.advance(_at(r, 0), 1450)!;
      expect(r.ahead(m)!.d, closeTo(50, 1));
    });

    test('分段 advance 和一次 advance 同一個位置', () {
      var m = _at(r, 0);
      for (var i = 0; i < 130; i++) {
        m = r.advance(m, 12.5)!;
      }
      final one = r.advance(_at(r, 0), 1625)!;
      expect(m.way, one.way);
      expect(_north(r, m), closeTo(_north(r, one), 0.5));
    });
  });

  group('TunnelDeadReckoner', () {
    test('OSM 前方有隧道 → 開始，吸附在路上照里程前進，出隧道 300 m 停', () {
      final t = TunnelDeadReckoner();
      expect(t.tryStart(r, _at(r, 0), 0, 250), isTrue);
      expect(t.source, 'osm');
      expect(t.current!.way, 0);
      expect(t.distance, closeTo(250, 0.1));
      double? sigD;
      String? why;
      for (var odo = 262.5; odo < 2000; odo += 12.5) {
        final m = t.step(r, odo);
        if (m == null) {
          why = t.exitWhy;
          expect(odo, closeTo(1512.5, 12.6));
          break;
        }
        expect(_north(r, m), closeTo(odo, 1));
        if ((odo - 1450).abs() < 1) sigD = r.ahead(m)!.d;
      }
      expect(why, 'left_tunnel');
      expect(sigD, closeTo(50, 1));
      expect(t.active, isFalse);
    });

    test('沒有隧道、沒有 TDX → 不開始；TDX 說是隧道 → 開始（src tdx）', () {
      final t = TunnelDeadReckoner();
      expect(t.tryStart(r, _at(r, 0), 0, 100), isFalse);
      expect(t.active, isFalse);
      expect(t.tryStart(r, _at(r, 0), 0, 100, tdxHint: '北宜隧道'), isTrue);
      expect(t.source, 'tdx');
      expect(t.tdxName, '北宜隧道');
    });

    test('只靠 TDX：推算 tdxOnlyM 就停', () {
      final t = TunnelDeadReckoner(tdxOnlyM: 500);
      expect(t.tryStart(r, _at(r, 5), 0, 100, tdxHint: '某某隧道'), isTrue);
      expect(t.step(r, 590), isNotNull);
      expect(t.step(r, 620), isNull);
      expect(t.exitWhy, 'left_tunnel');
    });

    test('走到盡頭 → road_end；開始時就超過盡頭 → 不開始', () {
      final t = TunnelDeadReckoner();
      expect(t.tryStart(r, _at(r, 4), 0, 350), isFalse);
      expect(t.tryStart(r, _at(r, 4), 0, 100), isTrue);
      expect(t.step(r, 250), isNotNull);
      expect(t.step(r, 350), isNull);
      expect(t.exitWhy, 'road_end');
    });

    test('推算上限 → max；收到定位 → gps', () {
      final t = TunnelDeadReckoner(maxM: 500);
      expect(t.tryStart(r, _at(r, 0), 0, 300), isTrue);
      expect(t.step(r, 600), isNull);
      expect(t.exitWhy, 'max');
      expect(t.tryStart(r, _at(r, 0), 0, 300), isTrue);
      t.stop('gps');
      expect(t.exitWhy, 'gps');
      expect(t.active, isFalse);
    });

    test('車速比例：里程 × scale', () {
      final t = TunnelDeadReckoner();
      expect(t.tryStart(r, _at(r, 0), 100, 600, scale: 1.02), isTrue);
      expect(t.distance, closeTo(510, 0.1));
      final m = t.step(r, 700)!;
      expect(_north(r, m), closeTo(612, 1));
      // 不合理的比例當 1
      final u = TunnelDeadReckoner();
      expect(u.tryStart(r, _at(r, 0), 0, 500, scale: 3), isTrue);
      expect(u.distance, closeTo(500, 0.1));
    });
  });

  group('岔路看轉向', () {
    // 真實路線：北宜路到 1200 m 岔口後走岔路（北偏東 40°）。EKF 航向偏 +3°、位置偏東 10 m（測位置差 / 航向差補償）
    DrEkf truth(double d) {
      final (n, e, h) = d <= 1200
          ? (d, 0.0, 0.0)
          : (1200 + (d - 1200) * math.cos(40 * math.pi / 180), (d - 1200) * math.sin(40 * math.pi / 180), 40.0);
      return (lat: _lat0 + n / _ky, lon: _lon0 + (e + 10) / _kxAt, hd: h + 3);
    }

    test('EKF 轉向顯示走岔路 → 改接岔路', () {
      final t = TunnelDeadReckoner();
      expect(t.tryStart(r, _at(r, 0), 0, 300), isTrue);
      RoadMatch? m;
      for (var d = 312.5; d <= 1350; d += 12.5) {
        m = t.step(r, d, ekf: truth(d), speed: 15);
        expect(m, isNotNull, reason: 'd=$d');
        if (d < 1200) expect(t.headingDiff, lessThan(1));
      }
      expect(t.reanchors, 1);
      expect(m!.way, 3);
      // 推算位置在岔路上、接近真實位置（不含 EKF 的 10 m 偏移）
      final (la, lo, _) = r.positionOf(m);
      final tr = truth(1350);
      final dn = (la - tr.lat) * _ky, de = (lo - tr.lon) * _kxAt + 10;
      expect(math.sqrt(dn * dn + de * de), lessThan(15));
    });

    test('EKF 轉向和道路一致 → 不改接', () {
      final t = TunnelDeadReckoner();
      expect(t.tryStart(r, _at(r, 0), 0, 300), isTrue);
      for (var d = 312.5; d <= 1450; d += 12.5) {
        expect(t.step(r, d, ekf: (lat: _lat0 + d / _ky, lon: _lon0, hd: 359.0), speed: 15), isNotNull);
      }
      expect(t.reanchors, 0);
      expect(t.current!.way, 2);
    });

    test('轉向和道路不合、附近沒有路 → 停止（heading）', () {
      final t = TunnelDeadReckoner();
      expect(t.tryStart(r, _at(r, 5), 0, 100, tdxHint: '某某隧道'), isTrue);
      RoadMatch? m;
      var d = 112.5;
      for (; d < 600; d += 12.5) {
        // 200 m 後往東轉 90°（離開道路）
        final e = d <= 200 ? 0.0 : d - 200;
        final n = d <= 200 ? d : 200.0;
        m = t.step(r, d, ekf: (lat: _lat0 + n / _ky, lon: _lon0 + (10000 + e) / _kxAt, hd: d <= 200 ? 0.0 : 90.0), speed: 15);
        if (m == null) break;
      }
      expect(m, isNull);
      expect(t.exitWhy, 'heading');
      expect(d, lessThan(270));
    });

    test('沒有 EKF 航向 → 照道路走、不檢查', () {
      final t = TunnelDeadReckoner();
      expect(t.tryStart(r, _at(r, 0), 0, 300), isTrue);
      expect(t.step(r, 1300)!.way, 2);
      expect(t.headingDiff, isNull);
    });
  });

  group('DrExitGate', () {
    final la = _lat0, lo = _lon0;
    double n(double m) => la + m / _ky;

    test('離推算位置 30 m 內 → 直接採用', () {
      final g = DrExitGate();
      expect(g.check(n(20), lo, 100, 1, la, lo, 100), isTrue);
      expect(g.why, 'agree');
    });

    test('里程差算進容許範圍', () {
      final g = DrExitGate();
      // 推算位置是 10 m 前（里程差 10 m）的，定位在 38 m 外 → 30 + 10 內
      expect(g.check(n(38), lo, 110, 1, la, lo, 100), isTrue);
    });

    test('跳點先不採用，下一筆和它一致才採用', () {
      final g = DrExitGate();
      expect(g.check(n(80), lo, 100, 1, la, lo, 100), isFalse);
      expect(g.why, 'wait');
      // 1 秒後、里程 +15 m、定位也往前 15 m → 一致
      expect(g.check(n(95), lo, 115, 2, la, lo, 100), isTrue);
      expect(g.why, 'pair');
    });

    test('兩筆互相不一致 → 繼續等', () {
      final g = DrExitGate();
      expect(g.check(n(80), lo, 100, 1, la, lo, 100), isFalse);
      expect(g.check(n(160), lo, 115, 2, la, lo, 100), isFalse);
      // 第三筆和第二筆一致
      expect(g.check(n(175), lo, 130, 3, la, lo, 100), isTrue);
    });

    test('兩筆間隔超過 5 秒不算一致', () {
      final g = DrExitGate();
      expect(g.check(n(80), lo, 100, 1, la, lo, 100), isFalse);
      expect(g.check(n(80), lo, 100, 8, la, lo, 100), isFalse);
    });
  });
}
