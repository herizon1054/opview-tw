// 慣導（ins_fuser.dart / ins_service.dart）與排序（pose.dart MonoGate）測試，2026-12-17
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/impl/cereal_adapter.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/osm/ins_fuser.dart';
import 'package:opview/services/osm/ins_service.dart';
import 'package:opview/services/osm/pose.dart';

final _ref = EnuFrame(25.0, 121.5, 20.0);

/// 往北直行模擬：[v] m/s、坡度 [pitch]（rad），每 0.05 秒一筆姿態；GPS 每秒一筆，[gpsUntil] 秒後斷訊；
/// GPS 報的是 [gpsDelay] 秒前的真實位置（收到時間 = 現在）；[latency] = 告訴濾波器的延遲；[altFrozenAfter] 秒後高度不再給
({InsFuser f, double trueN, double trueU}) _sim({double v = 15, double pitch = 0, double seconds = 30, double gpsUntil = 1e9,
    double gpsDelay = 0, double latency = 0, double altFrozenAfter = 1e9}) {
  final f = InsFuser();
  double n(double t) => v * math.cos(pitch) * t;
  double u(double t) => v * math.sin(pitch) * t;
  void gps(double t) {
    final tm = math.max(0.0, t - gpsDelay);
    final g = _ref.toGeo(0, n(tm), u(tm));
    f.updateGps(InsGps(t: t, latency: latency, lat: g.$1, lon: g.$2, alt: t > altFrozenAfter ? null : g.$3,
        hAcc: 3, vAcc: 2, bearingDeg: 0, bearingAcc: 2, speed: v, speedAcc: 0.3));
  }
  gps(0);
  for (var k = 1; k <= (seconds * 20).round(); k++) {
    final t = k * 0.05;
    f.predict(t, wx: 0, wy: 0, wz: 0, roll: 0, pitch: pitch, yaw: 0, valid: true, car: InsCar(vEgo: v));
    if (k % 20 == 0 && t <= gpsUntil) gps(t);
  }
  return (f: f, trueN: n(seconds), trueU: u(seconds));
}

