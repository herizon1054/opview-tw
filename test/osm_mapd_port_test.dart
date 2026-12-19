// 2026-12-17：移植 Candy0707/osm_mapd（main 304bfe4）四項的測試
//   ② 路段交接遲滯（matcher.go pastEnd）、④ 道路接續接在另一條路的中間點（upcoming.go findNextConnectedWay、
//   matcher.go connectedToLast）、③ 彎道曲率 / 建議過彎車速（upcoming.go resampledCurvature、computeCurvatureAndTurnSpeed）
//   與急彎前切 E2E（CurveDecider，opview 自己的判斷）。① 定位跳動不投票選層在 osm_ground_test.dart
// 地圖在測試裡直接組（tw_roads.bin 格式，組法同 tunnel_dr_test.dart）
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/osm_curve.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/viewer_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _lat0 = 24.0, _lon0 = 121.5, _ky = 110540.0;
final _kxAt = 111320.0 * math.cos(_lat0 * math.pi / 180);
final _kxGrid = 111320.0 * math.cos(23.5 * math.pi / 180);

class _W {
  _W(this.name, this.flags, this.pts, {this.maxspeed = 0});
  final String name;
  final int flags;
  final int maxspeed;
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
    b[o + 9] = ways[wi].maxspeed;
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

/// 左彎圓弧：從 (n0, e0) 往北進入，半徑 [r]、轉 [deg] 度（每 5° 一點）
List<(double, double, int)> _arcLeft(double n0, double e0, double r, double deg) => [
      for (var a = 0.0; a <= deg + 1e-9; a += 5)
        (n0 + r * math.sin(a * math.pi / 180), e0 - r + r * math.cos(a * math.pi / 180), 0),
    ];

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
      // W6 山路：往北直線 500 m → 左彎半徑 100 m、轉 90° → 往西直線 300 m（速限 40）
      _W('山路', 0, [
        ..._line(0, 9000, 0, 500, step: 50),
        ..._arcLeft(500, 9000, 100, 90).skip(1),
        ..._line(600, 8900, 270, 300, step: 50).skip(1),
      ], maxspeed: 40),
      // W7 直路：往北 600 m，300 m 處有 3° 小折角（單一節點）
      _W('直路', 0, [
        ..._line(0, 12000, 0, 300, step: 50),
        ..._line(300, 12000, 3, 300, step: 50).skip(1),
      ]),
      // W8 短彎（像瑞竹路 44 巷附近）：往北 300 m → 兩個 3.5° 折點相隔 10 m（共轉 7°）→ 直線 300 m
      _W('短彎路', 0, [
        ..._line(0, 15000, 0, 300, step: 50),
        (300 + 10 * math.cos(3.5 * math.pi / 180), 15000 - 10 * math.sin(3.5 * math.pi / 180), 0),
        ..._line(300 + 10 * math.cos(3.5 * math.pi / 180), 15000 - 10 * math.sin(3.5 * math.pi / 180), 353, 300, step: 50).skip(1),
      ]),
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

