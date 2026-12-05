// Gemini API 用戶端（文字模式 + 函式呼叫；GEMINI_ASSISTANT_zh-TW.md 第 6 節做法 B）
// REST：POST https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent
// 金鑰放在 x-goog-api-key 標頭（不放網址，log 不會出現）。
// 第二輪（回傳函式結果）時，把模型第一輪回的 content 原封不動送回去（Gemini 3 的 thoughtSignature 在裡面）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

class GeminiCall {
  final String name;
  final Map<String, dynamic> args;
  const GeminiCall(this.name, this.args);
  @override
  String toString() => '$name($args)';
}

class GeminiReply {
  /// 模型回的文字（不含 thought）
  final String text;
  final List<GeminiCall> calls;
  /// 模型這一輪的 content（第二輪要原封不動送回）
  final Map<String, dynamic>? modelContent;
  const GeminiReply(this.text, this.calls, this.modelContent);
}

/// [kind]：quota（每日額度用完）/ rate（每分鐘請求太多）/ key / model / network / timeout /
/// server（Google 伺服器忙碌，免費方案常見的 503）/ blocked / empty / bad_response
class GeminiException implements Exception {
  final String kind;
  final String detail;
  /// 429 回應建議的等待秒數（RetryInfo.retryDelay）；沒有為 null
  final int? retryAfterSec;
  const GeminiException(this.kind, [this.detail = '', this.retryAfterSec]);

  /// 換一個模型可能就會成功的錯誤（每個模型的免費額度分開算；伺服器忙碌通常只有某個模型）
  bool get modelSpecific => kind == 'quota' || kind == 'rate' || kind == 'server' || kind == 'model' || kind == 'timeout';

  /// 開車時念給使用者聽的一句話
  String get spoken => switch (kind) {
        'quota' => '今天的 AI 額度用完了',
        'rate' => '問得太頻繁，請等${retryAfterSec != null && retryAfterSec! <= 90 ? ' $retryAfterSec 秒' : '一下'}再問',
        'server' => 'Gemini 伺服器忙碌，請再說一次',
        'key' => 'Gemini 金鑰無效，請到設定檢查',
        'model' => '找不到這個 Gemini 模型，請到設定換一個',
        'network' => '目前沒有網路',
        'timeout' => 'Gemini 回應太慢，請再說一次',
        'blocked' => '這個問題 Gemini 不回答',
        'empty' => 'Gemini 沒有回答',
        _ => 'Gemini 暫時無法使用',
      };

  @override
  String toString() => 'GeminiException($kind${detail.isEmpty ? '' : ': $detail'})';
}

