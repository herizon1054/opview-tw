// 地圖車輛位置：貼到道路（RoadSnap）、來源切換平順、隧道推算、停在原地；讀地圖檔（PMTiles）裡的道路
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/map_position.dart';
import 'package:opview/services/map_roads.dart';

const _m = 1 / 111320; // 緯度 1 公尺
final _e = _m / math.cos(24 * math.pi / 180); // 經度 1 公尺
/// 以 (24, 120) 為原點，向東 x、向北 y 公尺
(double, double) _p(double x, double y) => (24 + y * _m, 120 + x * _e);
RoadLine _road(List<(double, double)> p, {String kind = 'residential', int oneway = 0, int level = 0}) =>
    RoadLine.of([for (final (x, y) in p) _p(x, y)], kind: kind, oneway: oneway, level: level);

/// 每 0.5 秒更新一次的車子
class _Car {
  final List<RoadLine>? roads;
  final pos = MapPosition();
  double t = 0, step = 0;
  _Car(this.roads);
  double get x => (pos.lon - 120) / _e;
  double get y => (pos.lat - 24) / _m;
  void go(double x, double y, {double speed = 10, double? heading = 0, bool sky = true}) {
    final before = pos.ready ? (this.x, this.y) : null;
    t += .5;
    final (la, lo) = _p(x, y);
    pos.update(t, lat: la, lon: lo, speed: speed, heading: heading, roads: roads, sky: sky);
    if (before != null) step = math.max(step, math.sqrt(math.pow(this.x - before.$1, 2) + math.pow(this.y - before.$2, 2)));
  }
  /// 往北開，x = 離原點向東幾公尺
  void north(double from, double to, double x, {double speed = 10}) {
    for (var y = from; y <= to; y += speed / 2) { go(x, y, speed: speed); }
  }
}

