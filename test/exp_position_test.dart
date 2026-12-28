// 動態 E2E 道路比對的位置來源（2026-12-14，v2.1.1，exp_position.dart）：EKF / GPS 切換、定位逾時、時間戳、切換瞬間的跳動
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/vehicle_ekf.dart';
import 'package:opview/services/osm/exp_position.dart';

const lat0 = 24.08, lon0 = 120.54;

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

/// 直線往東 15 m/s 開，每秒一筆 GPS（雜訊 ±2 m）；[gpsBias] 回傳某秒 GPS 額外往前偏多少公尺（模擬多路徑跳點），
/// [gap] 回傳那一秒有沒有 GPS（模擬斷訊）。回傳每一筆的結果
List<({double t, ExpPosition pos, double gpsLat, double gpsLon, bool useEkf, String why})> drive(
    {double seconds = 60, double Function(int s)? gpsBias, bool Function(int s)? gap, double acc = 4}) {
  final ekf = VehicleEkf();
  final picker = ExpPositionPicker();
  final rnd = math.Random(7);
  final out = <({double t, ExpPosition pos, double gpsLat, double gpsLon, bool useEkf, String why})>[];
  double lastFix = double.negativeInfinity;
  for (var i = 0; i <= seconds * 10; i++) {
    final t = i * 0.1;
    ekf.predict(15, 0, t);
    picker.tick(t - lastFix);
    if (i % 10 != 0) continue;
    final s = i ~/ 10;
    if (gap != null && gap(s)) continue;
    final d = t * 15 + (rnd.nextDouble() - .5) * 4 + (gpsBias?.call(s) ?? 0);
    final (la, lo) = offset(d, 90);
    final r = ekf.onGps(la, lo, acc, 90, t, speedMs: 15);
    lastFix = t;
    final pos = picker.pick(
        ekf: ekf.current(t), sinceInitSec: ekf.secondsSinceInit(t), gps: r,
        gpsLat: la, gpsLon: lo, gpsHeadingDeg: 90, odo: t * 15, speedMs: 15, fixAgeSec: 0);
    out.add((t: t, pos: pos, gpsLat: la, gpsLon: lo, useEkf: picker.useEkf, why: picker.why));
  }
  return out;
}

