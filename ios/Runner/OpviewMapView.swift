import Flutter
import MapLibre
import UIKit

// 離線地圖（Android：OpviewMap.kt，同樣是 MapLibre Native）
// 地圖檔（PMTiles）、樣式、字型全部在手機裡，不連網路。只負責畫圖與移動鏡頭；
// 定位、車頭朝上、日夜切換在 Dart（offline_map_view.dart）。
final class OpviewMapFactory: NSObject, FlutterPlatformViewFactory {
  static let viewType = "org.dragonpilot.opview/map"
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    OpviewMapView(frame: frame, id: viewId, args: args as? [String: Any] ?? [:], messenger: messenger)
  }
}

/// 大小改變（語音按鈕出現、全螢幕）時通知：車子位置要重算
private final class OpviewMapContainer: UIView {
  var onResize: (() -> Void)?
  private var last = CGSize.zero
  override func layoutSubviews() {
    super.layoutSubviews()
    if bounds.size != last {
      last = bounds.size
      onResize?()
    }
  }
}

final class OpviewMapView: NSObject, FlutterPlatformView, MLNMapViewDelegate {
  /// 每秒最多重畫次數：旁邊還有影像在解碼，不需要 60
  private static let maxFps = 30
  /// 車子在地圖上的高度比例（和 Dart 的 mapCarY 相同）
  private static let carY: CGFloat = 0.68

  private let container: OpviewMapContainer
  private let map: MLNMapView
  private let channel: FlutterMethodChannel
  private var last: [String: Any]
  /// 走過的路線（GeoJSON）：固定部分、最新一段；換日夜樣式後要重套
  private var trail: [String: String] = [:]
  private var styleReady = false

  init(frame: CGRect, id: Int64, args: [String: Any], messenger: FlutterBinaryMessenger) {
    container = OpviewMapContainer(frame: frame)
    channel = FlutterMethodChannel(name: "\(OpviewMapFactory.viewType)/\(id)", binaryMessenger: messenger)
    last = args
    let style = OpviewMapView.localStyle(args["style"] as? String ?? "{\"version\":8,\"sources\":{},\"layers\":[]}")
    map = MLNMapView(frame: container.bounds, styleJSON: style)
    super.init()
    map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    map.delegate = self
    map.isUserInteractionEnabled = false
    map.logoView.isHidden = true
    map.attributionButton.isHidden = true  // 資料來源由 Dart 顯示在角落
    map.compassView.isHidden = true
    map.automaticallyAdjustsContentInset = false
    map.minimumZoomLevel = 8
    map.maximumZoomLevel = 19
    map.preferredFramesPerSecond = MLNMapViewPreferredFramesPerSecond(rawValue: OpviewMapView.maxFps)
    container.addSubview(map)
    container.onResize = { [weak self] in
      guard let self = self else { return }
      self.move(self.last, 0)
    }
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    move(last, 0)
  }

  deinit { channel.setMethodCallHandler(nil) }

  func view() -> UIView { container }

  /// 字型網址：Android 是 APK 的 asset://flutter_assets/…，iOS 的 Flutter 資源在 App.framework 裡
  private static func localStyle(_ json: String) -> String {
    let key = FlutterDartProject.lookupKey(forAsset: "assets/map/fonts")
    let fonts = Bundle.main.bundleURL.appendingPathComponent(key).path
    return json.replacingOccurrences(of: "asset://flutter_assets/assets/map/fonts", with: "file://\(fonts)")
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "camera":
      if let a = call.arguments as? [String: Any] {
        last = a
        move(a, (a["ms"] as? NSNumber)?.intValue ?? 0)
      }
      result(nil)
    case "style":
      if let s = call.arguments as? String {
        styleReady = false
        map.styleJSON = OpviewMapView.localStyle(s)
      }
      result(nil)
    case "trail":
      if let a = call.arguments as? [String: Any] {
        for k in ["trail", "trail-live"] {
          if let s = a[k] as? String {
            trail[k] = s
            applyTrail(k)
          }
        }
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func applyTrail(_ id: String) {
    // 樣式還在載入：載入完會重套
    guard styleReady, let json = trail[id], let source = map.style?.source(withIdentifier: id) as? MLNShapeSource
    else { return }
    source.shape = try? MLNShape(data: Data(json.utf8), encoding: String.Encoding.utf8.rawValue)
  }

  private func move(_ a: [String: Any], _ ms: Int) {
    let size = container.bounds.size
    guard size.width > 1, size.height > 1 else { return }  // 還沒排版：大小確定後會再呼叫
    func d(_ k: String, _ or: Double) -> Double { (a[k] as? NSNumber)?.doubleValue ?? or }
    let center = CLLocationCoordinate2D(latitude: d("lat", 23.7), longitude: d("lon", 120.95))
    let zoom = min(max(d("zoom", 15), map.minimumZoomLevel), map.maximumZoomLevel)
    let bearing = d("bearing", 0)
    // 上方留白 → 地圖中心（車子位置）往下移到 carY
    let inset = UIEdgeInsets(top: size.height * (2 * OpviewMapView.carY - 1), left: 0, bottom: 0, right: 0)
    if map.contentInset != inset { map.setContentInset(inset, animated: false, completionHandler: nil) }
    if ms > 0, UIApplication.shared.applicationState == .active {
      // 每秒一次定位：等速滑過去，看起來是連續移動
      let alt = MLNAltitudeForZoomLevel(zoom, 0, center.latitude, map.frame.size)
      let cam = MLNMapCamera(lookingAtCenter: center, altitude: alt, pitch: 0, heading: bearing)
      map.setCamera(cam, withDuration: Double(ms) / 1000,
        animationTimingFunction: CAMediaTimingFunction(name: .linear), completionHandler: nil)
    } else {
      map.setCenter(center, zoomLevel: zoom, direction: bearing, animated: false, completionHandler: nil)
    }
  }

  // MARK: MLNMapViewDelegate

  func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
    styleReady = true
    for k in trail.keys { applyTrail(k) }
    channel.invokeMethod("ready", arguments: nil)
  }

  func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
    channel.invokeMethod("error", arguments: error.localizedDescription)
  }
}
