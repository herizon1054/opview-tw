// 簡單指令直接在手機判斷（不經 Gemini）：截圖、開始 / 停止錄影、錄影狀態。
// 好處：反應快（省一次網路來回）、不耗 Gemini 額度、沒網路 / 沒金鑰也能用。
// 句子比較長（可能夾帶其他要求，例如「截圖然後告訴我車速」）時交給 Gemini 判斷。

enum LocalAction { screenshot, startRecording, stopRecording, recordingStatus }

class LocalCommand {
  final LocalAction action;
  /// 錄影秒數（「錄 30 秒」）；null = 用設定的錄影上限
  final int? seconds;
  const LocalCommand(this.action, {this.seconds});
  @override
  bool operator ==(Object other) => other is LocalCommand && other.action == action && other.seconds == seconds;
  @override
  int get hashCode => Object.hash(action, seconds);
  @override
  String toString() => 'LocalCommand($action${seconds == null ? '' : ', $seconds s'})';
}

/// 超過這個字數（去掉空白標點後）且有 Gemini 可用時，交給 Gemini
const localCommandMaxChars = 12;

final _strip = RegExp(r'[\s，。！？、,.!?：:；;「」"“”…~～]');

String normalizeSpeech(String s) => s.replaceAll(_strip, '');

// 關鍵字（2026-11-24 擴充：台灣華語口語＋台語）。
// 台語：Google 語音辨識（zh-TW）是華語模型，台語會被轉成台語漢字或華語諧音（「落雨」「窒車」「佗位」「偌緊」「毋免」），
// 這裡把常見的寫法都列進來；整句純台語辨識率不穩定，台灣國語（華語夾台語詞）比較準。
// 注意：不要放單一個「拍」（「拍謝」= 不好意思）、「好了」（會和「要導航嗎 → 好了」衝突）。
const _stopWords = [
  '停止錄', '結束錄', '停錄', '關掉錄', '關閉錄', '關錄影', '暫停錄', '不要錄', '不用錄', '別錄', '錄影停', '停止攝影', '結束攝影',
  '錄好了', '錄完了', '錄完', '錄夠了', '先不要錄',
  // 台語：免錄 / 毋免錄（不用錄）、莫錄（別錄）、錄好矣（錄好了）、錄煞（錄完）
  '免錄', '毋免錄', '母免錄', '莫錄', '錄好矣', '錄煞', '毋通錄',
];
const _stopExact = {'停止', '停', '結束', '停止錄影', '結束錄影', '停掉', '停下來', '關掉', '收工', '停落來', '煞'};
const _shotWords = [
  '截圖', '截個圖', '截一張', '截張', '截一下', '截畫面', '截屏', '擷圖', '擷取畫面', '擷取', '抓圖', '抓一張',
  '拍照', '拍一張', '拍張', '拍個照', '拍下來', '拍起來', '拍一下', '幫我拍', '照一張', '照相', '照下來', '存一張', '快照',
  // 台語：翕相（拍照；辨識常出現諧音「吸相」）
  '翕相', '翕一張', '翕起來', '翕落來', '吸相', '吸一張',
];
/// 明確要開始錄影（「可以開始錄影嗎」是要錄，不是問狀態）
const _startWords = ['開始錄', '幫我錄', '錄一下', '錄起來', '錄下來', '錄一段', '開錄', '開始攝影', '錄個'];
const _askWords = ['嗎', '有沒有', '是不是', '還在', '多久了', '錄了多久', '錄多久', '了沒', '沒有在錄', '有在錄',
  // 台語：句尾「無」（有咧錄無？）、「敢」（敢有咧錄？）
  '咧錄', '敢有', '錄無'];

