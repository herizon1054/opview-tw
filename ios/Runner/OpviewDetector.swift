import Flutter
import ImageIO
import TensorFlowLite
import UIKit

// 車種 / 號誌辨識（Android：ObjectDetector.kt；同樣的模型檔、切塊、解碼、合併規則）
//   ・模型檔直接用 android/app/src/main/assets/detector（Xcode 專案用資料夾參照，不另外放一份）
//   ・iOS 只用 CPU 2 執行緒；Android 的 GPU / NPU 比速與降級沒有移植
//   ・推論在單一背景佇列，不卡畫面
final class OpviewDetector {
  static let shared = OpviewDetector()

  private static let models: [String: (String, String)] = [
    "lite0": ("efficientdet_lite0.tflite", "anchors.f32"),
    "lite1": ("efficientdet_lite1.tflite", "anchors_lite1.f32"),
  ]
  private static let numClasses = 90
  private static let iouMax: Float = 0.5
  /// 車頭蓋遮罩：畫面最下方這個比例塗黑再送進模型
  private static let hoodFraction: Double = 0.15
  private static let maxResults = 24
  private static let maxCandidates = 100
  private static let trafficLight = 9
  private static let maxSignals = 6
  private static let signalTileOverlap = 0.12
  /// 行人分數打五折再和其他類別比（機車容易被認成行人）
  private static let personWeight: Float = 0.5
  private static let names: [(Int, String)] = [
    (0, "person"), (1, "bicycle"), (2, "car"), (3, "motorcycle"), (5, "bus"), (7, "truck"), (9, "traffic light"),
  ]

  /// 一個框：類別、分數、整張畫面 0–1 座標
  private struct Box {
    let cls: Int
    let score: Float
    let x0: Float, y0: Float, x1: Float, y1: Float
    var area: Float { (x1 - x0) * (y1 - y0) }
  }

  private struct Tile { let x: Int, y: Int, w: Int, h: Int }

  private struct LoadError: Error { let text: String }

  private var channel: FlutterMethodChannel?
  private let worker = DispatchQueue(label: "opview-detector", qos: .userInitiated)

  // 以下只在 worker 上使用
  private var interpreter: Interpreter?
  private var loadedModel: String?
  private var loadError: String?
  private var anchors: [Float] = []
  private var inSize = 320
  private var floatInput = false
  private var boxIndex = 0
  private var scoreIndex = 1
  private var pixels: [UInt8] = []

  func register(_ messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "org.dragonpilot.opview/detector", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    channel = ch
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "detect":
      let a = call.arguments as? [String: Any] ?? [:]
      guard let jpeg = (a["jpeg"] as? FlutterStandardTypedData)?.data else {
        result(FlutterError(code: "args", message: "jpeg missing", details: nil))
        return
      }
      func d(_ k: String, _ or: Double) -> Double { (a[k] as? NSNumber)?.doubleValue ?? or }
      let model = (a["model"] as? String).flatMap { OpviewDetector.models[$0] == nil ? nil : $0 } ?? "lite0"
      let accel = a["accel"] as? String ?? "auto"
      let mode = a["mode"] as? String
      let minScore = Float(d("minScore", 0.35))
      let centerX = min(max(d("centerX", 0.5), 0), 1)
      let aspect = d("sensorAspect", 0)
      let signalOnly = a["signalOnly"] as? Bool ?? false
      let cropFrac = min(max(d("cropFrac", 1), 0.1), 1)
      worker.async {
        let r = Result { () throws -> [String: Any] in
          try self.ensureLoaded(model)
          var m = signalOnly
            ? try self.detectSignals(jpeg, minScore: minScore, aspect: aspect, cropFrac: cropFrac, centerX: centerX)
            : try self.detect(jpeg, minScore: minScore, high: mode == "high" || mode == "ultra",
              centerX: centerX, aspect: aspect)
          m["backend"] = "CPU"
          m["model"] = model
          m["gpuNote"] = accel == "gpu" || accel == "npu" ? "iOS 版只用 CPU" : ""
          m["bench"] = ""
          return m
        }
        DispatchQueue.main.async {
          switch r {
          case .success(let m): result(m)
          // 模型無法載入 → Flutter 端切回道路畫面
          case .failure(let e as LoadError): result(FlutterError(code: "load", message: e.text, details: nil))
          case .failure(let e): result(FlutterError(code: "detect", message: "\(e)", details: nil))
          }
        }
      }
    case "release":
      worker.async { self.unload() }
      result(true)
    case "thermal":
      result(OpviewDetector.thermal())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// 溫度狀態換成 Android PowerManager 的刻度（0 正常 … 4 危險）；iOS 拿不到電池溫度
  private static func thermal() -> [String: Any] {
    let t: Int
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: t = 0
    case .fair: t = 1
    case .serious: t = 3
    case .critical: t = 4
    @unknown default: t = -1
    }
    return [
      "os": "iOS", "thermal": t, "cpus": ProcessInfo.processInfo.activeProcessorCount,
      "model": "Apple \(OpviewLog.machine())", "sdk": UIDevice.current.systemVersion,
    ]
  }

