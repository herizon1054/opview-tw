// GPS 融合 EKF（2026-12-12，vehicle_ekf.dart）：座標轉換、推算、GPS 更新、靜止鎖定、斷訊、異常值、延遲補償、角度環繞
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/vehicle_ekf.dart';

const lat0 = 24.08, lon0 = 120.54; // 彰化

/// 從原點往 [bearingDeg] 走 [d] 公尺後的經緯度
(double, double) offset(double d, double bearingDeg) {
  final g = GeoConverter(lat0, lon0);
  final b = bearingDeg * math.pi / 180;
  return g.toLatLon(d * math.sin(b), d * math.cos(b));
}

double distM(double la1, double lo1, double la2, double lo2) {
  final g = GeoConverter(la1, lo1);
  final (x, y) = g.toXY(la2, lo2);
  return math.sqrt(x * x + y * y);
}

/// 直線行駛模擬：每 0.1 秒推算、每 1 秒 GPS（可加雜訊、延遲）
/// 回傳 (EKF, 最後時間, 真實行駛距離)
(VehicleEkf, double, double) drive({double v = 15, double bearing = 0, double secs = 20, double noise = 0,
    double gpsLag = 0, double reportedAge = 0, double? yawRate = 0, EkfParams params = const EkfParams(),
    double gpsStopAt = double.infinity, int seed = 1}) {
  final ekf = VehicleEkf(params: params);
  final rnd = math.Random(seed);
  var t = 0.0, d = 0.0;
  var nextGps = 0.0;
  while (t < secs - 1e-9) {
    if (t >= nextGps - 1e-9) {
      if (t < gpsStopAt) {
        // GPS 量到的是 gpsLag 秒前的位置
        final dm = math.max(0.0, d - v * gpsLag);
        final (la, lo) = offset(dm + (rnd.nextDouble() - .5) * 2 * noise, bearing);
        ekf.onGps(la, lo, 5, bearing, t, speedMs: v, ageSec: reportedAge);
      }
      nextGps += 1;
    }
    t += 0.1;
    d += v * 0.1;
    ekf.predict(v, yawRate, t);
  }
  return (ekf, t, d);
}

