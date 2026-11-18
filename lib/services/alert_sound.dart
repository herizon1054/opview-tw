// 起步提醒聲音（前車起步 / 綠燈起步）：靜音（預設）/ Google 語音 / 嗶嗶聲
//   Google 語音：手機 Google 文字轉語音（台灣中文預設聲音）；沒有中文語音資料或引擎失敗時改播嗶嗶聲
//   嗶嗶聲：播放 App 內建的 assets/sounds/beep.wav，失敗時改用程式產生的短音
// 直向、橫向都會播放（畫面提示也是直向、橫向都有）。
// Android：MainActivity 的 "alertSound"
//   voice → TextToSpeech（優先使用 Google 文字轉語音引擎，台灣中文），音訊用途為導航語音，會壓低音樂音量
//   beep  → ToneGenerator 雙短音

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'stop_go_alerts.dart';

enum AlertSoundMode { mute, voice, beep }

const _channel = MethodChannel('org.dragonpilot.opview/system');

String alertSoundLabel(AlertSoundMode m) => switch (m) {
  AlertSoundMode.mute => '靜音',
  AlertSoundMode.voice => 'Google 語音',
  AlertSoundMode.beep => '嗶嗶聲',
};

/// 嗶嗶聲的音檔（Flutter asset）
const beepSoundAsset = 'assets/sounds/beep.wav';

String stopGoSpeech(StopGoKind k) => switch (k) {
  StopGoKind.greenLight => '綠燈了，請注意起步',
  StopGoKind.leadDepart => '前車已起步',
};

/// 最近一次播放的結果（顯示設定的試聽按鈕下方顯示；也寫入 log）
final lastAlertSoundStatus = ValueNotifier<String?>(null);

AlertSoundMode? _prepared;

/// 預先準備提醒聲音（App 啟動、設定變更時呼叫）：Android 端把嗶嗶聲載入 SoundPool、
/// 把兩句 Google 語音先合成成 WAV，觸發時直接播放，減少延遲。
Future<void> prepareStopGoSounds(AlertSoundMode mode) async {
  if (mode == _prepared) return;
  _prepared = mode;
  try {
    await _channel.invokeMethod('alertSoundPrepare', {
      'mode': mode.name,
      'texts': [for (final k in StopGoKind.values) stopGoSpeech(k)],
    });
  } on PlatformException catch (e) {
    debugPrint('[opview] 提醒聲音準備失敗：${e.message}');
  } on MissingPluginException {
    // 測試 / 非 Android
  }
}

Future<void> playStopGoSound(StopGoKind kind, AlertSoundMode mode) async {
  if (mode == AlertSoundMode.mute) return;
  final sw = Stopwatch()..start();
  String status;
  try {
    final r = await _channel.invokeMethod<Object?>('alertSound', {
      'mode': mode == AlertSoundMode.voice ? 'voice' : 'beep',
      'text': stopGoSpeech(kind),
      if (mode == AlertSoundMode.beep) 'asset': beepSoundAsset,
    });
    status = r is String ? r : '已送出';
  } on PlatformException catch (e) {
    status = '播放失敗：${e.message}';
  } on MissingPluginException {
    return; // 測試 / 非 Android
  }
  // 送出 N ms：從 Dart 呼叫到 Android 開始播放（不含偵測本身與藍牙輸出延遲）
  debugPrint('[opview] 提醒聲音（${alertSoundLabel(mode)}「${stopGoSpeech(kind)}」）：$status；送出 ${sw.elapsedMilliseconds} ms');
  lastAlertSoundStatus.value = status;
}

/// 國道車速驟降：單聲嗶（1.0 kHz、150 ms，比近距離警示的 1.6 kHz 低；不受起步提醒聲音設定影響）
Future<void> playTdxDropBeep() async {
  String status;
  try {
    final r = await _channel.invokeMethod<Object?>('tdxDropBeep');
    status = r is String ? r : '已送出';
  } on PlatformException catch (e) {
    status = '播放失敗：${e.message}';
  } on MissingPluginException {
    return; // 測試 / 非 Android
  }
  debugPrint('[opview] 國道車速驟降提醒聲：$status');
}

/// 巡航解除：滴滴兩聲（Android 端程式產生 2.0 kHz、80 ms ×2，類似豐田解除定速；不受起步提醒聲音設定影響）
Future<void> playDisengageBeep() async {
  String status;
  try {
    final r = await _channel.invokeMethod<Object?>('disengageBeep');
    status = r is String ? r : '已送出';
  } on PlatformException catch (e) {
    status = '播放失敗：${e.message}';
  } on MissingPluginException {
    return; // 測試 / 非 Android
  }
  debugPrint('[opview] 巡航解除提醒聲：$status');
}

/// 近距離警示：單聲嗶（Android 端程式產生 1.6 kHz、180 ms，與起步提醒的雙聲嗶區隔）
Future<void> playProximityBeep() async {
  String status;
  try {
    final r = await _channel.invokeMethod<Object?>('proximityBeep');
    status = r is String ? r : '已送出';
  } on PlatformException catch (e) {
    status = '播放失敗：${e.message}';
  } on MissingPluginException {
    return; // 測試 / 非 Android
  }
  debugPrint('[opview] 近距離警示聲：$status');
}

