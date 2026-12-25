import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/portrait_panel.dart';
import 'package:opview/selfdrive/ui/onroad/parking_panel.dart';
import 'package:opview/selfdrive/ui/onroad/offline_map_view.dart';
import 'package:opview/selfdrive/ui/onroad/dashboard_hud.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/parking/parking_config.dart';
import 'package:opview/services/line_notifications.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async => null,
        );
  });
  // (高度, LINE 開關, LINE 有訊息, 停車查詢開啟, 應顯示停車按鈕, 應顯示 LINE)
  // 2026-12-26：停車平常只有一顆查詢按鈕，點了才展開
  for (final (height, line, msg, parkingOn, showParking, showLine) in [
    (160.0, false, false, true, true, false),
    (300.0, false, false, true, true, false),
    (500.0, false, false, true, true, false),
    (160.0, true, false, true, true, false),
    (500.0, true, false, true, true, false),
    (500.0, true, false, false, false, false), // 停車關閉 → 不顯示
    (500.0, true, true, true, true, true), // 按鈕 48，LINE 拿其餘
    (300.0, true, true, true, true, true),
    (500.0, true, true, false, false, true), // 停車關閉 → LINE 補滿
  ]) {
    testWidgets('portrait panel $height (LINE $line msg $msg, parking $parkingOn) fits and disposes timer', (
      tester,
    ) async {
      ParkingConfig.instance.enabled = parkingOn;
      addTearDown(() => ParkingConfig.instance.enabled = true);
      if (msg) LineNotifications.instance.add('小明', '到了嗎');
      addTearDown(LineNotifications.instance.clear);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 390,
                height: height,
                child: PortraitPanel(
                  state: UIState(),
                  stale: true,
                  lineEnabled: line,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('請先設定 TDX 金鑰'), showParking ? findsWidgets : findsNothing);
      expect(find.textContaining('到了嗎'), showLine ? findsOneWidget : findsNothing);
      // 上方徽章列已移除
      expect(find.text('opview'), findsNothing);
      expect(find.text('資料中斷'), findsNothing);
      LineNotifications.instance.clear(); // 取消 30 秒到期計時器
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 16));
      expect(tester.takeException(), isNull);
    });
  }

  test('splitRest: collapsed parking is one button, the map takes the rest', () {
    const btn = ParkingPanel.buttonHeight, two = PortraitPanel.lineMinH, mb = PortraitPanel.mapBottom;
    const mapMin = OfflineMapView.minHeight;
    ({double parking, double line, double map}) split(double rest, {bool msg = false, bool on = true,
        bool active = false, bool map = true, double want = two}) => PortraitPanel.splitRest(rest,
            hasMessages: msg, parkingOn: on, parkingActive: active, mapOn: map, lineWant: want);
    // 收合：按鈕 + 地圖；停車關閉：全部給地圖；地圖關閉：只有按鈕
    expect(split(400), (parking: btn, line: 0.0, map: 400 - btn - 8 - mb));
    expect(split(400, on: false), (parking: 0.0, line: 0.0, map: 400 - mb));
    expect(split(400, map: false), (parking: btn, line: 0.0, map: 0.0));
    // LINE 依內容高度，其餘給地圖；太長時地圖保留最小高度；沒有地圖時 LINE 全拿
    expect(split(400, msg: true, want: 100), (parking: btn, line: 100.0, map: 400 - btn - 8 - 100 - 8 - mb));
    expect(split(400, msg: true, want: 999).map, closeTo(mapMin, 1e-6));
    expect(split(300, msg: true, map: false), (parking: btn, line: 300 - btn - 8, map: 0.0));
    // 放不下地圖：LINE 拿剩下的；連兩行都放不下時按鈕讓出
    expect(split(200, msg: true), (parking: btn, line: 200 - btn - 8, map: 0.0));
    expect(split(btn + 8 + two - 1, msg: true, map: false), (parking: 0.0, line: btn + 8 + two - 1, map: 0.0));
    // 展開：夠高時和地圖並存，不夠時地圖先讓出；LINE 只留兩行
    final open = split(420, active: true);
    expect(open.parking, closeTo(231, 1e-6));
    expect(open.parking + 8 + open.map + mb, closeTo(420, 1e-6));
    expect(split(300, active: true), (parking: 300.0, line: 0.0, map: 0.0));
    expect(split(300, active: true, msg: true, map: false), (parking: 300 - two - 8, line: two, map: 0.0));
    expect(split(two + 8 + 99, active: true, msg: true, map: false), (parking: two + 8 + 99, line: 0.0, map: 0.0));
    // 任何高度都不超出、不為負
    for (var h = 0.0; h < 700; h += 7) {
      for (final msg in [true, false]) { for (final active in [true, false]) { for (final map in [true, false]) {
        final s = split(h, msg: msg, active: active, map: map, want: 150);
        final parts = [s.parking, s.line, if (s.map > 0) s.map + mb].where((x) => x > 0).toList();
        expect(parts.fold<double>(0, (a, b) => a + b) + (parts.isEmpty ? 0 : (parts.length - 1) * 8), lessThanOrEqualTo(h + 1e-6));
        expect([s.parking, s.line, s.map].every((x) => x >= 0), isTrue);
      }}}
    }
  });

  testWidgets('collapsed: only the query button; without a key it opens the parking settings', (tester) async {
    ParkingConfig.instance.enabled = true;
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: Scaffold(body: Center(
      child: SizedBox(width: 358, height: ParkingPanel.buttonHeight,
        child: ParkingPanel(state: UIState(), stale: true))))));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.settings_outlined), findsNothing);
    expect(find.textContaining('按上方按鈕'), findsNothing);
    expect(ParkingPanel.active.value, isFalse);
    await tester.tap(find.text('請先設定 TDX 金鑰'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(Dialog).evaluate().length + find.byType(AlertDialog).evaluate().length, greaterThan(0));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 16));
  });

  // 2026-11-12 版面統一：卡片角落的 EXP 拿掉（實驗模式看道路畫面上的圖示），卡片內不再有 EXP
  testWidgets('no EXP on the card in experimental mode; LINE gets four lines beside parking', (tester) async {
    ParkingConfig.instance.enabled = true;
    final state = UIState()..experimentalMode = true;
    LineNotifications.instance.add('小明',
        '第一行第一行第一行第一行第一行第一行第二行第二行第二行第二行第二行第二行第三行第三行第三行第三行第三行第三行第四行第四行第四行第四行');
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: Scaffold(body: Center(
      child: SizedBox(width: 390, height: 420,
        child: PortraitPanel(state: state, lineEnabled: true))))));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('EXP'), findsNothing);
    expect(find.byType(DashboardCard), findsOneWidget);
    // LINE：至少四行（字級 14 × 1.3、行高 1.3）
    final line = tester.getRect(find.textContaining('第一行'));
    expect(line.height, greaterThanOrEqualTo(14 * 1.3 * 1.3 * 4 - 1));
    expect(find.textContaining('請先設定 TDX 金鑰'), findsWidgets); // 停車面板仍在
    LineNotifications.instance.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 16));
    state.dispose();
  });

  testWidgets('no HUD card: card space goes to LINE and parking', (tester) async {
    ParkingConfig.instance.enabled = true;
    final state = UIState()..hideHudCard = true;
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: Scaffold(body: Center(
      child: SizedBox(width: 390, height: 160,
        child: PortraitPanel(state: state, stale: true))))));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(DashboardCard), findsNothing);
    expect(find.textContaining('請先設定 TDX 金鑰'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 16));
    state.dispose();
  });
}
