// OSM 道路比對 / 沿路找號誌 / 動態實驗模式判斷（2026-12-08）
// 地圖：tools/osm_signals/gen_test_osm.py 產生的合成地圖，build_tw_roads.py 轉成 tw_roads.bin.gz（下面 base64）
// 預期值和 tools/osm_signals/test_roads.py（Python 參考實作 roads_ref.py）相同
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/osm_roads.dart';

const _gz = 'H4sIAAAAAAAC/22XfUyVVRzHn4fL5VUopMQmg0nmC5qStVIrG2R0AUlRwjLzNSpErHwhK7IwNSS0XKatFrbcIrWGthQW6+0fN1irrbW1bG21gOSmbs5RhvRyvr/7uWBNtrPP5/7OOb9zzo/nee5zyxctmON7npfs2m7XElwrd+1b12JdS3PN/2NUtZpTL9ELeNG/f9xfomPK/2KjHIPEfGJjHAOW0fNiiGVZLM5iAWJjHa8mFkvsZtufH/QLlTcSy7dxMUpvoxWruExMm04nFk9s82Viby88m/p5TXXIk2TVI3V7kJMtyIyO6lBAsvcrIud/Rsr6kdaENSH/P5KSuSbSVT0N6SxAJlQg26qQX+qQ/FeQ5gPkGTxOZHEX0v4jMuqck7f6ztiiXnFeZPXh/fxeS+TAJ4gGK/PwEuqyyPkRkZMOH7n0DSK1SyiUxAolsUJJrFCSocFWKIkVSmKFktg2JFYfidVHYvWRqD6+xOojsfpIrD4S27PE6iOx+kisPhKrz2f3snmJ7VliW5XYDiW2MYntR2L/JomtLrFFJbaWxJb4cv7Z1G8yaiKSNxnZNRs5XYYUVSItm5BgE7JqP5LTUhMKSt5rrQkFJF98SNfJY0SWf0ok+wTy7PfID6eRmd7aiOxLR/rHIwtmIUdKnWyouESsS2KDJTZdYgkltoTEFpXYNiTaWFBiW5XY5iV2HIkOaBE7ssSKILGySKxQEiudxIopsfJKrOCFJ87YWt657xBd4Sahi4gubJPmLER3ikl/PjJUXrvxj7GERUoqiehuMnmnAdENYnLhMKK7yWTe18jAT5eIimBdJhpsoukmSmiiJUy0qIm2YTJUTG3VIkNXi45jER3QREc2URFMVBYTFcpEpTNRMU0iD33PG+maHuJ6aOe5VuBaCV8W3e0f9Bw9eqqttffI7l/37HfSs3Nf98fvS9rahnp76j861dHYV/9qT/sWN7Lv8Ou9zcfdR9fV3VHfu/VNZXjt3Z6mvU7ik8K+Ht7iGrgLvuw4OCns64vGyw372ld8LuMca+Ba2AR3QuUZKAr7OstgEXmKyVPMPMfH4OOwEb4ElXegijxVkTxihvKtJt9q5js+AdfBBrgDKv+FHWH7YhJ9OBbmQH0h/km/GAMDMAdeC8fB6LxbtG/Gi7EwCLNgNhwHr4PjYTTPDMeLzBfjYDwcDyfAiTA6b6bqxngxESbBDDgaToSTYC6M5pnl+BfzxWQ4AubCyXAKjM671fFvxospMBVOgdfDqTA67za9VDBevAJeCafCaTAPRufdrgugMTJeTIMj4RiYCfPgDXA6jOaZrRcx5ovp8Co4Hd4Ib4LReXfopY3xMfTHEA845sMC+Cis0ksccfFOOAc+DB+BmhekX7wLFsKHYCXU/Dj6xbthCK6Eq6Dmx9MvFsFiWALnwlJ4D1wCH4RL4TK4HK6AK+E6uB5ugBthLdwKt8Ht8EWo50UC+xHnwflwMXwAar+J9ItlcAG8D94PNT+JfnEhLIcVcBHU/GT6k+kfOBh5bgwe5H51vEbX4aHI9Rp/iPM6Pgk3wS3wBah6DHSSr5M8XeTpYp7jU/Bp+Dysh8o72Mf8MPPDjHd8BtbBzfA5aPmSfov0O6o/+mbsu58pQy/ZfuzwyzSul55YdyfH8gMpgR9FiTCNH0Sj+ZzJ52zGF/HjqBjOhUvhMrgCrocb4XbYAP8FXTyk9vENAAA=';
const _lat0 = 25.05, _lon0 = 121.50;
final _kx = 111320 * math.cos(_lat0 * math.pi / 180);
(double, double) ll(double x, double y) => (_lat0 + y / 110540, _lon0 + x / _kx);

