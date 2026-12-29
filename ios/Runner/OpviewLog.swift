import Flutter
import UIKit
import VideoToolbox

// opview log：檔案目錄、裝置資訊、分享（Android：MainActivity.kt 的 LOG_CHANNEL）
// log 放在 App 的「文件」資料夾：iPhone「檔案」App → 我的 iPhone → opview 看得到，
// 用傳輸線接 Windows 的 iTunes / Apple 裝置「檔案共享」也拿得到。
final class OpviewLog {
  static let shared = OpviewLog()
  private var channel: FlutterMethodChannel?

  static var documents: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  private static var crashFile: URL { documents.appendingPathComponent("last_crash.txt") }

  /// NSException（Objective-C 例外）寫到 last_crash.txt，下次啟動由 Dart 寫進 log。
  /// Swift 的 fatalError、記憶體錯誤抓不到，要看 iPhone「設定 → 隱私權與安全性 → 分析與改進功能 → 分析資料」
  static func installCrashRecorder() {
    NSSetUncaughtExceptionHandler { e in
      let text = "time=\(Int(Date().timeIntervalSince1970 * 1000)) \(e.name.rawValue): \(e.reason ?? "")\n"
        + e.callStackSymbols.prefix(60).joined(separator: "\n")
      try? text.write(to: OpviewLog.crashFile, atomically: true, encoding: .utf8)
    }
  }

  func register(_ messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "org.dragonpilot.opview/log", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    channel = ch
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "dir":
      result(OpviewLog.documents.path)
    case "info":
      result(OpviewLog.info())
    case "lastExit":
      var lines: [String] = []
      if let text = try? String(contentsOf: OpviewLog.crashFile, encoding: .utf8) {
        lines = text.split(separator: "\n").prefix(80).map { "prev crash: \($0)" }
        try? FileManager.default.removeItem(at: OpviewLog.crashFile)
      }
      result(lines)
    case "codecs":
      let hw = VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)
      result(["VideoToolbox H.264 [\(hw ? "hw" : "sw")]"])
    case "share":
      guard let path = call.arguments as? String else { result("error"); return }
      share(URL(fileURLWithPath: path), result)
    case "shareZip":
      guard let m = call.arguments as? [String: Any], let files = m["files"] as? [String], !files.isEmpty,
        let name = m["name"] as? String
      else { result("error"); return }
      let entries = m["entries"] as? [String] ?? []
      DispatchQueue.global(qos: .userInitiated).async {
        let zipped = Result { try OpviewLog.zip(files, entries: entries, name: name) }
        DispatchQueue.main.async {
          switch zipped {
          case .success(let url): self.share(url, result)
          case .failure(let e): result("error: \(e.localizedDescription)")
          }
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  static func machine() -> String {
    var u = utsname()
    uname(&u)
    return withUnsafePointer(to: &u.machine) {
      $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
    }
  }

  static func info() -> [String: Any] {
    let b = Bundle.main.infoDictionary ?? [:]
    var m: [String: Any] = [
      "os": "iOS",
      "manufacturer": "Apple",
      "model": machine(),
      "release": UIDevice.current.systemVersion,
      "sdk": ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
      "version": b["CFBundleShortVersionString"] as? String ?? "?",
    ]
    if let s = b["CFBundleVersion"] as? String, let n = Int(s) { m["build"] = n }
    return m
  }

  /// 開啟系統分享選單；Dart 只看開頭的 ok:
  private func share(_ url: URL, _ result: @escaping FlutterResult) {
    guard FileManager.default.fileExists(atPath: url.path) else { result("error: 找不到檔案"); return }
    guard let top = opviewTopController() else { result("error: 沒有可用的畫面"); return }
    let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    // iPad：分享選單要有錨點，否則會閃退
    if let pop = vc.popoverPresentationController {
      pop.sourceView = top.view
      pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
      pop.permittedArrowDirections = []
    }
    top.present(vc, animated: true)
    result("ok:「檔案」App → 我的 iPhone → opview/\(url.lastPathComponent)")
  }

  /// 打包 zip：把檔案複製到暫存資料夾，再讓系統壓縮（NSFileCoordinator forUploading 會產生 zip）
  private static func zip(_ files: [String], entries: [String], name: String) throws -> URL {
    let fm = FileManager.default
    let base = (name as NSString).deletingPathExtension
    let work = fm.temporaryDirectory.appendingPathComponent("opview_zip_\(UUID().uuidString)")
    let dir = work.appendingPathComponent(base)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }
    var n = 0
    for (i, path) in files.enumerated() where fm.fileExists(atPath: path) {
      let entry = i < entries.count ? entries[i] : (path as NSString).lastPathComponent
      let dst = dir.appendingPathComponent((entry as NSString).lastPathComponent)
      try fm.copyItem(at: URL(fileURLWithPath: path), to: dst)
      n += 1
    }
    guard n > 0 else { throw NSError(domain: "opview", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到記錄檔"]) }
    // 之前分享過的 zip 只留最新一份
    let old = (try? fm.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)) ?? []
    for f in old where f.lastPathComponent.hasPrefix("opview-osm-") && f.pathExtension == "zip" {
      try? fm.removeItem(at: f)
    }
    let out = documents.appendingPathComponent(name)
    var coordError: NSError?
    var copyError: Error?
    NSFileCoordinator().coordinate(readingItemAt: dir, options: .forUploading, error: &coordError) { tmp in
      do { try fm.copyItem(at: tmp, to: out) } catch { copyError = error }
    }
    if let e = coordError ?? copyError { throw e }
    return out
  }
}
