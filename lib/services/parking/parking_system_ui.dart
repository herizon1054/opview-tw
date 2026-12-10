import 'package:flutter/services.dart';

/// Self-contained status-bar control for app.dart, including older opview hosts
/// whose viewer_system.dart does not expose setStatusBarVisible.
///
/// 2026-12-11：顯示設定開著時，底部系統導覽列（返回 / 主畫面 / 多工）固定顯示、不隱藏
/// （[setSettingsNavBarVisible]，ViewerSettingsDialog 開啟 / 關閉時呼叫；viewer_system.dart 的
/// reapplyImmersive 也看這個旗標）。其他時候導覽列照舊隱藏（immersive）。
bool? _appliedStatus;
bool? _appliedNav;
Future<void>? _pending;
bool _wanted = false;
bool _navWanted = false;

/// 顯示設定開著時要不要顯示底部系統導覽列
bool get settingsNavBarWanted => _navWanted;

Future<void> setParkingAppStatusBarVisible(bool show) {
  _wanted = show;
  return _kick();
}

/// 顯示設定開啟（true）/ 關閉（false）：導覽列固定顯示 / 恢復隱藏
Future<void> setSettingsNavBarVisible(bool show) {
  _navWanted = show;
  return _kick();
}

Future<void> _kick() => _pending ??= _apply().whenComplete(() => _pending = null);

Future<void> _apply() async {
  try {
    while (_appliedStatus != _wanted || _appliedNav != _navWanted) {
      final status = _wanted;
      final nav = _navWanted;
      final overlays = <SystemUiOverlay>[
        if (status) SystemUiOverlay.top,
        if (nav) SystemUiOverlay.bottom,
      ];
      await SystemChrome.setEnabledSystemUIMode(
        overlays.isNotEmpty ? SystemUiMode.manual : SystemUiMode.immersiveSticky,
        overlays: overlays,
      );
      if (overlays.isNotEmpty) {
        SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle.light.copyWith(
          systemNavigationBarColor: const Color(0xFF000000),
          systemNavigationBarIconBrightness: Brightness.light,
        ));
      }
      _appliedStatus = status;
      _appliedNav = nav;
    }
  } on PlatformException {
    _appliedStatus = null;
    _appliedNav = null;
  } on MissingPluginException {
    _appliedStatus = null;
    _appliedNav = null;
  }
}
