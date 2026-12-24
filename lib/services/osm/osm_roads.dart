// OSM 道路資料：比對「現在在哪一條路、往哪個方向」，沿這條路往前找號誌（2026-12-08，動態E2E模式-OSM判定用）
//
// 資料檔 tw_roads.bin.gz 由 PC 工具 tools/osm_signals/build_tw_roads.py 產生（GitHub Actions 每月自動發佈；格式見該檔開頭）：
//   道路線形（汽車道路）＋道路點上的號誌 / 行人穿越號誌 / 路口旗標＋路口中心＋100 m 格子空間索引。
// 讀取：手機 App 外部檔案目錄的 tw_roads.bin.gz（自動更新下載到這裡）→ 內建 assets/osm/tw_roads.bin.gz（通常沒有，檔案大）。
// 解壓與檢查在背景 isolate；查詢直接讀解壓後的 bytes（不另外建表，記憶體 = 解壓大小）。
//
// 演算法與 tools/osm_signals/roads_ref.py 相同（常數相同；合成地圖測試 test_roads.py）：
//   比對：35 m 內、航向差 50° 內的線段（雙向道兩個方向都試），分數 = 距離/10 + 航向差/25
//         ＋車速 > 80 km/h 卻不是國道 / 快速道路等級 +1.5；同一條路同方向 −1.2（已經在路尾端點上不加）、
//         和上一條路共用任何一點（含接在中間點）−0.5；
//         TDX 對到國道：國道 / 快速道路等級 −1.0、其他 +1.0；TDX 對到非國道：motorway +1.0；TDX 路名相同 −0.8
//   上下重疊（高架 / 國道在上、一般道路在下）：30 m 內、行進方向差 < 30°、高度層（layer / 橋 / 隧道）不同的候選，
//         只靠位置分不出來 → 只信連續性：上一次比對可信且候選是同一條或相連（共用任何一點；高架和底下的路只在匝道相連）就選它；
//         否則標記 ambiguous，並把每一層的候選放在 alts（服務改用「任一層前方有號誌＋車速 < 80 km/h，或相機看到號誌」判斷）。
//         TDX 也是平面比對，一樣分不出上下，不拿來解這個問題。
//   相鄰平行道路（2026-12-08）：30 m 內、行進方向差 < 30°、同高度層、和比對結果不相連的其他道路（側車道、平行的另一條路），
//         放在 adjacent——比對可能選錯的情況，服務在這種地方（和上下重疊）才開相機偵測號誌
//   往前：沿行進方向走，遇到號誌點（有方向的只認同方向）就回傳「到號誌」和「到路口中心」距離；
//         道路端點接下一條：同名且轉角 < 60° 優先，否則轉角最小且 < 45°；最多接 4 次、300 m。
//         2026-12-17：接點可以是下一條路的起點、終點或中間點（T 字路口、匝道接到高架中間；中間點兩個方向都試，照單行道）
// 2026-12-17（移植 Candy0707/osm_mapd main 304bfe4）：路尾端點不加連續分（matcher.go pastEnd）、
//   比對連續性改用 [touches]（共用任何一點，matcher.go connectedToLast）、接路支援中間點（upcoming.go findNextConnectedWay）。
//   [connected]（端點相接）在相鄰平行道路、測速照相、選層保持照舊
// 2026-12-16：載入時記下 tw_roads.bin.gz（gzip 檔本身）SHA-256 前 4 bytes（[sha32]），地面高程檔 tw_roads_ground.bin.gz
//   的 roads_sha32 要和它相同才採用（osm_ground.dart）；公開 [walkAhead] 給測速照相沿路找（osm_cameras.dart）
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import 'osm_curve.dart' show CurveDecider;

const tlRoadsAsset = 'assets/osm/tw_roads.bin.gz';
const tlRoadsFile = 'tw_roads.bin.gz';

const _headerSize = 44, _waySize = 20, _ptSize = 9, _gridSize = 8, _centerSize = 12, _linkSize = 8;
const _noStr = 0xFFFFFFFF;
const _cellM = 100.0;
const _lat0 = 21.5, _lon0 = 119.0;
const _ky = 110540.0;
final _kxGrid = 111320.0 * math.cos(23.5 * math.pi / 180);

/// 號誌點種類（點旗標 bit0-1）
const roadKindSignal = 1, roadKindCrossing = 2, roadKindJunction = 3;
/// 2026-12-09：鐵路平交道（railway=level_crossing；點旗標 bit4，種類 bit0-1 可同時是號誌 / 路口）
const roadKindRail = 4;
const _fRail = 16;
const _wOneway = 1, _wOnewayRev = 2, _wBridge = 4, _wTunnel = 8;
const _fastClasses = {0, 1, 8, 9};

double _angDiff(double a, double b) => ((a - b + 180) % 360 - 180).abs();
double _kx(double lat) => 111320.0 * math.cos(lat * math.pi / 180);
String _normName(String? s) => (s ?? '').replaceAll(' ', '').replaceAll('臺', '台');

/// 比對結果：在 [way] 的第 [seg] 段（點 seg → seg+1）、段內比例 [t]、[dir] 1 = 順著畫的方向 / −1 = 逆著
class RoadMatch {
  const RoadMatch(this.way, this.seg, this.t, this.dir, this.d, this.score, this.margin, this.n,
      {this.ambiguous = false, this.stacked = 0, this.alts = const [], this.adjacent = const []});
  final int way, seg, dir, n;
  /// 上下重疊、又沒有可信的上一次比對 → 分不出在哪一層
  final bool ambiguous;
  /// 上下重疊的候選數
  final int stacked;
  /// ambiguous 時其他層的候選（不含自己）
  final List<RoadMatch> alts;
  /// 相鄰平行道路（同高度層、不相連）
  final List<RoadMatch> adjacent;
  final double t, d, score;
  /// 和第二名（不同道路）分數差；null = 只有一條候選
  final double? margin;
}

