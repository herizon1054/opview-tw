// 2026-12-25：comma 端送翻譯好的警示文字（alert_i18n.py）之後，opview 的兩處調整
//   ・Auto Hold 不重複顯示的比對多了「保持」
//   ・全螢幕警示的長短改看顯示寬度（中日韓文字算 2）
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/alert_renderer.dart';
import 'golden/mock_ui_state.dart';

void main() {
  group('Auto Hold 不重複顯示', () {
    String run(String t1, {String t2 = '', int size = 1}) {
      final s = createMockUIState(alertText1: t1, alertText2: t2, alertSize: size)
        ..autoHoldHolding = true
        ..autoHoldPaused = false;
      return s.autoHoldTextFor(portrait: false);
    }

    test('英文（沒有翻譯的分支）照舊', () {
      expect(run('Auto Brake Hold Active'), '');
      expect(run('Press Resume to Exit Brake Hold'), '');
      expect(run('Pedal Pressed'), 'AUTO HOLD 維持中');
    });
    test('翻譯後：維持、保持都算 comma 已經在講', () {
      expect(run('自動煞車維持中', t2: '踩油門解除，踩煞車重新計時'), '');
      expect(run('按下 Resume 解除煞車保持'), '');
      expect(run('踏板已踩下'), 'AUTO HOLD 維持中');
    });
    test('沒有警示時照樣顯示', () {
      expect(run('', size: 0), 'AUTO HOLD 維持中');
    });
  });

  group('全螢幕警示長短', () {
    test('英文和原本 length > 15 相同', () {
      for (final t in ['BRAKE!', 'PAY ATTENTION', 'TAKE CONTROL IMMEDIATELY', 'Cruise Is Off', 'Controls Mismatch',
          'Reverse\nGear', 'Calibration Invalid']) {
        expect(AlertRenderer.isLongTitle(t), t.length > 15, reason: t);
      }
    });
    test('中文一個字算 2', () {
      expect(AlertRenderer.displayWidth('立即解除'), 8);
      expect(AlertRenderer.displayWidth('LKAS 故障：請重新啟動車輛'), 5 + 10 * 2);
      expect(AlertRenderer.isLongTitle('請立刻接手控制'), isFalse);   // 7 字 = 14
      expect(AlertRenderer.isLongTitle('巡航故障：請重新啟動車輛'), isTrue); // 12 字 = 24（原本 length 12 → 大字會換行）
      expect(AlertRenderer.isLongTitle('煞車！'), isFalse);
    });
  });
}
