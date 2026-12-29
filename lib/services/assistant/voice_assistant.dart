// Gemini 語音助理（2026-11-24；GEMINI_ASSISTANT_zh-TW.md 第 6 節做法 B：文字模式 + 現有 Google 語音）
// 流程：按語音按鈕 → Android 語音辨識（zh-TW，一句）→
//   1. 簡單指令（截圖、開始 / 停止錄影、錄影狀態）直接在手機執行（local_commands.dart）
//   2. 其他交給 Gemini（函式呼叫：take_screenshot / start_recording / stop_recording / get_vehicle_status /
//      get_traffic_ahead（TDX 前方路況）/ get_current_road（所在道路）/ get_weather（Open-Meteo 天氣）/
//      find_nearby_parking、navigate_to_parking（附近停車場，沿用 opview 停車查詢））
//   3. 沒有金鑰、或 Gemini 失敗（額度用完 / 沒網路 / 逾時）時，路況 / 天氣 / 車速問題改用手機直接組一句回答
// → 用 opview 現有的 Google 台灣中文語音念出結果。
// log 只記流程（走本機 / Gemini、呼叫了哪些函式、耗時、錯誤），不記辨識文字與回答內容、不記金鑰。
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaStreamTrack;
import 'package:url_launcher/url_launcher.dart';

import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/tdx/tdx_traffic_core.dart' show tdxDistText;
import 'package:opview/services/tdx/tdx_traffic_service.dart';
import 'package:opview/services/app_platform.dart';
import 'package:opview/services/viewer_system.dart' as system;
import 'gemini_client.dart';
import 'gemini_config.dart';
import 'local_commands.dart';
import 'road_capture.dart';
import 'weather_service.dart';
import 'parking_voice.dart';

enum AssistantPhase { idle, listening, thinking, speaking }

const _assistantChannel = MethodChannel('org.dragonpilot.opview/assistant');
const _systemChannel = MethodChannel('org.dragonpilot.opview/system');

class _ExecResult {
  final String spoken;
  final Map<String, dynamic> result;
  /// 查詢類（要把結果交回 Gemini 組成回答）；動作類直接念 [spoken]
  final bool query;
  const _ExecResult(this.spoken, this.result, {this.query = false});
}

class VoiceAssistant {
  VoiceAssistant._();
  static final instance = VoiceAssistant._();

  final phase = ValueNotifier<AssistantPhase>(AssistantPhase.idle);
  /// 說話中按鈕上顯示的短結果（「已截圖」「開始錄影」、錯誤原因）；Gemini 的一般回答不顯示文字（null）
  final label = ValueNotifier<String?>(null);
  String? _actionLabel;
  /// 查過停車場、問過「要導航嗎」的時間；之後 [parkingOfferKeep] 內回答「好 / 第二個 / 不用」直接處理
  DateTime? _parkingOfferAt;
  static const parkingOfferKeep = Duration(seconds: 90);
  /// 這次說完後要不要自動接著聽（回答是問句，例如「要導航嗎？」）
  bool _listenAfter = false;
  int _speakSeq = 0;
  /// 助理說了話（app.dart 據此讓 TDX 語音播報晚一點再播）
  final _spoke = StreamController<void>.broadcast();
  Stream<void> get spoke => _spoke.stream;

  UIState? _state;
  GeminiClient client = GeminiClient();
  int _session = 0;
  Timer? _speakTimer;
  StreamSubscription<CaptureResult>? _autoSub;

  bool get busy => phase.value != AssistantPhase.idle;

  void attach({required UIState state, required MediaStreamTrack? Function() track}) {
    _state = state;
    RoadCapture.instance.attach(track);
    _autoSub ??= RoadCapture.instance.autoStopped.listen((r) => speak(r.spoken, label: r.spoken));
    system.onAssistantSpeakDone = _onSpeakDone;
    unawaited(GeminiConfig.instance.load());
  }