/// 前方號誌
class RoadAhead {
  const RoadAhead(this.d, this.centerD, this.kind, this.road, this.point);
  /// 沿道路到號誌點的距離（m，從比對位置）
  final double d;
  /// 到路口中心的距離（號誌點沒有對應的路口中心 = null）
  final double? centerD;
  /// [roadKindSignal] / [roadKindCrossing] / [roadKindJunction]
  final int kind;
  /// 號誌所在道路名稱（可能是接過去的下一條路）
  final String road;
  /// 號誌點索引（同一個號誌的識別）
  final int point;
}

/// tw_roads.bin.gz 檔頭資訊（設定頁 / 自動更新）
class RoadsInfo {
  const RoadsInfo(this.builtAt, this.osmAt, this.ways, this.points, this.centers, this.source);
  final DateTime builtAt, osmAt;
  final int ways, points, centers;
  final String source;
}

class OsmRoads {
  OsmRoads._(this._b, this._bd, this.nWays, this.nPts, this.nStr, this.nGrid, this.nCenters, this.nLinks,
      this._oWays, this._oPts, this._oStrOff, this._oStr, this._oGrid, this._oCtr, this._oLink, this.info, {this.sha32});

  final Uint8List _b;
  final ByteData _bd;
  final int nWays, nPts, nStr, nGrid, nCenters, nLinks;
  final int _oWays, _oPts, _oStrOff, _oStr, _oGrid, _oCtr, _oLink;
  final RoadsInfo info;
  /// 2026-12-16：tw_roads.bin.gz（壓縮檔本身）SHA-256 前 4 bytes 的 hex（8 字元）；[parseRaw] 直接給解壓資料時 = null
  final String? sha32;
  final _strCache = <int, String>{};

  static const matchRadiusM = 35.0;
  static const matchHeadingDeg = 50.0;
  static const maxAheadM = 300.0;
  static const stackRadiusM = 30.0;
  static const stackHeadingDeg = 30.0;

