// 橫向 HUD（吉米 / BMW 經典 / 賓士經典）：投影標記的目標篩選、eGPU / 個性 / 裝置狀態解析、設定切換
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/selfdrive/ui/onroad/cluster_hud.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/viewer_settings.dart';
import 'golden/mock_ui_state.dart';

Map<String, dynamic> _lead(double d, double yRel, double prob, {bool radar = true}) =>
    {'present': true, 'dRel': d, 'yRel': yRel, 'vRel': 0.0, 'vLead': 20.0, 'modelProb': prob, 'radar': radar};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  UIState fresh() {
    final s = UIState()
      ..lastRadarAt = DateTime.now()
      ..lastModelAt = DateTime.now();
    return s;
  }

  test('leadOne is always marked, leadTwo needs vision prob >= 0.4', () {
    final s = fresh()
      ..leadOne = _lead(30, 0, 0.2)
      ..leadTwo = _lead(50, 3.5, 0.39);
    var t = clusterTargets(s);
    expect(t.map((e) => e.kind), [ClusterTargetKind.lead1]);
    s.leadTwo = _lead(50, 3.5, 0.4);
    t = clusterTargets(s);
    expect(t.map((e) => e.kind), [ClusterTargetKind.lead2, ClusterTargetKind.lead1]); // 遠的先畫
    expect(t.last.y, 0.0);
    expect(t.first.y, -3.5); // yRel（左正）取負號 → 模型座標（右正）：左側車道
  });

  test('vision leads >= 0.4 are marked unless they overlap a radar lead', () {
    final s = fresh()..leadOne = _lead(30, 0, 0.9);
    s.visionLeads
      ..add(const VisionLead(31.52, 0.2, 0.95))  // 與 leadOne 同一台（dRel 30）→ 不重複
      ..add(const VisionLead(21.52, -3.4, 0.55)) // 左側車道切入車 → 標記
      ..add(const VisionLead(60, 3.5, 0.39));    // 信心不足 → 不標記
    final t = clusterTargets(s);
    expect(t.length, 2);
    final v = t.firstWhere((e) => e.kind == ClusterTargetKind.vision);
    expect(v.d, closeTo(20.0, 1e-9)); // x − RADAR_TO_CAMERA
    expect(v.y, -3.4);
    expect(v.prob, 0.55);
  });

  test('stale sources are not marked', () {
    final old = DateTime.now().subtract(const Duration(seconds: 3));
    final s = UIState()
      ..lastRadarAt = old
      ..lastModelAt = old
      ..leadOne = _lead(30, 0, 0.9);
    s.visionLeads.add(const VisionLead(20, 0, 0.9));
    expect(clusterTargets(s), isEmpty);
  });

  test('deviceState opviewEgpu / stats and selfdriveState personality are parsed', () {
    final s = UIState();
    s.applyDeviceState({'deviceType': 'tici', 'started': true, 'memoryUsagePercent': 38,
      'cpuUsagePercent': [20, 30, 25, 21], 'maxTempC': 52.4,
      'opviewEgpu': {'present': true, 'active': true, 'loading': false, 'compiled': true}});
    expect(s.memoryUsagePercent, 38);
    expect(s.cpuUsagePercent, 24);
    expect(s.maxTempC, 52.4);
    expect(s.egpuSeen && s.egpuPresent && s.egpuActive, isTrue);
    expect(ClusterSnapshot.from(s, metric: true).egpuText, 'eGPU');

    s.applyDeviceState({'deviceType': 'tici'}); // 舊版 comma：沒有這些欄位
    expect(s.egpuSeen, isFalse);
    expect(s.memoryUsagePercent, isNull);
    expect(ClusterSnapshot.from(s, metric: true).egpuText, '--');

    s.applyDeviceState({'opviewEgpu': {'present': false, 'active': false}});
    expect(ClusterSnapshot.from(s, metric: true).egpuText, 'stock');

    s.applySelfdriveState({'enabled': true, 'personality': 'standard'});
    expect(ClusterSnapshot.from(s, metric: true).personalityText, 'std.');
    s.applySelfdriveState({'enabled': true, 'personality': 2});
    expect(s.personality, 'relaxed');
  });

  test('modelV2 leadsV3 are all kept for the HUD', () {
    final s = UIState();
    s.applyModelV2({'leadsV3': [
      {'prob': 0.9, 'x': [30.0, 32.0], 'y': [0.1, 0.1]},
      {'prob': 0.5, 'x': [20.0], 'y': [-3.0]},
      {'prob': 0.1, 'x': [], 'y': []}, // 沒有座標 → 略過
    ]});
    expect(s.visionLeads.length, 2);
    expect(s.visionLeads[1].x, 20.0);
    expect(s.visionLeadX, 30.0); // 近距離警示仍讀 leadsV3[0]
  });

  test('lateral accel from model path curvature (v² · 2y / x²), right positive', () {
    // v = 10 m/s → 取 x ≥ 10 m 的點：y = 0.5 → κ = 2·0.5/100 = 0.01 → a = 100 · 0.01 = 1.0 m/s²
    expect(clusterLatAccel(10, [0, 5, 10, 20], [0, .1, .5, 2]), closeTo(1.0, 1e-9));
    expect(clusterLatAccel(10, [0, 5, 10, 20], [0, -.1, -.5, -2]), closeTo(-1.0, 1e-9));
    expect(clusterLatAccel(2, [0, 10], [0, 1]), 0.0); // 低速視為 0
    expect(clusterLatAccel(10, [], []), 0.0);
    final s = UIState()..aEgo = 0.981;
    expect(ClusterSnapshot.from(s, metric: true).lonG, closeTo(.1, 1e-9));
  });

  test('gear letters', () {
    expect(clusterGear('park'), 'P');
    expect(clusterGear('drive'), 'D');
    expect(clusterGear('sport'), 'S');
    expect(clusterGear('unknown'), '-');
  });

  test('cycleLandscapeHud goes off → jimmy → bmw → benz → off', () {
    final settings = ViewerSettings();
    expect(settings.landscapeHud, LandscapeHud.off);
    expect(settings.cycleLandscapeHud(), LandscapeHud.jimmy);
    expect(settings.cycleLandscapeHud(), LandscapeHud.bmw);
    expect(settings.cycleLandscapeHud(), LandscapeHud.benz);
    expect(settings.cycleLandscapeHud(), LandscapeHud.off);
    settings.dispose();
  });

  for (final style in [LandscapeHud.jimmy, LandscapeHud.bmw, LandscapeHud.benz]) {
    testWidgets('landscape HUD ${style.name} renders without exceptions', (tester) async {
      tester.view.physicalSize = const Size(844, 385);
      tester.view.devicePixelRatio = 1;
      addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
      final settings = ViewerSettings()..landscapeHud = style;
      final state = createMockUIState()..modernOverlay = true;
      state.visionLeads.add(const VisionLead(25, -3.2, 0.6));
      await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(),
        home: AugmentedRoadView(uiState: state, settings: settings, onExit: () {})));
      expect(find.byType(ClusterHudView), findsOneWidget);
      expect(find.text('HUD ${landscapeHudShort(style)}'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      settings.dispose();
      state.dispose();
    });
  }

  testWidgets('portrait never uses the landscape HUD', (tester) async {
    tester.view.physicalSize = const Size(385, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
    final settings = ViewerSettings()..landscapeHud = LandscapeHud.benz;
    final state = createMockUIState()..modernOverlay = true;
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(),
      home: AugmentedRoadView(uiState: state, settings: settings, onExit: () {})));
    expect(find.byType(ClusterHudView), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
    state.dispose();
  });
}
