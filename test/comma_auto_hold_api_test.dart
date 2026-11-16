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
}