  /// 載入（外部檔案優先，再試內建）；沒有 / 格式錯誤 → null
  static Future<OsmRoads?> load() async {
    try {
      final dir = await getExternalStorageDirectory();
      if (dir != null) {
        final f = File('${dir.path}/$tlRoadsFile');
        if (await f.exists()) {
          final path = f.path;
          final r = await Isolate.run(() => parse(File(path).readAsBytesSync(), source: '外部檔案'));
          if (r != null) return r;
          debugPrint('[opview] OSM 道路：外部 $tlRoadsFile 格式錯誤');
        }
      }
    } catch (e) {
      debugPrint('[opview] OSM 道路：讀外部檔案失敗：$e');
    }
    try {
      final d = await rootBundle.load(tlRoadsAsset);
      final gz = d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes);
      return await Isolate.run(() => parse(gz, source: '內建'));
    } catch (_) {
      return null;
    }
  }

  /// gzip 壓縮的檔案 → 解壓、檢查各段長度
  static OsmRoads? parse(Uint8List gz, {String source = ''}) {
    final Uint8List b;
    try {
      b = Uint8List.fromList(gzip.decode(gz));
    } catch (_) {
      return null;
    }
    final h = sha256.convert(gz).bytes;
    final sha32 = [for (final x in h.take(4)) x.toRadixString(16).padLeft(2, '0')].join();
    return parseRaw(b, source: source, sha32: sha32);
  }

  static OsmRoads? parseRaw(Uint8List b, {String source = '', String? sha32}) {
    if (b.length < _headerSize || b[0] != 0x54 || b[1] != 0x57 || b[2] != 0x52 || b[3] != 0x44) return null; // 'TWRD'
    final bd = ByteData.sublistView(b);
    int u32(int o) => bd.getUint32(o, Endian.little);
    if (bd.getUint16(4, Endian.little) != 1) return null;
    final nw = u32(8), npt = u32(12), ns = u32(16), nsb = u32(20), ng = u32(24), nc = u32(28), nl = u32(32);
    final oWays = _headerSize, oPts = oWays + nw * _waySize, oStrOff = oPts + npt * _ptSize;
    final oStr = oStrOff + (ns + 1) * 4, oGrid = oStr + nsb, oCtr = oGrid + ng * _gridSize, oLink = oCtr + nc * _centerSize;
    if (oLink + nl * _linkSize != b.length) return null;
    DateTime t(int o) => DateTime.fromMillisecondsSinceEpoch(u32(o) * 1000);
    return OsmRoads._(b, bd, nw, npt, ns, ng, nc, nl, oWays, oPts, oStrOff, oStr, oGrid, oCtr, oLink,
        RoadsInfo(t(36), t(40), nw, npt, nc, source), sha32: sha32);
  }

  // ------------------------------------------------------------------ 原始欄位
  int wayFirst(int w) => _bd.getUint32(_oWays + w * _waySize, Endian.little);
  int wayN(int w) => _bd.getUint16(_oWays + w * _waySize + 4, Endian.little);
  int wayClass(int w) => _b[_oWays + w * _waySize + 6];
  int wayFlags(int w) => _b[_oWays + w * _waySize + 7];
  int wayMaxspeed(int w) => _b[_oWays + w * _waySize + 9];
  int wayLayer(int w) => _bd.getInt8(_oWays + w * _waySize + 8);
  /// 高度層：layer 有標用 layer，否則 橋 1 / 隧道 −1 / 平面 0
  int level(int w) {
    final l = wayLayer(w);
    if (l != 0) return l;
    final f = wayFlags(w);
    return f & _wBridge != 0 ? 1 : f & _wTunnel != 0 ? -1 : 0;
  }
  int _wayStr(int w, int k) => _bd.getUint32(_oWays + w * _waySize + 12 + k * 4, Endian.little);
  int _latE7(int i) => _bd.getInt32(_oPts + i * _ptSize, Endian.little);
  int _lonE7(int i) => _bd.getInt32(_oPts + i * _ptSize + 4, Endian.little);
  double ptLat(int i) => _latE7(i) / 1e7;
  double ptLon(int i) => _lonE7(i) / 1e7;
  int ptFlag(int i) => _b[_oPts + i * _ptSize + 8];

  String _str(int i) {
    if (i == _noStr || i >= nStr) return '';
    return _strCache[i] ??= utf8.decode(_b.sublist(_oStr + _bd.getUint32(_oStrOff + i * 4, Endian.little),
        _oStr + _bd.getUint32(_oStrOff + (i + 1) * 4, Endian.little)), allowMalformed: true);
  }

  /// 路名（沒有就用道路編號）
  String wayName(int w) {
    final n = _str(_wayStr(w, 0));
    return n.isNotEmpty ? n : _str(_wayStr(w, 1));
  }

  String wayRef(int w) => _str(_wayStr(w, 1));
  String _ident(int w) {
    final n = wayName(w);
    return n.isNotEmpty ? n : '_${wayClass(w)}';
  }

  /// 點所在的道路（ways 依 first_point 遞增 → 二分搜尋）
  int wayOf(int p) {
    var lo = 0, hi = nWays - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (wayFirst(mid) <= p) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  (double, double) _xy(int i, double kx) => ((ptLon(i) - _lon0) * kx, (ptLat(i) - _lat0) * _ky);

  double segHeading(int s) {
    final kx = _kx(ptLat(s));
    final (x1, y1) = _xy(s, kx);
    final (x2, y2) = _xy(s + 1, kx);
    return (math.atan2(x2 - x1, y2 - y1) * 180 / math.pi) % 360;
  }

  double segLen(int s) {
    final kx = _kx(ptLat(s));
    final (x1, y1) = _xy(s, kx);
    final (x2, y2) = _xy(s + 1, kx);
    return math.sqrt((x2 - x1) * (x2 - x1) + (y2 - y1) * (y2 - y1));
  }

  int _gridLower(int cell) {
    var lo = 0, hi = nGrid;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_bd.getUint32(_oGrid + mid * _gridSize, Endian.little) < cell) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// 附近 3×3 格（約 300 m 見方）的線段
  Set<int> segsNear(double lat, double lon) {
    final cx = ((lon - _lon0) * _kxGrid / _cellM).floor(), cy = ((lat - _lat0) * _ky / _cellM).floor();
    final out = <int>{};
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        final c = (cy + dy) * 8192 + cx + dx;
        if (c < 0) continue;
        for (var i = _gridLower(c); i < nGrid && _bd.getUint32(_oGrid + i * _gridSize, Endian.little) == c; i++) {
          out.add(_bd.getUint32(_oGrid + i * _gridSize + 4, Endian.little));
        }
      }
    }
    return out;
  }

  bool _samePt(int a, int b) => _latE7(a) == _latE7(b) && _lonE7(a) == _lonE7(b);

  /// 兩條路的端點相接（相鄰平行道路判斷、測速照相、選層保持用這個）
  bool connected(int wa, int wb) {
    final a0 = wayFirst(wa), a1 = a0 + wayN(wa) - 1, b0 = wayFirst(wb), b1 = b0 + wayN(wb) - 1;
    return _samePt(a0, b0) || _samePt(a0, b1) || _samePt(a1, b0) || _samePt(a1, b1);
  }

  /// 2026-12-17（移植 osm_mapd matcher.go connectedToLast）：兩條路共用任何一點（含 T 字路口接在另一條路的中間點）。
  /// 只用在比對連續性（上一次的路 → 這次的候選）；[connected] 其他用途不變
  bool touches(int wa, int wb) {
    if (wa == wb) return true;
    final pts = _ptSet(wa);
    final b0 = wayFirst(wb), n = wayN(wb);
    for (var i = b0; i < b0 + n; i++) {
      if (pts.contains(_ptKey(i))) return true;
    }
    return false;
  }

  (int, int) _ptKey(int i) => (_latE7(i), _lonE7(i));
  int _ptSetWay = -1;
  Set<(int, int)> _ptSetCache = const {};
  Set<(int, int)> _ptSet(int w) {
    if (w != _ptSetWay) {
      final f = wayFirst(w);
      _ptSetCache = {for (var i = f; i < f + wayN(w); i++) _ptKey(i)};
      _ptSetWay = w;
    }
    return _ptSetCache;
  }

  // ------------------------------------------------------------------ 比對
  /// [heading]：行駛方位（度）；[speed]：m/s；[prev]：上一次比對；[tdxAuth]：'Freeway' / 'Highway' / 'City' / null；
  /// [tdxRoad]：TDX 路段路名
  /// [prevTrusted]：上一次比對可信（不是 ambiguous）
  RoadMatch? match(double lat, double lon, double heading, double speed,
      {RoadMatch? prev, bool prevTrusted = false, String? tdxAuth, String? tdxRoad}) {
    final kx = _kx(lat);
    final x = (lon - _lon0) * kx, y = (lat - _lat0) * _ky;
    final tdxName = tdxRoad == null || tdxRoad.isEmpty ? null : _normName(tdxRoad);
    final cands = <(double, int, int, double, int, double, double)>[];
    for (final s in segsNear(lat, lon)) {
      final wi = wayOf(s);
      final (x1, y1) = _xy(s, kx);
      final (x2, y2) = _xy(s + 1, kx);
      final vx = x2 - x1, vy = y2 - y1;
      final l2 = vx * vx + vy * vy;
      final t = l2 == 0 ? 0.0 : (((x - x1) * vx + (y - y1) * vy) / l2).clamp(0.0, 1.0).toDouble();
      final px = x1 + vx * t - x, py = y1 + vy * t - y;
      final d = math.sqrt(px * px + py * py);
      if (d > matchRadiusM) continue;
      final hs = (math.atan2(vx, vy) * 180 / math.pi) % 360;
      final f = wayFlags(wi);
      double? diff;
      var dr = 0;
      if (f & _wOnewayRev == 0) {
        diff = _angDiff(heading, hs);
        dr = 1;
      }
      if (f & _wOneway == 0) {
        final b = _angDiff(heading, hs + 180);
        if (diff == null || b < diff) {
          diff = b;
          dr = -1;
        }
      }
      if (diff == null || diff > matchHeadingDeg) continue;
      final cls = wayClass(wi);
      var sc = d / 10 + diff / 25;
      if (speed > 22.2 && !_fastClasses.contains(cls)) sc += 1.5;
      if (prev != null) {
        if (prev.way == wi && prev.dir == dr) {
          // 2026-12-17（移植 osm_mapd matcher.go pastEnd）：已經在路尾端點上（往前走到最後一段的終點 / 往回走到第一段的起點）
          // 不再加連續分，交接到下一條路不會被上一條路黏住
          final f0 = wayFirst(wi), lastSeg = f0 + wayN(wi) - 2;
          final pastEnd = (dr > 0 && s == lastSeg && t >= .999) || (dr < 0 && s == f0 && t <= .001);
          if (!pastEnd) sc -= 1.2;
        } else if (prev.way < nWays && touches(prev.way, wi)) {
          sc -= .5;
        }
      }
      if (tdxAuth == 'Freeway') {
        sc += _fastClasses.contains(cls) ? -1.0 : 1.0;
      } else if (tdxAuth != null && (cls == 0 || cls == 8)) {
        sc += 1.0;
      }
      if (tdxName != null && (tdxName == _normName(wayName(wi)) || tdxName == _normName(wayRef(wi)))) sc -= .8;
      cands.add((sc, wi, s, t, dr, d, dr > 0 ? hs : (hs + 180) % 360));
    }
    if (cands.isEmpty) return null;
    cands.sort((a, b) => a.$1.compareTo(b.$1));
    var best = cands.first;
    // 上下重疊
    // 每條路只取分數最好的線段
    final stackSeen = <int>{best.$2};
    final stacked = [
      for (final c in cands)
        if (c.$6 <= stackRadiusM && _angDiff(c.$7, best.$7) < stackHeadingDeg && level(c.$2) != level(best.$2) &&
            stackSeen.add(c.$2)) c,
    ];
    var ambiguous = false;
    if (stacked.isNotEmpty && best.$6 <= stackRadiusM) {
      final cont = [
        for (final c in [best, ...stacked])
          if (prev != null && prevTrusted && prev.way < nWays && (c.$2 == prev.way || touches(prev.way, c.$2))) c,
      ];
      if (cont.isNotEmpty) {
        cont.sort((a, b) => a.$1.compareTo(b.$1));
        best = cont.first;
      } else {
        ambiguous = true;
      }
    }
    double? margin;
    for (final c in cands) {
      if (c.$2 != best.$2) {
        margin = c.$1 - best.$1;
        break;
      }
    }
    final n = {for (final c in cands) c.$2}.length;
    // 相鄰平行道路
    final adjSeen = <int>{best.$2, for (final c in stacked) c.$2};
    final bw = best.$2, bl = level(bw), bh = best.$7;
    final adjacent = [
      for (final c in cands)
        if (c.$6 <= stackRadiusM && _angDiff(c.$7, bh) < stackHeadingDeg && level(c.$2) == bl &&
            !adjSeen.contains(c.$2) && !connected(bw, c.$2) && adjSeen.add(c.$2))
          RoadMatch(c.$2, c.$3, c.$4, c.$5, c.$6, c.$1, null, 1),
    ];
    return RoadMatch(best.$2, best.$3, best.$4, best.$5, best.$6, best.$1, margin, n,
        ambiguous: ambiguous, stacked: stacked.length, adjacent: adjacent,
        alts: ambiguous ? [for (final c in stacked) RoadMatch(c.$2, c.$3, c.$4, c.$5, c.$6, c.$1, null, 1)] : const []);
  }

  // ------------------------------------------------------------------ 往前找號誌
  RoadAhead? ahead(RoadMatch m, {bool junctions = false, double maxM = maxAheadM}) {
    final l = aheadList(m, junctions: junctions, maxM: maxM, maxN: 1);
    return l.isEmpty ? null : l.first;
  }

  /// 2026-12-24：往前依序找最多 [maxN] 個號誌 / 路口（[ahead] = 第一個）。走法和 [ahead] 完全相同，碰到一個之後繼續往前。
  /// 用來預先知道「下一個」號誌：過了目前的號誌，不必等下一筆定位重新比對就能接上（osm_exp_service.dart _next）。
  /// [nextMaxM]：預設的找下一個距離（前方第一個之後再找到 [maxAheadM] 以外）
  static const nextMaxM = 600.0;
  List<RoadAhead> aheadList(RoadMatch m, {bool junctions = false, double maxM = maxAheadM, int maxN = 3}) {
    final out = <RoadAhead>[];
    if (maxN <= 0) return out;
    var wi = m.way, dr = m.dir;
    var first = wayFirst(wi), last = first + wayN(wi) - 1;
    final s = m.seg;
    var dist = dr > 0 ? (1 - m.t) * segLen(s) : m.t * segLen(s);
    var i = dr > 0 ? s + 1 : s;
    var prevH = dr > 0 ? segHeading(s) : (segHeading(s) + 180) % 360;
    var hops = 0;
    final visited = <int>{wi};
    while (dist <= maxM) {
      final k = _kindAt(i, dr, junctions);
      if (k != 0) {
        out.add(RoadAhead(dist, _centerD(i, dist, prevH), k, wayName(wi), i));
        if (out.length >= maxN) return out;
      }
      final nxt = i + dr;
      if (nxt >= first && nxt <= last) {
        dist += segLen(math.min(i, nxt));
        prevH = dr > 0 ? segHeading(i) : (segHeading(nxt) + 180) % 360;
        i = nxt;
        continue;
      }
      if (++hops > 4) return out;
      final nb = _nextWay(wi, i, prevH, visited);
      if (nb == null) return out;
      wi = nb.$1;
      visited.add(wi);
      first = wayFirst(wi);
      last = first + wayN(wi) - 1;
      dr = nb.$2;
      i = nb.$3; // 接點本身已經檢查過（2026-12-17：接點可能在那條路的中間）
      final n2 = i + dr;
      dist += segLen(math.min(i, n2));
      prevH = dr > 0 ? segHeading(i) : (segHeading(n2) + 180) % 360;
      i = n2;
    }
    return out;
  }

  // ------------------------------------------------------------------ 隧道推算（2026-12-14，v2.1.2）
  /// OSM tunnel=*（建檔時 way flags bit3）
  bool isTunnel(int w) => wayFlags(w) & _wTunnel != 0;

  /// 2026-12-16：OSM bridge=* 或 tunnel=*（地面高程偏差只在平面路段累積，osm_ground.dart）
  bool isBridgeOrTunnel(int w) => wayFlags(w) & (_wBridge | _wTunnel) != 0;

  /// 從 [m] 沿道路往前逐段走（接路規則和 [ahead] 相同：同名道路優先、轉角小的優先）。每一段呼叫
  /// [visit](道路, 線段, 方向, 段起點離 [m] 的距離, 段長)；visit 回傳 true 就停。
  /// 超過 [maxM]、接不上、接超過 [maxHops] 條路就停。第一段的起點距離是負的（[m] 在段中間）
  void _walk(RoadMatch m, double maxM, int maxHops, bool Function(int w, int seg, int dr, double d0, double len) visit) {
    var wi = m.way, dr = m.dir;
    var first = wayFirst(wi), last = first + wayN(wi) - 1;
    final s = m.seg;
    final len0 = segLen(s);
    final d00 = -(dr > 0 ? m.t : 1 - m.t) * len0;
    if (visit(wi, s, dr, d00, len0)) return;
    var dist = d00 + len0;
    var i = dr > 0 ? s + 1 : s;
    var prevH = dr > 0 ? segHeading(s) : (segHeading(s) + 180) % 360;
    var hops = 0;
    final visited = <int>{wi};
    while (dist <= maxM) {
      final nxt = i + dr;
      if (nxt >= first && nxt <= last) {
        final sg = math.min(i, nxt);
        final l = segLen(sg);
        if (visit(wi, sg, dr, dist, l)) return;
        dist += l;
        prevH = dr > 0 ? segHeading(i) : (segHeading(nxt) + 180) % 360;
        i = nxt;
        continue;
      }
      if (++hops > maxHops) return;
      final nb = _nextWay(wi, i, prevH, visited);
      if (nb == null) return;
      wi = nb.$1;
      visited.add(wi);
      first = wayFirst(wi);
      last = first + wayN(wi) - 1;
      dr = nb.$2;
      i = nb.$3;
    }
  }

  /// 2026-12-16：[_walk] 的公開版（測速照相沿路找，osm_cameras.dart）。visit(道路, 線段, 方向, 段起點距離, 段長) 回傳 true 就停
  void walkAhead(RoadMatch m, double maxM, int maxHops,
          bool Function(int w, int seg, int dr, double d0, double len) visit) =>
      _walk(m, maxM, maxHops, visit);

  /// 沿道路往前 [meters] 公尺的位置（隧道內沒有 GPS 時照車速推算）；走到盡頭 / 接不上 → null
  RoadMatch? advance(RoadMatch m, double meters, {int maxHops = 60}) {
    if (!(meters >= 0)) meters = 0;
    RoadMatch? out;
    _walk(m, meters, maxHops, (w, seg, dr, d0, len) {
      if (d0 + len < meters) return false;
      final off = meters - d0;
      final f = len > 0 ? (off / len).clamp(0.0, 1.0).toDouble() : 0.0;
      out = RoadMatch(w, seg, dr > 0 ? f : 1 - f, dr, 0, 0, null, 1);
      return true;
    });
    return out;
  }

  /// 從 [m] 沿道路往前，第一條隧道（[isTunnel]）的距離（m；已經在隧道裡 = 0）；[maxM] 內沒有 → null
  double? tunnelAhead(RoadMatch m, double maxM, {int maxHops = 10}) {
    double? out;
    _walk(m, maxM, maxHops, (w, seg, dr, d0, len) {
      if (d0 > maxM) return true;
      if (isTunnel(w)) {
        out = math.max(0.0, d0);
        return true;
      }
      return false;
    });
    return out;
  }

  /// 從 [m] 沿道路往前 [maxM] 內，最後一段隧道的結束距離（m，超過 [maxM] 的算到 [maxM]）；沒有隧道 → null。
  /// 一次推算跨過整條隧道（計時器漏掉幾次）時也知道剛剛在隧道裡
  double? lastTunnelWithin(RoadMatch m, double maxM, {int maxHops = 20}) {
    double? out;
    _walk(m, maxM, maxHops, (w, seg, dr, d0, len) {
      if (d0 > maxM) return true;
      if (isTunnel(w)) out = math.max(0.0, math.min(d0 + len, maxM));
      return false;
    });
    return out;
  }

  /// [m] 的位置與行進方位（度）
  (double, double, double) positionOf(RoadMatch m) {
    final s = m.seg;
    final la = ptLat(s) + (ptLat(s + 1) - ptLat(s)) * m.t;
    final lo = ptLon(s) + (ptLon(s + 1) - ptLon(s)) * m.t;
    final h = m.dir > 0 ? segHeading(s) : (segHeading(s) + 180) % 360;
    return (la, lo, h);
  }

  int _kindAt(int i, int dr, bool junctions) {
    final f = ptFlag(i);
    final k = f & 3;
    // 號誌（方向符合）> 平交道 > 沒標號誌的路口
    if ((k == roadKindSignal || k == roadKindCrossing) && !((f & 4 != 0 && dr < 0) || (f & 8 != 0 && dr > 0))) return k;
    if (f & _fRail != 0) return roadKindRail;
    if (k == roadKindJunction && junctions) return k;
    return 0;
  }

  /// 點 [i] 的路口中心；沒有 = null
  int? centerOf(int i) {
    var lo = 0, hi = nLinks;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_bd.getUint32(_oLink + mid * _linkSize, Endian.little) < i) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo < nLinks && _bd.getUint32(_oLink + lo * _linkSize, Endian.little) == i) {
      return _bd.getUint32(_oLink + lo * _linkSize + 4, Endian.little);
    }
    return null;
  }

  double? _centerD(int i, double dist, double h) {
    final c = centerOf(i);
    if (c == null || c >= nCenters) return null;
    final o = _oCtr + c * _centerSize;
    final kx = _kx(ptLat(i));
    final (x, y) = _xy(i, kx);
    final cx = (_bd.getInt32(o + 4, Endian.little) / 1e7 - _lon0) * kx, cy = (_bd.getInt32(o, Endian.little) / 1e7 - _lat0) * _ky;
    final hr = h * math.pi / 180;
    return dist + (cx - x) * math.sin(hr) + (cy - y) * math.cos(hr);
  }

  /// 道路端點 [i] 接下一條路 → (道路, 方向 1 / −1, 接點)
  /// 2026-12-17（移植 osm_mapd upcoming.go findNextConnectedWay）：接點可以是那條路的起點、終點或中間點
  /// （T 字路口、匝道接到高架中間）；中間點兩個方向都試，照單行道限制。接路規則（同名 < 60° 優先、其他 < 45°）照舊
  (int, int, int)? _nextWay(int wi, int i, double prevH, Set<int> visited) {
    final me = _ident(wi);
    (int, double)? bestKey;
    (int, int, int)? best;
    final seen = <int>{};
    for (final s in segsNear(ptLat(i), ptLon(i))) {
      final wj = wayOf(s);
      if (visited.contains(wj)) continue;
      final f0 = wayFirst(wj), f1 = f0 + wayN(wj) - 1;
      for (final j in [s, s + 1]) {
        if (j < f0 || j > f1 || !_samePt(j, i) || !seen.add(j)) continue;
        final fl = wayFlags(wj);
        final same = _ident(wj) == me && !me.startsWith('_');
        for (final dr in const [1, -1]) {
          if (dr > 0 && (j >= f1 || fl & _wOnewayRev != 0)) continue;
          if (dr < 0 && (j <= f0 || fl & _wOneway != 0)) continue;
          final h = dr > 0 ? segHeading(j) : (segHeading(j - 1) + 180) % 360;
          final turn = _angDiff(h, prevH);
          final (int, double) key;
          if (same && turn < 60) {
            key = (0, turn);
          } else if (turn < 45) {
            key = (1, turn);
          } else {
            continue;
          }
          if (bestKey == null || key.$1 < bestKey.$1 || (key.$1 == bestKey.$1 && key.$2 < bestKey.$2)) {
            bestKey = key;
            best = (wj, dr, j);
          }
        }
      }
    }
    return best;
  }
}

