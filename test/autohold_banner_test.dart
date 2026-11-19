// Auto Hold 自動煞車維持中警示列（v2.0.9）：儀表介面、原版介面、四種橫向 HUD 共用 UIState.eventBannerFor
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

void main() {
  UIState holding() => UIState()
    ..isConnected = true
    ..autoHoldAvailable = true
    ..autoHoldHolding = true;

  test('holding shows the orange Auto Hold banner in both overlays (landscape short text)', () {
    for (final modern in [true, false]) {
      final s = holding()..modernOverlay = modern;
      final b = s.eventBannerFor(portrait: false);
      expect(b.hold, isTrue);
      expect(b.text, 'AUTO HOLD 維持中');
      final p = s.eventBannerFor(portrait: true);
      expect(p.hold, isTrue);
      expect(p.text, 'AUTO HOLD 自動煞車維持中');
    }
  });

  test('paused, released or disconnected: no banner', () {
    expect((holding()..autoHoldPaused = true).eventBanner.hold, isFalse);
    expect((holding()..autoHoldHolding = false).eventBanner.hold, isFalse);
    expect((holding()..isConnected = false).eventBanner.hold, isFalse);
  });

  test('comma alert already about Auto Hold: not shown twice', () {
    final s = holding()
      ..alertSize = 1
      ..alertText1 = '自動煞車維持中';
    expect(s.eventBanner.text, isEmpty);
  });
}
