import AVFoundation
import AVKit
import Flutter
import Photos
import Speech
import UIKit

// 語音助理的手機端（Android：VoiceAssistant.kt）
//   listen / cancel    iOS 語音辨識（SFSpeechRecognizer，zh-TW），一次一句；第一次使用才問麥克風與語音辨識權限
//   saveImage          道路截圖存到「照片」
//   saveVideo          錄好的 MP4 存到「照片」，成功後刪掉暫存檔
//   listCaptures / captureThumb / openCapture / deleteCapture   錄影查詢：列出、縮圖、播放、刪除 opview 存的檔案
// 不記錄、不保存語音內容；辨識結果只回傳給 Dart。
// 和 Android 不同：錄影存好時不跳通知（語音助理本來就會念出來）。
final class OpviewAssistant: NSObject {
  static let shared = OpviewAssistant()

  private var channel: FlutterMethodChannel?

  // 語音辨識
  private var engine: AVAudioEngine?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var pending: FlutterResult?
  private var bestText = ""
  private var silenceTimer: Timer?
  private var asking = false
  var isListening: Bool { pending != nil }

  /// 沒人說話就結束（Android 由系統判斷，大約 5 秒）
  private static let noSpeechSec: TimeInterval = 6
  /// 說完後停頓多久算講完一句
  private static let endOfSpeechSec: TimeInterval = 1.3