  /// 語音按鈕：閒置 → 開始聽；聽的時候再按 → 取消；說話中再按 → 停止說話並重新聽；思考中再按 → 取消
  Future<void> trigger() async {
    switch (phase.value) {
      case AssistantPhase.listening:
        _session++;
        phase.value = AssistantPhase.idle;
        await _invoke(_assistantChannel, 'cancel');
        return;
      case AssistantPhase.thinking:
        _session++;
        phase.value = AssistantPhase.idle;
        debugPrint('[opview] 語音助理：使用者取消');
        return;
      case AssistantPhase.speaking:
        await stopSpeaking();
        break;
      case AssistantPhase.idle:
        break;
    }
    final s = ++_session;
    _listenAfter = false;
    label.value = null;
    phase.value = AssistantPhase.listening;
    Map<String, dynamic>? r;
    try {
      r = await _assistantChannel.invokeMapMethod<String, dynamic>('listen', {'lang': 'zh-TW'});
    } on MissingPluginException {
      r = {'error': 'unavailable'};
    } on PlatformException catch (e) {
      r = {'error': 'platform', 'detail': e.message ?? ''};
    }
    if (s != _session) return;
    final text = (r?['text'] as String?)?.trim();
    if (text == null || text.isEmpty) {
      final err = r?['error'] as String? ?? 'no_match';
      debugPrint('[opview] 語音助理：語音辨識沒有結果（$err${r?['detail'] != null ? ' ${r!['detail']}' : ''}）');
      final msg = switch (err) {
        'cancelled' => null,
        'no_match' || 'timeout' => '沒聽清楚，請再按一次',
        'permission' => isIosApp ? '需要麥克風與語音辨識權限，請到「設定 → opview」允許'
            : '需要麥克風權限才能用語音，請到系統設定允許 opview 使用麥克風',
        'unavailable' => isIosApp ? '目前無法使用 iOS 語音辨識，請確認手機可以上網'
            : '這支手機沒有語音辨識服務，請安裝或更新 Google App',
        'network' => '語音辨識需要網路',
        'busy' => '語音辨識忙碌中，請再按一次',
        _ => '語音辨識失敗',
      };
      if (msg == null) {
        phase.value = AssistantPhase.idle;
      } else {
        speak(msg, label: err == 'no_match' || err == 'timeout' ? '沒聽清楚' : '語音辨識失敗');
      }
      return;
    }
    await handleText(text, session: s);
  }

  /// 處理一句話（語音辨識結果；設定頁的測試也走這裡）
  Future<void> handleText(String text, {int? session}) async {
    final s = session ?? ++_session;
    final cfg = GeminiConfig.instance;
    final gemini = cfg.hasKey;
    final local = parseLocalCommand(text, strict: gemini);
    if (local != null) {
      phase.value = AssistantPhase.thinking;
      debugPrint('[opview] 語音助理：本機指令 ${local.action.name}${local.seconds == null ? '' : ' ${local.seconds} 秒'}');
      final msg = await _runLocal(local);
      if (s != _session) return;
      speak(msg, label: msg);
      return;
    }
    // 剛查過停車場（問過要不要導航）：「好」「要」「第二個」直接導航，「不用」就結束（不經 Gemini，最可靠）
    final intent = parseQueryIntent(text);
    final offer = _parkingOfferAt;
    // 問別的事（天氣、路況…）不算回答導航
    if (offer != null && DateTime.now().difference(offer) < parkingOfferKeep &&
        (intent == null || intent == QueryIntent.parking)) {
      final f = parseFollowUp(text, choices: ParkingVoice.instance.last.length);
      if (f != null) {
        _parkingOfferAt = null;
        phase.value = AssistantPhase.thinking;
        debugPrint('[opview] 語音助理：停車導航回覆 ${f.yes ? '第 ${f.index} 個' : '不用'}');
        final msg = f.yes ? await _navigateParking(f.index) : '好，不導航';
        if (s != _session) return;
        _saveHistory([GeminiClient.userText(text)], null, msg);
        speak(msg, label: msg);
        return;
      }
    }
    // 「導航到最近的停車場」：查詢＋導航一次做完（不經 Gemini）
    if (intent == QueryIntent.parking && wantsNavigation(text)) {
      phase.value = AssistantPhase.thinking;
      debugPrint('[opview] 語音助理：本機指令 導航到最近停車場');
      ParkingVoice.instance.last = const [];
      final msg = await _navigateParking(parseFollowUp(text, choices: 5)?.index ?? 1);
      if (s != _session) return;
      _saveHistory([GeminiClient.userText(text)], null, msg);
      speak(msg, label: msg);
      return;
    }
    // 查詢類問題本機優先（2026-11-24，預設、不設開關）：有金鑰也先用手機回答；
    // 要解釋 / 一句問好幾件事 / 句子太長才交給 Gemini（沒金鑰時一律本機）
    // 附近地點（加油站、餐廳、廁所…）：一律在手機處理，打開 Google 地圖搜尋（Gemini 沒有位置也沒有地圖資料）
    if (intent == QueryIntent.poi) {
      final poi = parsePoi(text)!;
      phase.value = AssistantPhase.thinking;
      debugPrint('[opview] 語音助理：本機指令 附近地點（${poi.label}）');
      final msg = await openMapsSearch(poi.query, label: poi.label);
      if (s != _session) return;
      _saveHistory([GeminiClient.userText(text)], null, msg);
      speak(msg, label: msg);
      return;
    }
    if (intent != null && (!gemini || localQueryFirst(text))) {
      phase.value = AssistantPhase.thinking;
      debugPrint('[opview] 語音助理：本機回答 ${intent.name}${gemini ? '' : '（沒有 Gemini 金鑰）'}');
      final msg = await _answerLocally(intent, text);
      if (s != _session) return;
      _saveHistory([GeminiClient.userText(text)], null, msg); // 之後追問 Gemini 接得上
      speak(msg, label: switch (intent) {
        QueryIntent.weather => '天氣',
        QueryIntent.traffic => '前方路況',
        QueryIntent.speed => '車況',
        QueryIntent.road => '所在道路',
        QueryIntent.parking => '附近停車場',
        QueryIntent.time => msg,
        QueryIntent.poi => msg,
      });
      return;
    }
    if (!gemini) {
      debugPrint('[opview] 語音助理：沒有 Gemini 金鑰，非簡單指令略過');
      speak('還沒設定 Gemini 金鑰，目前只能說截圖、錄影、路況、天氣、車速、在哪條路、停車場', label: '未設定 Gemini 金鑰');
      return;
    }
    phase.value = AssistantPhase.thinking;
    final t0 = DateTime.now();
    try {
      final msg = await _askGemini(text, s);
      if (s != _session) return;
      debugPrint('[opview] 語音助理：Gemini 回答（${cfg.model}，${DateTime.now().difference(t0).inMilliseconds} ms）');
      speak(msg.isEmpty ? '好' : msg, label: _actionLabel);
    } on GeminiException catch (e) {
      if (s != _session) return;
      debugPrint('[opview] 語音助理：Gemini 失敗 ${e.kind} ${e.detail}（${cfg.model}，'
          '${DateTime.now().difference(t0).inMilliseconds} ms）');
      // 路況 / 天氣 / 車速：Gemini 不能用時改用手機直接回答（先說原因）
      if (intent != null && e.kind != 'blocked') {
        final msg = await _answerLocally(intent, text);
        if (s != _session) return;
        debugPrint('[opview] 語音助理：改用本機回答 ${intent.name}');
        speak('${e.spoken}。$msg', label: e.spoken);
        return;
      }
      speak(e.spoken, label: e.spoken);
    } catch (e) {
      if (s != _session) return;
      debugPrint('[opview] 語音助理：Gemini 失敗 ${e.runtimeType}');
      speak('Gemini 暫時無法使用', label: 'Gemini 暫時無法使用');
    }
  }

