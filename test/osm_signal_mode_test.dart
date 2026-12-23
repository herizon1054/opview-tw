// 路口號誌 E2E 切換三選一（2026-12-23）：預設 = 原本行為、選目標、全部路口不開相機、設定畫面
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/settings/viewer_settings_dialog.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/osm/osm_signal_mode.dart';
import 'package:opview/services/viewer_settings.dart';
import 'package:opview/services/viewer_system.dart' as system;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.dragonpilot.opview/system');
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => null);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    system.brightnessSupported.value = false;
  });

  group('設定', () {
    test('parse：沒存過 / 認不得 = 號誌、平交道、路口偵測（原本的行為）', () {
      expect(OsmSignalMode.parse(null), OsmSignalMode.signal);
      expect(OsmSignalMode.parse('xyz'), OsmSignalMode.signal);
      expect(OsmSignalMode.parse('off'), OsmSignalMode.off);
      expect(OsmSignalMode.parse('all'), OsmSignalMode.all);
      expect(OsmSignalMode.off.enabled, isFalse);
      expect(OsmSignalMode.signal.usesCamera, isTrue);
      expect(OsmSignalMode.all.usesCamera || OsmSignalMode.off.usesCamera, isFalse);
    });

    test('ViewerSettings：舊設定（只有總開關）讀進來是 signal；改了會存', () async {
      SharedPreferences.setMockInitialValues({'viewer_osm_exp': true});
      final s = ViewerSettings();
      await s.load();
      expect(s.osmExp, isTrue);
      expect(s.osmSignalMode, OsmSignalMode.signal);
      s.setOsmSignalMode(OsmSignalMode.all);
      final p = await SharedPreferences.getInstance();
      expect(p.getString('viewer_osm_signal_mode'), 'all');
      expect(p.getBool('viewer_osm_exp'), isTrue); // 總開關不受影響
      final s2 = ViewerSettings();
      await s2.load();
      expect(s2.osmSignalMode, OsmSignalMode.all);
      s.dispose();
      s2.dispose();
    });
  });

  group('選目標', () {
    const sig = RoadAhead(120, 125, roadKindSignal, 'A', 1);
    const rail = RoadAhead(90, null, roadKindRail, 'A', 2);
    const jnNear = RoadAhead(40, 45, roadKindJunction, 'A', 3);
    const jnFar = RoadAhead(200, 205, roadKindJunction, 'A', 4);

    test('關閉：沒有 E2E 目標、不開相機', () {
      for (final s in [sig, rail, null]) {
        for (final j in [jnNear, jnFar, null]) {
          expect(pickE2eTarget(s, j, mode: OsmSignalMode.off), isNull);
          expect(junctionNeedsCamera(s, j, mode: OsmSignalMode.off), isFalse);
        }
      }
    });

    test('號誌、平交道、路口偵測：E2E 只算號誌 / 平交道；較近的沒標號誌路口交給相機（原本的行為）', () {
      const m = OsmSignalMode.signal;
      expect(pickE2eTarget(sig, jnNear, mode: m), same(sig));
      expect(pickE2eTarget(null, jnNear, mode: m), isNull);
      expect(pickE2eTarget(rail, null, mode: m), same(rail));
      expect(junctionNeedsCamera(sig, jnNear, mode: m), isTrue);
      expect(junctionNeedsCamera(null, jnNear, mode: m), isTrue);
      expect(junctionNeedsCamera(sig, jnFar, mode: m), isFalse);
    });

    test('全部路口：沒標號誌的路口比號誌近就直接當 E2E 目標，完全不開相機', () {
      const m = OsmSignalMode.all;
      expect(pickE2eTarget(sig, jnNear, mode: m), same(jnNear));
      expect(pickE2eTarget(null, jnNear, mode: m), same(jnNear));
      expect(pickE2eTarget(sig, jnFar, mode: m), same(sig));
      expect(pickE2eTarget(rail, jnNear, mode: m), same(jnNear));
      expect(pickE2eTarget(null, null, mode: m), isNull);
      for (final s in [sig, null]) {
        for (final j in [jnNear, jnFar, null]) {
          expect(junctionNeedsCamera(s, j, mode: m), isFalse);
        }
      }
    });

    test('全部路口：上下重疊分不出哪一層時不算沒標號誌的路口', () {
      expect(pickE2eTarget(sig, jnNear, mode: OsmSignalMode.all, stacked: true), same(sig));
      expect(pickE2eTarget(null, jnNear, mode: OsmSignalMode.all, stacked: true), isNull);
    });
  });

  test('全部路口：沒標號誌的路口照距離切 E2E；重疊 / 相鄰 >= 70 km/h 沒相機確認不切', () {
    final x = ExpDecider();
    const v = 50 / 3.6;
    var pos = 300.0;
    double? first;
    while (pos > -40) {
      pos -= v * .05;
      x.update(.05, pos, v, targetId: 'c1');
      if (x.command != null) first ??= pos;
    }
    expect(first, isNotNull);
    expect(first!, lessThanOrEqualTo(ExpDecider.enterM(v, profile: x.profile) + 0.5));
    expect(x.command, isNull); // 過路口後交回
    String? run(double kph) {
      final d = ExpDecider();
      for (var k = 0; k < 20; k++) {
        d.update(.05, 50, kph / 3.6, targetId: 'c1', stacked: true, camera: false);
      }
      return d.command;
    }
    expect(run(60), 'blended');
    expect(run(72), isNull);
  });

  testWidgets('設定畫面：「路口號誌 E2E 切換」三選一，預設號誌＋路口偵測；關閉時切換距離隱藏', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
    SharedPreferences.setMockInitialValues({'viewer_osm_exp': true});
    final settings = ViewerSettings();
    await settings.load();
    system.brightnessSupported.value = true;
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(),
        home: Scaffold(body: ViewerSettingsDialog(settings: settings, opHost: () => '192.168.1.10',
            initialPage: SettingsPage.assist))));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final row = find.text('路口E2E切換');
    await tester.ensureVisible(row);
    expect(find.text(OsmSignalMode.signal.short), findsOneWidget);
    expect(find.text('路口E2E\n切換距離'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.text(OsmSignalMode.off.label).last); // 彎道的「關閉」也在頁面上
    await tester.pumpAndSettle();
    expect(settings.osmSignalMode, OsmSignalMode.off);
    expect(find.text('路口E2E\n切換距離'), findsNothing);
    await tester.tap(find.text('路口E2E切換'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(OsmSignalMode.all.label));
    await tester.pumpAndSettle();
    expect(settings.osmSignalMode, OsmSignalMode.all);
    expect(find.text('全部路口'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // 2026-12-24：切換距離只列距離（延遲、長的上限放問號說明）
    await tester.tap(find.text(OsmSignalMode.all.short)); // 全部路口：切換距離選項又出現
    await tester.pumpAndSettle();
    await tester.tap(find.text(OsmSignalMode.all.label).last);
    await tester.pumpAndSettle();
    expect(find.text('中 50～170 m'), findsOneWidget);
    await tester.tap(find.text('路口E2E\n切換距離'));
    await tester.pumpAndSettle();
    for (final t in ['短（40～160 m）', '中（50～170 m，預設）', '長（依車速計算）']) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    expect(find.textContaining('延遲'), findsNothing);
    expect(find.textContaining('300'), findsNothing);
    await tester.tap(find.text('中（50～170 m，預設）'));
    await tester.pumpAndSettle();
    // 彎道提前 E2E 距離也只列距離（2026-12-24）
    final curve = find.text('彎道提前 E2E 距離');
    await tester.ensureVisible(curve);
    await tester.tap(curve);
    await tester.pumpAndSettle();
    for (final t in ['短（最多 240 m）', '中（最多 400 m）', '長（最多 600 m）']) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    expect(find.textContaining('延遲'), findsNothing);
    expect(find.textContaining('預留'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
  });
}
