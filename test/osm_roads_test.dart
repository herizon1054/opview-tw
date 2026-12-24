// OSM 道路比對 / 沿路找號誌 / 動態實驗模式判斷（2026-12-08）
// 地圖：tools/osm_signals/gen_test_osm.py 產生的合成地圖，build_tw_roads.py 轉成 tw_roads.bin.gz（下面 base64）
// 預期值和 tools/osm_signals/test_roads.py（Python 參考實作 roads_ref.py）相同
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/osm_roads.dart';

/// 其他測試共用（osm_cameras_test.dart、osm_ground_test.dart）
const testRoadsGz = _gz;
const _gz = 'H4sIAAAAAAAC/22Xe2xURRSH7+12aUuhsqC0BlICYoGCUNEgoGKKiNsW5GlRRJ5WLaWgvESt1SLPCihSCsEIRowIaAoKtNL4+oekjdHoP0aMicYW6fJICMEg1Mf8zv12i4YmN9+3Z2bOzJzeu7N3+oyp43zP87q4a5e70tw1110t7kp2V8RdR77LKtPlWXvIi//94/7Uv+v/Yj0dw8R8Yr0cQ5bR85KIZVusk8VCxPo63kQsmdgIx3TPD/vjlTeI5Vu/JKW33ooVXyemRfcglkKs8jqxrba3YH2pxN6Zdj7jy/KyqCfJrkIqapCT+5CRjWXRkKT2GyIXf0WmXELqUhdF/f9I196LgqayYUjTWGRAMbK2FPmtAsl/A9m9lzztx4jMbEYafkZ6XnDydts5m9QrzAtm71jPHyuJ7P0MUWdl7phCTRa52CXYaceWJ+4isnIWhZJYoSRWKIkVSpLobIWSWKEkViiJLUNi9ZFYfSRWH4nq40usPhKrj8TqI7E1S6w+EquPxOojsfp88TCLl9iaJbZUia1QYguT2Hok9m+S2OwSm1Ric0lsiq8nn8/4PrM8kLzByJYxyNkpSEEJsm8VEt6ELNiD9NtXHg1LPqgrj4YkX31M08mjROZ+TqTPCeSlH5GfziKjvMWB7OiBXMpBpo5GDk10srz4GrEmiXWW2HCJJZTYFBKbVGLLkGhhYYktVWKLl9h2JNqgRWzLEiuCxMoisUJJrHQSK6bEyiuxgo8/cc7m8i78gOgON4leRXRjm+zORvSkmFzKRxLltQf/KFNYpKiEiJ4mk3c3IHpATC4fRPQ0mUz6FrnyyzWiIliTiTqbaLiJEppoChNNaqJlmCSKqaVaJHG3aDsW0QZNtGUTFcFEZTFRoUxUOhMVMyGZI5YEfUw03ESZTTS7pJtWaBEt3kT7MtGWTTxOnu7u0kmhkyHPXWPdVeSu6fFTqeGj1sOHT9fXnTq09feaPU5aN+9oOf6hpL4+0dpadeR0Y3Vb1bbWhtWuZ9vBnad2H3MfXVNLY9WpNW8pw/b3WzfVqvOnn7Qcfy9oTekc83ViiIvgFvi6TkNHnRTtg2K+TjkvN+ZrvSm59Hcsh4vhJrgZKl8kN8gjvul4pSDma8/tBeQtJG8heRyXwGdgNXwNap5IYZBP3Ka8peQtDfKKmcq/kPwLyef4LFwKN8CNUPNFFgZ5xRrHyxtjdoqKPuwL+0Gd3n/SLibBEOwHb4H9YXzcXdoH/cVkGIbZsA/sD2+FOTCeZ6TjVcaLnWAKzIED4EAYHzdKdaS/mAY7w0yYBQfCQTAXxvOMdvyL8WI67AJz4WA4BMbH3e34N/3FrjADDoG3waEwPu4e/dqhv3gD7AaHwmEwD8bH3asboDroL0Zgd9gL9oZ58HY4HMbzjNGvRsaLPeCNcDi8A94J4+Pu0y9M+ifRnkQ85JgPx8KnYal+cRIX74fj4JPwKahxYdrFB+B4+AQsgRrfiXbxQRiF8+ECqPEptIsFsBAWwQlwInwIzoKPw9lwDpwL58H5cClcBpfDFXAlXAPXwnVwPdT3RyrrESfByXAmfAxqvWm0i1PgVPgIfBRqfGfaxWlwOiyGM6DGp9OeTnukOvgeE7fr+2F/8D3Svp/n1/Fm3ZcHgvs35QD7d3wOroKr4atQ9YkcCPKKtcrfRP4m8jaTt5k8js/DF+ArsApqnkhzkE/coXxt5IuRL8Z4xxdhBayEL0Plj8SCPOJOO+/OBP0dK+3cO2Px+E9/370pJd4i/OSOtwVcv+qS3TdCMm+FqbwJpsEIb4FZfO7N5z70L+CNsBBOgLPhHDgPLoMr4Dq4Af4LanRzZuYOAAA=';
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
    expect(r.nWays, 12);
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
  test('平交道（2026-12-09）：不含路口也算，種類 4、沒有路口中心', () {
    final (n, a) = run(2500, -300, 0, 12);
    expect(n, '平交道路');
    expect(sum(a), [300, null, roadKindRail]);
  });
  test('ExpDecider 第三版：進入距離直線插值（2026-12-21 短 40 km/h 40 m ～ 90 km/h 160 m ＋ 延遲距離）、維持到通過 10 m', () {
    // 2026-12-21 第二版：短、中 = 表 ＋ 車速 × 1.35 s（延遲距離，含防彈跳 0.5 s）
    expect([for (final k in [40, 50, 60, 70, 74, 78, 30, 85, 90, 100]) ExpDecider.enterM(k / 3.6, profile: 'short').round()],
        [77, 107, 123, 138, 149, 160, 53, 180, 194, 198]); // 2026-12-25：30～60 km/h 由最小距離決定（原本 55、83、111、51）
    expect([for (final k in [40, 60, 90, 100]) ExpDecider.enterM(k / 3.6).round()], [88, 133, 204, 208]); // 中（預設；原本 65、121）
    expect(ExpDecider.enterM(70 / 3.6, profile: 'short') - 112, closeTo(70 / 3.6 * 1.35, 1e-9)); // 70 km/h 以上照表
    // 長（2026-12-21 依車速計算）：延遲 1.35 s ＋ 1 s ＋ v² / 2.0，至少等於中、最多 300 m
    expect([for (final k in [30, 40, 50, 60, 70, 80, 90]) ExpDecider.enterM(k / 3.6, profile: 'long').round()],
        [61, 88, 129, 178, 235, 299, 300]);
    expect(ExpDecider.enterM(20 / 3.6, profile: 'long'), closeTo(50 + 20 / 3.6 * 1.35, 1e-9)); // 太慢：至少等於中
    // 送指令來回時間變長：三段都加同樣的距離（2026-12-21 第二版起短、中也算延遲）
    for (final p in ['short', 'mid', 'long']) {
      expect(ExpDecider.enterM(60 / 3.6, profile: p, rttS: .65), closeTo(ExpDecider.enterM(60 / 3.6, profile: p) + 60 / 3.6 * .5, 1e-9));
    }
    for (final k in [30, 50, 70, 90]) {
      expect(ExpDecider.enterM(k / 3.6, profile: 'short'), lessThanOrEqualTo(ExpDecider.enterM(k / 3.6, profile: 'mid')));
      expect(ExpDecider.enterM(k / 3.6, profile: 'mid'), lessThanOrEqualTo(ExpDecider.enterM(k / 3.6, profile: 'long')));
    }
    (int, int)? approach(double kph) {
      final d = ExpDecider()..profile = 'short';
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
    // 2026-12-21 第二版：連續符合 0.5 s 才送 → 送出點 = 進入距離 − 車速 × 0.5 s（2026-12-25 進入改 0.25 s）
    //   = 表 ＋ 車速 × 0.85 s（延遲距離 1.35 s 扣掉防彈跳 0.5 s）：防彈跳照留，送出時剛好比表多出之後的延遲
    for (final kph in [40.0, 50.0, 70.0, 78.0]) {
      final v = kph / 3.6;
      expect(approach(kph)!.$1, closeTo(ExpDecider.enterM(v, profile: 'short') - v * ExpDecider.enterConfirmS, v * .05 + 1), reason: '$kph');
    }
    expect(approach(50), (103, -17)); // 2026-12-25：最小距離＋進入 0.25 s（原本 76）
    expect(approach(85), isNull);
    final d = ExpDecider()..profile = 'short';
    for (var k = 0; k < 20; k++) {
      d.update(.05, 50, 50 / 3.6);
    }
    for (var k = 0; k < 20; k++) {
      d.update(.05, 50, 30 / 3.6); // 已進入後減速：維持
    }
    expect(d.command, 'blended');
    for (var k = 0; k < 20; k++) {
      d.update(.05, null, 30 / 3.6); // 目標消失：解除
    }
    expect(d.command, isNull);
  });
  test('換目標要重新符合進入距離（2026-12-16）：通過號誌後下一個很遠 → 交回 comma；很近 → 無縫接續', () {
    // 號誌 A 在 100 m、B 在 100 + gap；跟 osm_exp_service.dart 一樣：通過 A 12 m 後丟掉 A、目標改成 B
    // 回傳：進入後第一次交回 comma 時已經過 A 多遠（m）；一路維持到 B = null
    double? release(double gap, {double kph = 50}) {
      final x = ExpDecider()..profile = 'short';
      final v = kph / 3.6;
      var odo = 0.0;
      var entered = false;
      while (odo < 100 + gap) {
        odo += v * .05;
        final dA = 100 - odo;
        final (id, d) = dA >= -12 ? ('A', dA) : ('B', 100 + gap - odo);
        x.update(.05, d, v, targetId: id);
        if (x.command != null) entered = true;
        if (entered && x.command == null) return -dA;
      }
      return null;
    }
    expect(release(600), closeTo(17.4, .5)); // 下一個號誌 600 m：通過 A 約 17 m 交回（原本一路維持到 B）
    expect(release(200), closeTo(17.4, .5));
    expect(release(60), isNull); // 下一個號誌在進入距離內（換目標時 48 m）：無縫接續
    final x = ExpDecider()..profile = 'short';
    for (var k = 0; k < 20; k++) {
      x.update(.05, 50, 50 / 3.6, targetId: 'A');
    }
    expect(x.activeId, 'A');
    for (var k = 0; k < 20; k++) {
      x.update(.05, 50, 30 / 3.6, targetId: 'A'); // 同一個目標、減速：維持
    }
    expect(x.command, 'blended');
    x.reset();
    expect(x.activeId, isNull);
  });
  test('上下重疊 / 相鄰：OSM 距離，>= 70 km/h 要相機確認（2026-12-09）', () {
    String? run({double? d, required double kph, bool stacked = false, bool camera = false}) {
      final x = ExpDecider()..profile = 'short';
      for (var k = 0; k < 20; k++) {
        x.update(.05, d, kph / 3.6, stacked: stacked, camera: camera);
      }
      return x.command;
    }
    expect(run(kph: 50, stacked: true, camera: true), isNull); // 相機看到但 OSM 沒有路口：不切
    expect(run(d: 50, kph: 50, stacked: true), 'blended'); // 相機沒看到：照 OSM 距離
    expect(run(d: 100, kph: 75, stacked: true), isNull); // >= 70 km/h、相機沒確認：不切
    expect(run(d: 100, kph: 75, stacked: true, camera: true), 'blended');
    expect(run(d: 60, kph: 85, stacked: true, camera: true), isNull); // >= 80 km/h 不介入
  });
  test('省道號誌上限 90 km/h（2026-12-09）', () {
    String? run(double kph, double limit) {
      final x = ExpDecider()..profile = 'short';
      for (var k = 0; k < 20; k++) {
        x.update(.05, 120, kph / 3.6, limitKph: limit);
      }
      return x.command;
    }
    expect(run(85, ExpDecider.maxKph), isNull);
    expect(run(85, ExpDecider.maxKphHigh), 'blended');
    expect(run(92, ExpDecider.maxKphHigh), isNull);
    expect(ExpDecider.enterM(90 / 3.6, profile: 'short').round(), 194);
  });
  test('2026-12-25 最小距離（含停止線 10 m）：短、中在 35～60 km/h 拉長，65 km/h 以上、20 km/h 以下不變；進入 0.25 s', () {
    double old(double kph, String p) {
      final v = kph / 3.6;
      final t = ExpDecider.enterDistOf(p);
      final k = kph.clamp(40.0, 90.0);
      return v * 1.35 + t[0] + (t[1] - t[0]) * (k - 40) / 50;
    }
    // 最小距離 = 車速 × 1 s ＋ v² / (2a) ＋ 停止線 10 m，短 1.5、中 1.2 m/s²，最多 100 / 110 m
    expect(ExpDecider.minM(40 / 3.6, 'short'), closeTo(40 / 3.6 + (40 / 3.6) * (40 / 3.6) / 3.0 + 10, 1e-9));
    expect(ExpDecider.minM(40 / 3.6, 'short', stopM: 0), closeTo(40 / 3.6 + (40 / 3.6) * (40 / 3.6) / 3.0, 1e-9));
    expect(ExpDecider.minM(80 / 3.6, 'short'), 100);
    expect(ExpDecider.minM(80 / 3.6, 'mid'), 110);
    expect([for (final k in [45, 50, 55]) ExpDecider.enterM(k / 3.6, profile: 'short').round()], [91, 107, 121]);
    expect([for (final k in [45, 50, 55]) ExpDecider.enterM(k / 3.6, profile: 'mid').round()], [104, 123, 131]);
    expect(ExpDecider.enterM(40 / 3.6, stopM: 0).round(), 78); // 號誌點畫在停止線：不加 10 m
    // 號誌點在路口中心（差 < 5 m）或沒有中心 → 加；明顯在中心前面 → 不加
    expect(ExpDecider.stopMFor(56, 56), 10);
    expect(ExpDecider.stopMFor(55, null), 10);
    expect(ExpDecider.stopMFor(70, 93), 0);
    for (final p in ['short', 'mid']) {
      for (final k in [20.0, 65.0, 70.0, 80.0, 90.0]) {
        expect(ExpDecider.enterM(k / 3.6, profile: p), closeTo(old(k, p), 1e-6), reason: '$p $k km/h 不變');
      }
      for (final k in [35.0, 40.0, 45.0, 50.0, 55.0, 60.0]) {
        final v = k / 3.6;
        // comma 開始減速的位置：送出（扣進入確認 0.25 s）再扣 RTT 0.15 s ＋ comma 0.4 s；到停止線（再少 10 m）要 <= 1.5 m/s²
        final start = ExpDecider.enterM(v, profile: p) - v * (ExpDecider.enterConfirmS + .15 + .4) - ExpDecider.stopLineM;
        expect(v * v / (2 * start), lessThanOrEqualTo(1.5), reason: '$p $k km/h');
        expect(ExpDecider.enterM(v, profile: p), greaterThan(old(k, p)), reason: '$p $k km/h 拉長');
      }
    }
    // 進入 0.25 s、解除仍 0.5 s
    final d = ExpDecider();
    // 第一次符合時開始計時（計時 0），之後每次加 dt
    for (var i = 0; i < 5; i++) {
      d.update(.05, 50, 40 / 3.6);
    }
    expect(d.command, isNull, reason: '0.2 s 還沒');
    d.update(.05, 50, 40 / 3.6);
    expect(d.command, 'blended', reason: '0.25 s 進入');
    for (var i = 0; i < 10; i++) {
      d.update(.05, null, 40 / 3.6);
    }
    expect(d.command, 'blended', reason: '0.45 s 還不解除');
    d.update(.05, null, 40 / 3.6);
    expect(d.command, isNull, reason: '0.5 s 解除');
  });
  test('2026-12-21 已經過的新目標不進入（原本 d >= −10 m 就會切）；維持中的同一個目標照舊到過 10 m', () {
    final d = ExpDecider();
    for (var k = 0; k < 20; k++) {
      d.update(.05, -5, 40 / 3.6, targetId: 'a');
    }
    expect(d.command, isNull);
    for (var k = 0; k < 20; k++) {
      d.update(.05, 0, 40 / 3.6, targetId: 'a');
    }
    expect(d.command, isNull, reason: 'd = 0 也不算還沒過');
    final h = ExpDecider();
    for (var k = 0; k < 20; k++) {
      h.update(.05, 20, 40 / 3.6, targetId: 'b');
    }
    expect(h.command, 'blended');
    for (var k = 0; k < 20; k++) {
      h.update(.05, -8, 40 / 3.6, targetId: 'b');
    }
    expect(h.command, 'blended', reason: '同一個目標維持到過 10 m');
    for (var k = 0; k < 20; k++) {
      h.update(.05, -8, 40 / 3.6, targetId: 'c');
    }
    expect(h.command, isNull, reason: '換成已經過的新目標：不維持');
  });
}
