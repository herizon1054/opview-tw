// 起步提醒聲音（前車起步 / 綠燈起步）：靜音（預設）/ Google 語音 / 嗶嗶聲
//   Google 語音：手機 Google 文字轉語音（台灣中文預設聲音）；沒有中文語音資料或引擎失敗時改播嗶嗶聲
//   嗶嗶聲：播放 App 內建的 assets/sounds/beep.wav，失敗時改用程式產生的短音
// 直向、橫向都會播放（畫面提示也是直向、橫向都有）。
// Android：MainActivity 的 "alertSound"
//   voice → TextToSpeech（優先使用 Google 文字轉語音引擎，台灣中文），音訊用途為導航語音，會壓低音樂音量
//   beep  → ToneGenerator 雙短音

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'app_platform.dart';
import 'stop_go_alerts.dart';
import 'tdx/tdx_voice.dart' show tdxVoiceAllSegments;

enum AlertSoundMode { mute, voice, beep }

const _channel = MethodChannel('org.dragonpilot.opview/system');

String get _voiceLabel => isIosApp ? 'iOS 語音' : 'Google 語音';

String alertSoundLabel(AlertSoundMode m) => switch (m) {
  AlertSoundMode.mute => '靜音',
  AlertSoundMode.voice => _voiceLabel,
  AlertSoundMode.beep => '嗶嗶聲',
};

/// 嗶嗶聲的音檔（Flutter asset）
const beepSoundAsset = 'assets/sounds/beep.wav';

String stopGoSpeech(StopGoKind k) => switch (k) {
  StopGoKind.greenLight => '綠燈了，請注意起步',
  StopGoKind.leadDepart => '前車已起步',
};

/// 近距離警示低速（1–19 km/h）的語音（2026-12-01）
const collisionSpeech = '注意碰撞';

/// 測速照相超速提示（2026-12-16 第五版，依使用者：「追加語音提示前方測速照相限速（看參數是多少）您已超速，請調整巡航車速」）
/// [over]：false = 沒超速（容許值「關閉（僅語音通知）」時不管車速都提示），只報測速點和速限
String speedCameraSpeech(int limitKph, {bool over = true}) =>
    '前方測速照相，限速$limitKph公里${over ? '，您已超速，請調整巡航車速' : ''}';

/// 最近一次播放的結果（顯示設定的試聽按鈕下方顯示；也寫入 log）
final lastAlertSoundStatus = ValueNotifier<String?>(null);

AlertSoundMode? _prepared;

