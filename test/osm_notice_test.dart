// TestFlight 版（--dart-define=OPVIEW_OSM_CONTROL=false）：OSM 只提示、不送指令給車子（2026-12-29）
// 不帶參數執行時檢查預設值：Android 與自己安裝的 IPA 照舊
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/osm_exp_badge.dart';
import 'package:opview/selfdrive/ui/settings/viewer_settings_dialog.dart';
import 'package:opview/services/app_platform.dart';
import 'package:opview/services/osm/osm_exp_service.dart';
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
  const wantControl = bool.fromEnvironment('OPVIEW_OSM_CONTROL', defaultValue: true);

  test('E2E frame on the badge only when commands are sent', () {
    expect(osmControlAllowed, wantControl);
    const s = OsmExpState(running: true, sigM: 80, kind: 'signal', mode: 'blended', commaOk: true, cmdSrc: 'signal');
    expect(osmExpBadgeLabels(s), [('號誌', '80 m', wantControl)]);
  });

  testWidgets('settings page: control options are hidden in the notice-only build', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() { tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio(); });
    final settings = ViewerSettings();
    await settings.load();
    settings.setOsmExp(true);
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: Scaffold(body: ViewerSettingsDialog(
        settings: settings, opHost: () => '192.168.1.10', initialPage: SettingsPage.assist))));
    await tester.pump();
    expect(find.text('動態E2E模式-OSM判定'), wantControl ? findsOneWidget : findsNothing);
    expect(find.text('前方號誌與測速提示'), wantControl ? findsNothing : findsOneWidget);
    expect(find.text('路口E2E切換'), wantControl ? findsOneWidget : findsNothing);
    expect(find.textContaining('E2E'), wantControl ? findsWidgets : findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
  });
}
