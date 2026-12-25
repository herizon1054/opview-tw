// 學習補償（2026-12-16 第三輪）：高度偏差格子、車速比例、GPS 延遲連續 3 次可信才套用、JSON 讀寫
// 2026-12-18：GPS 延遲估到上限 / ≥ 0.8 秒不可信、每次最多改 0.1 秒；comma 俯仰偏差學習
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/osm_learn.dart';
import 'package:opview/services/osm/vehicle_ekf.dart';

void main() {
  group('高度偏差格子（0.1°）', () {
    test('自己這格優先；沒有就用相鄰格平均；差太多不用；太舊不用', () {
      final c = ElevBiasCells();
      expect(c.get(25.05, 121.55, 100), isNull);
      c.put(25.15, 121.55, 20, 100); // 北邊一格
      c.put(25.05, 121.65, 22, 100); // 東邊一格
      expect(c.get(25.05, 121.55, 100), closeTo(21, 1e-9));
      c.put(25.05, 121.55, 19, 100);
      expect(c.get(25.05, 121.55, 100), 19);
      expect(c.get(25.05, 121.55, 100 + ElevBiasCells.elevMaxAgeDays + 1), isNull);
      final d = ElevBiasCells();
      d.put(25.15, 121.55, 20, 100);
      d.put(25.05, 121.65, 26, 100);
      expect(d.get(25.05, 121.55, 100), isNull); // 鄰格差 6 m > 4 m
    });
    test('寫入加權平均：新值權重 1/(n+1)，至少 0.2', () {
      final c = ElevBiasCells();
      c.put(25.05, 121.55, 20, 1);
      expect(c.put(25.05, 121.55, 22, 1), closeTo(21, 1e-9)); // n=1 → 權重 0.5
      for (var i = 0; i < 30; i++) {
        c.put(25.05, 121.55, 21, 1);
      }
      expect(c.put(25.05, 121.55, 26, 1), closeTo(21 + 5 * 0.2, 0.01)); // 權重下限 0.2
    });
  });

  group('GPS 延遲學習', () {
    GpsLagEstimate est(double lag, {double corr = 0.95, int n = 30}) => GpsLagEstimate(lag, corr, n, 2.0);

    test('連續 3 次可信才套用（取中位數 − 時間戳延遲）；2026-12-18 起每次最多改 0.1 秒', () {
      final l = LagLearner()..applied = 0.5;
      expect(l.onEstimate(est(0.6), 0.1), isNull);
      expect(l.onEstimate(null, 0.1), isNull); // 估不出來不算中斷
      expect(l.onEstimate(est(0.7), 0.1), isNull);
      expect(l.onEstimate(est(0.65), 0.1), closeTo(0.55, 1e-9));
      expect([l.applied, l.lastWhy], [closeTo(0.55, 1e-9), 'applied']);
      // 目標 0.55，從 0 開始：0.1 → 0.2 → … 每次一步
      final s = LagLearner();
      s.onEstimate(est(0.65), 0.1);
      s.onEstimate(est(0.65), 0.1);
      expect(s.onEstimate(est(0.65), 0.1), closeTo(0.1, 1e-9));
      expect(s.lastWhy, 'slew');
      expect(s.onEstimate(est(0.65), 0.1), closeTo(0.2, 1e-9));
      for (var i = 0; i < 3; i++) {
        s.onEstimate(est(0.65), 0.1);
      }
      expect([s.applied, s.lastWhy], [closeTo(0.5, 1e-9), 'slew']);
      expect(s.onEstimate(est(0.65), 0.1), closeTo(0.55, 1e-9));
      expect(s.lastWhy, 'applied');
      expect(s.onEstimate(est(0.65), 0.1), isNull);
      expect(s.lastWhy, 'same');
    });
    test('2026-12-18 估到搜尋上限、額外延遲 ≥ 0.8 秒 → 不可信，中斷連續計數', () {
      final l = LagLearner();
      for (var i = 0; i < 3; i++) {
        expect(l.onEstimate(est(1.9), 0), isNull);
        expect(l.lastWhy, 'too_big');
      }
      expect([l.applied, l.chain.length], [0.0, 0]);
      final e = LagLearner();
      for (var i = 0; i < 3; i++) {
        expect(e.onEstimate(est(2.0), 1.5), isNull); // 額外延遲只有 0.5，但估到上限 2.0
        expect(e.lastWhy, 'edge');
      }
      final c = LagLearner();
      c.onEstimate(est(0.5), 0);
      c.onEstimate(est(0.5), 0);
      c.onEstimate(est(1.2), 0); // 中斷
      expect(c.chain, isEmpty);
      expect(c.onEstimate(est(0.5), 0), isNull);
      // 峰值尖不尖只記錄
      c.onEstimate(const GpsLagEstimate(0.5, 0.95, 30, 2.0, sharp: 0.004), 0);
      expect(c.lastSharp, 0.004);
    });
    test('中間一次不可信就重新數；三次差太多不套用；變化太小不改', () {
      final l = LagLearner();
      l.onEstimate(est(0.6), 0);
      l.onEstimate(est(0.6), 0);
      expect(l.onEstimate(est(0.6, corr: 0.8), 0), isNull);
      expect(l.lastWhy, 'untrusted');
      expect(l.onEstimate(est(0.6), 0), isNull);
      expect(l.onEstimate(est(0.6), 0), isNull);
      expect(l.onEstimate(est(0.25), 0), isNull); // 0.6 / 0.6 / 0.25：差 0.35 > 0.3
      expect(l.lastWhy, 'spread');
      final l2 = LagLearner()..applied = 0.5;
      for (var i = 0; i < 3; i++) {
        l2.onEstimate(est(0.52), 0);
      }
      expect(l2.lastWhy, 'same');
      expect(l2.applied, 0.5);
    });
    test('估到的比時間戳延遲小：額外延遲 0（一次最多降 0.1 秒）', () {
      final l = LagLearner()..applied = 0.15;
      for (var i = 0; i < 2; i++) {
        l.onEstimate(est(0.1), 0.4);
      }
      expect(l.onEstimate(est(0.1), 0.4), closeTo(0.05, 1e-9));
      expect(l.onEstimate(est(0.1), 0.4), 0.0);
      expect(l.onEstimate(est(0.1), 0.4), isNull);
      expect(l.lastWhy, 'same');
    });
    test('estimateGpsLag：車速轉折明顯 → 峰值尖；車速一條斜線 → 峰值平', () {
      // vEgo 每 0.1 秒；GPS 每 0.5 秒、落後 0.6 秒
      double vBump(double t) => 20 + 5 * math.sin(t / 3);
      double vRamp(double t) => 10 + 0.5 * t;
      for (final (f, sharpMin, sharpMax) in [(vBump, 0.001, 1.0), (vRamp, -1.0, 0.0005)]) {
        final ego = [for (var i = 0; i <= 300; i++) (i / 10, f(i / 10))];
        final gps = [for (var i = 6; i <= 60; i++) (i / 2, f(i / 2 - 0.6))];
        final e = estimateGpsLag(ego, gps, minEgoStd: 0.5)!;
        expect(e.sharp, isNotNull);
        expect(e.sharp!, inInclusiveRange(sharpMin, sharpMax));
      }
      final ego = [for (var i = 0; i <= 300; i++) (i / 10, vBump(i / 10))];
      final gps = [for (var i = 6; i <= 60; i++) (i / 2, vBump(i / 2 - 0.6))];
      expect(estimateGpsLag(ego, gps)!.lagSec, closeTo(0.6, 0.051));
    });
  });

  test('車速比例：收斂才保存、範圍外不收；太舊不用', () {
    final o = OsmLearned();
    expect(o.putScale(1.03, 0.02, 10), isFalse);
    expect(o.putScale(1.2, 0.005, 10), isFalse);
    expect(o.putScale(1.03, 0.005, 10), isTrue);
    expect(o.scaleFor(10), 1.03);
    expect(o.scaleFor(10 + OsmLearned.scaleMaxAgeDays + 1), isNull);
  });

  group('comma 俯仰偏差（2026-12-18）', () {
    test('平面路樣本：atan((d15 − 地面變化) / 距離)；夠 60 筆用這趟中位數，不夠用保存的值', () {
      final p = PitchBiasLearner();
      expect([p.bias, p.src], [null, null]);
      expect(p.correct(5, 400, 0), isNull);
      p.saved = 0.8;
      expect([p.bias, p.src], [0.8, 'saved']);
      // 400 m 爬 7.33 m、地面爬 0 → 1.05°
      for (var i = 0; i < PitchBiasLearner.minN - 1; i++) {
        expect(p.add(7.33, 0, 400), isTrue);
      }
      expect(p.src, 'saved');
      p.add(7.33 + 2, 2, 400); // 地面也爬 2 m：一樣 1.05°
      expect(p.src, 'trip');
      expect(p.bias!, closeTo(1.05, 0.01));
      // 修正：平面路 d15 7.33 m → 約 0；真的上匝道（多爬 6 m）→ 約 +6
      expect(p.correct(7.33, 400, 0)!, closeTo(0, 0.1));
      expect(p.correct(13.33, 400, 0)!, closeTo(6, 0.1));
      // 地面不知道：只扣偏差
      expect(p.correct(13.33, 400, null)!, closeTo(6, 0.1));
      // 地面爬 4 m（坡道上的平面路）：扣掉
      expect(p.correct(11.33, 400, 4)!, closeTo(0, 0.1));
    });
    test('不收：距離太短、樣本超過 4°、NaN', () {
      final p = PitchBiasLearner();
      expect([p.add(5, 0, 80), p.lastWhy], [false, 'short']);
      expect([p.add(40, 0, 400), p.lastWhy], [false, 'big']); // 5.7°
      expect([p.add(double.nan, 0, 400), p.lastWhy], [false, 'nan']);
      expect(p.samples, isEmpty);
      for (var i = 0; i < PitchBiasLearner.maxN + 10; i++) {
        p.add(3, 0, 300);
      }
      expect(p.samples.length, PitchBiasLearner.maxN);
    });
    test('保存：60 天有效、超過 4° 不收', () {
      final o = OsmLearned();
      expect(o.putPitch(5, 10), isFalse);
      expect(o.putPitch(1.0512, 10), isTrue);
      final back = OsmLearned.fromJson(jsonDecode(jsonEncode(o.toJson())));
      expect(back.pitchFor(10), 1.051);
      expect(back.pitchFor(10 + OsmLearned.pitchMaxAgeDays + 1), isNull);
    });
  });

  test('JSON 讀寫；壞資料不當掉', () {
    final o = OsmLearned()
      ..putScale(1.0312, 0.004, 5)
      ..putLag(0.456, 5)
      ..putElev(25.05, 121.55, 20.123, 5);
    final back = OsmLearned.fromJson(jsonDecode(jsonEncode(o.toJson())));
    expect(back.scaleFor(5), 1.0312);
    expect(back.lagFor(5), 0.46);
    // 2026-12-18：舊版夾到 1 秒存下來的延遲（≥ 0.8 秒）不再讀回
    expect((OsmLearned()..putLag(1.0, 5)).lagFor(5), isNull);
    expect((OsmLearned()..putLag(0.79, 5)).lagFor(5), 0.79);
    expect(back.elev.get(25.05, 121.55, 5), 20.12);
    expect(OsmLearned.fromJson('x').elev.cells, isEmpty);
    expect(OsmLearned.fromJson({'elev': {'a': [1]}, 'scale': 'y'}).scale, isNull);
  });

  test('EKF：學到的車速比例當起始值、額外延遲可在執行中改', () {
    final e = VehicleEkf()
      ..initScale = 1.04
      ..initScaleStd = 0.015
      ..extraLagSec = 0.4;
    e.reset();
    e.onGps(25.0, 121.5, 5, 0, 0, speedMs: 10);
    expect(e.speedScale, 1.04);
    // 初始化會補 GPS 延遲（0.4 秒）推到現在，標準差跟著略增（0.0150 → 0.0151）
    expect(e.speedScaleSigma, closeTo(0.015, 2e-4));
    expect(e.extraLagSec, 0.4);
    final d = VehicleEkf()..reset();
    d.onGps(25.0, 121.5, 5, 0, 0, speedMs: 10);
    expect([d.speedScale, d.extraLagSec], [1.0, 0.0]);
  });
}