/// 預先準備提醒聲音（App 啟動、設定變更時呼叫）：Android 端把嗶嗶聲載入 SoundPool、
/// 把兩句 Google 語音先合成成 WAV，觸發時直接播放，減少延遲。
Future<void> prepareStopGoSounds(AlertSoundMode mode) async {
  if (mode == _prepared) return;
  _prepared = mode;
  try {
    // 2026-12-01：近距離警示低速語音「注意碰撞」只要開了近距離警示就一定播，不看起步提醒的聲音設定，
    //   所以一律以 voice 準備（初始化文字轉語音、預先合成；嗶嗶聲也照樣載入）。起步提醒實際播什麼仍依 [mode]。
    //   語速與起步提醒、TDX 播報、語音助理共用（顯示設定「說話速度」）；改語速時 Android 端會用新語速重新合成。
    await _channel.invokeMethod('alertSoundPrepare', {
      'mode': 'voice',
      'texts': [for (final k in StopGoKind.values) stopGoSpeech(k), collisionSpeech],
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

/// TDX 語音播報（v2.0.11）：試聽 / 實際播報的最近一次結果（設定頁試聽按鈕下方顯示；也寫入 log）
final lastTdxVoiceStatus = ValueNotifier<String?>(null);

/// 試聽用的播報稿（片段）
const tdxVoiceSampleSegments = ['前方1公里', '有事故，請減速注意'];

/// 預先合成 TDX 語音的所有片段（參考前車起步提醒：App 打開、設定開啟時呼叫）。
/// Android 端把每段合成成 WAV 存在手機，播放時接起來播；沒合成好的改用即時語音。
/// 全部合成完會記住（v2.0.12），之後打開 App 不再檢查、不再合成；播報片段或語音引擎 / 聲音變了才補合成
Future<void> prepareTdxVoice() async {
  try {
    await _channel.invokeMethod('tdxVoicePrepare', {'texts': tdxVoiceAllSegments()});
  } on PlatformException catch (e) {
    debugPrint('[opview] TDX 語音播報準備失敗：${e.message}');
  } on MissingPluginException {
    // 測試 / 非 Android
  }
}

/// TDX 語音片段的預先合成進度（v2.0.12；Android 回報 tdxVoiceProgress）。
/// [running] 合成中；[ready] 已有檔案的片段數；[failed] 這次合成失敗（改用即時語音）的片段數
class TdxVoiceSynth {
  final int ready, failed, total;
  final bool running;
  const TdxVoiceSynth({required this.ready, required this.failed, required this.total, required this.running});
  /// 已處理（成功＋失敗）的比例
  double get fraction => total <= 0 ? 1 : ((ready + failed) / total).clamp(0.0, 1.0);
  int get remaining => (total - ready - failed).clamp(0, total);
}

/// 最近一次回報的合成進度；還沒回報為 null（沒開 TDX 語音、非 Android、沒有中文語音）
final tdxVoiceSynth = ValueNotifier<TdxVoiceSynth?>(null);

/// Android 端的 tdxVoiceProgress（viewer_system 的 handler 轉過來）
void onTdxVoiceProgress(Object? args) {
  if (args is! Map) return;
  int n(Object? v) => v is num ? v.toInt() : 0;
  final s = TdxVoiceSynth(ready: n(args['ready']), failed: n(args['failed']), total: n(args['total']),
      running: args['running'] == true);
  if (s.running) {
    debugPrint('[opview] TDX 語音播報：合成中 ${s.ready + s.failed}/${s.total}');
  }
  tdxVoiceSynth.value = s;
}

/// 設定「重新合成」：刪掉已合成的片段全部重做（換了語音、或有片段失敗時用）
Future<void> resynthTdxVoice() async {
  try {
    await _channel.invokeMethod('tdxVoiceResynth');
  } on PlatformException catch (e) {
    debugPrint('[opview] TDX 語音播報重新合成失敗：${e.message}');
  } on MissingPluginException {
    // 測試 / 非 Android
  }
}

/// 播一則 TDX 語音（[segments] 接起來就是整句）。Android：片段都預先合成好 → 接起來直接播；
/// 否則即時合成整句、排在正在播的語音之後。起步提醒等其他提醒播放時會停掉正在播的 TDX 語音
Future<void> playTdxVoice(List<String> segments) async {
  final text = segments.join();
  String status;
  try {
    final r = await _channel.invokeMethod<Object?>('tdxSpeak', {'text': text, 'segments': segments});
    status = r is String ? r : '已送出';
  } on PlatformException catch (e) {
    status = '播放失敗：${e.message}';
  } on MissingPluginException {
    return; // 測試 / 非 Android
  }
  lastTdxVoiceStatus.value = status;
  debugPrint('[opview] TDX 語音播報「$text」：$status');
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

/// 測速照相超速提示：用起步提醒的同一個語音引擎即時合成（和「注意碰撞」相同的播放路徑，不看起步提醒的聲音設定）
Future<void> playSpeedCameraVoice(int limitKph, {bool over = true}) async {
  final text = speedCameraSpeech(limitKph, over: over);
  String status;
  try {
    final r = await _channel.invokeMethod<Object?>('alertSound', {'mode': 'voice', 'text': text});
    status = r is String ? r : '已送出';
  } on PlatformException catch (e) {
    status = '播放失敗：${e.message}';
  } on MissingPluginException {
    return; // 測試 / 非 Android
  }
  debugPrint('[opview] 測速照相語音「$text」：$status');
}

/// 近距離警示（低速 1–19 km/h）：Google 語音「注意碰撞」。開了近距離警示就一定播，不看起步提醒的聲音設定；
/// 語速、聲音與起步提醒相同（同一個語音引擎、同一個「說話速度」設定）。沒有中文語音時 Android 端改播嗶聲。
Future<void> playCollisionVoice() async {
  String status;
  try {
    final r = await _channel.invokeMethod<Object?>('alertSound', {'mode': 'voice', 'text': collisionSpeech});
    status = r is String ? r : '已送出';
  } on PlatformException catch (e) {
    status = '播放失敗：${e.message}';
  } on MissingPluginException {
    return; // 測試 / 非 Android
  }
  debugPrint('[opview] 近距離警示語音「$collisionSpeech」：$status');
}

// ── 自動煞車維持提示音（2026-11-18）──
// comma 回報 Auto Hold 進入「煞車保持中」的瞬間播一次：靜音（預設）/ Google 語音「自動煞車維持中」/ 貓叫聲 1 / 貓叫聲 2 / 水滴聲
//   貓叫聲：App 內建 assets/sounds/meow1.wav、meow2.wav（使用者提供的兩段錄音，2026-11-18），
//           已統一為單聲道 44.1 kHz、長度 1.0 秒、響度 -14 LUFS；由使用者在設定選其中一段
//   水滴聲：assets/sounds/water_drop.wav（使用者提供，2026-11-18）：去掉開頭 0.12 秒靜音、長 0.28 秒，
//           原檔太小聲（峰值 -27 dBFS）→ 放大到有聲段 RMS 約 -10 dBFS（比貓叫聲大 6 dB，短促聲音聽起來才不會偏小），峰值 -2.8 dBFS
//   不受「起步提醒聲音」設定影響。Android：MainActivity 的 "autoHoldSoundPrepare" / "autoHoldSound"
enum AutoHoldSoundMode { mute, voice, meow1, meow2, waterDrop }

/// 讀取設定：舊版存的 'meow'（單一貓叫聲）視為貓叫聲 1；已移除的選項（例如 chiikawaHa）回到靜音
AutoHoldSoundMode autoHoldSoundFromName(String? name) => name == 'meow'
    ? AutoHoldSoundMode.meow1
    : AutoHoldSoundMode.values.firstWhere((e) => e.name == name, orElse: () => AutoHoldSoundMode.mute);

String autoHoldSoundLabel(AutoHoldSoundMode m) => switch (m) {
  AutoHoldSoundMode.mute => '靜音',
  AutoHoldSoundMode.voice => _voiceLabel,
  AutoHoldSoundMode.meow1 => '貓叫聲 1',
  AutoHoldSoundMode.meow2 => '貓叫聲 2',
  AutoHoldSoundMode.waterDrop => '水滴聲',
};

const autoHoldSpeech = '自動煞車維持中';
const meowSoundAssets = ['assets/sounds/meow1.wav', 'assets/sounds/meow2.wav'];
const waterDropSoundAsset = 'assets/sounds/water_drop.wav';

/// 選項對應的貓叫聲檔（語音 / 靜音為 null）
String? autoHoldSoundAsset(AutoHoldSoundMode m) => switch (m) {
  AutoHoldSoundMode.meow1 => meowSoundAssets[0],
  AutoHoldSoundMode.meow2 => meowSoundAssets[1],
  AutoHoldSoundMode.waterDrop => waterDropSoundAsset,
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