/// 動態 E2E 模式判斷（2026-12-08 第三版，2026-12-09 更新，依使用者「動態E2E模式-OSM判定」）
///   目標：有號誌的路口 / 號誌（路口號誌、行人穿越號誌、平交道）；沒標號誌的路口要相機確認看到號誌才算（osm_exp_service.dart）
///   進入：距離 <= 進入距離，依車速直線插值 40 km/h ～ 90 km/h（設定三段：短 30～150 m、中 40～160 m（預設）、長 50～170 m）
///   （2026-12-21 起：短 40～160 m、中 50～170 m（預設）各再加延遲距離、長依車速計算，見 [ExpDecider.longM]）
///   維持：進入後一直維持到通過 [passM]（10 m；中途不因車速變慢、進入距離變短而解除）
///     2026-12-16 修正：「已進入就維持」只對進入時的同一個目標有效。原本通過號誌 12 m 後目標換成下一個號誌，
///     active 仍為 true，E2E 會一路維持到下一個號誌（不管多遠，車速 > 約 14.4 km/h 時防彈跳救不回來）。
///     現在目標換了要重新符合「距離 <= 進入距離」：下一個號誌很近 → 無縫接續；很遠 → 0.5 s 後交回 comma
///   解除：通過 [passM]、或前方目標消失（比對不到道路等）→ 交回 comma 自己的判斷（sunnypilot long_blend.py / AEM）
///   車速上限 [limitKph]（一般 80；省道上的號誌 / 平交道 90）以上不進入、已進入則解除
///   防彈跳：進入 / 解除都要連續 0.5 s
///   上下重疊分不出哪一層、或有相鄰平行道路（[stacked]）：照 OSM 距離；車速 >= [stackedOsmKph]（70）時要 [camera]
///     （相機確認過前方路口）才切；相機不單獨決定
///   刻意分歧：第一、二版的「方向盤 > 20° 取消」拿掉——使用者要求維持到通過路口（路口轉彎時正需要 E2E）
class ExpDecider {
  // 2026-12-09：進入距離三段（設定「路口號誌 E2E 切換距離」，預設中）：40 km/h → 90 km/h 直線插值，兩端夾住
  //   短 30 → 150 m、中 40 → 160 m、長 50 → 170 m
  // 2026-12-21（依使用者「號誌距離 本來的長距離改成中距離 中距離改成短距離 長距離請用計算的」）：
  //   短 = 舊的中 40 → 160 m、中 = 舊的長 50 → 170 m（插值照舊）；舊的短 30 → 150 m 不再使用。
  //   長 = 依車速計算 [longM]：延遲距離（和彎道同一套 [CurveDecider.delayS]，約 1.35 s）＋ 車速 × [longReactS] 1 s
  //     ＋ 停下來的距離 v² / (2 × [longDecelMps2] 1.0 m/s²)；至少等於中（第二版起中含延遲距離）、最多 [OsmRoads.maxAheadM] 300 m（前方只找 300 m 內的號誌）
  //   減速度用 1.0（彎道用 0.8）：號誌是要停到 0，0.8 時約 75 km/h 就碰到 300 m 上限，1.0 到約 80 km/h 都還分得出來
  // 2026-12-21 第二版（依使用者「因為我感覺實驗模式切換時機點都有點晚」「照這樣改」）：
  //   短、中也加上延遲距離（車速 × [CurveDecider.delayS] 約 1.35 s，和彎道、長同一套），長本來就有、不重複加。
  //   實車記錄 12/21 21:06–21:31：號誌送出時離號誌都比設定的距離少約車速 × 0.5 s（40 m 設定在 34～35 m 才送），
  //   原因是進入要連續符合 [confirmS] 0.5 s（防彈跳），短、中的表沒有把這 0.5 s 和之後送指令、comma 反應算進去。
  //   延遲距離裡已含這 0.5 s，所以防彈跳照留、送出時剛好在表上的距離。
  //   另外：新的目標要「還沒過」（d > 0）才開始算進入；已經過了的號誌只用來維持（照舊到過 [passM] 10 m）。
  //   原本 d >= −10 m 就能進入，相機在路口中央或剛過才確認的路口（12/21 21:23:54 −7.7 m、21:27:05 −5.0 m）也會切 E2E。
  static const enterKph = [40.0, 90.0];
  static const enterProfiles = <String, List<double>>{
    'short': [40.0, 160.0],
    'mid': [50.0, 170.0],
  };
  static const longReactS = 1.0;
  static const longDecelMps2 = 1.0;
  // 2026-12-24（依使用者「號誌E2E距離太短了 車速40～50 距離剩50米加上延遲整個幾乎是快到路口了」）：
  //   短、中加「最小距離」，只拉長中低速：車速 × [minReactS] 1 s ＋ 停下來的距離 v² / (2 × [minDecelMps2]) ＋ 停止線 [stopLineM]，
  //   最多 [minCapM]（短 100 m、中 110 m，不含延遲距離；等於表在 65 km/h 的距離，所以 65 km/h 以上照舊）。和表取大的，再加延遲距離。
  //   原本表在 40 km/h 只有 40 / 50 m，送出時（扣掉防彈跳 0.5 s）只剩約 49 / 59 m。
  //   停止線：手機的距離是到 OSM 號誌點，實車記錄（12/24 23:27～23:51）26 次送出裡 22 次量的是到路口中心，
  //   停止線大約還在前面 10 m，所以 40 km/h 中 comma 開始減速時離停止線只剩約 43 m，要 1.4 m/s²。
  //   號誌點明顯在路口中心前面（[stopLineNearM] 5 m 以上，多半就畫在停止線）時，呼叫端傳 stopM = 0。
  //   加了之後 35～60 km/h comma 開始減速時，到停止線約需 1.0～1.2（短）/ 0.9～1.1（中）m/s²；
  //   65 km/h 以上、30 km/h 以下照舊（短 30 km/h 多 1.5 m）。長本來就是依車速計算，只有「至少等於中」跟著變。
  static const minReactS = 1.0;
  static const minDecelMps2 = <String, double>{'short': 1.5, 'mid': 1.2};
  static const minCapM = <String, double>{'short': 100.0, 'mid': 110.0};
  /// 號誌點到停止線的預估距離（m）：OSM 號誌點畫在路口中心時，停止線大約在前面這麼遠
  static const stopLineM = 10.0;
  /// 號誌點離路口中心超過這個（m）→ 當成號誌點就畫在停止線附近，不另外加 [stopLineM]
  static const stopLineNearM = 5.0;