  Future<String> _runLocal(LocalCommand c) async {
    final cap = RoadCapture.instance;
    switch (c.action) {
      case LocalAction.screenshot:
        return (await cap.screenshot()).spoken;
      case LocalAction.startRecording:
        return (await cap.startRecording(seconds: c.seconds, limitSec: GeminiConfig.instance.recordLimitSec)).spoken;
      case LocalAction.stopRecording:
        return (await cap.stopRecording()).spoken;
      case LocalAction.recordingStatus:
        return cap.isRecording ? '正在錄影，已錄 ${spokenDuration(cap.elapsed.value)}' : '目前沒有在錄影';
    }
  }

  Future<String> _askGemini(String text, int s) async {
    _actionLabel = null;
    // 對話記憶（2026-11-24）：2 分鐘內的前幾輪一起送，「要不要導航？」→「好」才接得上
    final contents = <Map<String, dynamic>>[..._recentHistory(), GeminiClient.userText(text)];
    final turnStart = contents.length - 1;
    final (reply, model) = await _generate(contents, fallback: true);
    if (reply.calls.isEmpty) {
      if (reply.text.isEmpty) throw const GeminiException('empty');
      _saveHistory(contents.sublist(turnStart), reply.modelContent, reply.text);
      return reply.text;
    }
    if (s != _session) return '';
    debugPrint('[opview] 語音助理：Gemini 呼叫 ${reply.calls.map((c) => c.name).join('、')}');
    final spoken = <String>[];
    final responses = <({String name, Map<String, dynamic> result})>[];
    var followUp = false;
    for (final c in reply.calls) {
      final r = await _execute(c);
      responses.add((name: c.name, result: r.result));
      if (r.query) {
        followUp = true;
      } else {
        spoken.add(r.spoken);
      }
    }
    if (reply.modelContent != null) {
      contents
        ..add(reply.modelContent!)
        ..add(GeminiClient.functionResponses(responses));
    }
    if (!followUp || s != _session || reply.modelContent == null) {
      _actionLabel = spoken.join('，');
      _saveHistory(contents.sublist(turnStart), null, _actionLabel!);
      return _actionLabel!;
    }
    // 第二輪：把函式結果交回去，讓 Gemini 組成一句回答。第二輪要求的函式照樣執行（例如查完停車場接著導航），
    // 但不再跑第三輪：查詢類的結果不會再交回去
    // 第二輪用第一輪成功的那個模型（Gemini 3 的 thoughtSignature 只認同一個模型），只重試、不換模型
    final (r2, _) = await _generate(contents, model: model, fallback: false);
    if (r2.calls.isNotEmpty) debugPrint('[opview] 語音助理：Gemini 第二輪呼叫 ${r2.calls.map((c) => c.name).join('、')}');
    for (final c in r2.calls) {
      final r = await _execute(c);
      if (!r.query) spoken.add(r.spoken);
    }
    if (r2.text.isNotEmpty) spoken.add(r2.text);
    final answer = spoken.join('。');
    // 第二輪有函式呼叫時不存它的 content（函式結果沒交回去，下一輪送出會缺 functionResponse）
    _saveHistory(contents.sublist(turnStart), r2.calls.isEmpty ? r2.modelContent : null, answer);
    return answer;
  }