  func register(_ messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "org.dragonpilot.opview/assistant", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    channel = ch
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let kind = args["kind"] as? String ?? "video"
    switch call.method {
    case "available":
      result(SFSpeechRecognizer(locale: Locale(identifier: "zh-TW"))?.isAvailable ?? false)
    case "listen":
      listen(args["lang"] as? String ?? "zh-TW", result)
    case "cancel":
      finish(["error": "cancelled"])
      result(nil)
    case "saveImage":
      guard let data = (args["bytes"] as? FlutterStandardTypedData)?.data else {
        result(["error": "沒有圖片資料"])
        return
      }
      save(kind: "image", name: args["name"] as? String ?? "opview.jpg", bytes: data.count, result: result) { req, opt in
        req.addResource(with: .photo, data: data, options: opt)
      }
    case "saveVideo":
      guard let path = args["path"] as? String else { result(["error": "沒有檔案路徑"]); return }
      let url = URL(fileURLWithPath: path)
      let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
      if size == 0 { result(["error": "錄影檔是空的（可能沒有收到畫面）"]); return }
      save(kind: "video", name: args["name"] as? String ?? url.lastPathComponent, bytes: size, result: result) { req, opt in
        opt.shouldMoveFile = true
        req.addResource(with: .video, fileURL: url, options: opt)
      }
    case "listCaptures":
      photoAccess { ok in
        guard ok else { result(["error": "permission"]); return }
        DispatchQueue.global(qos: .userInitiated).async {
          let r = self.list(kind)
          DispatchQueue.main.async { result(r) }
        }
      }
    case "captureThumb":
      guard let id = args["id"] as? String else { result(nil); return }
      DispatchQueue.global(qos: .utility).async {
        let d = self.thumb(id)
        DispatchQueue.main.async { result(d.map { FlutterStandardTypedData(bytes: $0) }) }
      }
    case "openCapture":
      open(args["id"] as? String ?? "", result)
    case "deleteCapture":
      delete(args["id"] as? String ?? "", result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - 語音辨識

  private func listen(_ lang: String, _ result: @escaping FlutterResult) {
    if pending != nil || asking { result(["error": "busy"]); return }
    asking = true
    SFSpeechRecognizer.requestAuthorization { auth in
      DispatchQueue.main.async {
        guard auth == .authorized else {
          self.asking = false
          result(["error": "permission"])
          return
        }
        AVAudioSession.sharedInstance().requestRecordPermission { ok in
          DispatchQueue.main.async {
            self.asking = false
            if ok { self.start(lang, result) } else { result(["error": "permission"]) }
          }
        }
      }
    }
  }

  private func start(_ lang: String, _ result: @escaping FlutterResult) {
    guard let rec = SFSpeechRecognizer(locale: Locale(identifier: lang)), rec.isAvailable else {
      result(["error": "unavailable"])
      return
    }
    pending = result
    bestText = ""
    do {
      let s = AVAudioSession.sharedInstance()
      try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .duckOthers])
      try s.setActive(true)
      let eng = AVAudioEngine()
      let input = eng.inputNode
      let format = input.outputFormat(forBus: 0)
      guard format.sampleRate > 0, format.channelCount > 0 else {
        finish(["error": "audio"])
        return
      }
      let req = SFSpeechAudioBufferRecognitionRequest()
      req.shouldReportPartialResults = true
      input.installTap(onBus: 0, bufferSize: 1024, format: format) { buf, _ in req.append(buf) }
      eng.prepare()
      try eng.start()
      engine = eng
      request = req
      task = rec.recognitionTask(with: req) { [weak self] r, error in
        DispatchQueue.main.async { self?.onResult(req, r, error) }
      }
      restartTimer(OpviewAssistant.noSpeechSec)
    } catch {
      finish(["error": "start_failed", "detail": error.localizedDescription])
    }
  }

  private func onResult(_ req: SFSpeechAudioBufferRecognitionRequest, _ r: SFSpeechRecognitionResult?, _ error: Error?) {
    guard req === request, pending != nil else { return }  // 上一句的回呼
    if let r = r {
      bestText = r.bestTranscription.formattedString
      if r.isFinal {
        done(Array(r.transcriptions.prefix(3).map { $0.formattedString }))
        return
      }
      if !bestText.isEmpty { restartTimer(OpviewAssistant.endOfSpeechSec) }
    }
    if let e = error as NSError? {
      if !bestText.isEmpty { done([bestText]); return }
      // 沒聽到聲音（kAFAssistantErrorDomain 1110）是 no_match，其他多半是連不到 Apple 的辨識服務
      finish(["error": e.domain == NSURLErrorDomain ? "network" : (e.code == 1110 ? "no_match" : "server"), "code": e.code])
    }
  }

  private func restartTimer(_ sec: TimeInterval) {
    silenceTimer?.invalidate()
    silenceTimer = Timer.scheduledTimer(withTimeInterval: sec, repeats: false) { [weak self] _ in
      guard let self = self else { return }
      if self.bestText.isEmpty { self.finish(["error": "timeout"]) } else { self.done([self.bestText]) }
    }
  }

  private func done(_ texts: [String]) {
    let t = texts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    finish(t.isEmpty ? ["error": "no_match"] : ["text": t, "alternatives": texts])
  }

  private func finish(_ r: [String: Any]) {
    let p = pending
    pending = nil
    silenceTimer?.invalidate()
    silenceTimer = nil
    if let eng = engine {
      eng.inputNode.removeTap(onBus: 0)
      eng.stop()
    }
    engine = nil
    request?.endAudio()
    request = nil
    task?.cancel()
    task = nil
    if p != nil { OpviewSystem.shared.restoreAfterListening() }
    p?(r)
  }

  // MARK: - 存到照片

  /// opview 存過的檔案：{照片識別碼: {kind, name, bytes}}。只列自己存的，不讀使用者其他照片
  private static let savedKey = "opview_captures"
  private var saved: [String: [String: Any]] {
    get { UserDefaults.standard.dictionary(forKey: OpviewAssistant.savedKey) as? [String: [String: Any]] ?? [:] }
    set { UserDefaults.standard.set(newValue, forKey: OpviewAssistant.savedKey) }
  }

  private func photoAccess(_ done: @escaping (Bool) -> Void) {
    PHPhotoLibrary.requestAuthorization(for: .readWrite) { s in
      DispatchQueue.main.async { done(s == .authorized || s == .limited) }
    }
  }

  private func save(
    kind: String, name: String, bytes: Int, result: @escaping FlutterResult,
    add: @escaping (PHAssetCreationRequest, PHAssetResourceCreationOptions) -> Void
  ) {
    photoAccess { ok in
      guard ok else { result(["error": "沒有照片權限，請到「設定 → opview → 照片」允許"]); return }
      var id: String?
      PHPhotoLibrary.shared().performChanges({
        let req = PHAssetCreationRequest.forAsset()
        let opt = PHAssetResourceCreationOptions()
        opt.originalFilename = name
        add(req, opt)
        id = req.placeholderForCreatedAsset?.localIdentifier
      }) { success, error in
        DispatchQueue.main.async {
          guard success, let id = id else {
            result(["error": error?.localizedDescription ?? "存檔失敗"])
            return
          }
          self.saved[id] = ["kind": kind, "name": name, "bytes": bytes]
          self.addToAlbum(id)
          result(["ok": "照片 App「opview」相簿/\(name)", "bytes": bytes] as [String: Any])
        }
      }
    }
  }

  /// 收進「opview」相簿（只允許部分照片時系統不給建相簿，檔案仍在「最近項目」）
  private func addToAlbum(_ id: String) {
    guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
    let opt = PHFetchOptions()
    opt.predicate = NSPredicate(format: "title = %@", "opview")
    let album = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: opt).firstObject
    let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
    guard asset.count > 0 else { return }
    PHPhotoLibrary.shared().performChanges({
      let req = album.flatMap { PHAssetCollectionChangeRequest(for: $0) }
        ?? PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: "opview")
      req.addAssets(asset)
    }, completionHandler: nil)
  }

  // MARK: - 錄影查詢

  private func list(_ kind: String) -> [String: Any] {
    let mine = saved.filter { $0.value["kind"] as? String == kind }
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(mine.keys), options: nil)
    var items: [[String: Any]] = []
    assets.enumerateObjects { a, _, _ in
      let m = mine[a.localIdentifier] ?? [:]
      items.append([
        "id": a.localIdentifier,
        "name": m["name"] as? String ?? "",
        "bytes": m["bytes"] as? Int ?? 0,
        "time": Int((a.creationDate ?? Date()).timeIntervalSince1970 * 1000),
        "durationMs": Int(a.duration * 1000),
      ])
    }
    items.sort { ($0["time"] as? Int ?? 0) > ($1["time"] as? Int ?? 0) }
    return ["items": items, "where": "照片 App 的「opview」相簿", "legacy": false]
  }

  private func asset(_ id: String) -> PHAsset? {
    PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
  }

  private func thumb(_ id: String) -> Data? {
    guard let a = asset(id) else { return nil }
    let opt = PHImageRequestOptions()
    opt.isSynchronous = true
    opt.deliveryMode = .highQualityFormat
    opt.resizeMode = .fast
    var out: Data?
    PHImageManager.default().requestImage(
      for: a, targetSize: CGSize(width: 480, height: 270), contentMode: .aspectFill, options: opt
    ) { img, _ in out = img?.jpegData(compressionQuality: 0.8) }
    return out
  }

  private func open(_ id: String, _ result: @escaping FlutterResult) {
    guard let a = asset(id) else { result(["error": "檔案已不在照片裡"]); return }
    guard a.mediaType == .video else { result(["error": "請到「照片」App 查看"]); return }
    PHImageManager.default().requestPlayerItem(forVideo: a, options: nil) { item, _ in
      DispatchQueue.main.async {
        guard let item = item, let top = opviewTopController() else { result(["error": "無法播放"]); return }
        let vc = AVPlayerViewController()
        let player = AVPlayer(playerItem: item)
        vc.player = player
        top.present(vc, animated: true) { player.play() }
        result(["ok": true])
      }
    }
  }

  private func delete(_ id: String, _ result: @escaping FlutterResult) {
    guard let a = asset(id) else {
      saved[id] = nil
      result(["ok": true])
      return
    }
    // 系統會再問一次要不要刪除
    PHPhotoLibrary.shared().performChanges({
      PHAssetChangeRequest.deleteAssets([a] as NSArray)
    }) { ok, error in
      DispatchQueue.main.async {
        if ok {
          self.saved[id] = nil
          result(["ok": true])
        } else {
          result(["error": error?.localizedDescription ?? "刪除失敗"])
        }
      }
    }
  }
}