/// 函式宣告（型別用 proto 的大寫名稱；沒有參數的函式不放 parameters：空的 OBJECT 會被 API 拒絕）。
/// 只有道路截圖 / 錄影（只存在手機）與唯讀車況。
/// 會影響車輛控制的動作（接管、巡航速度、實驗模式、comma 參數）一律不宣告，模型叫不到。
const assistantFunctionDeclarations = <Map<String, dynamic>>[
  {
    'name': 'take_screenshot',
    'description': '擷取目前的道路畫面（comma 前鏡頭，不含 opview 介面）存到手機相簿。'
        '使用者說截圖、拍照、拍一張、記錄畫面時使用。',
    'parameters': {
      'type': 'OBJECT',
      'properties': {
        'note': {'type': 'STRING', 'description': '使用者說的原因或備註（例如「剛剛誤煞」），沒有就省略'},
      },
    },
  },
  {
    'name': 'start_recording',
    'description': '開始錄下道路畫面（comma 前鏡頭，無聲音），存到手機相簿。'
        '使用者說錄影、開始錄、錄一段時使用。',
    'parameters': {
      'type': 'OBJECT',
      'properties': {
        'seconds': {
          'type': 'INTEGER',
          'description': '錄多久（秒）。使用者有說時間才填，例如「錄 30 秒」= 30、「錄兩分鐘」= 120；沒說就省略',
        },
        'note': {'type': 'STRING', 'description': '使用者說的原因或備註，沒有就省略'},
      },
    },
  },
  {
    'name': 'stop_recording',
    'description': '停止目前的道路錄影並存到相簿。使用者說停止錄影、結束錄影、不要錄了時使用。',
  },
  {
    'name': 'get_vehicle_status',
    'description': '讀取目前車況：本車車速、檔位、巡航設定車速、openpilot 是否啟用、E2E 模式（舊稱實驗模式；關閉為輕鬆模式）、跟車個性、'
        '目前警示、前車距離與相對速度、是否正在錄影。問車速、前車、警示時呼叫，不可以猜。',
  },
  {
    'name': 'get_traffic_ahead',
    'description': '讀取前方路況（交通部 TDX 即時資料，依手機定位）：前方路段車速與壅塞程度、'
        '前方事故 / 施工 / 封閉等事件與距離、國道回堵起點距離 / 長度 / 均速、各車道車速、車速驟降警告。'
        '問前方路況、塞不塞車、前面有沒有事故施工、前面車速多少時呼叫。',
  },
  {
    'name': 'get_current_road',
    'description': '讀取目前所在道路：道路種類（國道 / 省道 / 市區道路）、道路名稱（例如國道1號、台1線）、'
        '所在路段（例如五股交流道-林口交流道）、手機地圖的路名、縣市、行駛方向。問現在在哪條路、在哪裡、這是什麼路時呼叫。',
  },
  {
    'name': 'find_nearby_parking',
    'description': '查附近停車場（交通部 TDX 與縣市政府資料，依手機定位）：名稱、直線距離、地址、剩餘車位。'
        '問附近停車場、哪裡可以停車、最近的停車場時呼叫。',
    'parameters': {
      'type': 'OBJECT',
      'properties': {
        'count': {'type': 'INTEGER', 'description': '要列幾個（1–5），沒說就省略（預設 3）'},
      },
    },
  },
  {
    'name': 'search_nearby_places',
    'description': '打開 Google 地圖 App 搜尋附近的地點（加油站、充電站、早餐店、拉麵、咖啡、廁所、醫院、景點、老街…），結果顯示在地圖上。'
        '使用者問附近有什麼店、哪裡可以吃、哪裡加油時呼叫。你沒有地圖資料，不要自己列店名。',
    'parameters': {
      'type': 'OBJECT',
      'properties': {
        'query': {'type': 'STRING', 'description': '搜尋關鍵字（繁體中文）。照使用者要的種類越具體越好，'
            '例如「早餐店」「牛肉麵」「火鍋」「飲料店」「加油站」「電動車充電站」「老街」「溫泉」「麥當勞」；使用者沒講吃什麼才用「餐廳」'},
      },
    },
  },
  {
    'name': 'navigate_to_parking',
    'description': '用 Google 地圖導航到上一次 find_nearby_parking 查到的停車場。'
        '使用者說「帶我去第一個」「導航到那裡」時呼叫；沒指定就用第 1 個。',
    'parameters': {
      'type': 'OBJECT',
      'properties': {
        'index': {'type': 'INTEGER', 'description': '第幾個（1 起算，對應查詢結果的 index）'},
      },
    },
  },
  {
    'name': 'get_weather',
    'description': '查天氣（Open-Meteo）：現在天氣、氣溫、體感溫度、濕度、風速、未來三小時降雨機率、'
        '今天與明天的天氣、最高最低溫、降雨機率。問天氣、會不會下雨、幾度、要不要帶傘時呼叫。',
    'parameters': {
      'type': 'OBJECT',
      'properties': {
        'place': {
          'type': 'STRING',
          'description': '使用者指定的地名（例如「台中」「墾丁」）；問目前所在地或沒說地點就省略',
        },
      },
    },
  },
];

const assistantSystemPrompt = '你是 opview 的開車語音助理，使用者正在開車，用繁體中文（台灣用語）回答。\n'
    '規則：\n'
    '1. 回答一到兩句話，不要用條列、表情符號、Markdown，直接講結果；數字直接講（例如「時速 62 公里」）。\n'
    '2. 截圖、錄影、停止錄影要呼叫對應的函式，不要只用文字說已經做了。\n'
    '3. 車速、前車、警示先呼叫 get_vehicle_status；前方路況、塞車、事故施工先呼叫 get_traffic_ahead；'
    '天氣、下雨、氣溫先呼叫 get_weather。依結果回答，資料裡沒有就照實說（例如「目前沒有 TDX 路況資料」），不可以猜。\n'
    '   附近的店家 / 地點（加油站、餐廳、廁所…）呼叫 search_nearby_places 打開 Google 地圖，不要自己編店名；\n'
    '   所在道路先呼叫 get_current_road；停車場先呼叫 find_nearby_parking，講最近的一到兩個（名稱、距離、空位），'
    '再問要不要導航；使用者要導航才呼叫 navigate_to_parking。\n'
    '   路況先講最重要的（事故 / 封閉 > 回堵 > 前方車速），距離用公里或公尺；天氣講現在天氣、氣溫和會不會下雨，溫度用「度」。\n'
    '4. 你不能控制車輛：接管、解除、巡航速度、E2E 模式、openpilot 設定都不能改，被要求時說明做不到。\n'
    '5. 其他一般問題簡短回答。\n'
    '6. 使用者是台灣人，可能說台灣國語或台語。語音辨識會把台語寫成台語漢字或諧音，要照台語意思理解，例如：'
    '落雨＝下雨、風颱＝颱風、窒車＝塞車、車真濟＝車很多、好行 / 歹行＝好走 / 難走、出代誌＝出事、頭前＝前面、'
    '佗位＝哪裡、啥物＝什麼、偌緊＝多快、駛車＝開車、翕相＝拍照、毋免 / 免＝不用、毋通 / 母湯＝不行、嘿 / 著＝對、欲＝要、'
    '今仔日＝今天、明仔載＝明天、拍謝＝不好意思。回答一律用台灣華語。';

class GeminiClient {
  GeminiClient({http.Client? httpClient}) : _http = httpClient ?? http.Client();
  final http.Client _http;
  static const timeout = Duration(seconds: 20);

  static Uri endpoint(String model) => Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/${Uri.encodeComponent(model)}:generateContent');

