// 吉米三線道模型 + 車種辨識（v2.0.9）：地面投影、追蹤、雷達融合、畫面
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/common/transformations.dart';
import 'package:opview/selfdrive/ui/onroad/lane_model_view.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/object_detection.dart';
import 'golden/mock_ui_state.dart';

Map<String, dynamic> _lead(double d, double yRel, {double prob = .9, double a = 0}) =>
    {'present': true, 'dRel': d, 'yRel': yRel, 'vRel': 0.0, 'vLead': 20.0, 'aLeadK': a, 'modelProb': prob,
      'radar': true};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('groundPoint inverts the camera projection (flat ground, calibrated)', () {
    const cam = CameraConfig(1928, 1208, 2648.0);
    final view = matmul3x3(viewFrameFromDeviceFrame, rotFromEuler([0.0, 0.02, -0.01]));
    for (final (x, y) in [(10.0, 0.0), (30.0, -3.5), (60.0, 3.2)]) {
      // 地面點（z 向下 = 相機高度）投影到影像
      final p = matvec3(view, [x, y, heightInit]);
      final u = (cam.focalLength * p[0] / p[2] + cam.width / 2) / cam.width;
      final v = (cam.focalLength * p[1] / p[2] + cam.height / 2) / cam.height;
      final g = groundPoint(u, v, cam: cam, viewFromCalib: view, height: heightInit)!;
      expect(g.$1, closeTo(x, 1e-6));
      expect(g.$2, closeTo(y, 1e-6));
    }
    // 地平線以上沒有地面點
    expect(groundPoint(.5, .1, cam: cam, viewFromCalib: viewFrameFromDeviceFrame, height: heightInit), isNull);
  });

  test('tracker confirms after 2 hits, keeps class, expires after 1.2 s', () {
    final tr = ObjectTracker();
    final t0 = DateTime(2026, 11, 19, 12);
    tr.update([(RoadClass.truck, .6, 30.0, 3.4)], t0);
    expect(tr.alive(t0), isEmpty); // 只看到一次
    tr.update([(RoadClass.truck, .55, 31.0, 3.3), (RoadClass.car, .5, 31.0, 3.3)], t0.add(const Duration(milliseconds: 400)));
    final alive = tr.alive(t0.add(const Duration(milliseconds: 400)));
    expect(alive.length, 1);
    expect(alive.first.cls, RoadClass.truck);
    expect(alive.first.d, closeTo(30.5, 1e-9));
    expect(tr.tracks.length, 2); // 小車是新的追蹤（類別不同不配對）
    expect(tr.alive(t0.add(const Duration(milliseconds: 1700))), isEmpty);
  });

  test('radar lead takes the camera class when positions match; unmatched stays unknown', () {
    final now = DateTime.now();
    final s = UIState()
      ..lastRadarAt = now
      ..lastModelAt = now
      ..leadOne = _lead(40, 0.3, a: -2)       // 雷達前車（煞車中）
      ..leadTwo = _lead(25, -3.6);            // 右側車道（yRel 左正），沒有相機配對
    final cam = [
      CameraObject(1, RoadClass.bus, 43, -0.5, .7, now)..hits = 3,  // 與 leadOne 相符（40 m 門檻 10 m）
      CameraObject(2, RoadClass.person, 12, 4.0, .6, now)..hits = 2, // 行人：不融合，單獨顯示
    ];
    final scene = buildLaneScene(s, cam, now: now);
    expect(scene.map((o) => o.d).toList(), [40, 25, 12]); // 由遠到近
    final lead = scene.firstWhere((o) => o.kind == SceneKind.lead1);
    expect(lead.cls, RoadClass.bus);
    expect(lead.classified, isTrue);
    expect(lead.braking, isTrue);
    expect(lead.y, -0.3); // 雷達位置（yRel 左正 → 右正）
    expect(scene.firstWhere((o) => o.kind == SceneKind.lead2).cls, RoadClass.unknown);
    expect(scene.firstWhere((o) => o.kind == SceneKind.camera).cls, RoadClass.person);
  });

  test('camera vehicles snap to radar points within 40 m; moving radar-only points become unknown', () {
    final now = DateTime.now();
    final s = UIState()
      ..lastRadarAt = now
      ..lastModelAt = now
      ..vEgo = 10;
    s.applyRadarState({
      'leadOne': null,
      'opviewTracks': [
        [7, 31.0, -3.4, -2.0],  // 右車道（yRel 左正）
        [9, 18.0, 3.5, 3.0],    // 左車道，往前開（絕對速度 13 m/s）
        [11, 12.0, 6.5, -10.0], // 左側路邊靜止物（絕對速度 0、超出 ±6 m）→ 不畫
      ],
    });
    expect(s.radarPointsSeen, isTrue);
    expect(s.radarPoints.first.y, 3.4); // 取負號 → 右正
    final cam = [CameraObject(1, RoadClass.truck, 28.5, 2.6, .6, now)..hits = 2]; // 相機估 28.5 m（門檻 3.42 m）
    final scene = buildLaneScene(s, cam, now: now);
    final truck = scene.firstWhere((o) => o.cls == RoadClass.truck);
    expect(truck.d, 31.0);
    expect(truck.y, 3.4);
    expect(truck.radar, isTrue);
    final radarOnly = scene.where((o) => o.kind == SceneKind.radar).toList();
    expect(radarOnly.length, 1);
    expect(radarOnly.first.d, 18.0);
    expect(radarOnly.first.cls, RoadClass.unknown);
  });

  test('lane camera puts the horizon high and the ego car near the bottom', () {
    final cam = LaneCamera(const Size(500, 300));
    expect(cam.horizonY, closeTo(300 * .17, 1));
    final egoRear = cam.project(-4.4, 0, 0)!;
    expect(egoRear.dy, closeTo(300 * .90, 2));
    expect(cam.project(-40, 0, 0), isNull); // 攝影機後方
    // 右側目標畫在中線右邊、遠的比近的高
    final near = cam.project(10, 3.6, 0)!, far = cam.project(60, 3.6, 0)!;
    expect(near.dx, greaterThan(250));
    expect(far.dy, lessThan(near.dy));
    // 直向另一組視角：本車車尾約在 85% 以下（橫向參數只到約 60%）
    final p = LaneCamera(const Size(400, 780));
    expect(p.camBack, LaneCamera.portrait.back);
    expect(p.project(-4.4, 0, 0)!.dy, greaterThan(780 * .8));
    expect(p.horizonY, closeTo(780 * .18, 1));
  });

  testWidgets('lane model renders every class without exceptions', (tester) async {
    final state = createMockUIState()
      ..lastRadarAt = DateTime.now()
      ..lastModelAt = DateTime.now()
      ..leadOne = _lead(18, 0, a: -2)
      ..leftBlinker = true
      ..rightBlindspot = true;
    final now = DateTime.now();
    final objs = [
      for (final (i, c) in RoadClass.values.where((c) => c != RoadClass.unknown).indexed)
        CameraObject(i + 1, c, 25.0 + i * 8, i.isEven ? -3.6 : 3.6, .6, now)..hits = 2,
    ];
    await tester.pumpWidget(MaterialApp(home: Center(child: SizedBox(width: 420, height: 300,
      child: LaneModelView(state: state, stale: false, metric: true, cameraObjects: () => objs)))));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(MaterialApp(home: SizedBox(width: 420, height: 300,
      child: LaneModelView(state: state, stale: true, metric: false, cameraObjects: () => objs))));
    expect(tester.takeException(), isNull);
    state.dispose();
  });
}
