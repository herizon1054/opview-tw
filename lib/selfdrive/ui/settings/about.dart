// 顯示設定「關於 opview」：版權聲明與開源授權（v2.0.9）
//
// 「開源授權」用 Flutter 內建的授權頁（showLicensePage）：pub 套件（含 third_party/flutter_webrtc）的授權由
// Flutter 自動收集；這裡另外登記 Flutter 收不到的項目：opview 本身、openpilot（設計參考）、
// EfficientDet-Lite0 模型與 LiteRT（Android 原生函式庫）。

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

bool _registered = false;

void _registerLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['opview'], await rootBundle.loadString('assets/licenses/opview_LICENSE.txt'));
    final mit = await rootBundle.loadString('assets/licenses/openpilot_MIT.txt');
    yield LicenseEntryWithLineBreaks(['openpilot'], mit);
    // v2.0.13：紅綠燈燈色判讀（SignalReader.kt）、追蹤器參考。該 repo 以 openpilot 的 MIT License（Copyright (c) 2018 comma.ai）散布
    yield LicenseEntryWithLineBreaks(['sunnypilot-carrot-cockpit-tw（紅綠燈判讀）'], mit);
    final apache = await rootBundle.loadString('assets/licenses/apache-2.0.txt');
    yield LicenseEntryWithLineBreaks(['EfficientDet-Lite0（Google MediaPipe）', 'LiteRT（Google）'], apache);
  });
}

/// 開源授權頁（Flutter 內建，列出全部套件與授權全文）
void showOpviewLicenses(BuildContext context, String version) {
  _registerLicenses();
  showLicensePage(
    context: context,
    applicationName: 'opview',
    applicationVersion: version.isEmpty ? null : 'v$version',
    applicationLegalese: 'Copyright (c) 2026, Rick Lan\n非商業用途授權',
  );
}

/// 「關於」連點三下：1.5 秒內點滿 3 下回傳 true
class TripleTap {
  final _taps = <DateTime>[];
  bool tap() {
    final now = DateTime.now();
    _taps.removeWhere((t) => now.difference(t) > const Duration(milliseconds: 1500));
    _taps.add(now);
    if (_taps.length >= 3) {
      _taps.clear();
      return true;
    }
    return false;
  }
}