// ── 自動煞車維持提示音（2026-11-18）──
// comma 回報 Auto Hold 進入「煞車保持中」的瞬間播一次：靜音（預設）/ Google 語音「自動煞車維持中」/ 貓叫聲 1 / 貓叫聲 2 / 水滴聲 / 吉伊卡哇（蛤）
//   貓叫聲：App 內建 assets/sounds/meow1.wav、meow2.wav（使用者提供的兩段錄音，2026-11-18），
//           已統一為單聲道 44.1 kHz、長度 1.0 秒、響度 -14 LUFS；由使用者在設定選其中一段
//   水滴聲：assets/sounds/water_drop.wav（使用者提供，2026-11-18）：去掉開頭 0.12 秒靜音、長 0.28 秒，
//           原檔太小聲（峰值 -27 dBFS）→ 放大到有聲段 RMS 約 -10 dBFS（比貓叫聲大 6 dB，短促聲音聽起來才不會偏小），峰值 -2.8 dBFS
//   吉伊卡哇（蛤）：assets/sounds/chiikawa_ha.wav（使用者提供，2026-11-18）：長 0.73 秒，
//           原檔 -23.7 LUFS → 調到 -14 LUFS（與貓叫聲相同），峰值 -3.5 dBFS；開頭 10 ms 淡入、結尾 50 ms 淡出
//           ※角色名稱與聲音可能涉及著作權／商標，公開散布前請自行確認授權
//   不受「起步提醒聲音」設定影響。Android：MainActivity 的 "autoHoldSoundPrepare" / "autoHoldSound"
enum AutoHoldSoundMode { mute, voice, meow1, meow2, waterDrop, chiikawaHa }

/// 讀取設定：舊版存的 'meow'（單一貓叫聲）視為貓叫聲 1
AutoHoldSoundMode autoHoldSoundFromName(String? name) => name == 'meow'
    ? AutoHoldSoundMode.meow1
    : AutoHoldSoundMode.values.firstWhere((e) => e.name == name, orElse: () => AutoHoldSoundMode.mute);

String autoHoldSoundLabel(AutoHoldSoundMode m) => switch (m) {
  AutoHoldSoundMode.mute => '靜音',
  AutoHoldSoundMode.voice => 'Google 語音',
  AutoHoldSoundMode.meow1 => '貓叫聲 1',
  AutoHoldSoundMode.meow2 => '貓叫聲 2',
  AutoHoldSoundMode.waterDrop => '水滴聲',
  AutoHoldSoundMode.chiikawaHa => '吉伊卡哇（蛤）',
};

const autoHoldSpeech = '自動煞車維持中';
const meowSoundAssets = ['assets/sounds/meow1.wav', 'assets/sounds/meow2.wav'];
const waterDropSoundAsset = 'assets/sounds/water_drop.wav';
const chiikawaHaSoundAsset = 'assets/sounds/chiikawa_ha.wav';

/// 選項對應的貓叫聲檔（語音 / 靜音為 null）
String? autoHoldSoundAsset(AutoHoldSoundMode m) => switch (m) {
  AutoHoldSoundMode.meow1 => meowSoundAssets[0],
  AutoHoldSoundMode.meow2 => meowSoundAssets[1],
  AutoHoldSoundMode.waterDrop => waterDropSoundAsset,
  AutoHoldSoundMode.chiikawaHa => chiikawaHaSoundAsset,
  _ => null,
};

Map<String, Object?> _autoHoldArgs(AutoHoldSoundMode m) {
  final asset = autoHoldSoundAsset(m);
  return {'mode': asset == null ? m.name : 'meow', 'text': autoHoldSpeech, 'asset': asset};
}

/// 最近一次播放結果（顯示設定試聽按鈕下方顯示）
final lastAutoHoldSoundStatus = ValueNotifier<String?>(null);

AutoHoldSoundMode? _autoHoldPrepared;

/// 預先準備（App 啟動、設定變更時）：語音先合成成 WAV、貓叫聲先載入，觸發時直接播放
Future<void> prepareAutoHoldSound(AutoHoldSoundMode mode) async {
  if (mode == _autoHoldPrepared) return;
  _autoHoldPrepared = mode;
  if (mode == AutoHoldSoundMode.mute) return;
  try {
    await _channel.invokeMethod('autoHoldSoundPrepare', _autoHoldArgs(mode));
  } on PlatformException catch (e) {
    debugPrint('[opview] 自動煞車維持提示音準備失敗：${e.message}');
  } on MissingPluginException {
    // 測試 / 非 Android
  }
}

Future<void> playAutoHoldSound(AutoHoldSoundMode mode) async {
  if (mode == AutoHoldSoundMode.mute) return;
  String status;
  try {
    final r = await _channel.invokeMethod<Object?>('autoHoldSound', _autoHoldArgs(mode));
    status = r is String ? r : '已送出';
  } on PlatformException catch (e) {
    status = '播放失敗：${e.message}';
  } on MissingPluginException {
    return; // 測試 / 非 Android
  }
  debugPrint('[opview] 自動煞車維持提示音（${autoHoldSoundLabel(mode)}）：$status');
  lastAutoHoldSoundStatus.value = status;
}
