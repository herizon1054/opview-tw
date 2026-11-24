// 背景執行（v2.0.14，2026-11-24 依使用者：語音都必須能在背景使用）：
// 任何一項會發出聲音的提醒開啟，離開 App 就保持連線（app.dart _wantBackground → 前景服務）。
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/alert_sound.dart';
import 'package:opview/services/viewer_settings.dart';

void main() {
  ViewerSettings quiet() => ViewerSettings()
    ..greenLightAlert = false
    ..leadDepartAlert = false
    ..alertSound = AlertSoundMode.mute
    ..tdx = false
    ..tdxVoice = false
    ..tdxDropBeep = false
    ..proximityAlert = false
    ..disengageAlert = false
    ..autoHoldSound = AutoHoldSoundMode.mute;

  test('全部關閉：不需要背景執行', () {
    expect(backgroundSoundWanted(quiet()), isFalse);
  });

  test('起步提醒要有聲音才算', () {
    final s = quiet()..leadDepartAlert = true;
    expect(backgroundSoundWanted(s), isFalse);
    s.alertSound = AlertSoundMode.voice;
    expect(backgroundSoundList(s), ['起步提醒']);
  });

  test('只開 TDX 語音 / 車速驟降也保持背景（原本不會）', () {
    expect(backgroundSoundList(quiet()..tdx = true..tdxVoice = true), ['TDX 語音播報']);
    expect(backgroundSoundList(quiet()..tdx = true..tdxDropBeep = true), ['國道車速驟降']);
    // TDX 總開關關閉：TDX 的聲音都不會響
    expect(backgroundSoundWanted(quiet()..tdxVoice = true..tdxDropBeep = true), isFalse);
  });

  test('近距離警示、巡航解除、煞車保持提示音', () {
    expect(backgroundSoundList(quiet()..proximityAlert = true), ['近距離警示']);
    expect(backgroundSoundList(quiet()..disengageAlert = true), ['巡航解除']);
    expect(backgroundSoundList(quiet()..autoHoldSound = AutoHoldSoundMode.voice), ['煞車保持提示音']);
  });
}