  group('③ 彎道曲率（osm_mapd resampledCurvature / SignedMengerCurvature）', () {
    test('Menger 曲率：半徑 100 m 圓上三點 = 0.01；左彎正、右彎負；太近 = 0', () {
      final pts = [for (final a in [0.0, 6.0, 12.0]) _ll(100 * math.sin(a * math.pi / 180), -100 + 100 * math.cos(a * math.pi / 180))];
      expect(OsmCurve.signedMenger(pts[0].$1, pts[0].$2, pts[1].$1, pts[1].$2, pts[2].$1, pts[2].$2), closeTo(.01, .0002));
      expect(OsmCurve.signedMenger(pts[2].$1, pts[2].$2, pts[1].$1, pts[1].$2, pts[0].$1, pts[0].$2), closeTo(-.01, .0002));
      final (a, b) = _ll(0, 0);
      final (c, d) = _ll(.3, 0);
      final (e, f) = _ll(10, 1);
      expect(OsmCurve.signedMenger(a, b, c, d, e, f), 0);
    });
    test('夾在 ±0.2（半徑 5 m 以下）', () {
      final (a, b) = _ll(0, 0);
      final (c, d) = _ll(1, 0);
      final (e, f) = _ll(1, -1);
      expect(OsmCurve.signedMenger(a, b, c, d, e, f), .2);
    });
    test('山路（從 100 m 開始）：最急處 |k| ≈ 0.01、左彎、在 400～560 m；建議車速受速限 40 限制', () {
      final c = OsmCurve.analyze(r, RoadMatch(6, r.wayFirst(6) + 2, 0, 1, 0, 0, null, 1))!;
      expect(c.maxK, closeTo(.01, .001));
      expect(c.maxD, inInclusiveRange(400, 560));
      expect(c.curK.abs(), lessThan(1e-6)); // 起點還在直線上
      expect(c.tslMps! * 3.6, closeTo(40, .01));
      expect(c.k.length, 761); // 1 m 一點，算到 760 m（2026-12-19 前 550 m）
      expect(c.pathM, greaterThan(760));
    });
    test('從彎道前 100 m 開始：建議車速 √(2 / 0.01) ≈ 50.9 km/h（沒有速限時）', () {
      // 沒有速限的版本：直接拿曲率算
      final c = OsmCurve.analyze(r, RoadMatch(6, r.wayFirst(6) + 8, 0, 1, 0, 0, null, 1))!;
      expect(OsmCurve.turnSpeed(c.maxK.abs()) * 3.6, closeTo(50.9, 3)); // 圓弧用 5° 一點的折線畫，略彎一點
      expect(c.maxD, inInclusiveRange(100, 260));
    });
    test('直路 3° 小折角：曲率有尖峰，但整個彎轉不到 6°，不算急彎點', () {
      final c = OsmCurve.analyze(r, _start(r, 7))!;
      expect(c.maxK.abs(), greaterThan(.004));
      expect(CurveDecider.sharpPoints(c, 0), isEmpty);
    });
    test('短彎共轉 7°（第三版）：舊版連續 15 m 擋掉，新版算急彎；預估側向加速度超過門檻就切', () {
      final c = OsmCurve.analyze(r, _start(r, 8))!;
      final pts = CurveDecider.sharpPoints(c, 0);
      expect(pts, isNotEmpty);
      // 舊版條件：|k| >= 0.005 連續不到 15 m
      var run = 0, best = 0;
      for (final k in c.k) {
        run = k.abs() >= CurveDecider.sharpK ? run + 1 : 0;
        best = math.max(best, run);
      }
      expect(best, lessThan(15));
      final vt = pts.map((p) => p.vt).reduce(math.min);
      expect(vt * 3.6, inInclusiveRange(35, 72.1)); // 半徑 200 m 以內
      for (final p in pts) {
        expect(p.odo, inInclusiveRange(285, 325));
      }
      // 預估側向加速度（車速² × 最急曲率）超過門檻（2.0 m/s²）、在提前距離內 → 切
      final kMax = pts.map((p) => p.k.abs()).reduce(math.max);
      final d = CurveDecider();
      final v = math.sqrt(CurveDecider.latAccelMax * 1.05 / kMax);
      expect(CurveDecider.latAccel(v, kMax), closeTo(CurveDecider.latAccelMax * 1.05, 1e-9));
      for (var i = 0; i < 10; i++) {
        d.update(.1, 300 - CurveDecider.enterM(v, vt) + 5, v, pts);
      }
      expect(d.active, isTrue);
      // 門檻的 95% → 不切
      final d2 = CurveDecider();
      for (var i = 0; i < 10; i++) {
        d2.update(.1, 280, math.sqrt(CurveDecider.latAccelMax * .95 / kMax), pts);
      }
      expect([d2.active, d2.why], [false, 'under']);
    });
  });