/// [strict] = true：句子太長就回 null（交給 Gemini）；沒有 Gemini 可用時傳 false，盡量判斷
LocalCommand? parseLocalCommand(String text, {bool strict = true}) {
  final t = normalizeSpeech(text);
  if (t.isEmpty) return null;
  if (strict && t.length > localCommandMaxChars) return null;
  final rec = t.contains('錄') || t.contains('攝影');
  if (rec && _askWords.any(t.contains) && !_startWords.any(t.contains)) {
    return const LocalCommand(LocalAction.recordingStatus);
  }
  if (_stopExact.contains(t) || _stopWords.any(t.contains)) return const LocalCommand(LocalAction.stopRecording);
  if (_shotWords.any(t.contains)) return const LocalCommand(LocalAction.screenshot);
  if (rec) return LocalCommand(LocalAction.startRecording, seconds: parseDurationSec(t));
  return null;
}

final _durRe = RegExp(r'([0-9]+|[零〇一二兩三四五六七八九十百半]+)(秒|分鐘|分)(半)?');

/// 「30秒」「三十秒」「兩分鐘」「一分半」「半分鐘」→ 秒數；沒有就 null
int? parseDurationSec(String text) {
  final m = _durRe.firstMatch(normalizeSpeech(text));
  if (m == null) return null;
  final numText = m.group(1)!;
  final unit = m.group(2)!;
  final half = m.group(3) != null;
  double? n;
  if (numText == '半') {
    n = 0.5;
  } else {
    n = int.tryParse(numText)?.toDouble() ?? parseChineseNumber(numText)?.toDouble();
  }
  if (n == null || n <= 0) return null;
  final sec = unit == '秒' ? n : n * 60 + (half ? 30 : 0);
  final r = sec.round();
  return r > 0 ? r : null;
}

const _digits = {'零': 0, '〇': 0, '一': 1, '二': 2, '兩': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9};

/// 中文數字（0–999）：「十」「二十五」「一百二十」「兩」
int? parseChineseNumber(String s) {
  if (s.isEmpty) return null;
  var total = 0, cur = 0;
  var any = false;
  for (final ch in s.split('')) {
    final d = _digits[ch];
    if (d != null) {
      cur = d;
      any = true;
    } else if (ch == '十') {
      total += (cur == 0 ? 1 : cur) * 10;
      cur = 0;
      any = true;
    } else if (ch == '百') {
      total += (cur == 0 ? 1 : cur) * 100;
      cur = 0;
      any = true;
    } else {
      return null;
    }
  }
  return any ? total + cur : null;
}

/// 查詢類問題的種類：沒有 Gemini（沒金鑰）或 Gemini 失敗（額度用完 / 沒網路）時，改用手機直接組一句回答
enum QueryIntent { traffic, weather, speed, road, parking, time, poi }

