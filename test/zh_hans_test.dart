// 簡體中文（大陸用語）：轉換規則、對照表兩端一致，以及「App 裡沒有漏翻的字」
//   ・lib 與 Android 端所有顯示用的中文都要經過 tr / L.t，而且有英文；沒有的話這裡會失敗並列出位置
//   ・轉成簡體後不可留下繁體字或台灣用語（用語不對改 tool/i18n/hans_words.txt，再執行 gen_hans.py）
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/common/i18n.dart';
import 'package:opview/common/zh_hans.dart';
import 'package:opview/common/zh_hans_table.dart';
import 'package:opview/services/assistant/gemini_client.dart';
import 'package:opview/services/assistant/local_commands.dart';
import 'package:opview/services/assistant/voice_assistant.dart';

/// 大陸不這樣說的詞（已轉成簡體字形）
const _twWords = [
  '萤幕', '荧幕', '预设', '网路', '资讯', '程式', '介面', '使用者', '登入', '硬体', '软体', '韧体', '解析度', '影片', '储存', '汇入', '汇出',
  '搜寻', '讯号', '讯息', '讯框', '记忆体', '载入', '图示', '图资', '金钥', '装置', '晶片', '连线', '断线', '效能', '除错', '音讯', '视讯', '视窗',
  '状态列', '通知列', '相簿', '贴上', '号志', '便利商店', '超商', '即时', '录影', '伺服器', '资料', '档案', '档', '公尺', '公分', '煞车', '塞车', '机车',
  '平交道', '交流道', '逾时', '伫列', '支援', '侦测', '辨识', '推论', '横向介面', '内建', '帐号', '回圈', '函式', '影像', '专案', '直向',
  '截取图', '药局', '提款机', '门槛', '台湾用语',
];

/// 不經過 tr、但不是漏翻的中文：log、內部比對用的值、另外交給 tr 的欄位
final _notShown = <String, RegExp?>{
  'lib/common/zh_hans_table.dart': null, // 對照表
  'lib/common/zh_hans.dart': null,
  'lib/common/i18n.dart': null, // log 用的語言名稱
  'lib/services/assistant/local_commands.dart': null, // 語音關鍵字；輸出經過 _out / _poi
  'lib/selfdrive/ui/settings/language_picker.dart': RegExp('繁體中文|简体中文|語言 / Language'), // 語言名稱用該語言寫
  'lib/selfdrive/ui/settings/viewer_settings_dialog.dart': // SettingsPage 的標題（title 用 tr）、語言名稱
      RegExp(r'^(行車畫面|行車提醒|駕駛輔助|開啟或離開 APP|AI 語音助理|語言、帳號與工具|简体中文 / 繁體中文 / English)$'),
  'lib/selfdrive/ui/op_look.dart': RegExp('質感|簡約|夜間道路主視覺|方塊按鈕'), // label / short / desc 用 tr
  'lib/selfdrive/ui/ui_palette.dart': RegExp(r'^[^，。]{2,8}$'), // 配色名稱（name 用 tr）
  // 以下只寫進 log
  'lib/app.dart': RegExp(r'^(懸浮窗|動態E2E模式-OSM判定|App 結束)$'),
  'lib/selfdrive/ui/ui_state.dart': RegExp('看不出有沒有前車'),
  'lib/services/map_roads.dart': RegExp('^(地圖檔不完整|不是 PMTiles v3|不支援的壓縮格式|圖磚格式錯誤)'),
  'lib/services/app_log.dart': RegExp('jank|prev exit|codec'),
  'lib/services/assistant/gemini_client.dart': RegExp(r'^([一二三四五六日]|回應不是 JSON)$|^6\. |^落雨|^佗位|^今仔日'), // 星期、第 6 條（台語說明，簡體不用）都放進 tr
  'lib/services/assistant/gemini_config.dart': RegExp('沒有變'),
  'lib/services/assistant/road_capture.dart': RegExp(r'^(沒有啟動成功|畫面中斷|到時間|使用者)$'),
  'lib/services/osm/osm_exp_service.dart':
      RegExp('GPS 延遲|不可信|從未收到|秒前|收到定位|道路走到盡頭|出隧道|推算超過|轉向和道路不合|斷訊太久|EKF|改用隧道推算'),
};

final _han = RegExp(r'[\u3400-\u9fff\uf900-\ufaff]');
final _trad = {...hansFrom.split('')};

typedef _Lit = ({int line, String text, List<(String, int)> calls});