  group('③ 弦長隨車速加長（第四版，刻意分歧：osm_mapd 固定 ±10 m）', () {
    test('70 km/h 以下 10 m、80 km/h 30 m、90 km/h 以上 50 m', () {
      expect(OsmCurve.chordFor(0), 10);
      expect(OsmCurve.chordFor(60 / 3.6), 10);
      expect(OsmCurve.chordFor(70 / 3.6), 10);
      expect(OsmCurve.chordFor(80 / 3.6), 30);
      expect(OsmCurve.chordFor(90 / 3.6), 50);
      expect(OsmCurve.chordFor(120 / 3.6), 50);
      expect(OsmCurve.chordFor(double.nan), 10);
    });
    test('真的圓弧（半徑 100 m）弦長 30 / 50 m 量到的半徑不變', () {
      for (final ch in [30.0, 50.0]) {
        final c = OsmCurve.analyze(r, RoadMatch(6, r.wayFirst(6) + 2, 0, 1, 0, 0, null, 1), chord: ch)!;
        expect(c.chordM, ch);
        expect(c.maxK, closeTo(.01, .0015));
        expect(CurveDecider.sharpPoints(c, 0), isNotEmpty);
      }
    });
    test('短彎共轉 7°：±10 m 是急彎，弦長 50 m 量成半徑 200 m 以上 → 不算急彎點', () {
      expect(CurveDecider.sharpPoints(OsmCurve.analyze(r, _start(r, 8))!, 0), isNotEmpty);
      final c = OsmCurve.analyze(r, _start(r, 8), chord: 50)!;
      expect(c.maxK.abs(), lessThan(CurveDecider.sharpK));
      expect(CurveDecider.sharpPoints(c, 0), isEmpty);
      expect(c.curK, c.k[50]); // 目前曲率 = 第「弦長」m 那點
    });
  });

  group('③ OSM 折點過濾（2026-12-18：國3 龍井交流道主線短 way 左偏又偏回，50 m 弦長量成半徑 150～190 m）', () {
    // 照航向表（每 1 m 一個航向，度）畫路徑，起點 (_lat0, _lon0)
    List<(double, double, double)> path(double Function(double d) hdg, double len) {
      var n = 0.0, e = 0.0;
      final out = <(double, double, double)>[(_lat0, _lon0, 0)];
      for (var d = 1.0; d <= len; d++) {
        final b = hdg(d - .5) * math.pi / 180;
        n += math.cos(b);
        e += math.sin(b);
        out.add((_lat0 + n / _ky, _lon0 + e / _kxAt, d));
      }
      return out;
    }
    CurveInfo info(List<(double, double, double)> p, double chord, {bool fast = true}) {
      final k = OsmCurve.resampled(p, chord: chord);
      return CurveInfo(curK: 0, maxK: 0, maxD: 0, tslMps: null, pathM: p.last.$3, k: k, chordM: chord, fastRoad: fast);
    }
    // 不過濾的版本（弦長 10 m 不套折點過濾，曲率照用 50 m 量的）
    CurveInfo noFilter(CurveInfo c) =>
        CurveInfo(curK: c.curK, maxK: c.maxK, maxD: c.maxD, tslMps: c.tslMps, pathM: c.pathM, k: c.k, chordM: OsmCurve.chordM);

    test('主線 37° → 60 m 長的一段 55° → 回到 37°：不過濾是急彎點，過濾後沒有', () {
      final c = info(path((d) => d >= 300 && d < 360 ? 55.0 : 37.0, 560), 50);
      expect(CurveDecider.sharpPoints(noFilter(c), 0), isNotEmpty);
      expect(CurveDecider.sharpPoints(c, 0), isEmpty);
    });
    test('左偏 19° 再右偏 13.5°（淨 5.5°，way 34637 → 34640 → 102663）：也濾掉', () {
      final c = info(path((d) => d < 300 ? 212.6 : d < 360 ? 231.6 : 218.1, 560), 50);
      expect(CurveDecider.sharpPoints(noFilter(c), 0), isNotEmpty);
      expect(CurveDecider.sharpPoints(c, 0), isEmpty);
    });
    test('真的彎（半徑 150 m 轉 20°、之後直路）照樣算', () {
      double h(double d) => d < 300 ? 0.0 : d < 352 ? (d - 300) / 150 * 180 / math.pi : 52 / 150 * 180 / math.pi;
      final c = info(path(h, 560), 50);
      expect(CurveDecider.sharpPoints(c, 0), isNotEmpty);
    });
    test('一般道路的真 S 彎（各轉 30°，半徑 120 m）照樣算：折點過濾只用在高速公路 / 快速道路主線', () {
      final a = 30 * math.pi / 180 * 120; // 弧長
      double h(double d) {
        if (d < 250) return 0;
        if (d < 250 + a) return (d - 250) / 120 * 180 / math.pi;
        if (d < 250 + 2 * a) return 30 - (d - 250 - a) / 120 * 180 / math.pi;
        return 0;
      }
      final c = info(path(h, 560), 50, fast: false);
      expect(CurveDecider.sharpPoints(c, 0), isNotEmpty);
    });
    test('弦長 10 m（70 km/h 以下）不套折點過濾', () {
      final c = info(path((d) => d >= 300 && d < 360 ? 55.0 : 37.0, 560), 10);
      expect(CurveDecider.sharpPoints(c, 0), isNotEmpty);
    });
  });