  /// 依目標決定要不要加停止線：[d] 到號誌點、[centerD] 到路口中心（同一個時間點；沒有中心 = null → 加）
  static double stopMFor(double? d, double? centerD) =>
      d == null || centerD == null || centerD - d < stopLineNearM ? stopLineM : 0.0;

  /// 短、中的最小距離（m，不含延遲距離）：車速 × [minReactS] ＋ v² / (2 × 減速度) ＋ [stopM]，最多 [minCapM]
  static double minM(double v, String profile, {double stopM = stopLineM}) {
    final a = minDecelMps2[profile] ?? minDecelMps2[defaultProfile]!;
    final cap = minCapM[profile] ?? minCapM[defaultProfile]!;
    final vv = math.max(v, 0.0);
    return math.min(vv * minReactS + vv * vv / (2 * a) + stopM, cap);
  }

  /// 「長」的進入距離（m）：[v] 車速（m/s），[rttS] 送指令到 comma 的來回時間（秒，null = 預設）
  static double longM(double v, {double? rttS}) {
    final vv = math.max(v, 0.0);
    final d = CurveDecider.delayM(vv, rttS: rttS) + vv * longReactS + vv * vv / (2 * longDecelMps2);
    return d.clamp(enterM(vv, profile: 'mid', rttS: rttS), OsmRoads.maxAheadM).toDouble();
  }
  static const defaultProfile = 'mid';
  /// 插值表（長沒有表，回傳中的表）
  static List<double> enterDistOf(String profile) => enterProfiles[profile] ?? enterProfiles[defaultProfile]!;
  /// 目前用的進入距離（OsmExpService 依設定改）
  String profile = defaultProfile;
  /// 2026-12-09：通過路口 / 號誌 10 m 就交回 comma（原本 50 m）
  static const passM = 10.0;
  /// 一般上限：車速 >= 這個不介入
  static const maxKph = 80.0;
  /// 2026-12-09：號誌 / 行人穿越號誌 / 平交道，在省道（TDX Highway；TDX 沒在跑時用 OSM trunk / primary）上限放寬到這個；
  /// 進入距離 150 m
  static const maxKphHigh = 90.0;
  /// 2026-12-09：上下重疊 / 相鄰道路一律照 OSM 距離切換，但車速 >= 這個時要相機確認過前方路口（兩次看到號誌）；
  /// 相機沒看到、車速低於這個 → 一樣視為前方有路口。相機不再單獨決定切換（OSM 沒有路口就不切）
  static const stackedOsmKph = 70.0;
  static const confirmS = 0.5;
  /// 2026-12-25（依使用者「連續 0.5 改 0.25」）：進入（切到 E2E）只要連續 0.25 s；解除和車速上限仍用 [confirmS] 0.5 s。
  /// 延遲距離（CurveDecider.delayS）仍以 0.5 s 估算，所以實際送出比進入距離少「車速 × 0.25 s」，比原本早 0.25 s
  static const enterConfirmS = 0.25;

