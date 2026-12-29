// 隱私說明與語音助理的同意（2026-12-29，iOS 版；App Review Guidelines 5.1.1、5.1.2）
// 內容和 repo 的 PRIVACY_zh-TW.md 相同；程式送出的資料有變動時兩邊一起改。
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

const privacyNote = 'opview 沒有自己的伺服器，沒有廣告，不追蹤使用者，開發者收不到你的資料。\n\n'
    '【留在手機裡】\n'
    '・定位、停車位置、行駛與判定記錄、log、截圖、錄影\n'
    '・TDX 與 Gemini 金鑰（存在系統的加密儲存區）\n'
    '・log 與判定記錄只有你按「分享」時才會送出，判定記錄含行駛位置\n\n'
    '【會送到其他服務】只有用到該功能時才送\n'
    '・comma（你自己的裝置，同一個區域網路）：連線與設定指令\n'
    '・交通部 TDX、縣市政府開放資料：查路況與停車場用的縣市、路段與查詢條件\n'
    '・Apple：把座標換成地名；用語音助理時，把你說的那一句話轉成文字\n'
    '・Google Gemini（要自己設定金鑰）：你說的那一句話的文字，加上回答需要的車況、路況、天氣文字；不送聲音、畫面、座標。'
    '免費方案的內容可能被 Google 用來改進產品\n'
    '・Open-Meteo：問天氣時的座標\n'
    '・Google 地圖：你要求找附近地點或導航時，帶著地點或座標開啟\n'
    '・GitHub：下載號誌、道路與地圖資料\n\n'
    '【權限】\n'
    '・每個權限都可以不給，也可以隨時到「設定 → opview」關閉，只有相關功能不能用\n'
    '・背景定位只在行車畫面開著、又切到其他 App 時使用，iPhone 會顯示定位指示\n\n'
    '【刪除】\n'
    '・「清除 log」刪除 log；移除 App 會刪除手機裡的全部資料，已存到「照片」的截圖與錄影要另外刪';

Future<void> showPrivacyNote(BuildContext context) => showDialog<void>(context: context,
  builder: (context) => AlertDialog(
    title: const Text('隱私說明'),
    content: const SingleChildScrollView(child: Text(privacyNote, style: TextStyle(fontSize: 14, height: 1.5))),
    actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('知道了'))],
  ));

const _consentKey = 'assistant_consent_v1';

/// 第一次開啟語音助理：說明會送出的資料，同意才開。同意過就不再問
Future<bool> askAssistantConsent(BuildContext context) async {
  final prefs = await SharedPreferences.getInstance();
  if (prefs.getBool(_consentKey) ?? false) return true;
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
    title: const Text('開啟語音助理前'),
    content: const SingleChildScrollView(child: Text(
      '使用時會把資料送給這些公司：\n\n'
      '・Apple：你說的那一句話，用來轉成文字\n'
      '・Google Gemini：那一句話的文字，加上回答需要的車況、路況、天氣文字。設定了 Gemini 金鑰才會送；'
      '免費方案的內容可能被 Google 用來改進產品\n'
      '・Open-Meteo：問天氣時的座標\n\n'
      '只在你按下語音按鈕後收音一句。隨時可以在這裡關閉。',
      style: TextStyle(fontSize: 14, height: 1.5))),
    actions: [
      TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('不開啟')),
      FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('同意並開啟')),
    ],
  ));
  if (ok != true) return false;
  await prefs.setBool(_consentKey, true);
  return true;
}