  group('③ 急彎前切 E2E（CurveDecider）', () {
    // 從 100 m 處算（整段彎道都在 550 m 內）；里程 = 離山路起點的距離
    final c = OsmCurve.analyze(r, RoadMatch(6, r.wayFirst(6) + 2, 0, 1, 0, 0, null, 1))!;
    final pts = CurveDecider.sharpPoints(c, 100);
    test('急彎點：在彎道裡、建議車速 48～72 km/h', () {
      expect(pts, isNotEmpty);
      expect(pts.first.odo, greaterThan(490));
      expect(pts.last.odo, inInclusiveRange(590, 670)); // 彎道到這裡結束
      for (final p in pts) {
        expect(p.vt * 3.6, inInclusiveRange(48, 72.1));
      }
    });
    test('進入距離（2026-12-19）：90 km/h、建議 51 km/h → 延遲 25 × 1.35 ＋ 預留 25 + (25² − 14.1²) / 1.6 ≈ 324 m；預留上限 400 m', () {
      expect(CurveDecider.delayS(), closeTo(.5 + .1 + .15 + .6, 1e-9));
      expect(CurveDecider.enterM(25, math.sqrt(200)), closeTo(25 * 1.35 + 25 + (625 - 200) / 1.6, .01));
      expect(CurveDecider.enterM(40, 10), closeTo(40 * 1.35 + 400, 1e-9));
    });
    test('90 km/h 開過去：遠時 far → 進入距離內 0.5 s 後切 E2E → 減速也維持 → 通過彎道 10 m 後交回', () {
      final d = CurveDecider();
      var odo = 0.0;
      void run(double v, double sec) {
        for (var i = 0; i < (sec / .1).round(); i++) {
          odo += v * .1;
          d.update(.1, odo, v, pts);
        }
      }
      run(25, 1);
      expect([d.active, d.why], [false, 'far']);
      while (!d.active && odo < 600) {
        run(25, .1);
      }
      expect(d.active, isTrue);
      expect(d.command, 'blended');
      expect(pts.first.odo - odo, greaterThan(150)); // 彎道前就切了
      run(10, 5); // 減速到 36 km/h（比建議車速慢）：維持
      expect(d.active, isTrue);
      expect(d.why, 'hold');
      while (odo < d.holdOdo! + CurveDecider.passM + 1) {
        run(10, .1);
      }
      run(10, .6);
      expect(d.active, isFalse);
      expect(d.holdOdo, isNull);
    });
    test('預估側向加速度不到門檻：不切（under）', () {
      final d = CurveDecider();
      for (var i = 0; i < 20; i++) {
        d.update(.1, 450 + i * 1.25, 12.5, pts); // 45 km/h（最急處建議約 49～51 km/h）
      }
      expect([d.active, d.why], [false, 'under']);
    });
    test('設定關、上下重疊分不出：不切', () {
      final off = CurveDecider(), stk = CurveDecider();
      for (var i = 0; i < 20; i++) {
        off.update(.1, 400, 25, pts, dist: 'off');
        stk.update(.1, 400, 25, pts, block: 'stacked');
      }
      expect([off.active, off.why], [false, 'off']);
      expect([stk.active, stk.why], [false, 'stacked']);
    });
    test('防彈跳：只符合 0.3 s 不切', () {
      final d = CurveDecider();
      for (var i = 0; i < 3; i++) {
        d.update(.1, 400, 25, pts);
      }
      expect(d.active, isFalse);
      d.update(.1, 400, 25, const []);
      expect(d.active, isFalse);
      expect(d.why, 'none');
    });
  });

