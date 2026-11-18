// Auto Hold 按鈕：comma 端點 POST :5088/api/auto_hold、carState.opviewAutoHold 解析、直向按鈕顯示條件
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opview/selfdrive/ui/onroad/portrait_panel.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/comma_auto_hold_api.dart';
import 'package:opview/services/comma_models_api.dart';
import 'package:opview/services/alert_sound.dart';

Map<String, dynamic> _car({double vEgo = 0, bool available = true, bool paused = false, bool holding = false,
        bool cruise = false}) =>
    {
      'vEgo': vEgo,
      'cruiseState': {'enabled': cruise},
      'opviewAutoHold': {'available': available, 'paused': paused, 'holding': holding},
    };

void main() {
  group('setCommaAutoHoldPaused', () {
    test('posts paused flag to :5088 and returns the value comma reports', () async {
      late http.Request sent;
      final client = MockClient((r) async {
        sent = r;
        return http.Response('{"paused": true, "available": true, "holding": false}', 200);
      });
      expect(await setCommaAutoHoldPaused('192.168.43.10', true, client: client), isTrue);
      expect(sent.method, 'POST');
      expect(sent.url.toString(), 'http://192.168.43.10:5088/api/auto_hold');
      expect(jsonDecode(sent.body), {'paused': true});
    });

    test('404 means the comma branch has no endpoint yet', () async {
      final client = MockClient((_) async => http.Response('not found', 404));
      expect(() => setCommaAutoHoldPaused('h', true, client: client),
          throwsA(isA<CommaApiException>().having((e) => e.message, 'message', contains('請更新 comma 分支'))));
    });

    test('error message from comma is shown as-is', () async {
      final client = MockClient((_) async => http.Response(jsonEncode({'error': 'comma 端自動煞車維持未啟用'}), 409,
          headers: {'content-type': 'application/json; charset=utf-8'}));
      expect(() => setCommaAutoHoldPaused('h', true, client: client),
          throwsA(isA<CommaApiException>().having((e) => e.message, 'message', 'comma 端自動煞車維持未啟用')));
    });
  });

  group('UIState auto hold', () {
    test('parses opviewAutoHold and cruiseState', () {
      final s = UIState()..applyCarState(_car(paused: true, holding: false, cruise: true));
      expect(s.autoHoldAvailable, isTrue);
      expect(s.autoHoldPaused, isTrue);
      expect(s.cruiseEnabled, isTrue);
      s.dispose();
    });

    test('old comma without opviewAutoHold: not available', () {
      final s = UIState()..applyCarState({'vEgo': 0.0});
      expect(s.autoHoldAvailable, isFalse);
      expect(s.autoHoldButtonEligible, isFalse);
      s.dispose();
    });

    test('eligible only below 60 km/h with cruise / openpilot off', () {
      final s = UIState()..applyCarState(_car(vEgo: 59 / 3.6));
      expect(s.autoHoldButtonEligible, isTrue);
      s.applyCarState(_car(vEgo: 61 / 3.6));
      expect(s.autoHoldButtonEligible, isFalse);
      s.applyCarState(_car(vEgo: 0, cruise: true));
      expect(s.autoHoldButtonEligible, isFalse);
      s.applyCarState(_car(vEgo: 0));
      s.enabled = true;
      expect(s.autoHoldButtonEligible, isFalse);
      s.dispose();
    });
  });

  group('PortraitPanel auto hold button', () {
    Future<UIState> pump(WidgetTester tester, {bool enabled = true, bool paused = false, VoidCallback? onTap}) async {
      final s = UIState()
        ..isConnected = true
        ..applyCarState(_car(paused: paused));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: SizedBox(width: 390, height: 400,
          child: PortraitPanel(state: s, autoHoldEnabled: enabled, onAutoHold: onTap ?? () {}))))));
      return s;
    }

    testWidgets('hidden when the setting is off (default)', (tester) async {
      final s = await pump(tester, enabled: false);
      expect(find.byKey(const ValueKey('autoHold')), findsNothing);
      s.dispose();
    });

    testWidgets('green = 正在運作, red = 暫停, tap calls back', (tester) async {
      var taps = 0;
      final s = await pump(tester, onTap: () => taps++);
      expect(find.text('正在運作'), findsOneWidget);
      expect(find.text('煞車保持中'), findsNothing);
      expect(find.text('點擊暫停'), findsOneWidget);
      expect(find.byIcon(Icons.front_hand_rounded), findsOneWidget);
      final active = tester.widget<Material>(find.descendant(of: find.byKey(const ValueKey('autoHold')),
          matching: find.byType(Material)).first);
      expect(active.color, PortraitPanel.autoHoldGreen);
      await tester.tap(find.text('點擊暫停'));
      expect(taps, 1);
      s.dispose();

      final g = await pump(tester, paused: true);
      expect(find.text('暫停'), findsOneWidget);
      expect(find.text('點擊恢復'), findsOneWidget);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      final pausedBtn = tester.widget<Material>(find.descendant(of: find.byKey(const ValueKey('autoHold')),
          matching: find.byType(Material)).first);
      expect(pausedBtn.color, PortraitPanel.autoHoldRed);
      g.dispose();
    });

    testWidgets('holding: white 煞車保持中 replaces 正在運作', (tester) async {
      final s = UIState()
        ..isConnected = true
        ..applyCarState(_car(holding: true));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: SizedBox(width: 320, height: 400,
          child: PortraitPanel(state: s, autoHoldEnabled: true, onAutoHold: () {}))))));
      expect(tester.takeException(), isNull);
      expect(find.text('煞車保持中'), findsOneWidget);
      expect(find.text('正在運作'), findsNothing);
      expect(find.text('保持中'), findsNothing);
      s.dispose();
    });
  });

  group('auto hold sound', () {
    test('every rising edge into holding fires; first sample after (re)connect is skipped', () async {
      var t = DateTime(2026, 11, 18, 8);
      final s = UIState()..clock = () => t;
      var n = 0;
      s.autoHoldHoldEvents.listen((_) => n++);
      void feed(bool holding, {int ms = 200}) {
        t = t.add(Duration(milliseconds: ms));
        s.applyCarState(_car(holding: holding));
      }
      s.applyCarState(_car(holding: true));        // 剛連上就已保持中：不播
      feed(false);
      feed(true);                                    // 未保持 → 保持中：播一次
      feed(true);
      feed(false);
      feed(true, ms: 2000);                          // 放開後再次進入（comma 端至少 2 秒）：再播一次
      feed(false, ms: 5000);                         // 斷線 5 秒後第一筆不算
      feed(true, ms: 5000);
      await Future<void>.delayed(Duration.zero);
      expect(n, 2);
      s.dispose();
    });

    test('paused or unavailable never fires', () async {
      var t = DateTime(2026, 11, 18, 8);
      final s = UIState()..clock = () => t;
      var n = 0;
      s.autoHoldHoldEvents.listen((_) => n++);
      s.applyCarState(_car(holding: false));
      t = t.add(const Duration(milliseconds: 200));
      s.applyCarState(_car(holding: true, paused: true));
      t = t.add(const Duration(milliseconds: 200));
      s.applyCarState(_car(holding: true, available: false));
      await Future<void>.delayed(Duration.zero);
      expect(n, 0);
      s.dispose();
    });

    test('labels', () {
      expect(AutoHoldSoundMode.values.map(autoHoldSoundLabel), ['靜音', 'Google 語音', '貓叫聲 1', '貓叫聲 2', '水滴聲', '吉伊卡哇（蛤）']);
      expect(autoHoldSoundAsset(AutoHoldSoundMode.chiikawaHa), 'assets/sounds/chiikawa_ha.wav');
      expect(autoHoldSoundAsset(AutoHoldSoundMode.waterDrop), 'assets/sounds/water_drop.wav');
      expect(autoHoldSoundAsset(AutoHoldSoundMode.meow1), 'assets/sounds/meow1.wav');
      expect(autoHoldSoundAsset(AutoHoldSoundMode.meow2), 'assets/sounds/meow2.wav');
      expect(autoHoldSoundAsset(AutoHoldSoundMode.voice), isNull);
      expect(autoHoldSoundFromName('meow'), AutoHoldSoundMode.meow1); // 舊設定
      expect(autoHoldSoundFromName('meow2'), AutoHoldSoundMode.meow2);
      expect(autoHoldSoundFromName(null), AutoHoldSoundMode.mute);
      expect(autoHoldSpeech, '自動煞車維持中');
      expect(meowSoundAssets, ['assets/sounds/meow1.wav', 'assets/sounds/meow2.wav']);
    });
  });

  group('auto hold support detection', () {
    test('available → supported at once; 10 s of unavailable → unsupported; no field → no change', () async {
      var t = DateTime(2026, 11, 19, 8);
      final s = UIState()..clock = () => t;
      final events = <bool>[];
      s.autoHoldSupportEvents.listen(events.add);
      void feed(Map<String, dynamic> d, {int ms = 200}) { t = t.add(Duration(milliseconds: ms)); s.applyCarState(d); }
      // 剛 onroad：card 還沒寫入（不可用）幾秒後變可用 → 只發出 true
      for (var i = 0; i < 10; i++) { feed(_car(available: false)); }
      feed(_car());
      // 舊版 comma 沒有欄位：不判斷
      for (var i = 0; i < 100; i++) { feed({'vEgo': 0.0}); }
      // 不支援車款：連續 10 秒不可用 → false
      for (var i = 0; i < 60; i++) { feed(_car(available: false)); }
      await Future<void>.delayed(Duration.zero);
      expect(events, [true, false]);
      s.dispose();
    });
  });
}