void main() {
  test('座標轉換：5 km 內來回誤差 < 1 cm；方向正確', () {
    final g = GeoConverter(lat0, lon0);
    for (final (x, y) in [(5000.0, 0.0), (0.0, 5000.0), (-3000.0, 4000.0)]) {
      final (la, lo) = g.toLatLon(x, y);
      final (x2, y2) = g.toXY(la, lo);
      expect((x2 - x).abs() + (y2 - y).abs(), lessThan(0.01));
    }
    final (la, lo) = g.toLatLon(0, 1000);
    expect(la, greaterThan(lat0)); // 北 = 緯度增加
    expect(lo, closeTo(lon0, 1e-9));
  });

  test('直線往北：位置跟上真實位置（< 2 m），航向 ≈ 0°', () {
    final (ekf, _, d) = drive(v: 15, bearing: 0, secs: 20, noise: 3);
    final loc = ekf.current()!;
    final (la, lo) = offset(d, 0);
    expect(distM(loc.lat, loc.lon, la, lo), lessThan(2.0));
    expect(loc.headingValid, isTrue);
    final hd = loc.bearingDeg > 180 ? loc.bearingDeg - 360 : loc.bearingDeg;
    expect(hd.abs(), lessThan(3));
  });

  test('角速度積分：10 m/s、右轉 0.1 rad/s 走 5 秒 → 航向約 +28.6°（順時針為正）', () {
    final ekf = VehicleEkf();
    final (la, lo) = offset(0, 0);
    ekf.onGps(la, lo, 3, 0, 0, speedMs: 10);
    var t = 0.0;
    for (var i = 0; i < 50; i++) {
      t += 0.1;
      ekf.predict(10, 0.1, t);
    }
    expect(ekf.current()!.bearingDeg, closeTo(0.5 * 180 / math.pi, 0.5));
  });

  test('GPS 斷訊 10 秒（高架下）：只靠推算，位置繼續往前、誤差小；位置標準差有上限', () {
    final (ekf, _, d) = drive(v: 20, bearing: 90, secs: 20, gpsStopAt: 10);
    final loc = ekf.current()!;
    final (la, lo) = offset(d, 90);
    expect(distM(loc.lat, loc.lon, la, lo), lessThan(3.0));
    expect(loc.posStdM, greaterThan(1));
    // 很久沒 GPS：標準差不超過上限
    final (ekf2, _, _) = drive(v: 30, bearing: 0, secs: 400, gpsStopAt: 2);
    expect(ekf2.current()!.posStdM, lessThanOrEqualTo(100.0 + 1e-6));
  });

  test('靜止鎖定：停車時 GPS 亂飄 ±8 m，位置與航向都不動', () {
    final ekf = VehicleEkf();
    final rnd = math.Random(7);
    final (la0, lo0) = offset(0, 0);
    // 先開一段讓航向校正、位置收斂
    var t = 0.0;
    for (var i = 0; i < 5; i++) {
      final (la, lo) = offset(i * 10.0, 45);
      ekf.onGps(la, lo, 3, 45, t, speedMs: 10);
      for (var k = 0; k < 10; k++) {
        t += 0.1;
        ekf.predict(10, 0, t);
      }
    }
    final before = ekf.current()!;
    for (var i = 0; i < 30; i++) {
      for (var k = 0; k < 10; k++) {
        t += 0.1;
        ekf.predict(0, 0.05, t); // 停著（先減速到 0，GPS 才在原地飄），角速度雜訊也不積分
      }
      final (la, lo) = offset(50 + (rnd.nextDouble() - .5) * 16, rnd.nextDouble() * 360);
      ekf.onGps(la, lo, 6, rnd.nextDouble() * 360, t, speedMs: 0.1);
    }
    final after = ekf.current()!;
    expect(distM(before.lat, before.lon, after.lat, after.lon), lessThan(0.5));
    expect(after.bearingDeg, closeTo(before.bearingDeg, 0.01));
    expect(la0, isNotNull);
  });

  test('異常值：精度差又跳 50 m → 略過；連續 3 筆 → 重設到 GPS', () {
    final (ekf, t, d) = drive(v: 10, bearing: 0, secs: 10);
    final (la, lo) = offset(d + 50, 90);
    final r1 = ekf.onGps(la, lo, 30, null, t);
    expect(r1.accepted, isFalse);
    final r2 = ekf.onGps(la, lo, 30, null, t + 0.01);
    expect(r2.accepted, isFalse);
    final r3 = ekf.onGps(la, lo, 30, null, t + 0.02);
    expect(r3.reset, isTrue);
    final loc = ekf.current()!;
    expect(distM(loc.lat, loc.lon, la, lo), lessThan(0.5));
    // 精度好的大跳（推算漂掉了）→ 採用
    final (ekf2, t2, d2) = drive(v: 10, bearing: 0, secs: 10);
    final (la2, lo2) = offset(d2 + 40, 0);
    expect(ekf2.onGps(la2, lo2, 4, null, t2).accepted, isTrue);
  });

  test('延遲補償：GPS 量到 0.5 秒前的位置、回報延遲 0.5 秒 → 估計貼近真實；沒補償會落後約 v×0.5', () {
    // 有補償
    final (ekf, _, d) = drive(v: 20, bearing: 0, secs: 20, gpsLag: 0.5, reportedAge: 0.5);
    final loc = ekf.current()!;
    final (la, lo) = offset(d, 0);
    expect(distM(loc.lat, loc.lon, la, lo), lessThan(1.5));
    // 沒補償（回報延遲 0）：明顯落後
    final (ekf0, _, d0) = drive(v: 20, bearing: 0, secs: 20, gpsLag: 0.5, reportedAge: 0);
    final loc0 = ekf0.current()!;
    final (la0, lo0) = offset(d0, 0);
    expect(distM(loc0.lat, loc0.lon, la0, lo0), greaterThan(3.0));
    // extraLagSec 參數也能補
    final (ekf1, _, d1) = drive(v: 20, bearing: 0, secs: 20, gpsLag: 0.5, reportedAge: 0,
        params: const EkfParams(extraLagSec: 0.5));
    final loc1 = ekf1.current()!;
    final (la1, lo1) = offset(d1, 0);
    expect(distM(loc1.lat, loc1.lon, la1, lo1), lessThan(1.5));
  });

  test('延遲估計：GPS 車速比 vEgo 落後 0.6 秒（加減速）→ 估出 ≈ 0.6 秒；車速不變估不出來', () {
    final ego = <(double, double)>[];
    final gps = <(double, double)>[];
    double speed(double t) => 12 + 8 * math.sin(t / 6); // 4～20 m/s 加減速
    for (var i = 0; i <= 900; i++) {
      final t = i * 0.1;
      ego.add((t, speed(t)));
    }
    final rnd = math.Random(3);
    for (var t = 3.0; t <= 90; t += 1.0) {
      gps.add((t, speed(t - 0.6) * 1.02 + (rnd.nextDouble() - .5) * 0.3)); // 比例差 2%、雜訊
    }
    final e = estimateGpsLag(ego, gps)!;
    expect(e.lagSec, closeTo(0.6, 0.1));
    expect(e.corr, greaterThan(0.95));
    // 等速：估不出來
    final flat = [for (var i = 0; i <= 900; i++) (i * 0.1, 15.0)];
    final gflat = [for (var t = 3.0; t <= 90; t += 1.0) (t, 15.0 + (rnd.nextDouble() - .5) * 0.3)];
    expect(estimateGpsLag(flat, gflat), isNull);
  });

  test('航向環繞：359° 與 1° 只差 2°，不會繞一大圈', () {
    final ekf = VehicleEkf();
    final (la, lo) = offset(0, 0);
    ekf.onGps(la, lo, 3, 359, 0, speedMs: 10);
    var t = 0.0;
    for (var i = 0; i < 10; i++) {
      t += 0.1;
      ekf.predict(10, 0, t);
    }
    final (la2, lo2) = offset(10, 0);
    ekf.onGps(la2, lo2, 3, 1, t, speedMs: 10);
    final hd = ekf.current()!.bearingDeg;
    expect(hd > 355 || hd < 5, isTrue, reason: 'hd=$hd');
  });

  test('沒有第一筆 GPS 前沒有輸出；reset 後重新開始', () {
    final ekf = VehicleEkf();
    expect(ekf.predict(10, 0, 0.1), isNull);
    final (la, lo) = offset(0, 0);
    ekf.onGps(la, lo, 5, null, 0.2);
    expect(ekf.current(), isNotNull);
    expect(ekf.current()!.headingValid, isFalse); // 沒 bearing：航向還沒校正
    ekf.reset();
    expect(ekf.current(), isNull);
  });

  test('離原點超過 10 km 自動換原點，位置不跳', () {
    final (ekf, _, d) = drive(v: 30, bearing: 0, secs: 400); // 12 km
    final loc = ekf.current()!;
    final (la, lo) = offset(d, 0);
    expect(distM(loc.lat, loc.lon, la, lo), lessThan(2.0));
  });
}
