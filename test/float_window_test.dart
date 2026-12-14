// 懸浮窗（狙擊鏡，2026-12-10）：前車分級、車距文字、TDX 標題、狀態計算
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/float_window.dart';
import 'package:opview/services/stop_go_alerts.dart';
import 'package:opview/services/tdx/tdx_voice.dart' show TdxVoiceItem;
import 'package:opview/services/viewer_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

TdxVoiceItem _ev({String title = '', String desc = '', int? code}) =>
    TdxVoiceItem(id: 'x', code: code, title: title, desc: desc, d: 500);

void main() {
  test('前車分級：沒有前車 0、鎖定 1、20 m 內 2（寫死）', () {
    expect(floatLeadLevel(null), 0);
    expect(floatLeadLevel(double.nan), 0);
    expect(floatLeadLevel(42), 1);
    expect(floatLeadLevel(20), 1);
    expect(floatLeadLevel(19.9), 2);
    expect(floatLeadLevel(3), 2);
  });

  test('車距文字', () {
    expect(floatDistText(null), '-- m');
    expect(floatDistText(41.6), '42 m');
    expect(floatDistText(6.2), '6 m');
  });

  test('TDX 標題：關鍵字優先，再看 EventType，最多 4 個字', () {
    expect(tdxFloatTitle(_ev(title: '國道1號南向 散落物', code: 4)), '掉落物');
    expect(tdxFloatTitle(_ev(desc: '濃霧 能見度不佳', code: 4)), '天氣異常');
    expect(tdxFloatTitle(_ev(title: '強風特報')), '天氣異常');
    expect(tdxFloatTitle(_ev(title: '道路施工', code: 2)), '施工');
    expect(tdxFloatTitle(_ev(code: 2)), '施工');
    expect(tdxFloatTitle(_ev(code: 5)), '道路管制');
    expect(tdxFloatTitle(_ev(title: '交通管制', code: 4)), '道路管制');
    expect(tdxFloatTitle(_ev(title: '外側車道封閉', code: 2)), '施工');
    expect(tdxFloatTitle(_ev(title: '外側車道封閉', code: 4)), '道路封閉');
    expect(tdxFloatTitle(_ev(desc: '施工 外側車道封閉', code: 4)), '施工');
    expect(tdxFloatTitle(_ev(code: 1)), '事故');
    expect(tdxFloatTitle(_ev(title: '路上有一隻很大的動物')), '路上有一');
    expect(tdxFloatTitle(_ev()), '路況');
  });

  test('狀態：未連線一律白色、沒有計時與事件', () {
    final s = UIState()..isConnected = false
      ..leadOne = {'status': true, 'dRel': 10.0};
    final f = floatStateOf(s, alerts: StopGoAlerts());
    expect(f, const FloatState(lead: 0, dist: '-- m'));
  });

  test('狀態：鎖定前車 / 20 m 內', () {
    final s = UIState()..isConnected = true
      ..leadOne = {'status': true, 'dRel': 35.4};
    expect(floatStateOf(s, alerts: StopGoAlerts()).lead, 1);
    expect(floatStateOf(s, alerts: StopGoAlerts()).dist, '35 m');
    s.leadOne = {'present': true, 'dRel': 12.0};
    expect(floatStateOf(s, alerts: StopGoAlerts()).lead, 2);
    s.leadOne = {'present': false, 'dRel': 12.0};
    expect(floatStateOf(s, alerts: StopGoAlerts()).lead, 0);
  });

  test('停等計時不看「車輛停等計時」開關', () {
    final a = StopGoAlerts()..configure(greenLight: false, leadDepart: false, standstillTimer: false);
    final s = UIState()..isConnected = true..standstill = true..vEgo = 0;
    a.update(s);
    expect(a.standstillSeconds, isNull);
    expect(a.standstillSecondsAny, isNotNull);
    expect(floatStateOf(s, alerts: a).standstill, '0:00');
  });

  test('狀態相等：沒變化就不重送', () {
    const a = FloatState(lead: 1, dist: '30 m', tdx: '施工');
    const b = FloatState(lead: 1, dist: '30 m', tdx: '施工');
    expect(a, b);
    expect(a == const FloatState(lead: 2, dist: '30 m', tdx: '施工'), isFalse);
  });

  group('瞄準鏡圖示（小車 / 佩奇 / 小小兵 / 奶龍，2026-12-14）', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('預設原本小車，選了會記住，不認得的值退回小車', () async {
      final s = ViewerSettings();
      await s.load();
      expect(s.floatIcon, 'car');
      s.setFloatIcon('minion');
      expect(s.floatIcon, 'minion');
      s.setFloatIcon('nailong');
      final again = ViewerSettings();
      await again.load();
      expect(again.floatIcon, 'nailong');
      again.setFloatIcon('bogus');
      expect(again.floatIcon, 'car');
      expect([for (final o in floatIcons) o.$2], ['原本小車', '小豬佩奇', '小小兵', '奶龍']);
      s.dispose(); again.dispose();
    });

    test('設定送到 Android 時帶 icon，換圖示會重送', () async {
      final sent = <Map>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('org.dragonpilot.opview/system'), (call) async {
        if (call.method == 'floatConfig') sent.add(call.arguments as Map);
        return call.method == 'floatCanDraw' ? true : null;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('org.dragonpilot.opview/system'), null));
      final st = ViewerSettings();
      await st.load();
      final ui = UIState();
      FloatWindow.instance.configure(st, wanted: false, state: ui);
      st.setFloatIcon('peppa');
      FloatWindow.instance.configure(st, wanted: false, state: ui);
      await Future<void>.delayed(Duration.zero);
      expect(sent.last['icon'], 'peppa');
      expect(sent.length, greaterThanOrEqualTo(1));
      st.dispose();
    });

    test('Android 圖片都在（佩奇、小小兵、奶龍）', () {
      const dir = 'android/app/src/main/res/drawable-nodpi';
      expect(File('$dir/float_peppa.png').lengthSync(), greaterThan(1000));
      expect(File('$dir/float_minion.png').lengthSync(), greaterThan(1000));
      expect(File('$dir/float_nailong.png').lengthSync(), greaterThan(1000));
      expect(File('$dir/float_nailong.webp').existsSync(), isFalse);
      final kt = File('android/app/src/main/kotlin/org/dragonpilot/opview/OpviewFloatWindow.kt').readAsStringSync();
      expect(kt, contains('R.drawable.float_peppa'));
      expect(kt, contains('R.drawable.float_nailong'));
      expect(kt, contains('R.drawable.float_minion'));
    });
  });
}
