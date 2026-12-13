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
    // 樣式卡只顯示兩個字；說明收在右上角說明按鈕
    expect(find.text('質感'), findsOneWidget);
    expect(find.text('簡約'), findsOneWidget);
    expect(find.text('質感樣式'), findsNothing);
    expect(find.byTooltip('版面設定說明'), findsOneWidget);
    expect(find.text('【會跟著換】'), findsNothing);
    expect(find.text('會跟著換'), findsNothing);
    await tester.tap(find.text('簡約'));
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

  testWidgets('layout picker fits large system fonts and keeps help behind the help button', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(() {
      tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final settings = ViewerSettings();
    await tester.runAsync(() => settings.load());
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: Scaffold(body: Builder(
        builder: (context) => TextButton(onPressed: () => showLayoutPicker(context, settings),
            child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    for (final t in ['質感', '簡約']) {
      final text = tester.widget<Text>(find.text(t));
      expect(text.overflow, isNot(TextOverflow.ellipsis), reason: t);
      // 兩個字完整顯示：文字框沒有被樣式卡壓縮
      final r = tester.getRect(find.text(t));
      final chip = tester.getRect(find.ancestor(of: find.text(t), matching: find.byType(StyleChip)));
      expect(chip.contains(r.topLeft) && chip.contains(r.bottomRight), isTrue, reason: t);
    }
    await tester.tap(find.byTooltip('版面設定說明'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('會跟著換'), findsOneWidget);
    expect(find.text('・'), findsWidgets);
    await tester.tap(find.text('知道了'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('會跟著換'), findsNothing);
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