  /// 送一次 Gemini 請求，失敗時：
  ///   伺服器忙碌（5xx）/ 逾時 → 0.8 秒後同一個模型重試一次
  ///   每分鐘限制（429，建議等 5 秒內）→ 等建議的時間再試一次
  ///   還是失敗、且是換模型可能會好的錯誤（額度 / 忙碌 / 找不到模型）→ 依序換模型清單裡的其他模型（最多 2 個）
  /// 回傳（回應, 成功的模型）
  Future<(GeminiReply, String)> _generate(List<Map<String, dynamic>> contents,
      {String? model, bool fallback = true, bool tools = true}) async {
    final cfg = GeminiConfig.instance;
    final first = model ?? cfg.model;
    var models = [
      first,
      if (fallback && cfg.autoFallback)
        ...geminiModelChoices.where((m) => m != first).take(2),
    ];
    // 剛失敗過的模型（每日額度用完到太平洋時間午夜、每分鐘限制 / 忙碌 1 分鐘）排到後面，少等一輪失敗
    if (models.length > 1) {
      final now = DateTime.now();
      bool avoid(String m) => (_avoidUntil[m]?.isAfter(now) ?? false);
      models = [...models.where((m) => !avoid(m)), ...models.where(avoid)];
    }
    GeminiException? last;
    for (var i = 0; i < models.length; i++) {
      final m = models[i];
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          cfg.countRequest(m);
          final r = await client.generate(apiKey: cfg.apiKey, model: m, contents: contents, tools: tools);
          if (i > 0) debugPrint('[opview] 語音助理：${models.first} 失敗（${last?.kind}），改用 $m 成功');
          return (r, m);
        } on GeminiException catch (e) {
          last = e;
          debugPrint('[opview] 語音助理：Gemini $m 失敗 ${e.kind} ${e.detail}');
          if (e.modelSpecific) {
            _avoidUntil[m] = DateTime.now().add(e.kind == 'quota' ? const Duration(hours: 1)
                : e.kind == 'model' ? const Duration(hours: 6) : Duration(seconds: (e.retryAfterSec ?? 60).clamp(30, 300).toInt()));
          }
          final retry = (e.kind == 'server' || e.kind == 'timeout') ||
              (e.kind == 'rate' && (e.retryAfterSec ?? 99) <= 5);
          if (attempt == 0 && retry) {
            await Future<void>.delayed(e.kind == 'rate'
                ? Duration(seconds: e.retryAfterSec ?? 1) : const Duration(milliseconds: 800));
            continue;
          }
          if (!e.modelSpecific) rethrow; // 金鑰錯、沒網路、被擋：換模型也沒用
          break;
        }
      }
    }
    throw last ?? const GeminiException('empty');
  }

  final _avoidUntil = <String, DateTime>{};

  // ---- 對話記憶 ----
  static const historyKeep = Duration(minutes: 2);
  static const historyMaxTurns = 3;
  final List<List<Map<String, dynamic>>> _history = [];
  DateTime? _historyAt;

  List<Map<String, dynamic>> _recentHistory() {
    final at = _historyAt;
    if (at == null || DateTime.now().difference(at) > historyKeep) {
      _history.clear();
      return const [];
    }
    return [for (final t in _history) ...t];
  }

  /// 存一輪：使用者那句＋（函式呼叫與結果）＋模型最後的回答。
  /// 最後一定以 model 的文字結尾，下一輪的 user 才不會接在 user 後面
  void _saveHistory(List<Map<String, dynamic>> turn, Map<String, dynamic>? modelContent, String answer) {
    final t = [...turn];
    if (modelContent != null) {
      t.add(modelContent);
    } else {
      t.add({
        'role': 'model',
        'parts': [
          {'text': answer.isEmpty ? '好' : answer}
        ],
      });
    }
    _history.add(t);
    while (_history.length > historyMaxTurns) {
      _history.removeAt(0);
    }
    _historyAt = DateTime.now();
  }

  Future<_ExecResult> _execute(GeminiCall c) async {
    final cap = RoadCapture.instance;
    final note = (c.args['note'] as String?)?.trim() ?? '';
    switch (c.name) {
      case 'take_screenshot':
        final r = await cap.screenshot(note: note);
        return _ExecResult(r.spoken, {'ok': r.ok, 'message': r.spoken});
      case 'start_recording':
        final r = await cap.startRecording(
            seconds: (c.args['seconds'] as num?)?.round(), note: note, limitSec: GeminiConfig.instance.recordLimitSec);
        return _ExecResult(r.spoken, {'ok': r.ok, 'message': r.spoken});
      case 'stop_recording':
        final r = await cap.stopRecording();
        return _ExecResult(r.spoken, {'ok': r.ok, 'message': r.spoken});
      case 'get_vehicle_status':
        return _ExecResult('', vehicleStatus(), query: true);
      case 'get_traffic_ahead':
        return _ExecResult('', trafficAhead(), query: true);
      case 'get_weather':
        return _weather((c.args['place'] as String?)?.trim());
      case 'get_current_road':
        return _ExecResult('', await currentRoad(), query: true);
      case 'find_nearby_parking':
        final r = await ParkingVoice.instance.nearest(count: (c.args['count'] as num?)?.round() ?? 3);
        if (ParkingVoice.instance.last.isNotEmpty) _parkingOfferAt = DateTime.now();
        return _ExecResult('', r, query: true);
      case 'search_nearby_places':
        final q = (c.args['query'] as String?)?.trim() ?? '';
        if (q.isEmpty) return const _ExecResult('請說要找什麼地方', {'ok': false});
        final msg = await openMapsSearch(q);
        return _ExecResult(msg, {'message': msg});
      case 'navigate_to_parking':
        final msg = await _navigateParking((c.args['index'] as num?)?.round() ?? 1);
        return _ExecResult(msg, {'message': msg});
      default:
        return _ExecResult('', {'error': '沒有這個功能：${c.name}'}, query: true);
    }
  }

  /// 附近地點（2026-11-25，方案 B）：打開 Google 地圖 App 搜尋 [query]，結果在地圖上看、點一下導航。
  /// 有定位時用 geo:緯度,經度?q=關鍵字（以目前位置為中心搜尋）；沒有定位用 Google 地圖網址（App 會以目前位置搜尋）。
  /// 不用金鑰、不耗任何額度；opview 會切到背景（開背景執行才保留連線）。
  Future<String> openMapsSearch(String query, {String? label}) async {
    final name = label ?? query;
    final pos = await WeatherService.instance.lastKnown();
    final uris = <Uri>[
      if (pos != null && !isIosApp) Uri.parse('geo:${pos.lat.toStringAsFixed(6)},${pos.lon.toStringAsFixed(6)}?q=${Uri.encodeComponent(query)}'),
      Uri.https('www.google.com', '/maps/search/', {'api': '1', 'query': query}),
    ];
    for (final u in uris) {
      try {
        if (await launchUrl(u, mode: LaunchMode.externalApplication)) {
          debugPrint('[opview] 語音助理：打開地圖搜尋（${u.scheme}，$name）');
          // 廁所：地圖上的公廁不一定多，提醒超商、加油站通常可以借
          return name == '廁所'
              ? '幫你打開 Google 地圖，找附近的廁所。便利商店和加油站通常也可以借'
              : '幫你打開 Google 地圖，找附近的$name';
        }
      } catch (_) {}
    }
    return '無法開啟 Google 地圖';
  }

  /// 導航到停車場：還沒查過（或查詢結果超過 5 分鐘）就先查一次再導航
  /// （「導航到最近的停車場」一句話時，Gemini 常常直接叫 navigate_to_parking，或和查詢同時叫）
  Future<String> _navigateParking(int index) async {
    final pv = ParkingVoice.instance;
    if (pv.last.isEmpty || pv.lastAt == null || DateTime.now().difference(pv.lastAt!) > const Duration(minutes: 5)) {
      final r = await pv.nearest();
      if (pv.last.isEmpty) return ParkingVoice.spokenSummary(r);
    }
    _parkingOfferAt = null;
    return pv.navigate(index);
  }

  Future<_ExecResult> _weather(String? place) async {
    try {
      return _ExecResult('', await WeatherService.instance.query(place: place), query: true);
    } on WeatherException catch (e) {
      debugPrint('[opview] 語音助理：天氣查詢失敗 ${e.spoken} ${e.detail}');
      return _ExecResult('', {'error': e.spoken}, query: true);
    }
  }

  /// get_traffic_ahead 的內容（opview 手機端 TDX 已經抓好的資料，不另外查詢）
  Map<String, dynamic> trafficAhead() {
    final s = _state;
    if (s == null || !s.tdxEnabled) {
      return {'available': false, 'reason': 'TDX 路況顯示沒有開啟（手機顯示設定）'};
    }
    const unit = 'km/h'; // 單位固定公制（2026-12-17 英制 mph 移除）
    final next = s.tdxNextSpeedDisplay;
    final rows = s.tdxEventRows;
    final evText = s.tdxEventText;
    final q = s.tdxQueueInfo;
    final lanes = s.tdxLanes;
    final drop = s.tdxDropText;
    if (next == null && rows.isEmpty && evText.isEmpty && q == null && lanes == null) {
      return {
        'available': false,
        'reason': '目前沒有前方路況資料',
        'tdx_status': TdxTrafficService.instance.status.value,
      };
    }
    final cong = switch (s.tdxCongestion) {
      'smooth' => '順暢', 'slow' => '車多', 'congested' => '壅塞', _ => '不明',
    };
    return {
      'available': true,
      'speed_unit': unit,
      if (next != null) 'next_section_speed': next,
      'congestion': cong,
      'events': rows.isNotEmpty
          ? [for (final e in rows) {'event': e.what, if (e.dist.isNotEmpty) 'distance': e.dist}]
          : (evText.isEmpty ? '沒有' : evText),
      if (q != null)
        'freeway_queue': {
          'starts_in': q.d < 50 ? '已經在回堵中' : tdxDistText(q.d),
          'length': '${tdxDistText(q.len)}${q.open ? '以上' : ''}',
          'average_speed': q.avg,
          'slowest_speed': q.min,
        },
      if (lanes != null)
        'lane_speeds_inner_to_outer': {'distance': tdxDistText(lanes.d), 'speeds': lanes.speeds},
      if (drop.isNotEmpty) 'speed_drop_warning': drop,
      if (s.isConnected) 'own_speed': (s.vEgo * 3.6).round(),
    };
  }

  /// 沒有 Gemini 時直接念的一句話
  Future<String> _answerLocally(QueryIntent intent, [String text = '']) async {
    switch (intent) {
      case QueryIntent.weather:
        try {
          final w = await WeatherService.instance.query(place: weatherPlace(text));
          return WeatherService.spokenSummary(w, tomorrow: asksTomorrow(text));
        } on WeatherException catch (e) {
          return e.spoken;
        }
      case QueryIntent.traffic:
        return spokenTraffic(trafficAhead());
      case QueryIntent.road:
        return spokenRoad(await currentRoad());
      case QueryIntent.parking:
        final r = await ParkingVoice.instance.nearest();
        if (ParkingVoice.instance.last.isEmpty) return ParkingVoice.spokenSummary(r);
        _parkingOfferAt = DateTime.now();
        return '${ParkingVoice.spokenSummary(r)}。要導航嗎？';
      case QueryIntent.time:
        return spokenTime(DateTime.now(), text);
      case QueryIntent.poi:
        final poi = parsePoi(text);
        if (poi == null) return '請說要找什麼地方';
        return openMapsSearch(poi.query, label: poi.label);
      case QueryIntent.speed:
        final v = vehicleStatus();
        if (v['connected_to_comma'] != true) return '目前沒有連上 comma';
        final unit = v['speed_unit'] == 'km/h' ? '公里' : '英里';
        final lead = v['lead_car'];
        final leadText = lead is Map ? '，前車 ${lead['distance_m']} 公尺' : '，沒有偵測到前車';
        return '時速 ${v['speed']} $unit$leadText';
    }
  }

  /// get_current_road 的內容：TDX 所在路段（opview 已經在算）＋手機地理編碼路名；
  /// TDX 沒在跑（沒開 TDX / 沒金鑰）時，自己定位一次再查路名
  Future<Map<String, dynamic>> currentRoad() async {
    final s = _state;
    final tdx = TdxTrafficService.instance;
    final kind = switch (s?.tdxAuth) {
      'Freeway' => '國道', 'Highway' => '省道', 'City' => '市區道路', _ => null,
    };
    final road = s?.tdxRoadName ?? '';
    final section = s?.tdxSectionName ?? '';
    var street = tdx.geocodedRoad;
    var city = tdx.cityName;
    final hd = tdx.heading;
    if (!tdx.hasFreshFix || (kind == null && street.isEmpty)) {
      try {
        final w = await WeatherService.instance.locate();
        street = w.street.isNotEmpty ? w.street : street;
        city ??= w.city;
      } on WeatherException catch (e) {
        if (kind == null && street.isEmpty) return {'available': false, 'reason': e.spoken};
      }
    }
    if (kind == null && road.isEmpty && street.isEmpty && city == null) {
      return {'available': false, 'reason': '目前查不到所在道路'};
    }
    return {
      'available': true,
      if (kind != null) 'road_type': kind,
      if (road.isNotEmpty) 'road_name': road,
      if (section.isNotEmpty && section != road) 'section': section,
      if (street.isNotEmpty) 'street_from_map': street,
      if (city != null) 'city': city,
      if (hd != null) 'heading': compassText(hd),
      if (kind == null) 'note': '不在 TDX 國道 / 省道 / 市區路段上，以手機地圖路名為準',
    };
  }

  /// 0–360 度 → 「往北」「往東南」
  static String compassText(double deg) {
    const names = ['北', '東北', '東', '東南', '南', '西南', '西', '西北'];
    return '往${names[((deg % 360) / 45).round() % 8]}';
  }

  /// get_current_road 結果 → 一句話
  static String spokenRoad(Map<String, dynamic> r) {
    if (r['available'] != true) return '${r['reason'] ?? '目前查不到所在道路'}';
    final b = StringBuffer('目前在');
    final name = r['road_name'] ?? r['street_from_map'];
    if (r['city'] != null && r['road_type'] != '國道') b.write(r['city']);
    b.write(name ?? '不明道路');
    if (r['section'] != null) b.write('，${r['section']}');
    if (r['heading'] != null) b.write('，${r['heading']}');
    return b.toString();
  }

  /// get_traffic_ahead 結果 → 一句話（事故 / 封閉 > 回堵 > 前方車速）
  static String spokenTraffic(Map<String, dynamic> t) {
    if (t['available'] != true) return '${t['reason'] ?? '目前沒有前方路況資料'}';
    final unit = t['speed_unit'] == 'km/h' ? '公里' : '英里';
    final parts = <String>[];
    final ev = t['events'];
    if (ev is List && ev.isNotEmpty) {
      final e = ev.first as Map;
      parts.add('${e['distance'] != null ? '前方${(e['distance'] as String).replaceAll(' km', '公里').replaceAll(' m', '公尺')}' : '前方'}${e['event']}'
          '${ev.length > 1 ? '，另有 ${ev.length - 1} 個事件' : ''}');
    } else if (ev is String && ev != '沒有') {
      parts.add(ev);
    }
    final q = t['freeway_queue'];
    if (q is Map) {
      parts.add(q['starts_in'] == '已經在回堵中'
          ? '目前在回堵中，還有${q['length']}，均速 ${q['average_speed']}'
          : '${q['starts_in']}後開始回堵${q['length']}，均速 ${q['average_speed']}');
    }
    if (t['next_section_speed'] != null) {
      parts.add('前方車速 ${t['next_section_speed']} $unit，${t['congestion']}');
    }
    return parts.isEmpty ? '前方路況順暢，沒有事件' : parts.join('。');
  }

  /// get_vehicle_status 的內容（只讀 UIState，不碰 comma）
  Map<String, dynamic> vehicleStatus() {
    final s = _state;
    final cap = RoadCapture.instance;
    final rec = cap.isRecording ? {'recording': true, 'recorded_seconds': cap.elapsed.value} : {'recording': false};
    if (s == null || !s.isConnected) return {'connected_to_comma': false, ...rec};
    const unit = 'km/h'; // 單位固定公制（2026-12-17 英制 mph 移除）
    double conv(double ms) => ms * 3.6;
    final lead = s.leadDistance;
    final vRel = (s.leadOne?['vRel'] as num?)?.toDouble();
    final headway = s.leadHeadway;
    final alert = [s.alertText1, s.alertText2].where((t) => t.trim().isNotEmpty).join('，');
    return {
      'connected_to_comma': true,
      'speed': conv(s.vEgo).round(),
      'speed_unit': unit,
      'gear': s.gearShifter,
      'openpilot_engaged': s.enabled,
      'experimental_mode': s.e2eBadge, // 2026-12-18：同右上角符號，看 OSM 判定（實驗模式開關已取消）
      if (s.personality.isNotEmpty) 'following_personality': s.personality,
      if (s.isCruiseSet) 'set_speed': s.setSpeed.round(),
      'current_alert': alert.isEmpty ? '沒有' : alert,
      'lead_car': lead == null
          ? '沒有偵測到前車'
          : {
              'distance_m': lead.round(),
              if (vRel != null) 'relative_speed': conv(vRel).round(),
              if (headway != null) 'headway_seconds': double.parse(headway.toStringAsFixed(1)),
            },
      if (s.tdxEnabled) 'tdx_congestion': s.tdxCongestion,
      if (s.tdxEnabled && s.tdxEventText.isNotEmpty) 'tdx_event_ahead': s.tdxEventText,
      if (s.tdxEnabled && s.tdxNextSpeedDisplay != null) 'tdx_next_section_speed': s.tdxNextSpeedDisplay,
      ...rec,
    };
  }

  /// 念一句話（Google 台灣中文語音），狀態顯示「說話中」到大約念完；[label] 是按鈕上顯示的短結果
  void speak(String text, {String? label}) {
    final t = text.trim();
    if (t.isEmpty) {
      phase.value = AssistantPhase.idle;
      return;
    }
    this.label.value = label;
    phase.value = AssistantPhase.speaking;
    _spoke.add(null);
    final seq = ++_speakSeq;
    // 回答是問句（「要導航嗎？」）：念完自動接著聽一次，不用再按按鈕
    _listenAfter = GeminiConfig.instance.enabled && RegExp(r'(嗎|呢|？|\?)\s*$').hasMatch(t);
    final rate = GeminiConfig.instance.speechRate;
    unawaited(_systemChannel.invokeMethod<String>('assistantSpeak', t).then((r) {
      if (r != null && !r.startsWith('語音播放中')) debugPrint('[opview] 語音助理：$r');
    }).catchError((Object e) {
      debugPrint('[opview] 語音助理：語音播放失敗 ${e.runtimeType}');
      return null;
    }));
    // Google 台灣中文 1.4 倍速大約每字 0.2 秒（其他語速依比例）
    _speakTimer?.cancel();
    // 沒收到念完通知時的備援（第一次初始化語音引擎時用的是起步提醒的 utterance，不會通知）：只回到待命，不自動聆聽
    _speakTimer = Timer(Duration(milliseconds: 1500 + (t.length * 250 * 1.4 / rate).round()), () {
      if (seq != _speakSeq) return;
      _listenAfter = false;
      if (phase.value == AssistantPhase.speaking) phase.value = AssistantPhase.idle;
    });
  }

  /// Android 文字轉語音念完（MainActivity → viewer_system → 這裡）。
  /// 被新的語音 QUEUE_FLUSH 蓋掉的那一句不會呼叫（Android 改呼叫 onStop）
  void _onSpeakDone() {
    _speakTimer?.cancel();
    final again = _listenAfter && (phase.value == AssistantPhase.speaking || phase.value == AssistantPhase.idle);
    _listenAfter = false;
    if (phase.value == AssistantPhase.speaking) phase.value = AssistantPhase.idle;
    if (again) {
      debugPrint('[opview] 語音助理：回答是問句，自動接著聆聽');
      // 稍等一下，避免收到自己聲音的尾巴
      Timer(const Duration(milliseconds: 250), () {
        if (phase.value == AssistantPhase.idle) unawaited(trigger());
      });
    }
  }

  Future<void> stopSpeaking() async {
    _listenAfter = false;
    _speakTimer?.cancel();
    if (phase.value == AssistantPhase.speaking) phase.value = AssistantPhase.idle;
    await _invoke(_systemChannel, 'assistantStopSpeak');
  }

  static Future<void> _invoke(MethodChannel ch, String method) async {
    try {
      await ch.invokeMethod<void>(method);
    } on MissingPluginException {
      // 測試 / 非 Android
    } on PlatformException {
      // best-effort
    }
  }
}