/// 掃出原始碼裡的字串（Dart 與 Kotlin 都適用）：位置、內容、外層呼叫（函式名, 第幾個參數）。${…} 裡面的字串另外列
List<_Lit> _literals(String src, {int baseLine = 0, List<(String, int)> outer = const []}) {
  final out = <_Lit>[];
  final stack = <(String, int)>[...outer];
  final callRe = RegExp(r'([\w.]+)\s*(<[^<>()]*>)?\s*$');
  var i = 0, line = baseLine;
  int skipString(int p, String q, bool raw, void Function(String inner, int at)? onExpr) {
    while (!src.startsWith(q, p)) {
      if (!raw && src[p] == r'\') { p += 2; continue; }
      if (!raw && src.startsWith(r'${', p)) {
        final start = p + 2;
        var depth = 1;
        p = start;
        while (depth > 0) {
          final c = src[p];
          if (c == "'" || c == '"') { p = skipString(p + 1, c, false, null); continue; }
          if (c == '{') depth++;
          if (c == '}') depth--;
          p++;
        }
        onExpr?.call(src.substring(start, p - 1), start);
        continue;
      }
      p++;
    }
    return p + q.length;
  }
  while (i < src.length) {
    final c = src[i];
    if (c == '\n') line++;
    if (src.startsWith('//', i)) { while (i < src.length && src[i] != '\n') { i++; } continue; }
    if (src.startsWith('/*', i)) { while (!src.startsWith('*/', i)) { if (src[i] == '\n') line++; i++; } i += 2; continue; }
    if (c == "'" || c == '"') {
      final q = src.startsWith(c * 3, i) ? c * 3 : c;
      final raw = i > 0 && src[i - 1] == 'r' && (i < 2 || !RegExp(r'\w').hasMatch(src[i - 2]));
      final start = i + q.length;
      final calls = [...stack];
      i = skipString(start, q, raw, (inner, _) => out.addAll(_literals(inner, baseLine: line, outer: calls)));
      final text = src.substring(start, i - q.length);
      out.add((line: line + 1, text: text, calls: calls));
      line += '\n'.allMatches(text).length;
      continue;
    }
    if (c == '(' || c == '[' || c == '{') {
      stack.add((c == '(' ? callRe.firstMatch(src.substring(i > 80 ? i - 80 : 0, i))?.group(1) ?? '' : '', 0));
    } else if (c == ')' || c == ']' || c == '}') {
      if (stack.length > outer.length) stack.removeLast();
    } else if (c == ',' && stack.isNotEmpty) {
      final (name, arg) = stack.removeLast();
      stack.add((name, arg + 1));
    }
    i++;
  }
  return out;
}

/// 拿掉程式碼的部分，只留會顯示的字
String _plain(String s) {
  var t = s;
  for (var n = -1; n != t.length;) {
    n = t.length;
    t = t.replaceAll(RegExp(r'\$\{[^{}]*\}'), '');
  }
  return t.replaceAll(RegExp(r'\$\w+'), '');
}

Iterable<File> _files(String dir, String ext) => (Directory(dir).listSync(recursive: true).whereType<File>()
    .where((f) => f.path.endsWith(ext)).toList()..sort((a, b) => a.path.compareTo(b.path)));

void main() {
  tearDown(() => AppLang.instance.debugSet(LangMode.zh));

  test('conversion uses mainland wording and is stable', () {
    for (final (tw, cn) in [
      ('設定', '设置'), ('螢幕亮度', '屏幕亮度'), ('自動（預設）', '自动（默认）'), ('號誌', '信号灯'), ('沒有網路', '没有网络'), ('導航', '导航'),
      ('連線中斷', '连接中断'), ('P 檔', 'P 挡'), ('刪除這個檔案', '删除这个文件'), ('煞車', '刹车'), ('錄影已儲存', '录像已保存'),
      ('前方 80 公尺', '前方 80 米'), ('便利商店', '便利店'), ('背景執行中', '后台运行中'), ('目前沒有網路', '目前没有网络'), ('跟著', '跟着'),
      ('「截圖」', '“截图”'), ('鐵路平交道', '铁路道口'), ('公里', '公里'), ('opview v1.2', 'opview v1.2'), ('', ''),
    ]) {
      expect(toHans(tw), cn, reason: tw);
      expect(toHans(toHans(tw)), cn, reason: '$tw 轉兩次');
    }
    for (final e in hansWords.entries) {
      expect(toHans(e.value), e.value, reason: '${e.key} → ${e.value} 再轉一次會變');
    }
    // 地名、路名只換字，不換成別的地方
    expect(toHans('目前在台中市西屯區台灣大道'), '目前在台中市西屯区台湾大道');
  });

  test('Android uses the same table', () {
    final kt = File('android/app/src/main/kotlin/org/dragonpilot/opview/ZhHansTable.kt').readAsStringSync();
    expect(kt, contains('FROM = "$hansFrom"'));
    expect(kt, contains('TO = "$hansTo"'));
    final words = {for (final m in RegExp(r'"([^"\n]*)\\t([^"\n]*)\\n"').allMatches(kt)) m.group(1)!: m.group(2)!};
    expect(words, hansWords);
  });

  test('every text on screen has Simplified Chinese and English', () {
    final missing = <String>[], bad = <String>[];
    var n = 0;
    void check(String path, String fn, RegExp log) {
      for (final l in _literals(File(path).readAsStringSync())) {
        if (!_han.hasMatch(_plain(l.text))) continue;
        final where = '$path:${l.line}';
        final short = l.text.length > 60 ? '${l.text.substring(0, 60)}…' : l.text;
        final t = l.calls.lastWhere((c) => c.$1 == fn || c.$1.endsWith('.$fn'), orElse: () => ('', -1));
        if (t.$2 < 0) {
          if (l.calls.any((c) => log.hasMatch(c.$1))) continue;
          final ok = _notShown.containsKey(path) && (_notShown[path]?.hasMatch(l.text) ?? true);
          if (!ok) missing.add('$where 沒有經過 $fn：$short');
          continue;
        }
        n++;
        if (t.$2 == 1) {
          // 英文裡只留語言名稱、【】分段標題以外不該有漢字
          final rest = l.text.replaceAll(RegExp('繁體中文|简体中文'), '');
          if (_han.hasMatch(_plain(rest))) bad.add('$where 英文裡有中文：$short');
          continue;
        }
        final s = toHans(_plain(l.text));
        final left = s.split('').where(_trad.contains).toSet();
        if (left.isNotEmpty) bad.add('$where 簡體留下繁體字 $left：$s');
        final tw = _twWords.where(s.contains).toList();
        if (tw.isNotEmpty) bad.add('$where 簡體留下台灣用語 $tw：$s');
      }
      // tr('中文', '') 或漏寫英文
      for (final m in RegExp('\\b${RegExp.escape(fn)}\\(\\s*([\'"])(?:(?!\\1).)*[一-鿿](?:(?!\\1).)*\\1\\s*(,\\s*([\'"])\\3)?\\s*\\)')
          .allMatches(File(path).readAsStringSync())) {
        bad.add('$path 沒有英文：${m.group(0)}');
      }
    }
    for (final f in _files('lib', '.dart')) {
      check(f.path, 'tr', RegExp(r'(^|\.)(debugPrint|RegExp|_?log|print|assert|_curveLog|_writeRaw)$'));
    }
    expect(n, greaterThan(1500), reason: '掃描器要真的掃到東西');
    expect(missing, isEmpty, reason: missing.join('\n'));
    expect(bad, isEmpty, reason: bad.join('\n'));
  });

  test('every Android text has Simplified Chinese and English', () {
    final bad = <String>[];
    var n = 0;
    for (final f in _files('android/app/src/main/kotlin', '.kt')) {
      if (f.path.endsWith('ZhHansTable.kt')) continue;
      for (final l in _literals(f.readAsStringSync())) {
        if (!_han.hasMatch(_plain(l.text))) continue;
        final t = l.calls.lastWhere((c) => c.$1 == 'L.t', orElse: () => ('', -1));
        if (t.$2 < 0) continue; // log 與錯誤代碼（nativeLog）
        n++;
        if (t.$2 == 1) { bad.add('${f.path}:${l.line} 英文裡有中文：${l.text}'); continue; }
        final s = toHans(_plain(l.text));
        if (s.split('').any(_trad.contains) || _twWords.any(s.contains)) bad.add('${f.path}:${l.line} $s');
      }
    }
    expect(n, greaterThan(90));
    expect(bad, isEmpty, reason: bad.join('\n'));
  });

  test('province names in the download list', () {
    // opview-osm cn-roads 發佈的 roads.json 裡的名稱
    const names = [
      ('北京', 'Beijing'), ('天津', 'Tianjin'), ('河北', 'Hebei'), ('山西', 'Shanxi'), ('內蒙古', 'Inner Mongolia'), ('遼寧', 'Liaoning'),
      ('吉林', 'Jilin'), ('黑龍江', 'Heilongjiang'), ('上海', 'Shanghai'), ('江蘇', 'Jiangsu'), ('浙江', 'Zhejiang'), ('安徽', 'Anhui'),
      ('福建', 'Fujian'), ('江西', 'Jiangxi'), ('山東', 'Shandong'), ('河南', 'Henan'), ('湖北', 'Hubei'), ('湖南', 'Hunan'), ('廣東', 'Guangdong'),
      ('廣西', 'Guangxi'), ('海南', 'Hainan'), ('重慶', 'Chongqing'), ('四川', 'Sichuan'), ('貴州', 'Guizhou'), ('雲南', 'Yunnan'), ('西藏', 'Tibet'),
      ('陝西', 'Shaanxi'), ('甘肅', 'Gansu'), ('青海', 'Qinghai'), ('寧夏', 'Ningxia'), ('新疆', 'Xinjiang'),
    ];
    expect(names.length, 31);
    for (final (zh, en) in names) {
      expect(toHans(zh).split('').where(_trad.contains), isEmpty, reason: zh);
      expect(en, isNot(matches(_han)));
      expect(en, isNotEmpty);
    }
    expect(names.map((e) => toHans(e.$1)), containsAll(['内蒙古', '陕西', '广东', '宁夏']));
  });

  group('Simplified voice commands', () {
    setUp(() => AppLang.instance.debugSet(LangMode.hans));
    test('screenshot and recording', () {
      expect(parseLocalCommand('截图'), const LocalCommand(LocalAction.screenshot));
      expect(parseLocalCommand('帮我拍一张'), const LocalCommand(LocalAction.screenshot));
      expect(parseLocalCommand('开始录像'), const LocalCommand(LocalAction.startRecording));
      expect(parseLocalCommand('录三十秒'), const LocalCommand(LocalAction.startRecording, seconds: 30));
      expect(parseLocalCommand('录两分钟'), const LocalCommand(LocalAction.startRecording, seconds: 120));
      expect(parseLocalCommand('停止录像'), const LocalCommand(LocalAction.stopRecording));
      expect(parseLocalCommand('结束'), const LocalCommand(LocalAction.stopRecording));
      expect(parseLocalCommand('有在录像吗'), const LocalCommand(LocalAction.recordingStatus));
      expect(parseLocalCommand('讲个笑话'), isNull);
    });
    test('questions', () {
      for (final (q, intent) in [
        ('今天天气怎么样', QueryIntent.weather), ('等一下会下雨吗', QueryIntent.weather), ('现在车速多少', QueryIntent.speed),
        ('前车多远', QueryIntent.speed), ('我在哪条路', QueryIntent.road), ('这是什么路', QueryIntent.road),
        ('现在几点', QueryIntent.time), ('今天星期几', QueryIntent.time), ('附近的加油站', QueryIntent.poi),
        ('附近有便利店吗', QueryIntent.poi), ('我想上厕所', QueryIntent.poi), ('前面堵车吗', null), ('讲个笑话', null),
      ]) {
        expect(parseQueryIntent(q), intent, reason: q);
      }
      expect(parsePoi('附近有便利店吗'), (label: '便利店', query: '便利店'));
      expect(parsePoi('哪里有药店'), (label: '药店', query: '药店'));
      expect(parsePoi('附近的充电站'), (label: '充电站', query: '电动汽车充电站'));
      expect(parsePoi('附近有麦当劳吗')?.query, '麦当劳');
      expect(parsePoi('附近的牛肉面')?.query, '牛肉面');
      expect(parsePoi('最近的五金店')?.query, '五金店');
      expect(weatherPlace('上海明天会下雨吗'), '上海');
      expect(weatherPlace('今天天气怎么样'), isNull);
      expect(asksTomorrow('明天会下雨吗'), isTrue);
      expect(localQueryFirst('为什么刚刚减速'), isFalse);
    });
    test('spoken answers and the Gemini prompt', () {
      final now = DateTime(2026, 11, 24, 18, 32);
      expect(spokenTime(now, '现在几点'), '现在是晚上 6 点 32 分');
      expect(spokenTime(now, '今天几号'), '今天是 11 月 24 日，星期二');
      expect(VoiceAssistant.spokenRoad({'available': true, 'street_from_map': '人民路', 'city': '上海市'}), '目前在上海市人民路');
      expect(assistantSystemPrompt, contains('用简体中文（大陆用语）回答'));
      expect(assistantSystemPrompt, isNot(contains('台')));
      final b = '${GeminiClient.requestBody([GeminiClient.userText('x')], now: now)}';
      expect(b.split('').where(_trad.contains).toSet(), isEmpty);
    });
    test('comma alerts: only the characters change', () {
      expect(commaText('請立即接管 預設'), '请立即接管 预设');
      expect(commaText('TAKE CONTROL'), 'TAKE CONTROL');
      AppLang.instance.debugSet(LangMode.zh);
      expect(commaText('請立即接管'), '請立即接管');
    });
  });
}
