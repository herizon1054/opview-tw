import CoreMotion
import Flutter

// 手機氣壓計（Android：OpviewBarometer.kt）
// EventChannel org.dragonpilot.opview/baro：先送 {"has", "name", "vendor", ...}，之後每筆 {"p": hPa, "t": 開機後奈秒}。
// iPhone 6 之後都有氣壓計，大約每秒一筆；第一次使用會問「動作與健身」權限，不允許時當成沒有。
final class OpviewBarometer: NSObject, FlutterStreamHandler {
  static let shared = OpviewBarometer()
  private let altimeter = CMAltimeter()
  private var channel: FlutterEventChannel?

  func register(_ messenger: FlutterBinaryMessenger) {
    let ch = FlutterEventChannel(name: "org.dragonpilot.opview/baro", binaryMessenger: messenger)
    ch.setStreamHandler(self)
    channel = ch
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    let auth = CMAltimeter.authorizationStatus()
    let has = CMAltimeter.isRelativeAltitudeAvailable() && auth != .denied && auth != .restricted
    var info: [String: Any] = [
      "has": has,
      "sdk": ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
      "t": Int64(ProcessInfo.processInfo.systemUptime * 1e9),
    ]
    if has {
      info["name"] = "CMAltimeter"
      info["vendor"] = "Apple"
    }
    events(info)
    guard has else { return nil }
    altimeter.startRelativeAltitudeUpdates(to: .main) { data, error in
      if let error = error as NSError? {
        events(FlutterError(code: "baro", message: error.localizedDescription, details: nil))
        return
      }
      guard let data = data else { return }
      // CMAltitudeData.pressure 單位是 kPa
      events(["p": data.pressure.doubleValue * 10, "t": Int64(data.timestamp * 1e9)] as [String: Any])
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    altimeter.stopRelativeAltitudeUpdates()
    return nil
  }
}