  bool active = false;
  bool _pending = false;
  double _pendingT = 0;
  bool speedOk = true;
  bool _spPending = true;
  double _spT = 0;
  /// 這一次是相機看到號誌（log）
  bool lastCamera = false;
  /// 2026-12-16：目前「維持中」的目標 id（只有這個目標能用 active 維持；換目標要重新符合進入距離）
  String? activeId;

  /// 進入距離（m）：短 / 中 = 延遲距離 ＋ max(車速（m/s）線性插值 [enterKph] → [enterProfiles]（兩端夾住），最小距離 [minM])；
  /// 長 = [longM]
  static double enterM(double v, {String profile = defaultProfile, double? rttS, double stopM = stopLineM}) {
    if (profile == 'long') return longM(v, rttS: rttS);
    final p = enterProfiles.containsKey(profile) ? profile : defaultProfile;
    return CurveDecider.delayM(v, rttS: rttS) + math.max(_interp(v, enterDistOf(p)), minM(v, p, stopM: stopM));
  }

  static double _interp(double v, List<double> enterDist) {
    final kph = math.max(v, 0) * 3.6;
    if (kph <= enterKph.first) return enterDist.first;
    if (kph >= enterKph.last) return enterDist.last;
    for (var i = 1; i < enterKph.length; i++) {
      if (kph <= enterKph[i]) {
        final t = (kph - enterKph[i - 1]) / (enterKph[i] - enterKph[i - 1]);
        return enterDist[i - 1] + (enterDist[i] - enterDist[i - 1]) * t;
      }
    }
    return enterDist.last;
  }