const _weatherWords = [
  '天氣', '下雨', '會下雨', '降雨', '雨會停', '雨停', '出太陽', '太陽', '晴天', '陰天', '起霧', '大霧', '濃霧', '打雷', '雷雨',
  '氣溫', '溫度', '幾度', '帶傘', '雨傘', '冷不冷', '熱不熱', '會冷', '會熱', '颱風', '豪雨', '大雨',
  // 台語：落雨（下雨）、風颱（颱風）、好天 / 歹天（好 / 壞天氣）、寒（冷）
  '落雨', '風颱', '好天', '歹天', '天氣按怎', '會寒', '寒毋寒', '寒袂', '熱袂',
];
const _trafficWords = [
  '路況', '塞車', '塞不塞', '有沒有塞', '會塞', '很塞', '好塞', '堵車', '壅塞', '回堵', '卡住', '卡不卡', '卡車陣',
  '車多不多', '車多嗎', '車很多', '順不順', '順嗎', '好不好走', '好走嗎', '走不走得動',
  '事故', '車禍', '擦撞', '追撞', '撞車', '施工', '修路', '封閉', '封路', '管制', '改道',
  '車流', '前面塞', '前方車速', '前面速度', '前面怎麼了', '前面發生什麼', '前面狀況', '前方狀況', '前面有什麼', '高速公路塞', '國道塞',
  // 台語：窒車（塞車）、車真濟（車很多）、好行 / 歹行（好走 / 難走）、出代誌（出事）、挵車（撞車）、頭前（前面）
  '窒車', '窒無', '真窒', '車真濟', '車濟', '好行', '歹行', '出代誌', '挵車', '頭前按怎', '頭前有代誌', '頭前窒',
];
const _speedWords = [
  '車速', '時速', '多快', '開多快', '跑多快', '現在多快', '速度', '前車', '跟車', '前面那台', '前面的車', '離前車', '跟前面',
  // 台語：偌緊（多快）、駛（開車）、頭前彼台（前面那台）
  '偌緊', '駛偌緊', '開偌緊', '頭前彼台', '頭前的車', '頭前車',
];
const _parkingWords = [
  '停車場', '停車位', '停車格', '車位', '哪裡停', '哪裡可以停', '可以停車', '找停車', '找車位', '停哪', '好停', '好不好停', '路邊停',
  // 台語：通停（可以停）、停佗（停哪）、欲停（要停）
  '通停', '停佗', '欲停', '停車的所在',
];
const _roadWords = [
  '哪條路', '哪一條路', '什麼路', '在哪', '哪裡', '路名', '位置', '這條路', '哪條高速', '哪個路段', '哪一段', '到哪',
  '什麼地方', '國道幾', '幾號國道', '哪條國道', '交流道', '哪個縣市', '哪個區', '哪一區',
  // 台語：佗位 / 佇佗（哪裡 / 在哪）、啥物 / 啥（什麼）、遮（這裡）
  '佗位', '佇佗', '啥物路', '啥路', '這是佗', '遮是佗', '行到佗',
];
/// 時間 / 日期（2026-11-24）。不收單獨的「時間」「今天」：「錄影時間」「今天天氣」不是問時間
const _timeWords = [
  '幾點', '幾分', '現在時間', '時間多少', '時間是', '報時', '點了',
  '幾號', '幾月幾', '星期幾', '禮拜幾', '週幾', '今天日期', '日期', '今天是',
  // 台語：幾點矣、這馬（現在）幾點、今仔日幾號、拜幾（禮拜幾）、初幾（農曆，回國曆）
  '幾點矣', '這馬幾點', '拜幾', '今仔日幾號', '今仔日是', '初幾',
];
const _timeDateWords = ['幾號', '幾月', '星期幾', '禮拜幾', '週幾', '拜幾', '日期', '今天是', '今仔日是', '初幾'];
const _timeClockWords = ['幾點', '幾分', '時間', '報時', '點了', '點矣'];

/// 本機報時（國台語問法都回華語）：「現在是晚上 6 點 32 分」「今天是 11 月 24 日，星期二」
/// 問日期就回日期；問「明天 / 明仔載 / 後天 / 昨天 / 昨昏」回那一天；同時問時間和日期兩個都講
String spokenTime(DateTime now, String text) {
  final t = normalizeSpeech(text);
  final wantDate = _timeDateWords.any(t.contains);
  final wantClock = _timeClockWords.any(t.contains) || !wantDate;
  var dayOffset = 0, dayName = '今天';
  if (asksTomorrow(t)) {
    dayOffset = 1;
    dayName = '明天';
  } else if (['後天', '後日'].any(t.contains)) {
    dayOffset = 2;
    dayName = '後天';
  } else if (['昨天', '昨昏', '昨日'].any(t.contains)) {
    dayOffset = -1;
    dayName = '昨天';
  }
  const week = ['一', '二', '三', '四', '五', '六', '日'];
  final d = DateTime(now.year, now.month, now.day + dayOffset);
  final date = '$dayName是 ${d.month} 月 ${d.day} 日，星期${week[d.weekday - 1]}';
  if (!wantClock) return date;
  final h = now.hour, m = now.minute;
  final part = h < 5 ? '凌晨' : h < 12 ? '上午' : h == 12 ? '中午' : h < 18 ? '下午' : '晚上';
  final h12 = h % 12 == 0 ? 12 : h % 12;
  final clock = '現在是$part $h12 點${m == 0 ? '整' : ' $m 分'}';
  return wantDate ? '$clock，$date' : clock;
}

