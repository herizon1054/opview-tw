// OSM 只提示、不送指令給車子（2026-12-29：手機控制 E2E 已移除，改由 comma 端判斷）
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/settings/viewer_settings_dialog.dart';
import 'package:opview/services/viewer_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.dragonpilot.opview/system');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(channel, (call) async => null);
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('no code path posts E2E commands to comma', () {
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      expect(f.readAsStringSync().contains('exp_command'), isFalse, reason: f.path);
    }
  });

  testWidgets('settings page: only notices, no E2E control options', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
    final settings = ViewerSettings();
    await settings.load();
    settings.setOsmExp(true);
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: Scaffold(body: ViewerSettingsDialog(
        settings: settings, opHost: () => '192.168.1.10', initialPage: SettingsPage.assist))));
    await tester.pump();
    expect(find.text('前方號誌與測速提示'), findsOneWidget);
    expect(find.text('測速照相提示'), findsOneWidget);
    expect(find.textContaining('E2E'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
  });
}
