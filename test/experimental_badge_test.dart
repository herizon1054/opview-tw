// 實驗模式圖示（openpilot HUD 圖案）：直向、橫向都在道路畫面右上角；關閉時不顯示
// 2026-12-18：只看動態E2E模式-OSM判定（UIState.osmE2E），實驗模式開關已取消
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/selfdrive/ui/onroad/experimental_badge.dart';
import 'package:opview/selfdrive/ui/onroad/tdx_marquee.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'golden/mock_ui_state.dart';

Future<void> _pump(WidgetTester tester, UIState state, {bool? osm}) async {
  await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(),
    home: AugmentedRoadView(uiState: state, onExit: () {})));
  await tester.pump();
  // AugmentedRoadView 建立時會依 OsmExpService 同步 osmE2E（測試沒開 OSM 判定 → false），之後再設定
  if (osm != null) {
    state.osmE2E = osm;
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(),
      home: AugmentedRoadView(uiState: state, onExit: () {})));
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final size in [const Size(844, 390), const Size(390, 844)]) {
    testWidgets('experimental badge at the top-right of the road view $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
      final state = createMockUIState()..modernOverlay = true;
      await _pump(tester, state, osm: true);
      expect(tester.takeException(), isNull);
      expect(find.byType(ExperimentalBadge), findsOneWidget);
      final r = tester.getRect(find.byType(ExperimentalBadge));
      // 直向、橫向都在右上角（同 openpilot HUD）
      expect(size.width - r.right, inInclusiveRange(0, 30), reason: '靠右');
      expect(r.top, lessThan(size.height > size.width ? 60 : 40), reason: '上方');
      // openpilot HUD 的實驗模式圖案
      expect(find.byWidgetPredicate((w) => w is Image && w.image is AssetImage &&
          (w.image as AssetImage).assetName == experimentalIconAsset), findsOneWidget);

      state.osmE2E = false;
      await _pump(tester, state);
      expect(find.byType(ExperimentalBadge), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      state.dispose();
    });

    testWidgets('badge follows the OSM decision (osmE2E) $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
      // 實驗模式開關開著也不顯示（開關已取消，不再依開關）
      final state = createMockUIState(experimentalMode: true)..modernOverlay = true;
      await _pump(tester, state);
      expect(find.byType(ExperimentalBadge), findsNothing);
      // OSM 判定要切實驗模式 → 出現
      state.osmE2E = true;
      await _pump(tester, state);
      expect(find.byType(ExperimentalBadge), findsOneWidget);
      // 交回 comma 判斷 → 消失
      state.osmE2E = false;
      await _pump(tester, state);
      expect(find.byType(ExperimentalBadge), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      state.dispose();
    });
  }

  // 直向：符號和上方跑馬燈警示列同一列；符號亮著時警示列畫到符號左邊就停，不覆蓋；符號沒亮時警示列照舊全寬
  testWidgets('portrait banner stops left of the badge and is full width without it', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
    final state = createMockUIState()..modernOverlay = true
      ..isConnected = true..autoHoldAvailable = true..autoHoldHolding = true; // 「AUTO HOLD 自動煞車維持中」警示列
    // 沒亮：警示列全寬（左右各 12 + 外框 6）
    await _pump(tester, state);
    expect(tester.takeException(), isNull);
    expect(find.byType(ExperimentalBadge), findsNothing);
    final full = tester.getRect(find.byType(TdxMarquee));
    expect(390 - full.right, closeTo(12 + 6, 1));
    // 亮：符號不往下排，和警示列同一列；警示列右緣在符號左邊
    await _pump(tester, state, osm: true);
    expect(tester.takeException(), isNull);
    final badge = tester.getRect(find.byType(ExperimentalBadge));
    final bar = tester.getRect(find.byType(TdxMarquee));
    expect(390 - badge.right, closeTo(12 + 6, 1));
    expect(badge.top, lessThan(30), reason: '不往下排');
    expect(badge.center.dy, closeTo(bar.center.dy, 2), reason: '和警示列垂直置中');
    expect(bar.right, lessThanOrEqualTo(badge.left - 4), reason: '警示列不覆蓋符號');
    expect(bar.left, closeTo(full.left, 1));
    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
  });

  testWidgets('portrait badge top-right margin (no event banner)', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
    final state = createMockUIState()..modernOverlay = true;
    await _pump(tester, state, osm: true);
    final r = tester.getRect(find.byType(ExperimentalBadge));
    expect(r.top, closeTo(6 + 8 + (16 * 2.2 - 34) / 2, 1)); // 外框 6 dp + 和警示列（上緣 8）垂直置中
    expect(390 - r.right, closeTo(12 + 6, 8));
    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
  });
}