  group('彎道提前 E2E 距離（第二版：關閉 / 短 / 中 / 長）', () {
    final pts = CurveDecider.sharpPoints(OsmCurve.analyze(r, RoadMatch(6, r.wayFirst(6) + 2, 0, 1, 0, 0, null, 1))!, 100);
    test('2026-12-19 提前距離 = 延遲距離 ＋ 比例 × 預留距離：短 0.6、中 1.0、長 1.5；預留上限 240 / 400 / 600 m', () {
      double e(double kph, double r, String dist, {double? rtt}) =>
          CurveDecider.enterM(kph / 3.6, math.sqrt(2.0 * r), dist: dist, rttS: rtt);
      // 90 km/h 進半徑 100 m（建議約 51 km/h）：延遲 25 × 1.35 = 33.75 m、預留 25 + 425 / 1.6 = 290.6 m
      const lead = 25 + (625 - 200) / 1.6, lag = 25 * 1.35;
      expect(CurveDecider.leadM(25, math.sqrt(200)), closeTo(lead, .01));
      expect(e(90, 100, 'short'), closeTo(lag + .6 * lead, .01));
      expect(e(90, 100, 'mid'), closeTo(lag + lead, .01));
      expect(e(90, 100, 'long'), closeTo(lag + 1.5 * lead, .01));
      expect(CurveDecider.enterM(25, math.sqrt(200)), e(90, 100, 'mid')); // 沒給選項 = 中
      expect(CurveDecider.enterM(25, math.sqrt(200), dist: 'xx'), e(90, 100, 'mid'));
      expect([for (final d in ['short', 'mid', 'long']) CurveDecider.enterM(45, 5, dist: d) - 45 * 1.35],
          [closeTo(240, 1e-9), closeTo(400, 1e-9), closeTo(600, 1e-9)]);
      // 延遲變大（送指令來回 0.6 s）：三段都加同樣的 25 × 0.45 m，扣掉延遲後仍是 0.6 : 1 : 1.5
      final lag2 = 25 * CurveDecider.delayS(rttS: .6);
      expect(lag2 - lag, closeTo(25 * .45, 1e-9));
      expect((e(90, 100, 'long', rtt: .6) - lag2) / (e(90, 100, 'mid', rtt: .6) - lag2), closeTo(1.5, 1e-9));
      expect((e(90, 100, 'short', rtt: .6) - lag2) / (e(90, 100, 'mid', rtt: .6) - lag2), closeTo(.6, 1e-9));
      // 來回時間上限 1 s、NaN 用預設
      expect(CurveDecider.delayS(rttS: 5), CurveDecider.delayS(rttS: 1));
      expect(CurveDecider.delayS(rttS: double.nan), CurveDecider.delayS());
      for (final (kph, r) in [(60.0, 50.0), (80.0, 200.0), (110.0, 150.0)]) {
        expect(e(kph, r, 'short'), lessThan(e(kph, r, 'mid')));
        expect(e(kph, r, 'mid'), lessThan(e(kph, r, 'long')));
      }
    });
    test('同一個彎，長比中早切、中比短早切', () {
      double firstOn(String dist) {
        final d = CurveDecider();
        var odo = 0.0;
        while (!d.active && odo < 700) {
          odo += 2.5;
          d.update(.1, odo, 25, pts, dist: dist);
        }
        return pts.first.odo - odo;
      }
      final s = firstOn('short'), m = firstOn('mid'), l = firstOn('long');
      expect(s, lessThan(m));
      expect(m, lessThan(l));
    });
    test('設定：預設關閉；第一版開過 → 中、關過 → 關閉；會保存並清掉舊 key', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      Future<ViewerSettings> load(Map<String, Object> init) async {
        SharedPreferences.setMockInitialValues(init);
        final a = ViewerSettings();
        await a.load();
        return a;
      }
      final def = await load({});
      expect(def.osmCurveDist, 'off');
      final on = await load({'viewer_osm_curve': true});
      expect(on.osmCurveDist, 'mid');
      final off = await load({'viewer_osm_curve': false});
      expect(off.osmCurveDist, 'off');
      final bad = await load({'viewer_osm_curve_dist': 'xx'});
      expect(bad.osmCurveDist, 'off');
      final cur = await load({'viewer_osm_curve': true});
      cur.setOsmCurveDist('long');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('viewer_osm_curve_dist'), 'long');
      expect(prefs.getBool('viewer_osm_curve'), isNull);
      final again = ViewerSettings();
      await again.load();
      expect(again.osmCurveDist, 'long');
      cur.setOsmCurveDist('xx'); // 不認得的值不存
      expect(cur.osmCurveDist, 'long');
      for (final x in [def, on, off, bad, cur, again]) {
        x.dispose();
      }
    });
  });
}
