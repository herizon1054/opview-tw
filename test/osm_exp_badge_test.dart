// comma 動態 E2E（OSM）送來的前方目標：解析、逾時清除、道路畫面上的標籤與位置
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/common/i18n.dart';
import 'package:opview/selfdrive/ui/onroad/augmented_road_view.dart';
import 'package:opview/selfdrive/ui/onroad/osm_exp_badge.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'golden/mock_ui_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('opviewOsm is parsed and cleared', () {
    final s = UIState();
    addTearDown(s.dispose);
    var now = DateTime(2026, 12, 29, 12);
    s.clock = () => now;
    s.applySelfdriveState({'enabled': true});
    expect(s.osmTargets, isEmpty, reason: '舊版 comma 沒有這個欄位');
    s.applySelfdriveState({'enabled': true, 'opviewOsm': {'items': [['signal', 86, true], ['curve', 230, false], ['bad']], 'e2e': true}});
    expect(s.osmTargets, [(kind: 'signal', distM: 86, e2e: true), (kind: 'curve', distM: 230, e2e: false)]);
    expect(s.e2eBadge, true);
    // comma 5 Hz 附一次，中間幾筆沒有 → 維持
    now = now.add(const Duration(milliseconds: 200));
    s.applySelfdriveState({'enabled': true});
    expect(s.osmTargets.length, 2);
    now = now.add(const Duration(seconds: 2));
    s.applySelfdriveState({'enabled': true});
    expect(s.osmTargets, isEmpty);
    expect(s.e2eBadge, false);
    s.applySelfdriveState({'opviewOsm': {'items': [['rail', 40, false]], 'e2e': false}});
    s.applySelfdriveState({'opviewOsm': {'items': [], 'e2e': false}});
    expect(s.osmTargets, isEmpty, reason: 'comma 送空的 = 前方沒有');
  });

  test('labels', () {
    expect([for (final k in ['signal', 'junction', 'rail', 'camera', 'curve']) OsmExpBadge.label(k)],
        [for (final (z, e) in [('號誌', 'Signal'), ('路口', 'Junction'), ('平交道', 'Rail'), ('測速', 'Camera'), ('彎道', 'Curve')]) tr(z, e)]);
  });

  for (final size in [const Size(844, 390), const Size(390, 844)]) {
    testWidgets('labels on the road view $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
      final state = createMockUIState()..modernOverlay = true;
      Future<void> pump() async {
        await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(),
          home: AugmentedRoadView(uiState: state, onExit: () {})));
        await tester.pump();
      }
      await pump();
      expect(find.byType(OsmExpBadge), findsNothing);
      state.osmTargets = [(kind: 'signal', distM: 86, e2e: true), (kind: 'curve', distM: 230, e2e: false)];
      await pump();
      expect(tester.takeException(), isNull);
      expect(find.text('86 m'), findsOneWidget);
      expect(find.text('230 m'), findsOneWidget);
      final r = tester.getRect(find.byType(OsmExpBadge));
      expect(r.height, closeTo(OsmExpBadge.heightOf(1, 2), 5));
      if (size.height > size.width) {
        expect(r.left, inInclusiveRange(12, 30), reason: '直向左側');
      } else {
        expect(size.width - r.right, inInclusiveRange(12, 30), reason: '橫向右側');
      }
      await tester.pumpWidget(const SizedBox.shrink());
      state.dispose();
    });
  }
}
