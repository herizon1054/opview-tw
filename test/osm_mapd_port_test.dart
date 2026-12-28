// 道路接續接在另一條路的中間點、路段交接遲滯（移植自 opview-tw newmain，出處 Candy0707/osm_mapd main 304bfe4）
// 地圖在測試裡直接組（TWRD 第 1 版，組法同 tunnel_dr_test.dart）
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/osm_roads.dart';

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

const _oneway = 1;

OsmRoads _map() => _build([
      // W0 中正路：往北 0–1000 m，650 m 有號誌（點 6.5 → 用 50 m 一點）
      _W('中正路', 0, _line(0, 0, 0, 1000, step: 50, flags: {13: roadKindSignal})),
      // W1 匝道：從東南方斜斜接到中正路 500 m 那一點（中正路的中間點，不是端點）
      _W('匝道', 0, [(400, 40, 0), (450, 20, 0), (500, 0, 0)]),
      // W2 單行道（只能往南：點的順序由北往南）＋ W3 匝道接到它的中間點（往北開過去）
      _W('單行道', _oneway, _line(1000, 3000, 180, 1000, step: 50, flags: {7: roadKindSignal})),
      _W('匝道二', 0, [(400, 3040, 0), (450, 3020, 0), (500, 3000, 0)]),
      // W4 / W5 民權路：同一條直線拆兩段（400 m 處相接）
      _W('民權路', 0, _line(0, 6000, 0, 400)),
      _W('民權路', 0, _line(400, 6000, 0, 400)),
    ]);

RoadMatch _start(OsmRoads r, int way) => RoadMatch(way, r.wayFirst(way), 0, 1, 0, 0, null, 1);

double _north(OsmRoads r, RoadMatch m) => (r.positionOf(m).$1 - _lat0) * _ky;
double _east(OsmRoads r, RoadMatch m) => (r.positionOf(m).$2 - _lon0) * _kxAt;
(double, double) _ll(double n, double e) => (_lat0 + n / _ky, _lon0 + e / _kxAt);

void main() {
  final r = _map();

  group('④ 道路接續：接在另一條路的中間點（osm_mapd findNextConnectedWay）', () {
    test('touches：匝道終點是中正路的中間點；connected（端點相接）照舊是 false', () {
      expect(r.touches(1, 0), isTrue);
      expect(r.touches(0, 1), isTrue);
      expect(r.connected(1, 0), isFalse);
      expect(r.touches(4, 5), isTrue);
      expect(r.touches(1, 4), isFalse);
    });
    test('匝道往前找號誌：接上中正路中間、往北找到 650 m 的號誌', () {
      final a = r.ahead(_start(r, 1));
      expect(a, isNotNull);
      expect(a!.road, '中正路');
      expect(a.kind, roadKindSignal);
      expect(a.d, closeTo(math.sqrt(100 * 100 + 40 * 40) + 150, 1));
    });
    test('沿路推算（advance / walkAhead）：從匝道走 300 m 會在中正路上、往北', () {
      final m = r.advance(_start(r, 1), 300)!;
      expect(m.way, 0);
      expect(m.dir, 1);
      expect(_north(r, m), closeTo(500 + 300 - math.sqrt(100 * 100 + 40 * 40), 1));
      expect(_east(r, m), closeTo(0, .5));
    });
    test('單行道：接點在中間、但往北是逆向、往南要迴轉 → 接不上', () {
      expect(r.ahead(_start(r, 3)), isNull);
      expect(r.advance(_start(r, 3), 300), isNull);
    });
  });

  group('② 路段交接遲滯（osm_mapd matcher.go pastEnd）', () {
    test('上一次在民權路前段：到了路尾端點（400 m）不再加連續分 → 換到後段', () {
      final prev = RoadMatch(4, r.wayFirst(4) + 3, .9, 1, 0, 0, null, 1);
      final (la, lo) = _ll(400, 6000);
      final m = r.match(la, lo, 0, 12, prev: prev, prevTrusted: true)!;
      expect(m.way, 5);
    });
    test('還沒到路尾（380 m）：照樣黏在前段', () {
      final prev = RoadMatch(4, r.wayFirst(4) + 3, .5, 1, 0, 0, null, 1);
      final (la, lo) = _ll(380, 6000);
      final m = r.match(la, lo, 0, 12, prev: prev, prevTrusted: true)!;
      expect(m.way, 4);
    });
    test('往回走（往南）到前段的起點：同樣不加分', () {
      final prev = RoadMatch(5, r.wayFirst(5), .1, -1, 0, 0, null, 1);
      final (la, lo) = _ll(400, 6000);
      final m = r.match(la, lo, 180, 12, prev: prev, prevTrusted: true)!;
      expect(m.way, 4); // 後段起點 = 往南的路尾 → 換到前段
    });
  });
}