void main() {
  test('正常行駛：暖機後切到 EKF，之後一直用 EKF', () {
    final r = drive();
    final firstEkf = r.indexWhere((e) => e.useEkf);
    expect(firstEkf >= 4, isTrue); // 暖機 3 秒＋連續 2 筆
    expect(r.skip(firstEkf).every((e) => e.useEkf), isTrue);
    expect(r[firstEkf].pos.fromEkf, isTrue);
  });

  test('切換瞬間：用 EKF 時和當筆 GPS 差不超過 25 m，從 GPS 切到 EKF 那一筆不超過 15 m', () {
    // 第 20～29 秒 GPS 往前偏 40 m（精度回報 4 m），之後恢復
    final r = drive(seconds: 80, gpsBias: (s) => s >= 20 && s < 30 ? 40.0 : 0.0);
    // 跳點那一筆 EKF 擋下、還在用 EKF（GPS 才是錯的那個）；超過 25 m 最多連續 1 筆（連續 2 筆就退回 GPS）
    var switches = 0, far = 0;
    for (var i = 0; i < r.length; i++) {
      final e = r[i];
      if (!e.pos.fromEkf) {
        far = 0;
        continue;
      }
      final d = distM(e.pos.lat, e.pos.lon, e.gpsLat, e.gpsLon);
      far = d > 25 ? far + 1 : 0;
      expect(far <= 1, isTrue);
      if (i > 0 && !r[i - 1].pos.fromEkf) {
        switches++;
        expect(d, lessThanOrEqualTo(15.0));
      }
    }
    expect(switches >= 2, isTrue); // 跳點期間退回 GPS、恢復後切回 EKF
    expect(r.any((e) => e.t >= 20 && e.t < 30 && !e.useEkf), isTrue);
    expect(r.last.useEkf, isTrue);
  });

  test('GPS 斷訊：超過 3 秒立刻標成 GPS / stale，恢復後連續 2 筆才切回', () {
    final ekf = VehicleEkf();
    final picker = ExpPositionPicker();
    var lastFix = double.negativeInfinity;
    String? whyInGap;
    bool? ekfInGap;
    for (var i = 0; i <= 400; i++) {
      final t = i * 0.1;
      ekf.predict(15, 0, t);
      picker.tick(t - lastFix);
      if (t >= 24 && t < 24.05) {
        whyInGap = picker.why;
        ekfInGap = picker.useEkf;
      }
      if (i % 10 != 0) continue;
      final s = i ~/ 10;
      if (s >= 20 && s < 30) continue; // 斷訊 10 秒
      final (la, lo) = offset(t * 15, 90);
      final r = ekf.onGps(la, lo, 4, 90, t, speedMs: 15);
      lastFix = t;
      picker.pick(ekf: ekf.current(t), sinceInitSec: ekf.secondsSinceInit(t), gps: r,
          gpsLat: la, gpsLon: lo, gpsHeadingDeg: 90, odo: t * 15, speedMs: 15, fixAgeSec: 0);
      if (s == 30) expect(picker.useEkf, isFalse); // 恢復第 1 筆：還在等
      if (s == 31) expect(picker.useEkf, isTrue);
    }
    expect(whyInGap == 'stale', isTrue);
    expect(ekfInGap, isFalse);
  });

  test('時間戳：同一筆重送、時間倒退都跳過', () {
    final p = ExpPositionPicker();
    final t0 = DateTime(2026, 12, 14, 9);
    expect(p.acceptTimestamp(t0), isTrue);
    expect(p.acceptTimestamp(t0), isFalse);
    expect(p.acceptTimestamp(t0.subtract(const Duration(seconds: 1))), isFalse);
    expect(p.acceptTimestamp(t0.add(const Duration(seconds: 1))), isTrue);
    expect(p.oldFixes == 2, isTrue);
    p.reset();
    expect(p.acceptTimestamp(t0), isTrue);
  });

  test('里程基準：EKF 用現在的里程，GPS 扣掉定位年齡走的距離（最多 5 秒）', () {
    final p = ExpPositionPicker();
    final g = p.pick(ekf: null, sinceInitSec: double.infinity, gpsLat: 24, gpsLon: 120,
        gpsHeadingDeg: 90, odo: 100, speedMs: 10, fixAgeSec: 0.5);
    expect(g.fromEkf, isFalse);
    expect(g.odoAtFix, closeTo(95, 1e-9));
    final g2 = p.pick(ekf: null, sinceInitSec: double.infinity, gpsLat: 24, gpsLon: 120,
        gpsHeadingDeg: null, odo: 100, speedMs: 10, fixAgeSec: 9);
    expect(g2.odoAtFix, closeTo(50, 1e-9));
    expect(g2.headingDeg == null, isTrue);
    const loc = FusedLocation(24.1, 120.1, 370, 10, 0, posStdM: 2, headingStdDeg: 2, headingValid: true);
    p.pick(ekf: loc, sinceInitSec: 10, gpsLat: 24, gpsLon: 120, gpsHeadingDeg: 90, odo: 100, speedMs: 10, fixAgeSec: 0.5);
    final e = p.pick(ekf: loc, sinceInitSec: 10, gpsLat: 24, gpsLon: 120, gpsHeadingDeg: 90, odo: 100, speedMs: 10, fixAgeSec: 0.5);
    expect(e.fromEkf, isTrue);
    expect(e.odoAtFix, closeTo(100, 1e-9));
    expect(e.headingDeg!, closeTo(10, 1e-9));
    expect(e.lat, closeTo(24.1, 1e-12));
  });
}
