// 學習補償（2026-12-16 第三輪）：高度偏差格子、車速比例、GPS 延遲連續 3 次可信才套用、JSON 讀寫
import 'dart:convert';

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

    test('連續 3 次可信才套用（取中位數 − 時間戳延遲），上限 1 秒', () {
      final l = LagLearner();
      expect(l.onEstimate(est(0.6), 0.1), isNull);
      expect(l.onEstimate(null, 0.1), isNull); // 估不出來不算中斷
      expect(l.onEstimate(est(0.7), 0.1), isNull);
      expect(l.onEstimate(est(0.65), 0.1), closeTo(0.55, 1e-9));
      expect(l.applied, closeTo(0.55, 1e-9));
      final l2 = LagLearner();
      for (var i = 0; i < 2; i++) {
        l2.onEstimate(est(1.9), 0);
      }
      expect(l2.onEstimate(est(1.9), 0), LagLearner.lagMaxS);
    });
    test('中間一次不可信就重新數；三次差太多不套用；變化太小不改', () {
      final l = LagLearner();
      l.onEstimate(est(0.6), 0);
      l.onEstimate(est(0.6), 0);
      expect(l.onEstimate(est(0.6, corr: 0.8), 0), isNull);
      expect(l.lastWhy, 'untrusted');
      expect(l.onEstimate(est(0.6), 0), isNull);
      expect(l.onEstimate(est(0.6), 0), isNull);
      expect(l.onEstimate(est(1.0), 0), isNull); // 0.6 / 0.6 / 1.0：差 0.4 > 0.3
      expect(l.lastWhy, 'spread');
      final l2 = LagLearner()..applied = 0.5;
      for (var i = 0; i < 3; i++) {
        l2.onEstimate(est(0.52), 0);
      }
      expect(l2.lastWhy, 'same');
      expect(l2.applied, 0.5);
    });
    test('估到的比時間戳延遲小：額外延遲 0', () {
      final l = LagLearner()..applied = 0.3;
      for (var i = 0; i < 2; i++) {
        l.onEstimate(est(0.1), 0.4);
      }
      expect(l.onEstimate(est(0.1), 0.4), 0);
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

  test('JSON 讀寫；壞資料不當掉', () {
    final o = OsmLearned()
      ..putScale(1.0312, 0.004, 5)
      ..putLag(0.456, 5)
      ..putElev(25.05, 121.55, 20.123, 5);
    final back = OsmLearned.fromJson(jsonDecode(jsonEncode(o.toJson())));
    expect(back.scaleFor(5), 1.0312);
    expect(back.lagFor(5), 0.46);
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
    expect(e.speedScaleSigma, closeTo(0.015, 1e-9));
    expect(e.extraLagSec, 0.4);
    final d = VehicleEkf()..reset();
    d.onGps(25.0, 121.5, 5, 0, 0, speedMs: 10);
    expect([d.speedScale, d.extraLagSec], [1.0, 0.0]);
  });
}