// ---- 附近地點（2026-11-25，方案 B：打開 Google 地圖搜尋，不用金鑰）----
// 依序比對，先比對到的種類勝出；品牌（麥當勞、7-11、中油…）直接用品牌名搜尋。
// 台語：Google 語音辨識（華語模型）會寫成台語漢字或諧音，常見寫法都列進來。
typedef PoiCategory = ({String label, String query, List<String> words});
const List<PoiCategory> _poiCategories = [
  (label: '加油站', query: '加油站', words: [
    '加油站', '油站', '要加油', '去加油', '哪裡加油', '加個油', '加油的地方', '沒油', '快沒油', '油快沒', '缺油',
    // 台語：欲加油（要加油）、無油（沒油）、加油的所在（加油的地方）、油站
    '欲加油', '無油矣', '油欲無', '加油的所在', '佗位加油',
  ]),
  (label: '充電站', query: '電動車充電站', words: ['充電站', '充電樁', '充電的地方', '欲充電', '充電的所在']), // 不收「沒電了」：常是講手機
  (label: '便利商店', query: '便利商店', words: ['便利商店', '超商', '超市', '量販店', '欲買物件', '買東西']),
  (label: '廁所', query: '公共廁所', words: [
    '廁所', '洗手間', '化妝室', '上廁所', '尿急', '想尿尿', '想上大號', '想上小號',
    // 台語：便所（廁所）、放尿（尿尿）、欲放尿 / 欲放屎
    '便所', '放尿', '欲放尿', '欲放屎', '屎緊', '尿緊',
  ]),
  (label: '休息站', query: '休息站', words: ['休息站', '服務區', '歇睏']),
  (label: '醫院', query: '醫院', words: ['醫院', '急診', '診所', '看醫生', '病院', '看先生']),
  (label: '藥局', query: '藥局', words: ['藥局', '藥房', '買藥']),
  (label: '警察局', query: '派出所', words: ['警察局', '派出所']), // 不收單獨「警察」：「前面有警察嗎」是問測速
  (label: 'ATM', query: 'ATM', words: ['ATM', 'atm', '提款機', '領錢', '提錢', '銀行']),
  (label: '洗車場', query: '洗車場', words: ['洗車']),
  (label: '咖啡店', query: '咖啡店', words: ['咖啡', '啉咖啡']),
  (label: '餐廳', query: '餐廳', words: [
    '餐廳', '吃飯', '吃東西', '吃的', '好吃', '美食', '小吃', '夜市', '早餐', '午餐', '晚餐', '宵夜', '便當', '肚子餓', '好餓',
    // 台語：食飯（吃飯）、食晝（午餐）、食暗（晚餐）、好食（好吃）、枵（餓）、腹肚枵（肚子餓）、呷飯（諧音）
    '食飯', '欲食', '食晝', '食暗', '好食', '食物件', '腹肚枵', '枵矣', '真枵', '呷飯', '呷',
  ]),
];
/// 品牌：說了品牌就直接搜品牌（「附近有沒有麥當勞」→ 麥當勞）
const _poiBrands = {
  '麥當勞': '麥當勞', '麥噹噹': '麥當勞', '肯德基': '肯德基', '摩斯': '摩斯漢堡', '漢堡王': '漢堡王', '頂呱呱': '頂呱呱',
  '星巴克': '星巴克', '路易莎': '路易莎咖啡', '85度C': '85度C', 'cama': 'cama café',
  '7-11': '7-ELEVEN', '711': '7-ELEVEN', '7-ELEVEN': '7-ELEVEN', '小七': '7-ELEVEN', '全家': '全家便利商店',
  '萊爾富': '萊爾富', 'OK超商': 'OK超商', '美廉社': '美廉社', '全聯': '全聯福利中心', '家樂福': '家樂福', '好市多': '好市多',
  '中油': '中油加油站', '台塑': '台塑石油加油站', '全國加油': '全國加油站', '台亞': '台亞加油站', '福懋': '福懋加油站',
  '特斯拉': 'Tesla 超級充電站', 'Tesla': 'Tesla 超級充電站',
};

