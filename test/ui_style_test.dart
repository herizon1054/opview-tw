// 版面設定：質感樣式 / 簡約樣式切換（2026-12-13）
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/home/home_page.dart';
import 'package:opview/selfdrive/ui/home/home_page_simple.dart';
import 'package:opview/selfdrive/ui/op_look.dart';
import 'package:opview/selfdrive/ui/settings/palette_picker.dart';
import 'package:opview/selfdrive/ui/settings/viewer_settings_dialog.dart';
import 'package:opview/services/viewer_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => OpStyle.apply('quality'));

  test('style defaults to quality, persists and reloads; unknown ids fall back', () async {
    final s = ViewerSettings();
    await s.load();
    expect(s.uiStyle, 'quality');
    expect(OpStyle.isSimple, isFalse);
    s.setUiStyle('simple');
    expect(OpStyle.isSimple, isTrue);
    final again = ViewerSettings();
    await again.load();
    expect(again.uiStyle, 'simple');
    expect(OpStyle.byId('nope'), OpStyle.quality);
    s.dispose(); again.dispose();
  });

  testWidgets('layout picker switches the home page between the two styles', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
    final settings = ViewerSettings();
    await tester.runAsync(() => settings.load());
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: HomePage(
        settings: settings, hostGetter: () => null, onEnterOpview: () {})));
    await tester.pump();
    expect(find.byType(QualityHomePage), findsOneWidget);
    await tester.tap(find.text('版面設定'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('樣式'), findsOneWidget);
    expect(find.text('配色'), findsOneWidget);
    expect(find.byType(StyleChip), findsNWidgets(2));
    await tester.tap(find.text('簡約樣式'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(settings.uiStyle, 'simple');
    await tester.tap(find.text('完成'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(SimpleHomePage), findsOneWidget);
    expect(find.byType(QualityHomePage), findsNothing);
    // 簡約樣式主畫面：方塊按鈕＋同一顆「版面設定」
    for (final t in ['版面設定', '尋找愛車', '進入 opview', '顯示設定', '裝置設定', '離開程式']) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    expect(tester.takeException(), isNull);
    settings.dispose();
  });

  testWidgets('display settings render in the simple style without overflow', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
    final settings = ViewerSettings();
    await tester.runAsync(() => settings.load());
    settings.setUiStyle('simple');
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(),
        home: Scaffold(body: ViewerSettingsDialog(settings: settings))));
    await tester.pump();
    expect(find.text('手機顯示設定'), findsOneWidget);
    expect(find.byType(OpPanel), findsNothing); // 簡約樣式不用毛玻璃面板
    expect(tester.takeException(), isNull);
    settings.dispose();
  });
}
