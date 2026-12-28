// 介面語言（opview-cn）：簡體中文 / 繁體中文 / English，自動（跟隨手機系統語言）或手動指定
//
//   tr('中文', 'English')  依目前語言回傳其中一個；兩個字串都寫在使用的地方，方便對照
//     簡體不另外寫：由繁體字串轉成大陸用語（lib/common/zh_hans.dart），用語不對就改 tool/i18n/hans_words.txt
//   自動：系統語言是簡體中文（zh-Hans，或中國大陸 / 新加坡 / 馬來西亞的中文）→ 簡體中文；
//     繁體中文（zh-Hant，或台灣 / 香港 / 澳門的中文）→ 繁體中文；其他語言 → English。
//     系統語言在 App 執行中改變也會跟著換
//   手動：顯示設定「語言、帳號與工具 → 語言」或主畫面「版面設定」旁的語言按鈕
//
// 切換後 App 不用重開：app.dart 監聽 [AppLang.instance] 後重建整個畫面樹，並通知 Android 端
// （原生文字、通知、語音合成與語音辨識的語言，見 setLanguage）。log（debugPrint）固定中文，給開發者看。
import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'zh_hans.dart';

enum LangMode { auto, hans, zh, en }

class AppLang extends ChangeNotifier {
  AppLang._();
  static final instance = AppLang._();
  static const prefKey = 'viewer_language';
  static const _channel = MethodChannel('org.dragonpilot.opview/system');

  LangMode _mode = LangMode.auto;
  LangMode get mode => _mode;

  // 目前實際用的語言（不會是 auto）；還沒讀設定前（以及單元測試）是繁體中文
  LangMode _lang = LangMode.zh;

  /// 目前實際用的語言（zh / hans / en）
  static LangMode get current => instance._lang;

  /// 目前介面是不是英文
  static bool get isEn => instance._lang == LangMode.en;

  /// 目前介面是不是簡體中文
  static bool get isHans => instance._lang == LangMode.hans;

  /// 目前語言的地區代碼（地址、地名查詢用）
  static String get localeId => pick('zh_TW', 'zh_CN', 'en_US');

  /// 三種語言各自指定（不能用轉換的地方，例如語言代碼）
  static T pick<T>(T zh, T hans, T en) => isEn ? en : isHans ? hans : zh;

  /// 語音辨識 / 語音合成用的語言代碼
  static String get speechLocale => pick('zh-TW', 'zh-CN', 'en-US');

  /// 實際要用的語言；自動模式依系統語言決定（規則見檔案開頭）
  static LangMode resolve(LangMode mode, Locale system) {
    if (mode != LangMode.auto) return mode;
    if (system.languageCode != 'zh') return LangMode.en;
    if (system.scriptCode != null) return system.scriptCode == 'Hant' ? LangMode.zh : LangMode.hans;
    return const {'TW', 'HK', 'MO'}.contains(system.countryCode) ? LangMode.zh : LangMode.hans;
  }

  /// App 啟動時呼叫（runApp 之前）
  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final name = p.getString(prefKey);
      _mode = LangMode.values.firstWhere((m) => m.name == name, orElse: () => LangMode.auto);
    } catch (e) {
      debugPrint('[opview] 語言設定讀取失敗：${e.runtimeType}');
    }
    _apply(force: true);
  }

  Future<void> setMode(LangMode mode) async {
    _mode = mode;
    _apply(force: true);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(prefKey, mode.name);
    } catch (e) {
      debugPrint('[opview] 語言設定儲存失敗：${e.runtimeType}');
    }
  }

  /// 系統語言改變（app.dart didChangeLocales）
  void systemLocaleChanged() => _apply();

  void _apply({bool force = false}) {
    final lang = resolve(_mode, PlatformDispatcher.instance.locale);
    if (!force && lang == _lang) return;
    _lang = lang;
    debugPrint('[opview] 介面語言：${pick('繁體中文', '簡體中文', 'English')}（${_mode.name}）');
    _channel.invokeMethod<void>('setLanguage', lang.name).catchError((Object _) {});
    notifyListeners();
  }

  /// 測試用：直接指定語言
  @visibleForTesting
  void debugSet(LangMode mode) {
    _mode = mode;
    _lang = mode == LangMode.auto ? LangMode.zh : mode;
    notifyListeners();
  }
}

/// 依目前語言選字串
String tr(String zh, String en) => AppLang.isEn ? en : AppLang.isHans ? toHans(zh) : zh;

/// comma 傳來的警示文字：內容與語言由 comma 決定，App 不翻譯；簡體介面只把繁體字換成簡體字
String commaText(String s) => AppLang.isHans ? toHansChars(s) : s;

final _han = RegExp(r'[\u3400-\u9fff\uf900-\ufaff]|[\ud840-\ud87f][\udc00-\udfff]');

/// 字串裡有沒有漢字（語音辨識結果是中文還是英文）
bool hasHan(String s) => _han.hasMatch(s);

/// 標題字距：中文拉開 [zh]，英文字母不拉開（拉開會太寬、不好讀）
double cjkSpacing(double zh) => AppLang.isEn ? .2 : zh;
