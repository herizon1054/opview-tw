// OSM 號誌資料（2026-12-07；動態E2E模式在沒有道路資料時的備用找法）
//
// 資料檔 tw_signals.bin 由 PC 工具 tools/osm_signals/build_tw_signals.py 產生（格式見該檔 write_bin）：
//   header 20 bytes：'TWSG'、version u16 = 1、record_size u16 = 12、count u32、產生時間 u32、OSM 檔時間 u32
//   每筆 12 bytes：lat×1e7 i32、lon×1e7 i32、kind u8（0 路口號誌 / 1 行人穿越號誌 / 2 沒有號誌標記的路口）、
//                 flags u8（bit0 = bearing 有效）、bearing u16（度 ×100）
//   依緯度排序 → 二分搜尋
// 讀取順序：手機 App 外部檔案目錄的 tw_signals.bin（Android/data/org.dragonpilot.opview/files/，不用重新編譯就能更新）
//          → 內建 assets/osm/tw_signals.bin
//
// 前方號誌（同 openpilot-full yolo/tlwatchd.py Signals.ahead）：
//   把附近號誌投影到行駛方向：along（前方距離）、cross（左右偏移）；0 < along < [aheadRange]、|cross| < [crossRange]，取 along 最小。
//   距離是直線投影，不是沿道路距離（tlwatchd 相同；彎道上會偏短 / 偏長，250 m 內影響小）。
//   和 tlwatchd 不同（刻意）：OSM 有標方向的號誌（traffic_signals:direction）只認同方向 ±60° 的，避免對向車道的號誌
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

const tlSignalsAsset = 'assets/osm/tw_signals.bin';
const tlSignalsFile = 'tw_signals.bin';

/// 前方號誌查詢結果
class SignalAhead {
  /// 沿行駛方向的距離（m，從手機定位點算）
  final double along;
  /// 左右偏移（m，右正）
  final double cross;
  /// 0 路口號誌 / 1 行人穿越號誌 / 2 沒有號誌標記的路口（[kindJunction]）
  final int kind;
  /// 號誌在資料檔裡的索引（同一個號誌的識別）
  final int index;
  const SignalAhead(this.along, this.cross, this.kind, this.index);
}

class OsmSignals {
  OsmSignals._(this._lat, this._lon, this._kind, this._bearing, this.builtAt, this.osmAt, this.source);

  final Float64List _lat, _lon;
  final Uint8List _kind;
  /// 號誌管的行駛方位（度）；NaN = 不限方向
  final Float32List _bearing;
  final DateTime builtAt, osmAt;
  /// 讀取來源（'外部檔案' / '內建'）
  final String source;

  int get length => _lat.length;

  static const aheadRange = 250.0; // m，同 tlwatchd AHEAD_RANGE
  static const crossRange = 20.0;  // m，同 tlwatchd CROSS_M
  static const bearingTol = 60.0;  // 度：有方向的號誌，行駛方位差在這之內才算
  /// 沒有號誌標記的路口（2026-12-07 追加：OSM 漏標號誌的路口也辨識燈號；PC 工具判定見 build_tw_signals.py）
  static const kindJunction = 2;

  /// 號誌 / 路口筆數（log 用）
  int get signalCount => _kind.where((k) => k != kindJunction).length;
  int get junctionCount => _kind.where((k) => k == kindJunction).length;

