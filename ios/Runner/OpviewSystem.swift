import AVFoundation
import CoreLocation
import Flutter
import UIKit

// 提醒聲音、語音、背景執行、亮度、開網址（Android：MainActivity.kt 的 SYSTEM_CHANNEL、OpviewKeepAliveService.kt）
//
// 和 Android 刻意不同的地方：
//   ・語音用 iOS 內建的 AVSpeechSynthesizer（zh-TW），念之前不用預先合成；所以沒有 TDX 片段合成進度
//   ・聲音跟著目前的輸出（喇叭 / 藍牙 / CarPlay）：iOS 的「播放」模式不能指定只走手機喇叭
//   ・背景執行：iOS 沒有前景服務。離開 App 後持續使用定位（路況提醒、記錄停車位置本來就要用），連線才不會被暫停。
//     2026-12-29 之前是播無聲音訊；App Review Guidelines 2.5.4 只允許背景服務用在原本的用途，會被退件，所以改掉。
//     提醒語音在背景播放要靠 UIBackgroundModes 的 audio
//   ・亮度是整支手機的亮度：離開 App 時還原成原本的值
//   ・LINE 通知、懸浮窗、子母畫面、安裝 APK 沒有對應做法，回傳 notImplemented（Dart 端已處理）
final class OpviewSystem: NSObject, AVSpeechSynthesizerDelegate, CLLocationManagerDelegate {
  static let shared = OpviewSystem()

  private enum Speech { case alert, tdx, assistant }

  private var channel: FlutterMethodChannel?
  private let synth = AVSpeechSynthesizer()
  private var kinds: [ObjectIdentifier: Speech] = [:]
  private var players: [String: AVAudioPlayer] = [:]
  /// 語速倍率（顯示設定「說話速度」，1.0 = 一般速度）
  private var speechRate: Float = 1.25
  private var duckUntil = Date.distantPast

  // 背景執行
  private var keepAliveWanted = false
  private var locating = false
  private lazy var location: CLLocationManager = {
    let m = CLLocationManager()
    m.delegate = self
    // 精確度太低或設了距離篩選時，iOS 16.4 起會把背景的 App 暫停
    m.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    m.distanceFilter = kCLDistanceFilterNone
    m.activityType = .automotiveNavigation
    m.pausesLocationUpdatesAutomatically = false
    return m
  }()

  // 亮度
  private var wantedBrightness: CGFloat?
  private var originalBrightness: CGFloat?