  // MARK: - 載入

  private func unload() {
    interpreter = nil
    loadedModel = nil
    loadError = nil
    anchors = []
    pixels = []
  }

  private func ensureLoaded(_ name: String) throws {
    if loadedModel == name {
      if interpreter != nil { return }
      if let e = loadError { throw LoadError(text: e) }
    }
    unload()
    loadedModel = name
    do {
      let (modelFile, anchorFile) = OpviewDetector.models[name]!
      guard let dir = Bundle.main.resourceURL?.appendingPathComponent("detector") else { throw LoadError(text: "沒有模型資料夾") }
      var opt = Interpreter.Options()
      opt.threadCount = 2
      let itp = try Interpreter(modelPath: dir.appendingPathComponent(modelFile).path, options: opt)
      try itp.allocateTensors()
      try itp.invoke()  // 先跑一次：之後才讀得到輸出的格式
      let inT = try itp.input(at: 0)
      floatInput = inT.dataType == .float32
      inSize = inT.shape.dimensions[1]  // [1, inSize, inSize, 3]
      // 兩個輸出：最後一維 4 = 框、90 = 分數（不依賴輸出順序）
      var n = 0
      for i in 0..<itp.outputTensorCount {
        let dims = try itp.output(at: i).shape.dimensions
        if dims.last == 4 {
          boxIndex = i
          n = dims[1]
        } else if dims.last == OpviewDetector.numClasses {
          scoreIndex = i
        }
      }
      let raw = try Data(contentsOf: dir.appendingPathComponent(anchorFile))
      anchors = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
      guard n > 0, anchors.count == n * 4 else { throw LoadError(text: "anchors \(anchors.count / 4) != model \(n)") }
      pixels = [UInt8](repeating: 0, count: inSize * inSize * 4)
      interpreter = itp
    } catch {
      let text = (error as? LoadError)?.text ?? "\(error)"
      loadError = text
      throw LoadError(text: text)
    }
  }

  // MARK: - 推論

  private func decodeJpeg(_ data: Data) throws -> CGImage {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
      let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    else { throw JpegError() }
    return img
  }

  private struct JpegError: Error, CustomStringConvertible { var description: String { "JPEG 解碼失敗" } }