  static Map<String, dynamic> userText(String text) => {
        'role': 'user',
        'parts': [
          {'text': text}
        ],
      };

  static Map<String, dynamic> functionResponses(List<({String name, Map<String, dynamic> result})> rs) => {
        'role': 'user',
        'parts': [
          for (final r in rs)
            {
              'functionResponse': {'name': r.name, 'response': r.result}
            }
        ],
      };

  /// 系統提示最後附上手機目前時間（Gemini 自己不知道現在幾點；「現在幾點然後…」這種長句才會交給 Gemini）
  static String nowLine(DateTime now) {
    const week = ['一', '二', '三', '四', '五', '六', '日'];
    String two(int v) => v.toString().padLeft(2, '0');
    return '\n現在時間（手機時間）：${now.year}-${two(now.month)}-${two(now.day)} 星期${week[now.weekday - 1]} '
        '${two(now.hour)}:${two(now.minute)}';
  }

  static Map<String, dynamic> requestBody(List<Map<String, dynamic>> contents, {bool tools = true, DateTime? now}) => {
        'systemInstruction': {
          'parts': [
            {'text': assistantSystemPrompt + (now == null ? '' : nowLine(now))}
          ]
        },
        'contents': contents,
        if (tools) 'tools': [
          {'functionDeclarations': assistantFunctionDeclarations}
        ],
        if (tools) 'toolConfig': {
          'functionCallingConfig': {'mode': 'AUTO'}
        },
        'generationConfig': {'temperature': 0.3},
      };

  Future<GeminiReply> generate({
    required String apiKey,
    required String model,
    required List<Map<String, dynamic>> contents,
    bool tools = true,
  }) async {
    http.Response res;
    try {
      res = await _http
          .post(endpoint(model),
              headers: {'Content-Type': 'application/json', 'x-goog-api-key': apiKey},
              body: jsonEncode(requestBody(contents, tools: tools, now: DateTime.now())))
          .timeout(timeout);
    } on TimeoutException {
      throw const GeminiException('timeout');
    } on SocketException catch (e) {
      throw GeminiException('network', e.osError?.message ?? e.message);
    } on http.ClientException catch (e) {
      throw GeminiException('network', e.message);
    }
    return parseResponse(res.statusCode, utf8.decode(res.bodyBytes));
  }

  /// 解析回應（拆出來方便測試）
  static GeminiReply parseResponse(int status, String body) {
    Map<String, dynamic>? data;
    try {
      final d = jsonDecode(body);
      if (d is Map<String, dynamic>) data = d;
    } catch (_) {}
    if (status != 200) {
      final err = data?['error'];
      final msg = err is Map ? '${err['status'] ?? ''} ${err['message'] ?? ''}'.trim() : '';
      final short = msg.length > 160 ? '${msg.substring(0, 160)}…' : msg;
      final detail = 'HTTP $status${short.isEmpty ? '' : ' $short'}';
      if (status == 429 || msg.contains('RESOURCE_EXHAUSTED')) {
        // 每日額度（quotaId 含 PerDay）和每分鐘限制分開：每分鐘的等幾十秒就好，不是「今天用完」
        final daily = body.contains('PerDay');
        final m = RegExp(r'"retryDelay"\s*:\s*"(\d+)(?:\.\d+)?s"').firstMatch(body);
        final quotaId = RegExp(r'"quotaId"\s*:\s*"([^"]+)"').firstMatch(body)?.group(1);
        throw GeminiException(daily ? 'quota' : 'rate',
            '$detail${quotaId == null ? '' : '（$quotaId）'}', m == null ? null : int.tryParse(m.group(1)!));
      }
      if (msg.contains('API_KEY_INVALID') || msg.contains('API key not valid') ||
          status == 401 || status == 403) {
        throw GeminiException('key', detail);
      }
      if (status == 404) throw GeminiException('model', detail);
      throw GeminiException(status >= 500 ? 'server' : 'bad_response', detail);
    }
    if (data == null) throw const GeminiException('bad_response', '回應不是 JSON');
    final block = (data['promptFeedback'] as Map?)?['blockReason'];
    final cands = data['candidates'];
    if (cands is! List || cands.isEmpty) {
      throw GeminiException(block != null ? 'blocked' : 'empty', block?.toString() ?? '');
    }
    final c0 = cands.first as Map;
    final content = c0['content'];
    if (content is! Map) throw GeminiException('empty', '${c0['finishReason'] ?? ''}');
    final text = StringBuffer();
    final calls = <GeminiCall>[];
    for (final p in (content['parts'] as List? ?? const [])) {
      if (p is! Map) continue;
      if (p['thought'] == true) continue;
      final fc = p['functionCall'];
      if (fc is Map && fc['name'] is String) {
        final args = fc['args'];
        calls.add(GeminiCall(fc['name'] as String,
            args is Map ? Map<String, dynamic>.from(args) : const <String, dynamic>{}));
      } else if (p['text'] is String) {
        text.write(p['text']);
      }
    }
    return GeminiReply(text.toString().trim(), calls, Map<String, dynamic>.from(content));
  }
}
