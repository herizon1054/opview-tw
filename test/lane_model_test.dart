// 吉米三線道模型 + 車種辨識（v2.0.9）：地面投影、追蹤、雷達融合、畫面
import 'dart:math' as math;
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

  test('tracker keeps one track when the class flickers and shows the class seen most', () {
    final tr = ObjectTracker();
    final t0 = DateTime(2026, 11, 20, 8);
    var t = t0;
    // 同一台車：小車、偶爾被認成貨車
    for (final c in [RoadClass.car, RoadClass.truck, RoadClass.car, RoadClass.car, RoadClass.truck]) {
      tr.update([(c, .6, 25.0, 0.2)], t);
      t = t.add(const Duration(milliseconds: 200));
    }
    expect(tr.tracks.length, 1);
    expect(tr.tracks.first.cls, RoadClass.car);
    // 行人不會配到車輛的追蹤
    tr.update([(RoadClass.person, .6, 25.0, 0.2)], t);
    expect(tr.tracks.length, 2);
  });

  test('vanishing point centers the medium-mode crop on the road ahead', () {
    final s = UIState();
    expect(vanishingPointX(s), .5); // 沒有校正資料：畫面正中央
    s
      ..calStatus = 'calibrated'
      ..rpyCalib.addAll([0.0, 0.0, 0.05]);
    final right = vanishingPointX(s);
    s.rpyCalib..clear()..addAll([0.0, 0.0, -0.05]);
    final left = vanishingPointX(s);
    // comma 朝左 / 右偏 0.05 rad：消失點偏離中央約 f·tan(0.05) / 寬 ≈ 6.9%，兩邊對稱
    expect((right - .5).abs(), closeTo(2648 * math.tan(.05) / 1928, .01));
    expect(right + left, closeTo(1.0, 1e-9));
  });

  test('class is corrected by estimated real height', () {
    expect(correctClassByHeight(RoadClass.truck, 1.7), RoadClass.car);   // 休旅車 / 皮卡被認成貨車
    expect(correctClassByHeight(RoadClass.bus, 2.2), RoadClass.truck);   // 廂型車被認成大客車
    expect(correctClassByHeight(RoadClass.bus, 3.1), RoadClass.bus);
    expect(correctClassByHeight(RoadClass.car, 3.2), RoadClass.truck);
    expect(correctClassByHeight(RoadClass.truck, 1.7, truncated: true), RoadClass.truck); // 框被畫面頂端截斷不修正
    expect(correctClassByHeight(RoadClass.motorcycle, 1.2), RoadClass.motorcycle);
  });

  test('radar lead takes the camera class when positions match; unmatched radar target is not drawn', () {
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
    expect(scene.map((o) => o.d).toList(), [40, 12]); // 由遠到近；leadTwo 只有雷達看到、相機沒辨識 → 不畫
    final lead = scene.firstWhere((o) => o.kind == SceneKind.lead1);
    expect(lead.cls, RoadClass.bus);
    expect(lead.classified, isTrue);
    expect(lead.braking, isTrue);
    expect(lead.y, -0.3); // 雷達位置（yRel 左正 → 右正）
    expect(scene.where((o) => o.kind == SceneKind.lead2), isEmpty);
    expect(scene.firstWhere((o) => o.kind == SceneKind.camera).cls, RoadClass.person);
  });

  test('camera vehicles snap to radar points within 40 m; radar-only points are not drawn', () {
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
    // 左車道往前開的雷達點（18 m）相機沒辨識 → 不畫；只剩配到雷達點的貨車
    expect(scene.length, 1);
    expect(scene.where((o) => o.kind == SceneKind.radar || o.cls == RoadClass.unknown), isEmpty);
  });

  test('lanes follow the model lane lines, not the planned path', () {
    final s = UIState();
    final xs = [for (var i = 0; i <= 20; i++) i * 5.0];
    // 本車偏右 0.6 m：左線 -2.4、右線 +1.2；左外線 -6.0；右外線機率太低 → 用右線 + 車道寬補
    final ys = [-6.0, -2.4, 1.2, 9.0];
    for (var i = 0; i < 4; i++) {
      s.laneLineX[i]..clear()..addAll(xs);
      s.laneLineY[i]..clear()..addAll([for (final _ in xs) ys[i]]);
    }
    s.laneLineProbs.setAll(0, [.8, .9, .9, .1]);
    double path(double d) => 1.5; // 規劃路徑偏到右邊（例如準備變換車道）：車道不能跟著位移
    final ln = laneLinesFrom(s, 3.6, path);
    expect(ln.fromModel, isTrue);
    expect(ln.l1(20), closeTo(-2.4, 1e-9));
    expect(ln.l2(20), closeTo(1.2, 1e-9));
    expect(ln.l0(20), closeTo(-6.0, 1e-9));
    expect(ln.l3(20), closeTo(1.2 + 3.6, 1e-9));
    // 右側車道中央（y ≈ 3.0）的車要落在右線和右外線之間
    expect(3.0 > ln.l2(20) && 3.0 < ln.l3(20), isTrue);
    // 外側線寬度不合理（左外線離左線 0.5 m）→ 改用車道寬
    s.laneLineY[0]..clear()..addAll([for (final _ in xs) -2.9]);
    expect(laneLinesFrom(s, 3.6, path).l0(20), closeTo(-2.4 - 3.6, 1e-9));
    // 4 條都看不到 → 退回模型路徑 ± 半個車道寬
    s.laneLineProbs.setAll(0, [0, 0, 0, 0]);
    final fb = laneLinesFrom(s, 3.6, path);
    expect(fb.fromModel, isFalse);
    expect(fb.l1(20), closeTo(1.5 - 1.8, 1e-9));
    expect(fb.l2(20), closeTo(1.5 + 1.8, 1e-9));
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
