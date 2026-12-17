import 'dart:math' as math;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/impl/cereal_adapter.dart';
import 'package:opview/services/osm/pose.dart';

void main() {
  group('PoseTrack.upVelocity', () {
    test('level car: no vertical speed', () {
      expect(PoseTrack.upVelocity(0, 0, 20, 0, 0), closeTo(0, 1e-9));
    });
    test('nose up 5 deg at 10 m/s forward: climbs ~0.87 m/s', () {
      expect(PoseTrack.upVelocity(5 * math.pi / 180, 0, 10, 0, 0), closeTo(0.8716, 1e-3));
    });
    test('device velocity already in device frame: z down counts as descending', () {
      expect(PoseTrack.upVelocity(0, 0, 0, 0, 1), closeTo(-1, 1e-9));
    });
  });

  group('PoseTrack integration', () {
    // 20 Hz，從 t0 開始，pitch 給定（rad），前進 [v] m/s
    void drive(PoseTrack tr, double t0, double secs, double pitch, {double v = 15, bool ok = true}) {
      for (var i = 0; i < (secs * 20).round(); i++) {
        final t = t0 + i / 20;
        tr.add(t: t, monoNs: (t * 1e9).round(), pitch: pitch, roll: 0, vx: v, vy: 0, vz: 0, ok: ok);
      }
    }

    test('flat road: d15 near zero', () {
      final tr = PoseTrack();
      drive(tr, 100, 20, 0);
      expect(tr.d15(119.95), closeTo(0, 1e-6));
      expect(tr.epoch, 0);
    });

    test('5% ramp for 15 s at 15 m/s: d15 about +11 m', () {
      final tr = PoseTrack();
      drive(tr, 100, 5, 0);
      drive(tr, 105, 16, math.atan(0.05));
      // 15 × 15 × sin(atan 0.05) ≈ 11.2 m
      expect(tr.d15(120.95), closeTo(11.2, 0.8));
    });

    test('invalid samples are not integrated and a long gap starts a new epoch', () {
      final tr = PoseTrack();
      drive(tr, 100, 5, 0.05);
      final before = tr.h(104.95)!;
      drive(tr, 105, 3, 0.05, ok: false);
      expect(tr.nOk, 100);
      expect(tr.lastOk, isFalse);
      drive(tr, 108, 2, 0.05);
      expect(tr.epoch, 1);
      expect(tr.h(109.95)!, lessThan(before));
    });

    test('stale data: h and d15 are null', () {
      final tr = PoseTrack();
      drive(tr, 100, 20, 0);
      expect(tr.h(130), isNull);
      expect(tr.d15(130), isNull);
    });
  });

  group('PoseService.apply', () {
    Map<String, dynamic> msg({double pitch = 0.05, bool valid = true, bool inputs = true}) => {
          'orientationNED': {'x': 0.0, 'y': pitch, 'z': 1.0, 'valid': valid},
          'velocityDevice': {'x': 20.0, 'y': 0.0, 'z': 0.0, 'valid': true},
          'inputsOK': inputs, 'sensorsOK': true, 'posenetOK': true,
        };

    setUp(() => PoseService.instance.reset());

    test('livePose and deviceMotion are parsed the same way', () {
      for (final type in ['livePose', 'deviceMotion']) {
        final ps = PoseService.instance..reset();
        ps.apply(type, msg(), logMonoTime: 1000000000, now: 10);
        ps.apply(type, msg(), logMonoTime: 1050000000, now: 10.05);
        expect(ps.service, type);
        expect(ps.track.lastOk, isTrue);
        expect(ps.track.pitchDeg, closeTo(2.865, 1e-3));
        expect(ps.track.vUp, closeTo(20 * math.sin(0.05), 1e-6));
        expect(ps.track.h(10.05), closeTo(20 * math.sin(0.05) * 0.05, 1e-6));
      }
    });

    test('not valid → not integrated', () {
      final ps = PoseService.instance;
      ps.apply('livePose', msg(inputs: false), logMonoTime: 1, now: 10);
      ps.apply('livePose', msg(valid: false), logMonoTime: 2, now: 10.05);
      expect(ps.track.nOk, 0);
      expect(ps.track.h(10.05), isNull);
    });

    test('missing fields do not throw', () {
      PoseService.instance.apply('livePose', <String, dynamic>{}, now: 10);
      expect(PoseService.instance.track.lastOk, isFalse);
    });
  });

  test('CerealAdapter routes livePose / deviceMotion to PoseService with logMonoTime', () {
    PoseService.instance.reset();
    final a = CerealAdapter();
    final state = UIState();
    for (final (i, type) in [(0, 'deviceMotion'), (1, 'deviceMotion')]) {
      a.apply(state, jsonEncode({
        'type': type, 'logMonoTime': 1000000000 + i * 50000000, 'valid': true,
        'data': {
          'orientationNED': {'x': 0.0, 'y': 0.0, 'z': 0.0, 'valid': true},
          'velocityDevice': {'x': 10.0, 'y': 0.0, 'z': -1.0, 'valid': true},
          'inputsOK': true, 'sensorsOK': true, 'posenetOK': true,
        },
      }));
    }
    expect(PoseService.instance.service, 'deviceMotion');
    expect(PoseService.instance.track.nOk, 2);
    expect(PoseService.instance.track.vUp, closeTo(1.0, 1e-9));
  });
}