  func register(_ messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "org.dragonpilot.opview/system", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    channel = ch
    synth.delegate = self
    let saved = UserDefaults.standard.float(forKey: "opview_speech_rate")
    if saved > 0 { speechRate = saved }

    let nc = NotificationCenter.default
    nc.addObserver(self, selector: #selector(willResignActive), name: UIApplication.willResignActiveNotification, object: nil)
    nc.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
    nc.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    nc.addObserver(self, selector: #selector(willTerminate), name: UIApplication.willTerminateNotification, object: nil)
    nc.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
    nc.addObserver(self, selector: #selector(mediaReset), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
  }

  private func log(_ msg: String) { channel?.invokeMethod("nativeLog", arguments: msg) }

  // MARK: - 方法

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let text = args["text"] as? String ?? ""
    switch call.method {
    case "setPipEnabled", "isInPip", "enterPip":
      result(false)
    case "setBrightness":
      setBrightness((call.arguments as? NSNumber)?.doubleValue ?? -1)
      result(nil)
    case "openUrl":
      guard let s = call.arguments as? String, let url = URL(string: s) else { result(false); return }
      UIApplication.shared.open(url, options: [:]) { ok in result(ok) }
    case "setBackgroundKeepAlive":
      keepAliveWanted = (call.arguments as? Bool) ?? false
      if keepAliveWanted {
        // 還沒問過：在前景先問，離開 App 時才來得及用
        if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
      } else {
        stopBackgroundLocation()
      }
      result(true)

    // 聲音：先把音檔載入，觸發時直接播
    case "alertSoundPrepare":
      _ = player(asset: "assets/sounds/beep.wav")
      result(true)
    case "autoHoldSoundPrepare":
      if let a = args["asset"] as? String { _ = player(asset: a) }
      result(true)
    case "tdxVoicePrepare", "tdxVoiceResynth":
      result(true)  // 即時合成，不用準備
    case "alertSound":
      if (args["mode"] as? String ?? "beep") == "voice" {
        result(speak(text, .alert))
      } else {
        finish(play(asset: args["asset"] as? String ?? "assets/sounds/beep.wav"), "嗶嗶聲", result)
      }
    case "autoHoldSound":
      if (args["mode"] as? String ?? "voice") == "meow" {
        let asset = args["asset"] as? String ?? "assets/sounds/meow1.wav"
        finish(play(asset: asset), (asset as NSString).lastPathComponent, result)
      } else {
        result(speak(text, .alert))
      }
    // 頻率、長度和 Android 相同
    case "proximityBeep":
      finish(playTone("proximity", freq: 1600, ms: 180), "單聲嗶", result)
    case "tdxDropBeep":
      finish(playTone("tdxDrop", freq: 1000, ms: 150), "單聲嗶", result)
    case "disengageBeep":
      finish(playTone("disengage", freq: 2000, ms: 80, count: 2, gapMs: 70), "滴滴兩聲", result)
    case "tdxSpeak":
      result(speak(text, .tdx))
    case "assistantSpeak":
      result(speak(call.arguments as? String ?? text, .assistant))
    case "assistantStopSpeak":
      stopSpeaking()
      result(nil)
    case "setSpeechRate":
      let r = min(max((call.arguments as? NSNumber)?.floatValue ?? 1.25, 0.6), 2)
      if r == speechRate {
        result("語速 \(r) 倍（沒有變）")
      } else {
        speechRate = r
        UserDefaults.standard.set(r, forKey: "opview_speech_rate")
        result("語速改為 \(r) 倍")
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func finish(_ error: String?, _ name: String, _ result: FlutterResult) {
    if let e = error {
      result(FlutterError(code: "beep", message: "\(e)；\(volumeNote())", details: nil))
    } else {
      result("\(name)播放中；\(volumeNote())")
    }
  }

  // MARK: - 音訊工作階段

  /// 和其他 App 的音樂混音；[duck] = 播放提醒時把音樂壓低
  private func activate(duck: Bool) throws {
    let s = AVAudioSession.sharedInstance()
    var options: AVAudioSession.CategoryOptions = [.mixWithOthers]
    if duck { options.insert(.duckOthers) }
    if s.category != .playback || s.categoryOptions != options {
      try s.setCategory(.playback, mode: .default, options: options)
    }
    try s.setActive(true)
  }

  /// [seconds] 秒後（而且沒有在念語音）把音樂音量還回去
  private func releaseDuck(after seconds: TimeInterval) {
    duckUntil = max(duckUntil, Date().addingTimeInterval(seconds))
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.1) { [weak self] in
      guard let self = self, Date() >= self.duckUntil, !self.synth.isSpeaking,
        !OpviewAssistant.shared.isListening, !self.players.values.contains(where: { $0.isPlaying })
      else { return }
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
  }

  private func volumeNote() -> String {
    let s = AVAudioSession.sharedInstance()
    let v = Int((s.outputVolume * 100).rounded())
    let route = s.currentRoute.outputs.first?.portName ?? "未知"
    return "音量 \(v)%\(v == 0 ? "（靜音，聽不到，請調高音量）" : "")；輸出：\(route)"
  }

  // MARK: - 音效

  private func player(asset: String) -> AVAudioPlayer? {
    if let p = players[asset] { return p }
    guard let path = opviewAssetPath(asset), let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
    else {
      log("提醒聲音：\(asset) 載入失敗")
      return nil
    }
    p.prepareToPlay()
    players[asset] = p
    return p
  }

  private func play(asset: String) -> String? {
    guard let p = player(asset: asset) else { return "音檔載入失敗" }
    return start(p)
  }

  private func playTone(_ key: String, freq: Double, ms: Int, count: Int = 1, gapMs: Int = 0) -> String? {
    if players[key] == nil {
      players[key] = try? AVAudioPlayer(data: OpviewSystem.toneWav(freq: freq, ms: ms, count: count, gapMs: gapMs))
      players[key]?.prepareToPlay()
    }
    guard let p = players[key] else { return "音效產生失敗" }
    return start(p)
  }

  private func start(_ p: AVAudioPlayer) -> String? {
    do { try activate(duck: true) } catch { return "音訊啟動失敗：\(error.localizedDescription)" }
    stopTdx()  // 其他提醒優先：停掉正在念的 TDX
    p.currentTime = 0
    guard p.play() else { return "播放失敗" }
    releaseDuck(after: p.duration)
    return nil
  }

  /// 正弦波 WAV（16-bit mono 44.1 kHz，每聲頭尾 6 ms 淡入淡出）；和 Android 的 toneWav 相同
  private static func toneWav(freq: Double, ms: Int, count: Int, gapMs: Int) -> Data {
    let rate = 44100
    let tone = rate * ms / 1000
    let gap = rate * gapMs / 1000
    let n = tone * count + gap * (count - 1)
    let fade = Double(rate) * 0.006
    var pcm = [Int16](repeating: 0, count: n)
    for i in 0..<n {
      let k = i % (tone + gap)
      if k >= tone { continue }  // 兩聲之間的靜音
      let env = min(1, Double(k) / fade, Double(tone - 1 - k) / fade)
      pcm[i] = Int16(sin(2 * Double.pi * freq * Double(k) / Double(rate)) * env * 0.85 * Double(Int16.max))
    }
    return wav(pcm, rate: rate)
  }

  private static func wav(_ pcm: [Int16], rate: Int) -> Data {
    var d = Data()
    func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
    let bytes = pcm.count * 2
    d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVE".utf8))
    d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
    d.append(contentsOf: Array("data".utf8)); u32(bytes)
    pcm.withUnsafeBytes { d.append(contentsOf: $0) }
    return d
  }

  // MARK: - 語音

  private lazy var voice: AVSpeechSynthesisVoice? =
    AVSpeechSynthesisVoice(language: "zh-TW") ?? AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix("zh") }

  /// AVSpeechUtterance 的 rate：0.5 是一般速度，但不是倍率。往上每 0.1 大約快 0.5 倍（估計值，可調）
  private var utteranceRate: Float {
    let r = speechRate >= 1 ? 0.5 + (speechRate - 1) * 0.2 : 0.5 * speechRate
    return min(max(r, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
  }

  private func speak(_ text: String, _ kind: Speech) -> String {
    if text.isEmpty { return "沒有文字" }
    guard let v = voice else {
      if kind == .alert { _ = play(asset: "assets/sounds/beep.wav") }
      return "手機沒有中文語音，請到「設定 → 輔助使用 → 語音內容 → 聲音」下載中文（台灣）"
    }
    do { try activate(duck: true) } catch { return "音訊啟動失敗：\(error.localizedDescription)" }
    // 起步提醒、助理回答：立刻念，蓋掉正在念的；TDX：排在正在念的後面（和 Android 的 QUEUE_FLUSH / QUEUE_ADD 相同）
    if kind != .tdx { stopSpeaking() }
    let u = AVSpeechUtterance(string: text)
    u.voice = v
    u.rate = utteranceRate
    kinds[ObjectIdentifier(u)] = kind
    synth.speak(u)
    return "iOS 語音播放中；\(volumeNote())"
  }

  /// 正在念 TDX 就停掉（起步提醒、助理的語音不動）
  private func stopTdx() {
    if !kinds.isEmpty, kinds.values.allSatisfy({ $0 == .tdx }) { stopSpeaking() }
  }

  /// 停掉正在念和排隊中的語音
  private func stopSpeaking() {
    kinds.removeAll()
    if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    DispatchQueue.main.async { self.ended(utterance, finished: true) }
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    DispatchQueue.main.async { self.ended(utterance, finished: false) }
  }

  private func ended(_ u: AVSpeechUtterance, finished: Bool) {
    let kind = kinds.removeValue(forKey: ObjectIdentifier(u))
    releaseDuck(after: 0.3)
    // 念完通知 Dart（回答是問句時自動接著聆聽）；被其他提醒蓋掉時不通知，和 Android 相同
    if finished, kind == .assistant { channel?.invokeMethod("assistantSpeakDone", arguments: nil) }
  }

  /// 語音助理聽完：回到播放模式
  func restoreAfterListening() { releaseDuck(after: 0.2) }

  // MARK: - 背景執行

  @objc private func willResignActive() {
    // 要在還在前景時開始，「使用 App 期間」的權限才能延續到背景
    if keepAliveWanted { startBackgroundLocation() }
  }

  @objc private func didEnterBackground() {
    if keepAliveWanted { log("背景執行：\(locating ? "使用定位保持連線" : "沒有位置權限，稍後會中斷連線")") }
    if let o = originalBrightness { UIScreen.main.brightness = o }
  }

  @objc private func didBecomeActive() {
    stopBackgroundLocation()
    if let b = wantedBrightness { UIScreen.main.brightness = b }
  }

  @objc private func willTerminate() {
    if let o = originalBrightness { UIScreen.main.brightness = o }
  }

  private func startBackgroundLocation() {
    guard !locating else { return }
    let s = location.authorizationStatus
    guard s == .authorizedWhenInUse || s == .authorizedAlways else { return }
    location.allowsBackgroundLocationUpdates = true
    location.showsBackgroundLocationIndicator = true
    location.startUpdatingLocation()
    locating = true
  }

  private func stopBackgroundLocation() {
    guard locating else { return }
    location.stopUpdatingLocation()
    location.allowsBackgroundLocationUpdates = false
    locating = false
  }

  // 位置本身由 Dart（geolocator）取用；這裡只要保持定位進行中
  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    // 暫時定不到位（隧道、停車場）會繼續嘗試；權限被關掉才停
    if (error as? CLError)?.code == .denied { stopBackgroundLocation() }
  }

  /// 來電等中斷：正在播的提醒音停掉，之後的提醒會重新啟動音訊
  @objc private func interrupted(_ n: Notification) {
    DispatchQueue.main.async { self.duckUntil = .distantPast }
  }

  @objc private func mediaReset() {
    DispatchQueue.main.async { self.players.removeAll() }
  }

  // MARK: - 亮度

  private func setBrightness(_ v: Double) {
    if v < 0 {
      if let o = originalBrightness { UIScreen.main.brightness = o }
      originalBrightness = nil
      wantedBrightness = nil
      return
    }
    if originalBrightness == nil { originalBrightness = UIScreen.main.brightness }
    wantedBrightness = CGFloat(min(max(v, 0.01), 1))
    UIScreen.main.brightness = wantedBrightness ?? 1
  }
}
