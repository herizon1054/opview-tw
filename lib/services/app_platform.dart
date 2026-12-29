// iOS / Android 的差異集中在這裡（2026-12-29，iOS 版）
//
// iOS 系統不開放、所以 iOS 版沒有的功能（畫面上直接隱藏，設定值維持預設的關）：
//   LINE 通知（iOS 不能讀其他 App 的通知）、懸浮窗（不能畫在其他 App 上層）、
//   App 內更新（只能重新安裝 IPA）、「離開程式」按鈕（App 不能自己關閉）
// 用 defaultTargetPlatform 判斷：測試可以用 debugDefaultTargetPlatformOverride 切換；測試預設是 Android，行為不變。
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

bool get isIosApp => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// 使用者看得到的 App 檔案目錄（OSM 資料、判定記錄、重播檔）。
/// Android：Android/data/org.dragonpilot.opview/files；iOS：「檔案」App → 我的 iPhone → opview
Future<Directory?> appFilesDirectory() =>
    isIosApp ? getApplicationDocumentsDirectory() : getExternalStorageDirectory();