  /// 載入資料檔；都沒有 / 格式錯誤 → null（原因寫進 log）
  static Future<OsmSignals?> load() async {
    try {
      final dir = await getExternalStorageDirectory();
      if (dir != null) {
        final f = File('${dir.path}/$tlSignalsFile');
        if (await f.exists()) {
          final s = parse(await f.readAsBytes(), source: '外部檔案');
          if (s != null) return s;
          debugPrint('[opview] OSM 號誌：外部 $tlSignalsFile 格式錯誤，改用內建');
        }
      }
    } catch (e) {
      debugPrint('[opview] OSM 號誌：讀外部號誌資料失敗：$e');
    }
    try {
      final d = await rootBundle.load(tlSignalsAsset);
      return parse(d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes), source: '內建');
    } catch (e) {
      debugPrint('[opview] OSM 號誌：沒有號誌資料（$tlSignalsAsset）：$e');
      return null;
    }
  }

  /// 只讀檔頭（2026-12-07，自動更新用）：目前會載入的那份資料（外部檔案優先，否則內建）的 OSM 時間與筆數
  static Future<TlDataInfo?> peek() async {
    try {
      final dir = await getExternalStorageDirectory();
      if (dir != null) {
        final f = File('${dir.path}/$tlSignalsFile');
        if (await f.exists()) {
          final raf = await f.open();
          try {
            final i = TlDataInfo.fromHeader(await raf.read(20), await f.length(), '外部檔案');
            if (i != null) return i;
          } finally {
            await raf.close();
          }
        }
      }
    } catch (_) {}
    try {
      final d = await rootBundle.load(tlSignalsAsset);
      return TlDataInfo.fromHeader(d.buffer.asUint8List(d.offsetInBytes, math.min(20, d.lengthInBytes)), d.lengthInBytes, '內建');
    } catch (_) {
      return null;
    }
  }

  static OsmSignals? parse(Uint8List bytes, {String source = ''}) {
    if (bytes.length < 20) return null;
    final bd = ByteData.sublistView(bytes);
    if (bytes[0] != 0x54 || bytes[1] != 0x57 || bytes[2] != 0x53 || bytes[3] != 0x47) return null; // 'TWSG'
    final ver = bd.getUint16(4, Endian.little), rs = bd.getUint16(6, Endian.little);
    final n = bd.getUint32(8, Endian.little);
    if (ver != 1 || rs != 12 || bytes.length != 20 + n * rs) return null;
    final lat = Float64List(n), lon = Float64List(n), kind = Uint8List(n), br = Float32List(n);
    for (var i = 0; i < n; i++) {
      final o = 20 + i * rs;
      lat[i] = bd.getInt32(o, Endian.little) / 1e7;
      lon[i] = bd.getInt32(o + 4, Endian.little) / 1e7;
      kind[i] = bytes[o + 8];
      final flags = bytes[o + 9];
      br[i] = (flags & 1) != 0 ? bd.getUint16(o + 10, Endian.little) / 100.0 : double.nan;
    }
    DateTime t(int off) => DateTime.fromMillisecondsSinceEpoch(bd.getUint32(off, Endian.little) * 1000);
    return OsmSignals._(lat, lon, kind, br, t(12), t(16), source);
  }

  /// 第一個緯度 ≥ [v] 的索引
  int _lower(double v) {
    var lo = 0, hi = _lat.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_lat[mid] < v) { lo = mid + 1; } else { hi = mid; }
    }
    return lo;
  }

  /// 前方號誌（[bearingDeg] = 行駛方位，0 = 北、順時針）；沒有 → null。
  /// [junctions]：false = 只找號誌（kind 0 / 1）、true = 只找沒有號誌標記的路口（kind 2）
  SignalAhead? ahead(double lat, double lon, double bearingDeg, {bool junctions = false}) {
    if (_lat.isEmpty) return null;
    const box = 0.003; // 約 330 m，同 tlwatchd
    final kx = 111320.0 * math.cos(lat * math.pi / 180);
    const ky = 110540.0;
    final b = bearingDeg * math.pi / 180;
    final sb = math.sin(b), cb = math.cos(b);
    SignalAhead? best;
    for (var i = _lower(lat - box); i < _lat.length && _lat[i] <= lat + box; i++) {
      if ((_lon[i] - lon).abs() >= box || (_kind[i] == kindJunction) != junctions) continue;
      final dx = (_lon[i] - lon) * kx, dy = (_lat[i] - lat) * ky;
      final along = dx * sb + dy * cb;
      final cross = dx * cb - dy * sb;
      if (along <= 0 || along >= aheadRange || cross.abs() >= crossRange) continue;
      final sbr = _bearing[i];
      if (!sbr.isNaN) {
        final diff = ((sbr - bearingDeg + 540) % 360 - 180).abs();
        if (diff > bearingTol) continue;
      }
      if (best == null || along < best.along) best = SignalAhead(along, cross, _kind[i], i);
    }
    return best;
  }
}


/// tw_signals.bin 檔頭資訊（2026-12-07，自動更新用）
class TlDataInfo {
  final DateTime builtAt, osmAt;
  final int count;
  final String source;
  const TlDataInfo(this.builtAt, this.osmAt, this.count, this.source);

  /// [length]：整個檔案大小（檢查是否完整）
  static TlDataInfo? fromHeader(Uint8List h, int length, String source) {
    if (h.length < 20 || h[0] != 0x54 || h[1] != 0x57 || h[2] != 0x53 || h[3] != 0x47) return null;
    final bd = ByteData.sublistView(h);
    final ver = bd.getUint16(4, Endian.little), rs = bd.getUint16(6, Endian.little);
    final n = bd.getUint32(8, Endian.little);
    if (ver != 1 || rs != 12 || length != 20 + n * rs) return null;
    DateTime t(int off) => DateTime.fromMillisecondsSinceEpoch(bd.getUint32(off, Endian.little) * 1000);
    return TlDataInfo(t(12), t(16), n, source);
  }
}