  void reset() {
    active = _pending = false;
    activeId = null;
    _pendingT = _spT = 0;
    speedOk = _spPending = true;
  }

  /// [d]：到路口 / 號誌的距離（推算到現在；通過後為負；沒有 = null）；[v]：m/s；[targetId]：目前目標的 id
  void update(double dt, double? d, double v,
      {String? targetId, bool stacked = false, bool camera = false, double limitKph = maxKph, double? rttS,
      double stopM = stopLineM}) {
    final enter = enterM(v, profile: profile, rttS: rttS, stopM: stopM);
    // 已進入：維持到通過 passM（只限同一個目標）；未進入或換了目標：距離 <= 進入距離
    //   沒給 targetId（null == null）維持原本行為；服務端只有在 d 也是 null 時才會傳 null
    final same = active && targetId == activeId;
    // 2026-12-21：新的目標要還沒過（d > 0）才進入；維持中的同一個目標到過 passM 才放
    final osm = d != null && (same ? d >= -passM : d > 0 && d <= enter);
    final cand = stacked ? osm && (camera || v * 3.6 < stackedOsmKph) : osm;
    lastCamera = stacked && camera;
    if (cand == _pending) {
      _pendingT += dt;
    } else {
      _pending = cand;
      _pendingT = 0;
    }
    if (_pending != active && _pendingT >= (_pending ? enterConfirmS : confirmS) - 1e-6) active = _pending;
    // 維持中的目標：進入時記下；維持中換了目標而且新目標已在進入距離內（cand 成立）→ 改記新目標；解除時清掉
    if (!active) {
      activeId = null;
    } else if (activeId == null || (cand && targetId != activeId)) {
      activeId = targetId;
    }
    final c = v * 3.6 < limitKph;
    if (c == _spPending) {
      _spT += dt;
    } else {
      _spPending = c;
      _spT = 0;
    }
    if (_spPending != speedOk && _spT >= confirmS - 1e-6) speedOk = _spPending;
  }

  /// 'blended' = 要求 E2E；null = 不介入（comma 照 long_blend.py / AEM / 實驗模式開關）
  String? get command => active && speedOk ? 'blended' : null;

  /// 給 log / 狀態
  String get why => !active ? 'far' : !speedOk ? 'speed' : 'on';
}
