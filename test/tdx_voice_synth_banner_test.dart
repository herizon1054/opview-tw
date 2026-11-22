// TDX 語音片段預先合成進度（v2.0.12）：Android 回報的解析、畫面上方的進度條
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/alert_sound.dart';
import 'package:opview/selfdrive/ui/tdx_voice_synth_banner.dart';

Widget _app() => MaterialApp(
      // 和 app.dart 一樣放在 builder（Navigator 上面）
      builder: (context, child) => Stack(fit: StackFit.expand, children: [child!, const TdxVoiceSynthBanner()]),
      home: const Scaffold(body: SizedBox.expand()),
    );

void main() {
  tearDown(() => tdxVoiceSynth.value = null);

  test('progress from Android is parsed; fraction counts failed segments as handled', () {
    onTdxVoiceProgress({'ready': 30, 'failed': 2, 'total': 100, 'running': true});
    final s = tdxVoiceSynth.value!;
    expect(s.running, isTrue);
    expect(s.remaining, 68);
    expect(s.fraction, closeTo(0.32, 1e-9));
    onTdxVoiceProgress('bad');
    expect(tdxVoiceSynth.value, same(s)); // 格式不對不改
  });

  testWidgets('already synthesized: no banner at all', (tester) async {
    await tester.pumpWidget(_app());
    onTdxVoiceProgress({'ready': 100, 'failed': 0, 'total': 100, 'running': false});
    await tester.pump();
    expect(find.byKey(const ValueKey('tdx-voice-synth-banner')), findsNothing);
  });

  testWidgets('running shows progress; done shows for 4 s then hides', (tester) async {
    await tester.pumpWidget(_app());
    onTdxVoiceProgress({'ready': 40, 'failed': 0, 'total': 100, 'running': true});
    await tester.pump();
    expect(find.text('TDX 語音合成中 40 / 100'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    onTdxVoiceProgress({'ready': 99, 'failed': 1, 'total': 100, 'running': false});
    await tester.pump();
    expect(find.text('TDX 語音合成完成（1 段失敗，改用即時語音）'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(const ValueKey('tdx-voice-synth-banner')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('close hides it while synthesis continues', (tester) async {
    await tester.pumpWidget(_app());
    onTdxVoiceProgress({'ready': 10, 'failed': 0, 'total': 100, 'running': true});
    await tester.pump();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(find.byKey(const ValueKey('tdx-voice-synth-banner')), findsNothing);
    onTdxVoiceProgress({'ready': 11, 'failed': 0, 'total': 100, 'running': true});
    await tester.pump();
    expect(find.byKey(const ValueKey('tdx-voice-synth-banner')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