void main() {
  test('beside the road: on the road after a short drive; sideways noise does not show', () {
    final c = _Car([_road([(0, 0), (0, 900)])]);
    c.north(0, 60, 5);
    expect(c.pos.snapped, isTrue);
    for (var i = 0; i < 60; i++) {
      c.go(i.isEven ? 8 : -5, 65 + i * 5);
      expect(c.x.abs(), lessThan(4)); // 剛貼上時還在慢慢靠過去
    }
    expect(c.x.abs(), lessThan(.5));
    expect(c.y, closeTo(360, 1));
    expect(c.step, lessThan(9)); // 每 0.5 秒開 5 公尺，貼上時不會跳
  });

  test('no road data: the position is shown as it is', () {
    final c = _Car(null)..north(0, 200, 5);
    expect([c.pos.snapped, c.x.round(), c.y.round()], [false, 5, 200]);
  });

  test('two parallel roads that cannot be told apart: not snapped', () {
    final c = _Car([_road([(0, 0), (0, 900)], kind: 'primary', oneway: 1), _road([(10, 0), (10, 900)], kind: 'secondary', oneway: 1)]);
    c.north(0, 600, 5);
    expect(c.pos.snapped, isFalse);
    expect(c.x, closeTo(5, .5));
  });

  test('on the main road beside a side road: stays on the main road, also with a bad stretch', () {
    final c = _Car([_road([(0, 0), (0, 1500)], kind: 'primary', oneway: 1), _road([(22, 0), (22, 1500)], kind: 'secondary', oneway: 1)]);
    c.north(0, 300, 2);
    c.go(18, 305); c.go(18, 310); // 定位漂過去 1 秒
    c.north(315, 600, 2);
    expect(c.pos.snapped, isTrue);
    expect(c.x.abs(), lessThan(.5));
  });

  test('taking a ramp follows the ramp; passing one stays on the motorway', () {
    final roads = [
      _road([(0, 0), (0, 1500)], kind: 'motorway', oneway: 1),
      _road([(0, 300), (8, 400), (30, 550), (80, 800)], kind: 'motorway_link', oneway: 1),
    ];
    final pass = _Car(roads)..north(0, 900, 2, speed: 25);
    expect(pass.pos.snapped, isTrue);
    expect(pass.x.abs(), lessThan(.5));
    final take = _Car(roads)..north(0, 300, 2, speed: 25);
    for (final (x, y) in [(3.0, 312.0), (4.0, 325.0), (5.0, 337.0), (6.0, 350.0), (7.0, 362.0), (8.0, 375.0), (9.0, 387.0), (10.0, 400.0)]) { take.go(x, y, speed: 25, heading: 5); }
    for (var y = 412.0; y <= 550; y += 12) { take.go(8 + (y - 400) * 22 / 150 + 1, y, speed: 25, heading: 8); }
    for (var y = 562.0; y <= 780; y += 12) { take.go(30 + (y - 550) * .2 + 1, y, speed: 25, heading: 11); }
    expect(take.pos.snapped, isTrue);
    expect(take.x, closeTo(30 + (take.y - 550) * .2, 1.5));
  });

  test('a road crossing above and the opposite carriageway are not taken', () {
    final c = _Car([
      _road([(0, 0), (0, 600)], kind: 'primary', oneway: 1),
      _road([(-12, 600), (-12, 0)], kind: 'primary', oneway: 1), // 對向
      _road([(-300, 300), (300, 300)], kind: 'trunk', level: 1), // 上方高架
    ]);
    for (var i = 0; i < 110; i++) { c.go(-5, i * 5, heading: i == 60 ? 50 : 0); }
    expect(c.pos.snapped, isTrue);
    expect(c.x.abs(), lessThan(.5));
  });

  test('car park: does not grab the street next to it, the road comes back after driving out', () {
    final c = _Car([_road([(0, 0), (0, 600)]), _road([(70, 60), (70, 600)])]);
    c.north(0, 200, 0);
    for (var x = 5.0; x <= 40; x += 2) { c.go(x, 200, speed: 4, heading: 90); }
    expect(c.pos.snapped, isFalse);
    expect(c.x, closeTo(39, 2));
    for (var i = 0; i < 8; i++) { c.go(40 + i * 2, 200.0 + i, speed: 2, heading: 60); } // 找車位：慢，不貼
    expect(c.pos.snapped, isFalse);
  });

  test('stopped at a light: the car stays put while the GPS wanders', () {
    final c = _Car([_road([(0, 0), (0, 600)])])..north(0, 200, 3);
    for (var i = 0; i < 6; i++) { c.go(3, 200, speed: 0); }
    final y = c.y;
    for (var i = 0; i < 60; i++) { c.go(3 + 6 * math.sin(i / 9), 200 + 8 * math.sin(i / 7), speed: 0, heading: null); }
    expect(c.y, closeTo(y, .5));
    expect(c.x.abs(), lessThan(.5));
  });

  test('the source moves sideways: the car slides over, no jump', () {
    final c = _Car(null)..north(0, 200, 0);
    c.step = 0;
    for (var i = 1; i <= 16; i++) { c.go(20, 200 + i * 5); }
    expect(c.step, lessThan(10)); // 5 公尺是車子自己開的
    expect(c.x, closeTo(20, .5));
    c.go(500, 280); // 差太遠：直接過去
    expect(c.x, closeTo(500, .1));
  });

  test('looks ahead along the road, around a corner', () {
    final c = _Car([_road([(0, 0), (0, 200), (300, 200)])])..north(0, 195, 0);
    final (la, lo, _) = c.pos.ahead(1);
    expect((lo - 120) / _e, closeTo(5, 1));
    expect((la - 24) / _m, closeTo(200, 1));
  });

  test('tunnel without GPS: follows the tunnel at the speed of the car, then stops after 300 m outside', () {
    final c = _Car([
      _road([(0, 0), (0, 300)], kind: 'trunk'),
      _road([(0, 300), (0, 800), (400, 1100)], kind: 'trunk', level: -1),
      _road([(400, 1100), (1500, 1100)], kind: 'trunk'),
    ]);
    c.north(0, 300, 3, speed: 20);
    c.go(3, 310, speed: 20);
    bool coast(double v) { c.t += .5; return c.pos.coast(c.t, speed: v, roads: c.roads); }
    // 隧道 1000 公尺，中途停 10 秒
    for (var i = 0; i < 20; i++) { expect(coast(20), isTrue); }
    final y = c.y;
    for (var i = 0; i < 20; i++) { expect(coast(0), isTrue); }
    expect(c.y, closeTo(y, 2));
    for (var i = 0; i < 75; i++) { expect(coast(20), isTrue); }
    // 從 310 開了 950：第二段斜的走了 460（每公尺向東 0.8、向北 0.6）
    expect(c.y, closeTo(800 + 460 * .6, 3));
    expect(c.x, closeTo(460 * .8, 3));
    var more = 0;
    while (coast(20)) { more++; expect(more, lessThan(60)); }
    expect(c.x, closeTo(700, 15));
  });

  test('city underpass below a surface road: GPS lost means the car went in; with GPS it did not', () {
    final roads = [
      _road([(0, 0), (0, 300)], kind: 'primary', oneway: 1),
      _road([(0, 300), (4, 330), (4, 900)], kind: 'primary', oneway: 1), // 平面
      _road([(0, 300), (-3, 330), (-3, 900)], kind: 'trunk', oneway: 1, level: -1), // 地下道
    ];
    final up = _Car(roads)..north(0, 800, 1);
    expect(up.pos.snapped, isTrue);
    expect(up.x, closeTo(4, .5));
    final down = _Car(roads)..north(0, 340, -2);
    for (var i = 0; i < 40; i++) { down.t += .5; expect(down.pos.coast(down.t, speed: 10, roads: roads), isTrue); }
    expect(down.x, closeTo(-3, .5));
    expect(down.y, closeTo(540, 2));
    // 沒有隧道的地方不推算
    final c = _Car([_road([(0, 0), (0, 600)])])..north(0, 200, 0);
    expect(c.pos.coast(c.t + .5, speed: 10, roads: c.roads), isFalse);
  });

  test('nothing known: stops where it was; no road is remembered', () {
    final c = _Car([_road([(0, 0), (0, 600)])])..north(0, 200, 3);
    c.pos.hold(.5);
    final y = c.y;
    expect(y, closeTo(205, 1));
    c.pos.hold(.5);
    expect([c.y, c.pos.speed, c.pos.snapped], [y, 0, false]);
    expect(c.pos.coast(c.t + 1, speed: 10, roads: c.roads), isFalse);
  });

  test('reads roads from the map file, any zoom of the view', () async {
    final dir = Directory.systemTemp.createTempSync('roads');
    addTearDown(() => dir.deleteSync(recursive: true));
    const x = 13653, y = 7061; // 24N 120E 附近
    final f = File('${dir.path}/a.pmtiles')..writeAsBytesSync(_pmtiles(x, y));
    final roads = readRoadTile(f.path, x, y);
    expect(roads, hasLength(2)); // 行人徒步區、建築物不算
    expect((roads[0].kind, roads[0].oneway, roads[0].level), ('primary', -1, 1));
    expect(roads[0].pts, [x * 4096 + 100, y * 4096 + 200, x * 4096 + 400, y * 4096 + 150]);
    expect((roads[1].kind, roads[1].oneway, roads[1].level), ('service', 0, 0));
    expect(readRoadTile(f.path, x + 1, y), isEmpty);
    expect(() => readRoadTile((File('${dir.path}/b')..writeAsBytesSync(List.filled(200, 1))).path, x, y), throwsFormatException);

    // 第一次要等背景讀取；讀好後直接給
    final t = MapRoadTiles();
    final lat = math.atan((math.exp(math.pi * (1 - 2 * (y + .5) / 16384)) - math.exp(-math.pi * (1 - 2 * (y + .5) / 16384))) / 2) * 180 / math.pi;
    const lon = (x + .5) / 16384 * 360 - 180;
    expect(t.near(f.path, lat, lon), isNull);
    List<RoadLine>? r;
    for (var i = 0; i < 100 && r == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      r = t.near(f.path, lat, lon);
    }
    expect(r, hasLength(2));
  });
}

