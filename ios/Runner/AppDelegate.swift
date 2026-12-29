import Flutter
import UIKit

// iOS 版（2026-12-29）：Android 的 MainActivity.kt 對應的原生端。
// 通道名稱、方法名稱、回傳格式和 Android 相同，Dart 端共用同一份程式。
//   wake_lock          這個檔案
//   system             OpviewSystem.swift（提醒聲音、語音、背景執行、亮度、開網址）
//   log                OpviewLog.swift（log 目錄、裝置資訊、分享）
//   assistant          OpviewAssistant.swift（語音辨識、截圖 / 錄影存相簿）
//   baro               OpviewBarometer.swift（氣壓計）
//   map                OpviewMapView.swift（離線地圖，MapLibre）
//   detector           OpviewDetector.swift（車種 / 號誌辨識，TensorFlow Lite）
//   line、懸浮窗、App 更新：iOS 不開放，沒有原生端；Dart 端用 app_platform.dart 的 isIosApp 隱藏
@main
@objc class AppDelegate: FlutterAppDelegate {
  private var wakeLock: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    OpviewLog.installCrashRecorder()
    GeneratedPluginRegistrant.register(with: self)

    if let registrar = self.registrar(forPlugin: "OpviewNative") {
      let messenger = registrar.messenger()

      // wake lock: toggle idle timer via platform channel
      let channel = FlutterMethodChannel(name: "org.dragonpilot.opview/wake_lock", binaryMessenger: messenger)
      channel.setMethodCallHandler { call, result in
        if call.method == "setKeepScreenOn" {
          UIApplication.shared.isIdleTimerDisabled = (call.arguments as? Bool) ?? true
          result(nil)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
      wakeLock = channel

      OpviewSystem.shared.register(messenger)
      OpviewLog.shared.register(messenger)
      OpviewAssistant.shared.register(messenger)
      OpviewDetector.shared.register(messenger)
      OpviewBarometer.shared.register(messenger)
      registrar.register(OpviewMapFactory(messenger: messenger), withId: OpviewMapFactory.viewType)
    }

    // start with screen on (matches Android FLAG_KEEP_SCREEN_ON in onCreate)
    UIApplication.shared.isIdleTimerDisabled = true

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}

/// 目前最上層的畫面（分享選單、影片播放用）
func opviewTopController() -> UIViewController? {
  let windows = UIApplication.shared.connectedScenes
    .compactMap { $0 as? UIWindowScene }
    .flatMap { $0.windows }
  var top = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController
  while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
  return top
}

/// Flutter asset 在 App 裡的檔案路徑
func opviewAssetPath(_ asset: String) -> String? {
  let key = FlutterDartProject.lookupKey(forAsset: asset)
  return Bundle.main.path(forResource: key, ofType: nil)
}