void main() {
  final r = OsmRoads.parse(base64Decode(_gz))!;

  (String?, RoadAhead?) run(double x, double y, double hd, double v, {bool junctions = false, RoadMatch? prev, String? tdxRoad}) {
    final (la, lo) = ll(x, y);
    final m = r.match(la, lo, hd, v, prev: prev, tdxRoad: tdxRoad);
    if (m == null) return (null, null);
    return (r.wayName(m.way), r.ahead(m, junctions: junctions));
  }

  List<Object?> sum(RoadAhead? a) => a == null ? [null] : [a.d.round(), a.centerD?.round(), a.kind];

  test('檔頭', () {
    expect(r.nWays, 11);
    expect(r.nCenters, 4);
  });
  test('沿路找號誌', () {
    var (n, a) = run(150, 2, 90, 12);
    expect([n, ...sum(a)], ['中山路', 250, 250, 1]);
    (n, a) = run(100, -2, 90, 12, junctions: true);
    expect([n, ...sum(a)], ['中山路', 100, 100, 3]);
    (n, a) = run(550, 1, 90, 12);
    expect([n, ...sum(a)], ['中山路', 250, 250, 1]);
    (n, a) = run(650, 0, 270, 12);
    expect([n, ...sum(a)], ['中山路', 250, 250, 1]);
    (n, a) = run(350, 24, 90, 8);
    expect([n, ...sum(a)], ['中山路側車道', 250, null, 1]);
    (n, a) = run(300, 6, 90, 22.5);
    expect([n, a], ['市民高架道路', null]);
    (n, a) = run(300, 6, 270, 12);
    expect(n, '中山路');
    (n, a) = run(400, -250, 0, 10);
    expect([n, ...sum(a)], ['民生路', 250, 250, 1]);
  });
  test('分隔道路：號誌與路口中心', () {
    var (n, a) = run(1300, -8, 90, 12);
    expect([n, ...sum(a)], ['仁愛路', 170, 200, 1]);
    (n, a) = run(1700, 8, 270, 12);
    expect([n, ...sum(a)], ['仁愛路', 170, 200, 1]);
    (n, a) = run(1508, -300, 0, 12, junctions: true);
    expect([n, ...sum(a)], ['敦化路', 292, 300, 3]);
    (n, a) = run(1508, -300, 0, 12);
    expect([n, a], ['敦化路', null]);
  });
  test('連續性與 TDX 提示', () {
    final (la1, lo1) = ll(300, 15);
    final m1 = r.match(la1, lo1, 270, 12)!;
    expect(r.wayName(m1.way), '中山路側車道');
    final (la2, lo2) = ll(300, 14);
    final main = r.match(la2, lo2, 270, 12, tdxRoad: '中山路')!;
    expect(r.wayName(main.way), '中山路');
    final m2 = r.match(la2, lo2, 270, 12, prev: main)!;
    expect(r.wayName(m2.way), '中山路');
  });
  test('上下重疊（高架在中山路北邊 6 m）', () {
    RoadMatch m(double x, double y, double hd, double v, {int? prevWay, bool trusted = false}) {
      final (la, lo) = ll(x, y);
      return r.match(la, lo, hd, v,
          prev: prevWay == null ? null : RoadMatch(prevWay, 0, 0, 1, 0, 0, null, 1), prevTrusted: trusted)!;
    }
    expect(m(300, 3, 90, 12).ambiguous, isTrue);
    final a = m(300, 5, 90, 12, prevWay: 0, trusted: true);
    expect([r.wayName(a.way), a.ambiguous], ['中山路', false]);
    final b = m(300, 1, 90, 25, prevWay: 6, trusted: true);
    expect([r.wayName(b.way), b.ambiguous], ['市民高架道路', false]);
    expect(m(300, 3, 90, 12, prevWay: 0).ambiguous, isTrue);
    expect(m(1300, -8, 90, 12).ambiguous, isFalse);
    final amb = m(300, 3, 90, 12);
    expect(([amb, ...amb.alts].map((x) => r.wayName(x.way)).toList()..sort()), ['中山路', '市民高架道路']);
    final ds = [for (final x in [amb, ...amb.alts]) r.ahead(x)?.d].whereType<double>().toList()..sort();
    expect(ds.first.round(), 100);
  });
  test('相鄰平行道路', () {
    final (la, lo) = ll(300, 10);
    final m = r.match(la, lo, 90, 12, prev: const RoadMatch(0, 0, 0, 1, 0, 0, null, 1), prevTrusted: true)!;
    expect(r.wayName(m.way), '中山路');
    expect(m.adjacent.map((x) => r.wayName(x.way)).toList(), ['中山路側車道']);
    final (la2, lo2) = ll(1300, -8);
    expect(r.match(la2, lo2, 90, 12)!.adjacent, isEmpty);
  });
  test('ExpDecider 第三版：進入距離插值、維持到通過 50 m', () {
    expect([for (final k in [40, 50, 60, 70, 74, 78, 30, 90]) ExpDecider.enterM(k / 3.6).round()],
        [50, 80, 115, 150, 160, 170, 50, 175]);
    (int, int)? approach(double kph) {
      final d = ExpDecider();
      final v = kph / 3.6;
      var pos = 300.0;
      double? first, last;
      while (pos > -80) {
        pos -= v * .05;
        d.update(.05, pos, v);
        if (d.command != null) {
          first ??= pos;
          last = pos;
        }
      }
      return first == null ? null : (first.round(), last!.round());
    }
    expect(approach(50), (73, -56));
    expect(approach(70)!.$1, 140);
    expect(approach(40)!.$1, 44);
    expect(approach(78)!.$1, 159);
    expect(approach(85), isNull);
    final d = ExpDecider();
    for (var k = 0; k < 20; k++) {
      d.update(.05, 60, 50 / 3.6);
    }
    for (var k = 0; k < 20; k++) {
      d.update(.05, 60, 30 / 3.6); // 已進入後減速：維持
    }
    expect(d.command, 'blended');
    for (var k = 0; k < 20; k++) {
      d.update(.05, null, 30 / 3.6); // 目標消失：解除
    }
    expect(d.command, isNull);
  });
  test('上下重疊：相機', () {
    String? run({double? d, required double kph, bool stacked = false, bool camera = false}) {
      final x = ExpDecider();
      for (var k = 0; k < 20; k++) {
        x.update(.05, d, kph / 3.6, stacked: stacked, camera: camera);
      }
      return x.command;
    }
    expect(run(kph: 50, stacked: true, camera: true), 'blended');
    expect(run(kph: 50, camera: true), isNull);
    expect(run(d: 60, kph: 50, stacked: true), 'blended'); // 重疊 < 70 km/h：OSM 距離也算
    expect(run(d: 140, kph: 75, stacked: true), isNull); // 重疊 >= 70 km/h：只看相機
    expect(run(kph: 75, stacked: true, camera: true), 'blended');
  });
}
