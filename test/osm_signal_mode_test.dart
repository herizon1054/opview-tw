// 路口目標的選法（2026-12-23）。2026-12-29：手機不再控制 E2E，三選一設定已拿掉，App 固定用 signal；這裡只測純函式
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/osm/osm_signal_mode.dart';

void main() {
  group('設定', () {
    test('parse：沒存過 / 認不得 = 號誌、平交道、路口偵測（原本的行為）', () {
      expect(OsmSignalMode.parse(null), OsmSignalMode.signal);
      expect(OsmSignalMode.parse('xyz'), OsmSignalMode.signal);
      expect(OsmSignalMode.parse('off'), OsmSignalMode.off);
      expect(OsmSignalMode.parse('all'), OsmSignalMode.all);
      expect(OsmSignalMode.off.enabled, isFalse);
      expect(OsmSignalMode.signal.usesCamera, isTrue);
      expect(OsmSignalMode.all.usesCamera || OsmSignalMode.off.usesCamera, isFalse);
    });
  });

  group('選目標', () {
    const sig = RoadAhead(120, 125, roadKindSignal, 'A', 1);
    const rail = RoadAhead(90, null, roadKindRail, 'A', 2);
    const jnNear = RoadAhead(40, 45, roadKindJunction, 'A', 3);
    const jnFar = RoadAhead(200, 205, roadKindJunction, 'A', 4);

    test('關閉：沒有 E2E 目標、不開相機', () {
      for (final s in [sig, rail, null]) {
        for (final j in [jnNear, jnFar, null]) {
          expect(pickE2eTarget(s, j, mode: OsmSignalMode.off), isNull);
          expect(junctionNeedsCamera(s, j, mode: OsmSignalMode.off), isFalse);
        }
      }
    });

    test('號誌、平交道、路口偵測：E2E 只算號誌 / 平交道；較近的沒標號誌路口交給相機（原本的行為）', () {
      const m = OsmSignalMode.signal;
      expect(pickE2eTarget(sig, jnNear, mode: m), same(sig));
      expect(pickE2eTarget(null, jnNear, mode: m), isNull);
      expect(pickE2eTarget(rail, null, mode: m), same(rail));
      expect(junctionNeedsCamera(sig, jnNear, mode: m), isTrue);
      expect(junctionNeedsCamera(null, jnNear, mode: m), isTrue);
      expect(junctionNeedsCamera(sig, jnFar, mode: m), isFalse);
    });

    test('全部路口：沒標號誌的路口比號誌近就直接當 E2E 目標，完全不開相機', () {
      const m = OsmSignalMode.all;
      expect(pickE2eTarget(sig, jnNear, mode: m), same(jnNear));
      expect(pickE2eTarget(null, jnNear, mode: m), same(jnNear));
      expect(pickE2eTarget(sig, jnFar, mode: m), same(sig));
      expect(pickE2eTarget(rail, jnNear, mode: m), same(jnNear));
      expect(pickE2eTarget(null, null, mode: m), isNull);
      for (final s in [sig, null]) {
        for (final j in [jnNear, jnFar, null]) {
          expect(junctionNeedsCamera(s, j, mode: m), isFalse);
        }
      }
    });

    test('全部路口：上下重疊分不出哪一層時不算沒標號誌的路口', () {
      expect(pickE2eTarget(sig, jnNear, mode: OsmSignalMode.all, stacked: true), same(sig));
      expect(pickE2eTarget(null, jnNear, mode: OsmSignalMode.all, stacked: true), isNull);
    });
  });

  test('全部路口：沒標號誌的路口照距離切 E2E；重疊 / 相鄰 >= 70 km/h 沒相機確認不切', () {
    final x = ExpDecider();
    const v = 50 / 3.6;
    var pos = 300.0;
    double? first;
    while (pos > -40) {
      pos -= v * .05;
      x.update(.05, pos, v, targetId: 'c1');
      if (x.command != null) first ??= pos;
    }
    expect(first, isNotNull);
    expect(first!, lessThanOrEqualTo(ExpDecider.enterM(v, profile: x.profile) + 0.5));
    expect(x.command, isNull); // 過路口後交回
    String? run(double kph) {
      final d = ExpDecider();
      for (var k = 0; k < 20; k++) {
        d.update(.05, 50, kph / 3.6, targetId: 'c1', stacked: true, camera: false);
      }
      return d.command;
    }
    expect(run(60), 'blended');
    expect(run(72), isNull);
  });
}
