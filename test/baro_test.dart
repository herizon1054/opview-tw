// 手機氣壓計（2026-12-16 第三輪）：氣壓高度換算、1 秒中位數、擾動扣除、斷訊換段、15 秒變化
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/baro.dart';

/// 高度 [h] m 對應的氣壓（hPa；pressureAltitudeM 的反函數）
double pAt(double h) {
  var lo = 300.0, hi = 1100.0;
  for (var i = 0; i < 60; i++) {
    final mid = (lo + hi) / 2;
    if (pressureAltitudeM(mid) > h) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return (lo + hi) / 2;
}

void main() {
  test('氣壓高度：1013.25 hPa = 0 m，每 hPa 約 8.3 m', () {
    expect(pressureAltitudeM(1013.25), closeTo(0, 1e-6));
    expect(pressureAltitudeM(1012.25), closeTo(8.3, 0.2));
    expect(pressureAltitudeM(1000), closeTo(110.9, 0.5));
  });

  test('1 秒中位數：單筆尖峰不影響', () {
    final b = BaroTrack();
    for (var i = 0; i < 30; i++) {
      final t = 100 + i * 0.1;
      b.add(i % 10 == 3 ? pAt(80) : pAt(20), t); // 每秒一筆 60 m 尖峰
    }
    b.add(pAt(20), 103.05);
    expect(b.h(103.1), closeTo(20, 0.05));
    expect(b.jumps, 0);
  });

  test('爬升 1.5 m/s（匝道）照實記錄；15 秒變化 = 爬升量', () {
    final b = BaroTrack();
    for (var i = 0; i <= 450; i++) {
      final t = i * 0.1;
      final h = t < 20 ? 10.0 : t < 26 ? 10 + (t - 20) * 1.5 : 19.0;
      b.add(pAt(h), t);
    }
    expect(b.jumps, 0);
    expect(b.h(45.05), closeTo(19, 0.1));
    expect(b.d15(45.05), closeTo(0, 0.1)); // 爬完 19 秒後：15 秒前已經在上面
    final b2 = BaroTrack();
    for (var i = 0; i <= 280; i++) {
      final t = i * 0.1;
      final h = t < 20 ? 10.0 : 10 + (t - 20) * 1.5;
      b2.add(pAt(h), t);
    }
    expect(b2.d15(28.05)!, greaterThan(9)); // 15 秒前在 10 m，現在 ~21 m
  });

  test('車內氣壓擾動（一秒跳 8 m）：扣掉，曲線保持連續', () {
    final b = BaroTrack();
    for (var i = 0; i <= 200; i++) {
      final t = i * 0.1;
      b.add(pAt(t < 10 ? 50 : 58), t); // 開窗：一秒內跳 8 m 之後維持
    }
    expect(b.jumps, 1);
    expect(b.h(20.05), closeTo(50, 0.1));
    expect(b.d15(20.05), closeTo(0, 0.1));
  });

  test('斷訊 > 5 秒：沒有高度；之後換一段，15 秒變化要重新湊', () {
    final b = BaroTrack();
    for (var i = 0; i <= 200; i++) {
      b.add(pAt(30), i * 0.1);
    }
    expect(b.h(26), isNull);
    expect(b.fresh(26), isFalse);
    for (var i = 0; i <= 50; i++) {
      b.add(pAt(40), 30 + i * 0.1);
    }
    expect(b.epoch, 1);
    expect(b.h(35.05), closeTo(40, 0.05));
    expect(b.d15(35.05), isNull);
  });

  test('不合理的氣壓不收', () {
    final b = BaroTrack();
    b.add(double.nan, 1);
    b.add(0, 1.1);
    b.add(2000, 1.2);
    expect(b.lastP, isNull);
  });
}