void main() {
  group('EnuFrame', () {
    test('經緯度 ↔ ENU 來回一致', () {
      final g = _ref.toGeo(1234.5, -876.5, 12.25);
      final e = _ref.toEnu(g.$1, g.$2, g.$3);
      expect(e.$1, closeTo(1234.5, 1e-4));
      expect(e.$2, closeTo(-876.5, 1e-4));
      expect(e.$3, closeTo(12.25, 1e-4));
    });
  });

  group('InsFuser', () {
    test('Joseph 更新縮小變異數、拉向量測', () {
      final f = InsFuser();
      final (x, p) = InsFuser.joseph(f.x, f.p, [List.filled(9, 0.0)..[iU] = 1], [10], [4]);
      expect(x[iU], closeTo(10 * 1e4 / (1e4 + 4), 1e-6));
      expect(p[iU * 9 + iU], lessThan(4.01));
    });

    test('GPS 斷訊 20 秒：靠角速度與車速推算，位置誤差 < 3 m', () {
      final r = _sim(seconds: 50, gpsUntil: 30);
      final s = r.f.state(50)!;
      final e = _ref.toEnu(s.lat, s.lon, s.alt);
      expect(s.valid, isTrue);
      expect(s.dropoutS, closeTo(20, 0.1));
      expect((e.$2 - r.trueN).abs(), lessThan(3));
      expect(e.$1.abs(), lessThan(3));
    });

    test('上坡 3%、GPS 高度凍住：高度照坡度推算，15 秒高度變化 ≈ 6.7 m', () {
      final pitch = math.atan(0.03);
      final r = _sim(pitch: pitch, seconds: 40, altFrozenAfter: 10);
      final s = r.f.state(40)!;
      expect(s.u, closeTo(r.trueU, 1.0));
      expect(s.d15, closeTo(15 * 15 * math.sin(pitch), 0.5));
      expect(s.gradePct, closeTo(3, 0.3));
    });

    test('延遲補正：GPS 晚 0.5 秒，告訴濾波器延遲 → 位置不落後；不告訴 → 落後約 v × 延遲', () {
      final ok = _sim(seconds: 30, gpsDelay: 0.5, latency: 0.5);
      final bad = _sim(seconds: 30, gpsDelay: 0.5, latency: 0);
      double err(({InsFuser f, double trueN, double trueU}) r) {
        final s = r.f.state(30)!;
        return _ref.toEnu(s.lat, s.lon, s.alt).$2 - r.trueN;
      }
      expect(err(ok).abs(), lessThan(1.0));
      expect(err(bad), lessThan(-4.0));
    });

    test('輸出往後推算到現在（姿態傳輸延遲）', () {
      final r = _sim(seconds: 10);
      final s0 = r.f.state(10)!, s1 = r.f.state(10.2)!;
      final d = _ref.toEnu(s1.lat, s1.lon, s1.alt).$2 - _ref.toEnu(s0.lat, s0.lon, s0.alt).$2;
      expect(d, closeTo(15 * 0.2, 0.05));
      expect(s1.extS, closeTo(0.2, 1e-9));
      expect(r.f.state(15)!.extS, 1.0); // 最多推 1 秒
    });

    test('外參俯仰：同 openpilot（ned_from_calib = ned_from_device · device_from_calib），小角度時相加', () {
      final f = InsFuser()..setCalib(0, 2 * math.pi / 180, 0);
      expect(f.carPitch(0, -2 * math.pi / 180, 0), closeTo(0, 1e-9));
      expect(f.carPitch(0, 1 * math.pi / 180, 0), closeTo(3 * math.pi / 180, 1e-9));
    });

    test('偏差 > 100 m → 直接重設到 GPS', () {
      final r = _sim(seconds: 5);
      final g = _ref.toGeo(300, 75, 0);
      expect(r.f.updateGps(InsGps(t: 5.05, latency: 0, lat: g.$1, lon: g.$2, alt: g.$3, hAcc: 3)), 'reset');
    });
  });

  group('選層用的 15 秒高度變化（voteD15）', () {
    test('上坡 3%：15 秒後 ok、約 +6.7 m；之前 short；姿態停了 stale；中斷 / 重置後重來', () {
      final pitch = math.atan(0.03);
      final r = _sim(pitch: pitch, seconds: 20);
      final (d, why) = r.f.voteD15(20.0);
      expect(why, 'ok');
      expect(d!, closeTo(15 * math.sin(pitch) * 15, 0.5));
      expect(r.f.voteD15(20.6).$2, 'stale'); // 姿態 0.6 秒沒進來
      expect(_sim(pitch: pitch, seconds: 8).f.voteD15(8.0).$2, 'short');
      r.f.onGap(2);
      expect(r.f.voteD15(22.0).$2, 'stale');
      r.f.predict(22.0, pitch: pitch, valid: true, car: const InsCar(vEgo: 15));
      expect(r.f.voteD15(22.0).$2, 'short');
      r.f.reset();
      expect(r.f.voteD15(22.0).$2, 'no_init');
    });
    test('15 秒窗內有姿態不可用 → pose_bad（值照給）；滑出窗之後恢復 ok', () {
      final r = _sim(pitch: 0.03, seconds: 20);
      r.f.predict(20.05, valid: false, car: const InsCar(vEgo: 15));
      final (d, why) = r.f.voteD15(20.05);
      expect([why, d != null], ['pose_bad', true]);
      for (var k = 1; k <= 320; k++) {
        r.f.predict(20.05 + k * 0.05, wx: 0, wy: 0, wz: 0, roll: 0, pitch: 0.03, yaw: 0, valid: true, car: const InsCar(vEgo: 15));
      }
      expect(r.f.voteD15(20.05 + 320 * 0.05).$2, 'ok');
    });
    test('InsService：沒有 comma 時間 → no_pose', () {
      PoseService.instance.reset();
      InsService.instance.reset();
      expect(InsService.instance.heightD15(), (null, 'no_pose'));
    });
  });

  group('MonoGate（排序）', () {
    test('重複 / 亂序丟掉、估算掉包、中斷、comma 重開機', () {
      final g = MonoGate(nominalS: 0.05);
      const s = 1000000000;
      expect(g.check(10 * s), 'first');
      expect(g.check(10 * s + 50000000), 'ok');
      expect(g.check(10 * s + 50000000), 'dup');
      expect(g.check(10 * s + 20000000), 'ooo');
      expect(g.check(10 * s + 200000000), 'ok'); // 掉了 2 筆
      expect(g.check(12 * s), 'gap');
      expect(g.check(1 * s), 'jump');
      expect(g.log(), {'ok': 5, 'dup': 1, 'ooo': 1, 'drop': 2, 'gap': 1, 'jump': 1});
    });
  });

  group('InsService', () {
    setUp(() {
      PoseService.instance.reset();
      InsService.instance.reset();
    });

    test('carState 重複 / 亂序丟掉，姿態時間點的車速內插', () {
      final ins = InsService.instance;
      ins.onCarState(1000000000, {'vEgo': 10.0});
      ins.onCarState(1100000000, {'vEgo': 12.0});
      ins.onCarState(1100000000, {'vEgo': 99.0});
      ins.onCarState(1050000000, {'vEgo': 99.0});
      expect(ins.carGate.log(), {'ok': 2, 'dup': 1, 'ooo': 1});
      expect(ins.carAt(1050000000)!.vEgo, closeTo(11.0, 1e-9));
      expect(ins.carAt(1500000000)!.vEgo, 12.0);
      expect(ins.carAt(2200000000), isNull); // 超過 1 秒沒有 carState
      expect(ins.carAt(950000000)!.vEgo, 10.0); // 稍早 0.05 秒：用第一筆
    });

    test('CerealAdapter：carState / 姿態進慣導，重複的姿態不推算', () {
      final a = CerealAdapter(), st = UIState();
      String msg(String type, int mono, String data) => '{"type":"$type","logMonoTime":$mono,"valid":true,"data":$data}';
      const pose = '{"orientationNED":{"x":0,"y":0,"z":0,"valid":true},"velocityDevice":{"x":10,"y":0,"z":0,"valid":true},'
          '"angularVelocityDevice":{"x":0,"y":0,"z":0,"valid":true},"inputsOK":true,"sensorsOK":true,"posenetOK":true}';
      a.apply(st, msg('carState', 1000000000, '{"vEgo":10.0,"standstill":false}'));
      a.apply(st, msg('livePose', 1010000000, pose));
      a.apply(st, msg('livePose', 1010000000, pose));
      a.apply(st, msg('carState', 1040000000, '{"vEgo":10.0,"standstill":false}'));
      a.apply(st, msg('livePose', 1060000000, pose));
      expect(InsService.instance.predicts, 2);
      expect(PoseService.instance.gate.log(), {'ok': 2, 'dup': 1});
      expect(PoseService.instance.commaNowS(), isNotNull);
    });

    test('GPS：還沒有 comma 時間不用；高度凍住不用高度；行進中位置凍住、高度也凍住 → 整筆不用', () {
      final ins = InsService.instance;
      expect(ins.onGps(lat: 25, lon: 121.5, alt: 30, acc: 3, ageS: 0.1), 'no_clock');
      PoseService.instance.apply('livePose', {'inputsOK': true, 'sensorsOK': true}, logMonoTime: 1000000000, arrivalUs: 5000000);
      expect(ins.onGps(lat: 25, lon: 121.5, alt: 30, acc: 3, ageS: 0.1, heading: 0, headingAcc: 2, speed: 10, arrivalUs: 5100000), 'init');
      expect(ins.onGps(lat: 25.0001, lon: 121.5, alt: 30, acc: 3, ageS: 0.1, arrivalUs: 6100000), 'ok');
      expect(ins.altFrozen, isTrue);
      ins.fuser.lastSpeed = 10;
      expect(ins.onGps(lat: 25.0001, lon: 121.5, alt: 30, acc: 3, ageS: 0.1, arrivalUs: 7100000), 'frozen');
      expect(ins.onGps(lat: 25.0002, lon: 121.5, alt: 31, acc: 3, ageS: 2.5, arrivalUs: 8100000), 'stale');
      final log = ins.log();
      expect(log['frz'], containsPair('alt_n', 2));
      expect(log['gps'], containsPair('init', 1));
    });

    test('預設不用 GPS 高度：高度變異數不被 GPS 更新、log 不寫 alt', () {
      final ins = InsService.instance;
      PoseService.instance.apply('livePose', {'inputsOK': true, 'sensorsOK': true}, logMonoTime: 1000000000, arrivalUs: 5000000);
      expect(ins.onGps(lat: 25, lon: 121.5, alt: 30, acc: 3, altAcc: 2, ageS: 0.1, heading: 0, headingAcc: 2, speed: 10, arrivalUs: 5100000), 'init');
      expect(ins.onGps(lat: 25.0001, lon: 121.5, alt: 45, acc: 3, altAcc: 2, ageS: 0.1, arrivalUs: 6100000), 'ok');
      expect(ins.fuser.p[iU * 9 + iU], 1e4);
      expect(ins.fuser.x[iU], 0);
      final log = ins.log();
      expect(log['gps_alt'], isFalse);
      expect(log.containsKey('alt'), isFalse);
    });
  });
}