// ───── 最小的 PMTiles：一張第 14 級圖磚 ─────
List<int> _v(int n) { final o = <int>[]; while (n > 127) { o.add(n & 127 | 128); n >>= 7; } return o..add(n); }
List<int> _msg(int field, List<int> b) => [..._v(field << 3 | 2), ..._v(b.length), ...b];
int _zig(int n) => n < 0 ? -2 * n - 1 : 2 * n;

List<int> _tile() {
  List<int> feature(List<int> tags, List<int> geo) => _msg(2, [
    ..._msg(2, [for (final t in tags) ..._v(t)]), ..._v(3 << 3), 2, ..._msg(4, [for (final g in geo) ..._v(g)])]);
  List<int> str(String s) => _msg(4, _msg(1, utf8.encode(s)));
  List<int> line(int x, int y, int dx, int dy) => [9, _zig(x), _zig(y), 10, _zig(dx), _zig(dy)];
  final road = [
    ..._msg(1, utf8.encode('road')),
    ...feature([0, 0, 1, 1, 2, 2], line(100, 200, 300, -50)),
    ...feature([0, 3], line(0, 0, 10, 10)), // 行人徒步區
    ...feature([0, 4], line(500, 500, 10, 10)),
    for (final k in ['kind', 'oneway', 'bridge']) ..._msg(3, utf8.encode(k)),
    ...str('primary'), ..._msg(4, [6 << 3, _zig(-1)]), ..._msg(4, [5 << 3, 1]), ...str('pedestrian'), ...str('service'),
    ..._v(5 << 3), ..._v(4096), ..._v(15 << 3), 2,
  ];
  return [..._msg(3, _msg(1, utf8.encode('building'))), ..._msg(3, road)];
}

Uint8List _pmtiles(int x, int y) {
  // Hilbert 編號（和正式程式分開寫，互相驗證）
  var id = ((1 << 28) - 1) ~/ 3, tx = x, ty = y;
  for (var s = 8192; s > 0; s ~/= 2) {
    final rx = (tx & s) > 0 ? 1 : 0, ry = (ty & s) > 0 ? 1 : 0;
    id += s * s * ((3 * rx) ^ ry);
    if (ry == 0) { if (rx == 1) { tx = 16383 - tx; ty = 16383 - ty; } (tx, ty) = (ty, tx); }
  }
  final tile = gzip.encode(_tile());
  final leaf = gzip.encode([..._v(1), ..._v(id), 1, ..._v(tile.length), 1]);
  final root = gzip.encode([..._v(1), ..._v(id - 5), 0, ..._v(leaf.length), 1]); // 經過一層下層目錄
  final h = ByteData(127);
  for (final (i, c) in 'PMTiles'.codeUnits.indexed) { h.setUint8(i, c); }
  h.setUint8(7, 3);
  void u(int at, int v) => h.setUint64(at, v, Endian.little);
  u(8, 127); u(16, root.length); u(40, 127 + root.length); u(48, leaf.length);
  u(56, 127 + root.length + leaf.length); u(64, tile.length);
  h.setUint8(97, 2); h.setUint8(98, 2);
  return Uint8List.fromList([...h.buffer.asUint8List(), ...root, ...leaf, ...tile]);
}