  /// 切一塊縮成模型輸入大小；[blackFrom] 列以下塗黑（車頭蓋）
  private func fill(_ img: CGImage, _ t: Tile, blackFrom: Int?) {
    guard let crop = img.cropping(to: CGRect(x: t.x, y: t.y, width: t.w, height: t.h)) else { return }
    let size = inSize
    pixels.withUnsafeMutableBytes { buf in
      guard let ctx = CGContext(data: buf.baseAddress, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { return }
      ctx.interpolationQuality = .medium
      ctx.draw(crop, in: CGRect(x: 0, y: 0, width: size, height: size))
      if let row = blackFrom, row < size {
        // CGContext 的 y 往上：最下面 (size - row) 列
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size - row))
      }
    }
  }

  /// pixels → 模型 → （框, 分數）
  private func runModel() throws -> ([Float], [Float]) {
    guard let itp = interpreter else { throw LoadError(text: "模型沒有載入") }
    let n = inSize * inSize
    let input: Data
    if floatInput {
      var f = [Float](repeating: 0, count: n * 3)
      for i in 0..<n {
        for c in 0..<3 { f[i * 3 + c] = (Float(pixels[i * 4 + c]) - 127.5) / 127.5 }
      }
      input = f.withUnsafeBytes { Data($0) }
    } else {
      var b = [UInt8](repeating: 0, count: n * 3)
      pixels.withUnsafeBufferPointer { p in
        b.withUnsafeMutableBufferPointer { o in
          for i in 0..<n {
            o[i * 3] = p[i * 4]
            o[i * 3 + 1] = p[i * 4 + 1]
            o[i * 3 + 2] = p[i * 4 + 2]
          }
        }
      }
      input = Data(b)
    }
    try itp.copy(input, toInputAt: 0)
    try itp.invoke()
    func floats(_ i: Int) throws -> [Float] {
      try itp.output(at: i).data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
    return (try floats(boxIndex), try floats(scoreIndex))
  }

  /// 第 i 個 anchor 的框，切塊內 0–1 座標；太小 = nil
  private func decodeBox(_ boxes: [Float], _ i: Int) -> (x0: Float, y0: Float, x1: Float, y1: Float)? {
    let k = i * 4
    let ay = anchors[k], ax = anchors[k + 1], ah = anchors[k + 2], aw = anchors[k + 3]
    let yc = boxes[k] * ah + ay
    let xc = boxes[k + 1] * aw + ax
    let h = exp(boxes[k + 2]) * ah
    let w = exp(boxes[k + 3]) * aw
    func clip(_ v: Float) -> Float { min(max(v, 0), 1) }
    let x0 = clip(xc - w / 2), x1 = clip(xc + w / 2), y0 = clip(yc - h / 2), y1 = clip(yc + h / 2)
    return x1 - x0 < 0.004 || y1 - y0 < 0.004 ? nil : (x0, y0, x1, y1)
  }

  private func detect(_ jpeg: Data, minScore: Float, high: Bool, centerX: Double, aspect: Double) throws -> [String: Any] {
    let t0 = CACurrentMediaTime()
    let img = try decodeJpeg(jpeg)
    let fw = img.width, fh = img.height
    // 切塊在感光元件座標是正方形：切塊寬 = 影像寬 / 感光元件寬高比（見 ObjectDetector.kt）
    let tw: Int, th: Int
    if aspect > 0.3 {
      tw = min(max(Int((Double(fw) / aspect).rounded()), 1), fw)
      th = fh
    } else {
      tw = min(fw, fh)
      th = tw
    }
    let xs: [Int]
    if !high {
      // 中：一塊，橫向中心對準消失點（超出畫面就靠邊）
      xs = [min(max(Int(centerX * Double(fw) - Double(tw) / 2), 0), fw - tw)]
    } else if Double(fw - tw) > Double(fw) * 0.05 {
      xs = [0, fw - tw]
    } else {
      xs = [(fw - tw) / 2]
    }
    let ty = xs.count > 1 ? 0 : (fh - th) / 2
    let multi = xs.count > 1
    let hoodRow = min(max(Int((Double(fh) * (1 - OpviewDetector.hoodFraction) - Double(ty)) * Double(inSize) / Double(th)), 0), inSize)

    var cand: [Box] = []
    var infer = 0.0
    for tx in xs {
      fill(img, Tile(x: tx, y: ty, w: tw, h: th), blackFrom: hoodRow)
      let ti = CACurrentMediaTime()
      let (boxes, scores) = try runModel()
      infer += CACurrentMediaTime() - ti
      decodeTile(boxes, scores, minScore, Tile(x: tx, y: ty, w: tw, h: th), fw, fh, multi, &cand)
    }
    cand.sort { $0.score > $1.score }
    // 合併：同一組類別 IoU > 0.5，或小框有 70% 以上在大框裡
    var kept: [Box] = []
    for c in cand.prefix(OpviewDetector.maxCandidates) {
      let g = OpviewDetector.group(c.cls)
      if kept.contains(where: { OpviewDetector.group($0.cls) == g && OpviewDetector.same($0, c) }) { continue }
      kept.append(c)
    }
    // 騎士：行人框有 50% 以上疊在機車 / 單車框上 → 不另外當行人
    let riders = kept.filter { $0.cls == 1 || $0.cls == 3 }
    let objects = kept.filter { p in
      p.cls != OpviewDetector.trafficLight
        && (p.cls != 0 || !riders.contains { r in p.area > 0 && OpviewDetector.inter(p, r) / p.area > 0.5 })
    }.prefix(OpviewDetector.maxResults)
    let lights = kept.filter { $0.cls == OpviewDetector.trafficLight }.prefix(OpviewDetector.maxSignals)
    return [
      "width": fw, "height": fh,
      "inferMs": Int(infer * 1000), "totalMs": Int((CACurrentMediaTime() - t0) * 1000), "tiles": xs.count,
      "objects": (Array(objects) + Array(lights)).map(OpviewDetector.toMap),
    ]
  }

  private func decodeTile(
    _ boxes: [Float], _ scores: [Float], _ minScore: Float, _ t: Tile, _ fw: Int, _ fh: Int, _ multi: Bool,
    _ out: inout [Box]
  ) {
    let edge: Float = 0.01
    let nc = OpviewDetector.numClasses
    let wanted = OpviewDetector.names.map { $0.0 }
    let W = Float(fw), H = Float(fh), tx = Float(t.x), ty = Float(t.y), tw = Float(t.w), th = Float(t.h)
    for i in 0..<(anchors.count / 4) {
      var best = -1
      var bestScore = minScore
      for c in wanted {
        let s = scores[i * nc + c] * (c == 0 ? OpviewDetector.personWeight : 1)
        if s >= bestScore {
          bestScore = s
          best = c
        }
      }
      guard best >= 0, let b = decodeBox(boxes, i) else { continue }
      let x0 = (tx + b.x0 * tw) / W, x1 = (tx + b.x1 * tw) / W
      let y0 = (ty + b.y0 * th) / H, y1 = (ty + b.y1 * th) / H
      if multi {
        // 框貼著切塊內側邊緣（被截斷）而且另一塊看得到完整的 → 交給另一塊
        let innerRight = t.x == 0 && t.w < fw && b.x1 > 1 - edge
        let innerLeft = t.x > 0 && b.x0 < edge
        if innerRight && x0 >= (W - tw) / W + edge { continue }
        if innerLeft && x1 <= tw / W - edge { continue }
      } else if (t.x > 0 && b.x0 < edge) || (t.x + t.w < fw && b.x1 > 1 - edge) {
        continue  // 只有中央一塊：被左右邊緣截斷的框位置會偏，不用
      }
      out.append(Box(cls: best, score: bestScore, x0: x0, y0: y0, x1: x1, y1: y1))
    }
  }

  /// 背景號誌偵測：只看 traffic light；JPEG 是畫面上方 [cropFrac]，取最下面一條、以消失點為中心左右兩塊
  private func detectSignals(_ jpeg: Data, minScore: Float, aspect: Double, cropFrac: Double, centerX: Double) throws -> [String: Any] {
    let t0 = CACurrentMediaTime()
    let img = try decodeJpeg(jpeg)
    let fw = img.width, ch = img.height
    let fhFull = max(Int((Double(ch) / cropFrac).rounded()), ch)  // 整張畫面高（座標換算用）
    let tDec = CACurrentMediaTime()
    let th = min(max(Int((Double(inSize * fhFull) / 720).rounded()), 1), ch)
    let ty = ch - th
    let ratio = aspect > 0.3 ? Double(fw) / (Double(fhFull) * aspect) : 1
    let tw = min(max(Int((Double(th) * ratio).rounded()), 1), fw)
    let ov = Int((Double(tw) * OpviewDetector.signalTileOverlap).rounded())
    let span = min(2 * tw - ov, fw)
    let x0 = min(max(Int((centerX * Double(fw) - Double(span) / 2).rounded()), 0), fw - span)
    let xs = span <= tw ? [x0] : [x0, x0 + span - tw]

    var cand: [Box] = []
    var infer = 0.0
    let edge: Float = 0.01
    for tx in xs {
      fill(img, Tile(x: tx, y: ty, w: tw, h: th), blackFrom: nil)
      let ti = CACurrentMediaTime()
      let (boxes, scores) = try runModel()
      infer += CACurrentMediaTime() - ti
      for i in 0..<(anchors.count / 4) {
        let s = scores[i * OpviewDetector.numClasses + OpviewDetector.trafficLight]
        guard s >= minScore, let b = decodeBox(boxes, i) else { continue }
        let W = Float(tw), px0 = Float(tx) + b.x0 * W, px1 = Float(tx) + b.x1 * W
        // 接縫：貼著內側邊緣被截斷，而且別塊完整涵蓋 → 交給別塊
        let cut = (tx > 0 && b.x0 < edge) || (tx + tw < fw && b.x1 > 1 - edge)
        if cut && xs.contains(where: { $0 != tx && px0 >= Float($0) + edge * W && px1 <= Float($0 + tw) - edge * W }) { continue }
        let H = Float(fhFull)
        cand.append(Box(cls: OpviewDetector.trafficLight, score: s, x0: px0 / Float(fw), y0: (Float(ty) + b.y0 * Float(th)) / H,
          x1: px1 / Float(fw), y1: (Float(ty) + b.y1 * Float(th)) / H))
      }
    }
    let tPost = CACurrentMediaTime()
    cand.sort { $0.score > $1.score }
    var kept: [Box] = []
    for c in cand.prefix(OpviewDetector.maxCandidates) where kept.count < OpviewDetector.maxSignals {
      if !kept.contains(where: { OpviewDetector.same($0, c) }) { kept.append(c) }
    }
    let t2 = CACurrentMediaTime()
    return [
      "width": fw, "height": fhFull, "cropHeight": ch, "tileW": tw, "tileH": th, "tileX0": x0,
      "inferMs": Int(infer * 1000), "decodeMs": Int((tDec - t0) * 1000), "postMs": Int((t2 - tPost) * 1000),
      "totalMs": Int((t2 - t0) * 1000), "tiles": xs.count,
      "objects": kept.map(OpviewDetector.toMap),
    ]
  }

  // MARK: - 框的計算

  /// 合併用的類別組：0 行人、1 二輪、2 車輛、3 紅綠燈
  private static func group(_ cls: Int) -> Int {
    switch cls {
    case 0: return 0
    case 1, 3: return 1
    case trafficLight: return 3
    default: return 2
    }
  }

  private static func inter(_ a: Box, _ b: Box) -> Float {
    max(0, min(a.x1, b.x1) - max(a.x0, b.x0)) * max(0, min(a.y1, b.y1) - max(a.y0, b.y0))
  }

  /// 同一個物體：IoU > 0.5，或較小的框有 70% 以上重疊
  private static func same(_ a: Box, _ b: Box) -> Bool {
    let i = inter(a, b)
    let union = a.area + b.area - i
    let small = min(a.area, b.area)
    return (union > 0 && i / union > iouMax) || (small > 0 && i / small > 0.7)
  }

  private static func toMap(_ b: Box) -> [String: Any] {
    [
      "cls": names.first { $0.0 == b.cls }?.1 ?? "car", "score": Double(b.score),
      "x0": Double(b.x0), "y0": Double(b.y0), "x1": Double(b.x1), "y1": Double(b.y1),
    ]
  }
}
