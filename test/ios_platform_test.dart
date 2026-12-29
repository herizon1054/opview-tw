// iOS 版（2026-12-29）：iOS 做不到的功能要隱藏，Android 不受影響
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:opview/selfdrive/ui/home/home_page.dart';
import 'package:opview/selfdrive/ui/settings/viewer_settings_dialog.dart';
import 'package:opview/services/app_platform.dart';
import 'package:opview/services/assistant/gemini_config.dart';
import 'package:opview/services/offline_map.dart';
import 'package:opview/services/tdx/tdx_traffic_service.dart';
import 'package:opview/services/viewer_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const system = MethodChannel('org.dragonpilot.opview/system');
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(system, (call) async => null);
  });
  tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(system, null));

  Future<void> onIos(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null; // testWidgets 結束前一定要還原
    }
  }

  test('platform switch: tests run as Android by default', () async {
    expect(isIosApp, isFalse);
    expect(phoneLocationSettings(), isA<AndroidSettings>());
    await onIos(() async {
      expect(isIosApp, isTrue);
      final s = phoneLocationSettings();
      expect(s, isA<AppleSettings>());
      expect((s as AppleSettings).allowBackgroundLocationUpdates, isTrue);
      expect(s.pauseLocationUpdatesAutomatically, isFalse);
      expect(OfflineMap.supported, isTrue);
    });
  });

  Future<ViewerSettings> open(WidgetTester tester, {SettingsPage? page, ViewerSettings? use}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
    final settings = use ?? ViewerSettings();
    if (use == null) await settings.load();
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: Scaffold(body: ViewerSettingsDialog(
        key: ValueKey(page), settings: settings, opHost: () => '192.168.1.10', initialPage: page))));
    await tester.pump();
    return settings;
  }

  testWidgets('iOS: LINE page is not listed; every other page renders', (tester) => onIos(() async {
    final settings = await open(tester);
    settings.setTestMode(true);
    expect(find.byKey(ValueKey('settings-cat-${SettingsPage.notify.name}')), findsNothing);
    expect(find.byKey(ValueKey('settings-cat-${SettingsPage.leaveApp.name}')), findsOneWidget);
    for (final p in SettingsPage.values) {
      if (p == SettingsPage.notify) continue;
      await open(tester, page: p, use: settings);
      expect(tester.takeException(), isNull, reason: p.title);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
  }));

  testWidgets('floating window section: Android only', (tester) async {
    final settings = await open(tester, page: SettingsPage.leaveApp);
    expect(find.text('啟用懸浮窗'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await onIos(() async {
      await open(tester, page: SettingsPage.leaveApp, use: settings);
      expect(find.text('啟用懸浮窗'), findsNothing);
      expect(find.text('懸浮窗'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    settings.dispose();
  });

  testWidgets('iOS: no exit button on the home page', (tester) => onIos(() async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1;
    addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
    final settings = ViewerSettings();
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: HomePage(
        settings: settings, hostGetter: () => null, onEnterOpview: () {})));
    await tester.pump();
    expect(find.text('進入 opview'), findsOneWidget);
    expect(find.text('離開程式'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
  }));

  testWidgets('iOS: assistant asks for consent first; privacy note is reachable', (tester) => onIos(() async {
    final settings = await open(tester, page: SettingsPage.assistant);
    await tester.tap(find.text('Gemini 語音助理'));
    await tester.pumpAndSettle();
    expect(find.text('開啟語音助理前'), findsOneWidget);
    await tester.tap(find.text('不開啟'));
    await tester.pumpAndSettle();
    expect(GeminiConfig.instance.enabled, isFalse);
    await tester.tap(find.text('Gemini 語音助理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同意並開啟'));
    await tester.pumpAndSettle();
    expect(GeminiConfig.instance.enabled, isTrue);
    GeminiConfig.instance.setEnabled(false);

    await open(tester, page: SettingsPage.tools, use: settings);
    await tester.scrollUntilVisible(find.text('示範畫面'), 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('隱私說明'));
    await tester.pump();
    await tester.tap(find.text('隱私說明'));
    await tester.pumpAndSettle();
    expect(find.textContaining('不追蹤使用者'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
  }));
}