/// 問附近地點：回傳要搜尋的關鍵字與種類名稱；不是問地點回 null
({String label, String query})? parsePoi(String text) {
  final t = normalizeSpeech(text);
  if (t.isEmpty) return null;
  for (final e in _poiBrands.entries) {
    if (t.contains(e.key)) return (label: e.value, query: e.value);
  }
  for (final c in _poiCategories) {
    if (c.words.any(t.contains)) return (label: c.label, query: c.query);
  }
  return null;
}

QueryIntent? parseQueryIntent(String text) {
  final t = normalizeSpeech(text);
  if (t.isEmpty) return null;
  // 順序：天氣 > 停車（「停車場在哪」）> 路況（「哪裡塞車」、「前方車速」是 TDX 路段車速）> 所在道路 > 本車車速
  if (_weatherWords.any(t.contains)) return QueryIntent.weather;
  if (_parkingWords.any(t.contains)) return QueryIntent.parking;
  // 附近地點（加油站、餐廳…）放在路況、所在道路之前：「前面有什麼好吃的」「哪裡有加油站」不是問路況 / 道路
  if (parsePoi(t) != null) return QueryIntent.poi;
  if (_trafficWords.any(t.contains)) return QueryIntent.traffic;
  if (_roadWords.any(t.contains)) return QueryIntent.road;
  // 時間放在所在道路之後：「這是國道幾號」是問道路，不是問日期
  if (_timeWords.any(t.contains)) return QueryIntent.time;
  if (_speedWords.any(t.contains)) return QueryIntent.speed;
  return null;
}

/// 「導航到最近的停車場」「帶我去停車場」
bool wantsNavigation(String text) {
  final t = normalizeSpeech(text);
  return ['導航', '帶我去', '帶路', '報路', '指路', '怎麼去', '怎麼走', '開過去', '去最近', '我要去', '前往',
    // 台語：欲去（要去）、按怎去 / 按怎行（怎麼去 / 怎麼走）、𤆬我去（帶我去，辨識常寫成「娶我去」「導我去」）
    '欲去', '按怎去', '按怎行', '𤆬我去', '娶我去', '導我去'].any(t.contains);
}

// 先比對「不要 / 不行 / 不對…」再比對「要 / 行 / 對」（「不行」不能被當成「行」）
const _noWords = ['不用', '不要', '不必', '算了', '取消', '不需要', '免了', '先不', '不了', '沒關係', '晚點', '再說', '等一下再',
  '不行', '不好', '不對', '不是', '不可以', '不去',
  // 台語：毋免 / 免（不用）、毋愛（不要）、毋通 / 母湯（不行）、袂使（不可以）、莫（別）
  '毋免', '母免', '免啦', '免', '毋愛', '母愛', '毋通', '母湯', '袂使', '莫'];
const _yesWords = ['好', '要', '可以', '對', '是', '嗯', '恩', '導航', '帶我去', '走吧', '去吧', '出發', '就這個', '這個', '那個',
  'OK', 'ok', '歐給', '沒問題', '麻煩', '讚', '行', '當然',
  // 台語：嘿 / 嘿啦（是啊）、著（對）、欲（要）、好啦、好勢（好了）、來去（走吧）
  '嘿', '著', '欲', '好啦', '好勢', '來去', '行啦'];
const _ordinals = {'第一': 1, '第1': 1, '第二': 2, '第2': 2, '第三': 3, '第3': 3, '第四': 4, '第4': 4, '第五': 5, '第5': 5,
    // 台語：頭一個（第一個）、上近 / 上倚 / 最倚（最近）
    '頭一個': 1, '上近': 1, '上倚': 1, '最倚': 1,
    '最近': 1, '第一個': 1};

