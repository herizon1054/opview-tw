// GPS 融合 EKF（2026-12-12，vehicle_ekf.dart）：座標轉換、推算、GPS 更新、靜止鎖定、斷訊、異常值、延遲補償、角度環繞
// 2026-12-13：車速比例 s（vEgo 比實際車速低幾 % 時不再固定落後 GPS）、低速不改 s
// 2026-12-13 轉彎修正：轉彎時 GPS 航向權重降低、5 m/s 以下不用 GPS 航向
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
    double gpsStopAt = double.infinity, int seed = 1, double egoScale = 1.0, double acc = 5}) {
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
        ekf.onGps(la, lo, acc, bearing, t, speedMs: v, ageSec: reportedAge);
      }
      nextGps += 1;
    }
    t += 0.1;
    d += v * 0.1;
    ekf.predict(v * egoScale, yawRate, t); // egoScale：comma vEgo 和實際車速的比例（輪速通常低 1～3%）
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
    // 精度好的大跳：2026-12-14 起也被馬氏距離擋（原本直接採用）；如果真的是推算漂掉了，連續 3 筆一樣重設到 GPS
    final (ekf2, t2, d2) = drive(v: 10, bearing: 0, secs: 10);
    final (la2, lo2) = offset(d2 + 40, 0);
    final g1 = ekf2.onGps(la2, lo2, 4, null, t2);
    expect(g1.accepted, isFalse);
    expect(g1.gated, isTrue);
    ekf2.onGps(la2, lo2, 4, null, t2 + 0.01);
    expect(ekf2.onGps(la2, lo2, 4, null, t2 + 0.02).reset, isTrue);
    // 關掉把關 = 原本的行為：採用
    final (ekf3, t3, d3) = drive(v: 10, bearing: 0, secs: 10, params: const EkfParams(outlierGateSigma: 0));
    final (la3, lo3) = offset(d3 + 40, 0);
    expect(ekf3.onGps(la3, lo3, 4, null, t3).accepted, isTrue);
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

  test('車速比例：vEgo 比實際低 3%（GPS 精度回報 10 m）→ s 收斂到約 1.03，位置不再固定落後', () {
    // 實車 12/12：vEgo 比 GPS 車速低約 1～3%，修正前 EKF 位置固定落後 GPS 3～8 m（國道 12～19 m）
    final (ekf, _, d) = drive(v: 25, bearing: 0, secs: 120, noise: 3, egoScale: 1 / 1.03, acc: 10);
    final loc = ekf.current()!;
    final (la, lo) = offset(d, 0);
    expect(ekf.speedScale, closeTo(1.03, 0.01));
    expect(loc.speedScale, closeTo(1.03, 0.01));
    expect(distM(loc.lat, loc.lon, la, lo), lessThan(2.0));
    // 不估比例（修正前的行為）：明顯落後
    final (ekf0, _, d0) = drive(v: 25, bearing: 0, secs: 120, noise: 3, egoScale: 1 / 1.03, acc: 10,
        params: const EkfParams(estimateScale: false));
    final loc0 = ekf0.current()!;
    final (la0, lo0) = offset(d0, 0);
    expect(distM(loc0.lat, loc0.lon, la0, lo0), greaterThan(5.0));
    expect(ekf0.speedScale, 1.0);
  });

  test('車速比例：低速（停車場 3 m/s）GPS 亂飄 ±8 m 不會把 s 拉歪', () {
    final (ekf, t0, d0) = drive(v: 20, bearing: 0, secs: 60, egoScale: 1 / 1.02, acc: 10);
    final s0 = ekf.speedScale;
    expect(s0, closeTo(1.02, 0.01));
    final rnd = math.Random(11);
    var t = t0, d = d0;
    for (var i = 0; i < 60; i++) {
      for (var k = 0; k < 10; k++) {
        t += 0.1;
        d += 3 * 0.1;
        ekf.predict(3 / 1.02, 0, t);
      }
      final (la, lo) = offset(d + (rnd.nextDouble() - .5) * 16, (rnd.nextDouble() - .5) * 20);
      ekf.onGps(la, lo, 10, null, t, speedMs: 3);
    }
    expect((ekf.speedScale - s0).abs(), lessThan(0.005));
  });

  test('車速比例：一直加減速、GPS 車速落後 0.8 秒 → 只在接近等速時用 GPS 車速，比例不會被延遲誤導', () {
    final ekf = VehicleEkf();
    var t = 0.0, d = 0.0;
    double speed(double t) => 15 + 6 * math.sin(t / 4); // 一直在加減速
    var next = 0.0;
    var used = 0, total = 0;
    while (t < 120) {
      if (t >= next - 1e-9) {
        final (la, lo) = offset(d, 0);
        // GPS 車速落後 0.8 秒，位置準
        final r = ekf.onGps(la, lo, 5, 0, t, speedMs: speed(math.max(0, t - 0.8)));
        if (r.speedUsed) used++;
        total++;
        next += 1;
      }
      t += 0.1;
      d += speed(t) * 0.1;
      ekf.predict(speed(t), 0, t);
    }
    expect(used, lessThan(total ~/ 3)); // 大部分時間在加減速：不用
    expect(ekf.speedScale, closeTo(1.0, 0.02));
  });

  test('車速比例：異常值重設後保留已估的 s', () {
    final (ekf, t, d) = drive(v: 20, bearing: 0, secs: 60, egoScale: 1 / 1.03, acc: 10);
    final s0 = ekf.speedScale;
    final (la, lo) = offset(d + 60, 90);
    ekf.onGps(la, lo, 30, null, t);
    ekf.onGps(la, lo, 30, null, t + 0.01);
    expect(ekf.onGps(la, lo, 30, null, t + 0.02).reset, isTrue);
    expect(ekf.speedScale, closeTo(s0, 1e-9));
  });
  test('轉彎修正：轉彎中 GPS 航向標準差 ×3，直線不變', () {
    final (ekf, t, d) = drive(v: 15, bearing: 0, secs: 10);
    final (la, lo) = offset(d, 0);
    final r1 = ekf.onGps(la, lo, 5, 0, t, speedMs: 15);
    expect(r1.turning, isFalse);
    expect(r1.headingSigmaDeg, closeTo(10, 1e-6)); // 沒有 headingAccuracy → 預設 10°
    for (var i = 1; i <= 10; i++) {
      ekf.predict(15, 0.2, t + i * 0.1);
    }
    final r2 = ekf.onGps(la, lo, 5, 0, t + 1.0, speedMs: 15);
    expect(r2.turning, isTrue);
    expect(r2.headingSigmaDeg, closeTo(30, 1e-6));
  });

  test('轉彎修正：一直轉彎、GPS 航向延遲 1 秒 → 航向誤差比修正前小', () {
    double run(EkfParams params) {
      final ekf = VehicleEkf(params: params);
      const v = 12.0, w = 0.15; // 右轉 0.15 rad/s（約 70 m 半徑）
      final g = GeoConverter(lat0, lon0);
      var t = 0.0, x = 0.0, y = 0.0, th = 0.0, nextGps = 0.0;
      final hist = <(double, double)>[]; // (t, 航向)
      var maxErr = 0.0;
      while (t < 30 - 1e-9) {
        hist.add((t, th));
        if (t >= nextGps - 1e-9) {
          final (la, lo) = g.toLatLon(x, y);
          // GPS bearing 是 1 秒前的航向
          final lagTh = hist.lastWhere((h) => h.$1 <= t - 1.0 + 1e-9, orElse: () => hist.first).$2;
          ekf.onGps(la, lo, 5, lagTh * 180 / math.pi % 360, t, speedMs: v);
          nextGps += 1;
        }
        t += 0.1;
        x += v * math.sin(th) * 0.1;
        y += v * math.cos(th) * 0.1;
        th += w * 0.1;
        final loc = ekf.predict(v, w, t)!;
        if (t > 5) {
          var e = (loc.bearingDeg - th * 180 / math.pi) % 360;
          if (e > 180) e -= 360;
          maxErr = math.max(maxErr, e.abs());
        }
      }
      return maxErr;
    }
    final before = run(const EkfParams(turnSigmaMult: 1));
    final after = run(const EkfParams());
    expect(after, lessThan(before * 0.6));
    expect(after, lessThan(3.0));
  });

  test('轉彎修正：5 m/s 以下不用 GPS 航向', () {
    final ekf = VehicleEkf();
    final (la, lo) = offset(0, 0);
    ekf.predict(4, 0, 0);
    ekf.onGps(la, lo, 5, 90, 0.05, speedMs: 4);
    final (la2, lo2) = offset(4, 0);
    ekf.predict(4, 0, 1.0);
    final r = ekf.onGps(la2, lo2, 5, 90, 1.0, speedMs: 4);
    expect(r.headingUsed, isFalse);
    expect(ekf.headingValid, isFalse);
  });

  FusedLocation fl({double pos = 2, double hd = 3, bool ok = true}) =>
      FusedLocation(25, 121, 90, 10, 0, posStdM: pos, headingStdDeg: hd, headingValid: ok);

  test('來源切換：沒輸出、剛初始化、航向未校正都用 GPS（不等連續筆數）', () {
    final s = EkfSourceSelector();
    expect(s.update(fl(), 10), isFalse);
    expect(s.update(fl(), 10), isTrue); // 連續 2 筆可靠才切
    expect(s.update(null, 10), isFalse);
    expect(s.why == 'none', isTrue);
    s.update(fl(), 10);
    expect(s.update(fl(), 10), isTrue);
    expect(s.update(fl(), 1.0), isFalse);
    expect(s.why == 'init', isTrue);
    s.update(fl(), 10);
    expect(s.update(fl(), 10), isTrue);
    expect(s.update(fl(ok: false), 10), isFalse);
    expect(s.why == 'hd', isTrue);
  });

  test('來源切換：進出門檻不同（遲滯）＋連續 2 筆', () {
    final s = EkfSourceSelector();
    expect(s.update(fl(pos: 6), 10), isFalse); // 進 EKF 要 <= 5 m
    expect(s.why == 'pos_std', isTrue);
    expect(s.update(fl(pos: 4), 10), isFalse); // 第 1 筆可靠：還在等
    expect(s.why == 'ok', isTrue);
    expect(s.update(fl(pos: 4), 10), isTrue);
    expect(s.update(fl(pos: 7, hd: 11), 10), isTrue); // 已在 EKF：8 m / 12° 內不退
    expect(s.update(fl(pos: 9), 10), isTrue); // 超標第 1 筆：還不退
    expect(s.why == 'pos_std', isTrue);
    expect(s.update(fl(pos: 9), 10), isFalse); // 連續第 2 筆：退回
    expect(s.update(fl(pos: 7), 10), isFalse); // 退回後要再 <= 5 m
    expect(s.update(fl(pos: 5), 10), isFalse);
    expect(s.update(fl(pos: 5), 10), isTrue);
    expect(s.update(fl(hd: 13), 10), isTrue);
    expect(s.update(fl(), 10), isTrue); // 超標只有 1 筆，中間恢復 → 重新計數
    expect(s.update(fl(hd: 13), 10), isTrue);
    expect(s.update(fl(hd: 13), 10), isFalse);
    expect(s.why == 'hd_std', isTrue);
  });

  test('來源切換：和 GPS 差太遠不切到 EKF；在用 EKF 時差 > 25 m 或 GPS 被當異常值才退回', () {
    final s = EkfSourceSelector();
    expect(s.update(fl(), 10, gpsDiffM: 16), isFalse); // 標準差很小但和 GPS 差 16 m（> 15）
    expect(s.update(fl(), 10, gpsDiffM: 16), isFalse);
    expect(s.why == 'gps_diff', isTrue);
    expect(s.update(fl(pos: 6, hd: 3), 10, gpsDiffM: 16), isFalse); // 標準差 6 m 也還是超過進入門檻
    s.update(fl(), 10, gpsDiffM: 3);
    expect(s.update(fl(), 10, gpsDiffM: 3), isTrue);
    expect(s.update(fl(), 10, gpsDiffM: 20), isTrue); // 在用 EKF：25 m 內不退
    s.update(fl(), 10, gpsDiffM: 30);
    expect(s.update(fl(), 10, gpsDiffM: 30), isFalse);
    expect(s.why == 'gps_diff', isTrue);
    s.update(fl(), 10, gpsDiffM: 3);
    expect(s.update(fl(), 10, gpsDiffM: 3), isTrue);
    s.update(fl(), 10, gpsRejected: true);
    expect(s.update(fl(), 10, gpsRejected: true), isFalse);
    expect(s.why == 'gps_rej', isTrue);
    // 位置標準差大時門檻放寬到 3σ（σ 7 m → 21 m；但 σ 7 已超過進入門檻 5 m，所以只在留在 EKF 時用得到）
    final s2 = EkfSourceSelector();
    s2.update(fl(), 10);
    s2.update(fl(), 10);
    expect(s2.update(fl(pos: 7.9), 10, gpsDiffM: 23.5), isTrue); // max(25, 23.7)
  });

  test('來源切換：定位逾時立刻退回 GPS（stale），恢復後連續 2 筆才切回', () {
    final s = EkfSourceSelector();
    s.update(fl(), 10);
    expect(s.update(fl(), 10), isTrue);
    s.markStale();
    expect(s.useEkf, isFalse);
    expect(s.why == 'stale', isTrue);
    expect(s.update(fl(), 10), isFalse);
    expect(s.update(fl(), 10), isTrue);
  });

  test('來源切換：EKF 重設後先退回 GPS，3 秒後切回', () {
    final ekf = VehicleEkf();
    final s = EkfSourceSelector();
    var t = 0.0;
    for (var i = 0; i <= 100; i++) {
      t = i * 0.1;
      ekf.predict(10, 0, t);
      if (i % 10 == 0) {
        final (la, lo) = offset(t * 10, 90);
        ekf.onGps(la, lo, 4, 90, t, speedMs: 10);
      }
      if (i % 10 == 0) s.update(ekf.current(t), ekf.secondsSinceInit(t));
    }
    expect(s.useEkf, isTrue);
    ekf.reset();
    final (la, lo) = offset(500, 90);
    ekf.onGps(la, lo, 4, 90, t + 0.1, speedMs: 10);
    expect(s.update(ekf.current(t + 0.2), ekf.secondsSinceInit(t + 0.2)), isFalse);
    expect(s.why == 'init' || s.why == 'hd', isTrue);
    final t0 = t + 0.1;
    var back = false;
    for (var i = 1; i <= 60; i++) {
      final tt = t0 + i * 0.1;
      ekf.predict(10, 0, tt);
      if (i % 10 == 0) {
        final (la2, lo2) = offset(500 + i * 0.1 * 10, 90);
        ekf.onGps(la2, lo2, 4, 90, tt, speedMs: 10);
        final u = s.update(ekf.current(tt), ekf.secondsSinceInit(tt));
        if (i * 0.1 < 3.0) expect(u, isFalse);
        if (u) back = true;
      }
    }
    expect(back, isTrue);
  });

  test('異常值：精度 9.9 m 的 50 m 跳點會被馬氏距離擋下（原本會採用）', () {
    VehicleEkf run(EkfParams prm) {
      final ekf = VehicleEkf(params: prm);
      for (var i = 0; i <= 200; i++) {
        final t = i * 0.1;
        ekf.predict(15, 0, t);
        if (i % 10 == 0) {
          final (la, lo) = offset(t * 15, 90);
          ekf.onGps(la, lo, 4, 90, t, speedMs: 15);
        }
      }
      return ekf;
    }
    final t = 20.1;
    final (la, lo) = offset(t * 15 + 50, 90); // 往前跳 50 m，精度回報 9.9 m
    final on = run(const EkfParams());
    on.predict(15, 0, t);
    final r = on.onGps(la, lo, 9.9, 90, t, speedMs: 15);
    expect(r.accepted, isFalse);
    expect(r.gated, isTrue);
    final off = run(const EkfParams(outlierGateSigma: 0));
    off.predict(15, 0, t);
    expect(off.onGps(la, lo, 9.9, 90, t, speedMs: 15).accepted, isTrue);
    // 正常雜訊（差 5 m）不擋
    final (la2, lo2) = offset(t * 15 + 5, 90);
    final ok = run(const EkfParams());
    ok.predict(15, 0, t);
    expect(ok.onGps(la2, lo2, 9.9, 90, t, speedMs: 15).accepted, isTrue);
  });

  test('異常值：靜止時 GPS 飄 20 m 不把關、不累積重設', () {
    final ekf = VehicleEkf();
    final (la, lo) = offset(0, 0);
    for (var i = 0; i <= 100; i++) {
      ekf.predict(0, 0, i * 0.1);
      if (i % 10 == 0) ekf.onGps(la, lo, 4, null, i * 0.1, speedMs: 0);
    }
    final (la2, lo2) = offset(20, 45);
    for (var k = 0; k < 4; k++) {
      final t = 10.1 + k;
      ekf.predict(0, 0, t);
      final r = ekf.onGps(la2, lo2, 6, null, t, speedMs: 0);
      expect(r.gated, isFalse);
      expect(r.reset, isFalse);
    }
  });

  test('太舊的定位（延遲 > 2 秒）不套用、不算異常值', () {
    final ekf = VehicleEkf();
    final (la, lo) = offset(0, 90);
    ekf.predict(10, 0, 0);
    ekf.onGps(la, lo, 4, 90, 0.05, speedMs: 10);
    final (la2, lo2) = offset(200, 90);
    ekf.predict(10, 0, 1.0);
    final before = ekf.current(1.0)!;
    final r = ekf.onGps(la2, lo2, 4, 90, 1.0, speedMs: 10, ageSec: 2.5);
    expect(r.stale, isTrue);
    expect(r.accepted, isFalse);
    final after = ekf.current(1.0)!;
    expect(distM(before.lat, before.lon, after.lat, after.lon), lessThan(0.01));
  });

  test('高速中啟動＋額外延遲 0.8 秒：不會一直被擋、一直重設（2026-12-25 台61 96 km/h）', () {
    for (final yaw in [0.0, 0.03]) {
      final ekf = VehicleEkf()..extraLagSec = 0.79;
      const v = 26.7;
      final g = GeoConverter(lat0, lon0);
      final track = <(double, double, double)>[]; // 每 0.1 秒的真實 x, y, 航向
      var x = 0.0, y = 0.0, th = 0.0, resets = 0, rejects = 0;
      for (var i = 0; i <= 300; i++) {
        track.add((x, y, th));
        ekf.predict(v, yaw, i * 0.1);
        if (i >= 10 && i % 10 == 0) {
          final (gx, gy, gth) = track[i - 8];
          final (la, lo) = g.toLatLon(gx, gy);
          final r = ekf.onGps(la, lo, 3.2, (gth * 180 / math.pi) % 360, i * 0.1, speedMs: v);
          if (r.reset) resets++;
          if (r.gated) rejects++;
        }
        x += v * math.sin(th) * 0.1;
        y += v * math.cos(th) * 0.1;
        th += yaw * 0.1;
      }
      expect(resets, 0);
      expect(rejects, 0);
      final loc = ekf.current()!;
      final (tx, ty, _) = track.last;
      final (la, lo) = g.toLatLon(tx, ty);
      expect(distM(loc.lat, loc.lon, la, lo), lessThan(3));
    }
  });

  test('重設時也補延遲：推算漂掉 60 m → 3 筆後重設，下一筆就正常採用', () {
    final ekf = VehicleEkf()..extraLagSec = 0.79;
    const v = 26.7;
    final res = <EkfGpsResult>[];
    for (var i = 0; i <= 200; i++) {
      ekf.predict(v, 0, i * 0.1);
      if (i >= 10 && i % 10 == 0) {
        final (la, lo) = offset(v * (i - 8) * 0.1 + (i >= 100 ? 60 : 0), 0);
        res.add(ekf.onGps(la, lo, 3.2, 0, i * 0.1, speedMs: v));
      }
    }
    expect(res.where((r) => r.reset).length, 1);
    expect(res.skip(12).every((r) => r.accepted && !r.reset), isTrue);
  });

  test('倒車：車速傳負值 → 位置往車頭反方向退、航向不變；反向的 GPS 航向不採用（2026-12-25 停車場）', () {
    final ekf = VehicleEkf();
    final (la, lo) = offset(0, 0);
    ekf.onGps(la, lo, 3, 0, 0, speedMs: 6); // 車頭朝北
    var t = 0.0;
    for (var i = 0; i < 100; i++) {
      t += 0.1;
      ekf.predict(-1.5, 0, t);
    }
    final loc = ekf.current()!;
    final (tx, ty) = offset(-15, 0);
    expect(distM(loc.lat, loc.lon, tx, ty), lessThan(0.5));
    expect(loc.speedMs, greaterThan(0));
    for (var i = 0; i < 30; i++) {
      t += 0.1;
      ekf.predict(-6, 0, t);
      if (i % 10 == 9) {
        final (gx, gy) = offset(-15 - 0.6 * (i + 1), 0);
        final r = ekf.onGps(gx, gy, 3, 180, t, speedMs: 6);
        expect(r.accepted, isTrue);
        expect(r.headingUsed, isFalse);
      }
    }
    final hd = ekf.current()!.bearingDeg;
    expect(math.min(hd, 360 - hd), lessThan(1));
  });

  test('倒車轉彎：角速度照樣積分（後退 1.5 m/s、0.1 rad/s 走 5 秒 → 航向 +28.6°，位置在後方）', () {
    final ekf = VehicleEkf();
    final (la, lo) = offset(0, 0);
    ekf.onGps(la, lo, 3, 0, 0, speedMs: 6);
    for (var i = 1; i <= 50; i++) {
      ekf.predict(-1.5, 0.1, i * 0.1);
    }
    final loc = ekf.current()!;
    expect(loc.bearingDeg, closeTo(28.6, 0.5));
    expect(loc.lat, lessThan(lat0));
  });

  test('倒車後航向偏 40°：標準差放大，前進約 25 m 就靠 GPS 位置拉回 10° 內，不用重設', () {
    final ekf = VehicleEkf();
    final (la, lo) = offset(0, 0);
    ekf.onGps(la, lo, 3, 40, 0, speedMs: 6); // EKF 以為朝 40°，實際朝北
    var t = 0.0, d = 0.0;
    for (var i = 0; i < 20; i++) {
      t += 0.1;
      d -= 0.05;
      ekf.predict(-0.5, 0, t);
    }
    expect(ekf.current()!.headingStdDeg, greaterThanOrEqualTo(29.9));
    for (var i = 1; i <= 100; i++) {
      t += 0.1;
      d += 0.25;
      ekf.predict(2.5, 0, t);
      if (i % 10 == 0) {
        final (gx, gy) = offset(d, 0);
        expect(ekf.onGps(gx, gy, 3, null, t, speedMs: 2.5).accepted, isTrue);
      }
    }
    final hd = ekf.current()!.bearingDeg;
    expect(math.min(hd, 360 - hd), lessThan(10));
  });
}