/// 問過「要導航嗎」之後的回答：要（第幾個，預設 1）/ 不要；聽不出來回 null（交給 Gemini）
({bool yes, int index})? parseFollowUp(String text, {required int choices}) {
  final t = normalizeSpeech(text);
  if (t.isEmpty || t.length > localCommandMaxChars) return null;
  if (_noWords.any(t.contains)) return (yes: false, index: 0);
  for (final e in _ordinals.entries) {
    if (t.contains(e.key) && e.value <= (choices < 1 ? 1 : choices)) return (yes: true, index: e.value);
  }
  // 「好」「要」只認短回答（「好像要下雨」這種長句不算）
  if (t.length <= 6 && _yesWords.any(t.contains)) return (yes: true, index: 1);
  return null;
}

// ---- 查詢類問題本機優先（2026-11-24 依使用者：預設就是，不設開關）----
// 路況 / 車速 / 天氣 / 所在道路 / 停車場：有金鑰也先用手機直接回答（快、不耗額度）。
// 下面這些情況才交給 Gemini（有金鑰時）：
//   要解釋或判斷（為什麼、什麼意思、建議、要不要…）、一句話問好幾件事（然後、還有、順便…）、句子太長

const _explainWords = ['為什麼', '為何', '什麼意思', '意思', '解釋', '建議', '應該', '怎麼辦', '比較', '適合', '要不要帶'];
const _comboWords = ['然後', '還有', '順便', '另外', '並且', '同時', '再幫我'];
/// 本機優先的句子長度上限（去掉空白標點）
const localQueryMaxChars = 16;

bool localQueryFirst(String text) {
  final t = normalizeSpeech(text);
  if (t.isEmpty || t.length > localQueryMaxChars) return false;
  if (_explainWords.any(t.contains) || _comboWords.any(t.contains)) return false;
  return true;
}

/// 天氣問句裡的地名（「台中天氣」「墾丁明天會下雨嗎」→ 台中 / 墾丁）；沒有地名回 null（目前位置）
String? weatherPlace(String text) {
  var t = normalizeSpeech(text);
  const filler = [
    '今天', '明天', '後天', '今晚', '晚上', '早上', '下午', '中午', '明早', '等一下', '等等', '待會', '現在', '目前', '這裡', '這邊',
    '附近', '我這', '外面', '天氣', '下雨', '降雨', '氣溫', '溫度', '幾度', '帶傘', '冷不冷', '熱不熱', '颱風', '會不會', '會',
    '怎麼樣', '怎樣', '如何', '好不好', '多少', '的', '嗎', '呢', '啊', '吧', '請問', '幫我', '查一下', '查', '看看', '告訴我', '我想知道',
    '有沒有', '要', '不', '冷', '熱', '雨', '了',
    // 台語：今仔日（今天）、明仔載 / 明仔再（明天）、敢會（會不會）、無（嗎）、按怎 / 啥款（怎樣）、遮（這裡）
    '今仔日', '明仔載', '明仔再', '敢會', '按怎', '啥款', '遮', '落雨', '風颱', '好天', '歹天', '寒', '袂', '毋', '無', '咧',
    '出太陽', '太陽', '晴天', '陰天', '起霧', '打雷', '雷雨', '雨傘', '豪雨', '大雨',
  ];
  // 長的先去掉（「落雨」要在「雨」之前，否則會剩下「落」被當成地名）
  for (final f in [...filler]..sort((a, b) => b.length.compareTo(a.length))) {
    t = t.replaceAll(f, '');
  }
  return t.length >= 2 ? t : null;
}

/// 問的是明天（天氣摘要改念明天）
bool asksTomorrow(String text) {
  final t = normalizeSpeech(text);
  return ['明天', '明早', '明仔載', '明仔再', '明日'].any(t.contains);
}

