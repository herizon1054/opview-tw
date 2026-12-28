// 地圖上的車子貼著道路走（2026-12-28）：讀離線地圖檔（PMTiles）裡的道路，把車輛位置（EKF 或手機 GPS）對到路上。
//
//   MapRoadTiles：讀手機裡同一個地圖檔的第 14 級圖磚，只取道路；和畫面上的道路是同一份資料，車子會剛好在路上。
//     不看目前的縮放。解碼在背景 isolate，不卡畫面。不需要另外下載路口資料（.opj）
//   RoadSnap：選路。沒把握就不貼（回傳 null），由 MapPosition（map_position.dart）平順地換回原本的位置
//
// 和 opview-tw newmain 的 map_roads.dart：讀圖磚與路網（_Graph）相同；選路重寫——newmain 只用來畫軌跡、用原始 GPS、
//   每秒一次，離路 25 公尺內就貼；這裡車子圖示也要貼，所以加上「旁邊有平行道路分不出來就不貼」「開一段才貼上」
//   「接不到目前這條路的先不換」，軌跡就是車子圖示走過的地方
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

const _z = 14, _extent = 4096;
const _world = (1 << _z) * _extent; // 整個世界的寬（單位 = 圖磚內的格，台灣約 0.55 公尺）

double _ux(double lon) => (lon + 180) / 360 * _world;
double _uy(double lat) {
  final s = math.sin(lat * math.pi / 180);
  return (.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)) * _world;
}
double _toLon(double x) => x / _world * 360 - 180;
double _toLat(double y) => math.atan(_sinh(math.pi * (1 - 2 * y / _world))) * 180 / math.pi;
double _sinh(double v) => (math.exp(v) - math.exp(-v)) / 2;

/// 一條道路：全世界座標（單位見 [_world]），x, y, x, y…
class RoadLine {
  final String kind;
  /// 1 = 沿著點的順序單行、-1 = 反向、0 = 雙向
  final int oneway;
  /// 1 = 橋 / 高架、-1 = 隧道、0 = 平面：上下交叉的路不相連
  final int level;
  final Int32List pts;
  late final int minX, minY, maxX, maxY;
  RoadLine(this.kind, this.pts, {this.oneway = 0, this.level = 0}) {
    var a = pts[0], b = pts[1], c = a, d = b;
    for (var i = 2; i < pts.length; i += 2) {
      a = math.min(a, pts[i]); c = math.max(c, pts[i]);
      b = math.min(b, pts[i + 1]); d = math.max(d, pts[i + 1]);
    }
    minX = a; minY = b; maxX = c; maxY = d;
  }

  /// 測試用：由 [緯度, 經度] 建立
  factory RoadLine.of(List<(double, double)> p, {String kind = 'residential', int oneway = 0, int level = 0}) =>
      RoadLine(kind, Int32List.fromList([for (final (la, lo) in p) ...[_ux(lo).round(), _uy(la).round()]]),
          oneway: oneway, level: level);
}

// ───── 地圖檔 ─────

/// 地圖檔裡 (x, y) 這張圖磚的道路；沒有這張圖磚 = 空的。格式不對會丟例外
List<RoadLine> readRoadTile(String path, int x, int y) {
  final f = File(path).openSync();
  try {
    Uint8List read(int off, int len) {
      f.setPositionSync(off);
      final b = f.readSync(len);
      if (b.length != len) throw const FormatException('地圖檔不完整');
      return b;
    }
    final h = read(0, 127);
    final d = ByteData.sublistView(h);
    int u64(int at) => d.getUint64(at, Endian.little);
    if (String.fromCharCodes(h, 0, 7) != 'PMTiles' || h[7] != 3) throw const FormatException('不是 PMTiles v3');
    Uint8List unzip(Uint8List b, int how) => switch (how) {
      1 => b,
      2 => Uint8List.fromList(gzip.decode(b)),
      _ => throw FormatException('不支援的壓縮格式 $how'),
    };
    final id = _tileId(x, y);
    var off = u64(8), len = u64(16);
    for (var depth = 0; depth < 4; depth++) {
      final e = _find(unzip(read(off, len), h[97]), id);
      if (e == null) return const [];
      if (e.$1 > 0) return _roads(unzip(read(u64(56) + e.$2, e.$3), h[98]), x, y);
      off = u64(40) + e.$2; len = e.$3; // 下一層目錄
    }
    return const [];
  } finally {
    f.closeSync();
  }
}

/// PMTiles 的圖磚編號（Hilbert 曲線）
int _tileId(int x, int y) {
  var id = 0;
  for (var i = 0; i < _z; i++) { id += 1 << (2 * i); }
  for (var s = 1 << (_z - 1); s > 0; s >>= 1) {
    final rx = (x & s) > 0 ? 1 : 0, ry = (y & s) > 0 ? 1 : 0;
    id += s * s * ((3 * rx) ^ ry);
    if (ry == 0) {
      if (rx == 1) { x = s - 1 - (x & (s - 1)); y = s - 1 - (y & (s - 1)); }
      final t = x; x = y; y = t;
    }
  }
  return id;
}

/// 目錄裡找圖磚：(連續張數；0 = 下層目錄, 位移, 長度)
(int, int, int)? _find(Uint8List dir, int id) {
  final r = _Pb(dir);
  final n = r.varint();
  final ids = Int64List(n), run = Int64List(n), len = Int64List(n), off = Int64List(n);
  for (var i = 0, a = 0; i < n; i++) { ids[i] = a += r.varint(); }
  for (var i = 0; i < n; i++) { run[i] = r.varint(); }
  for (var i = 0; i < n; i++) { len[i] = r.varint(); }
  for (var i = 0; i < n; i++) {
    final v = r.varint();
    off[i] = v == 0 && i > 0 ? off[i - 1] + len[i - 1] : v - 1;
  }
  var lo = 0, hi = n - 1;
  while (lo <= hi) {
    final m = (lo + hi) >> 1;
    if (ids[m] <= id) { lo = m + 1; } else { hi = m - 1; }
  }
  if (hi < 0) return null;
  if (run[hi] > 0 && id - ids[hi] >= run[hi]) return null;
  return (run[hi], off[hi], len[hi]);
}

/// protobuf 讀取（只有向量圖磚用得到的部分）。下面 case 的數字 = 欄位編號 × 8 + 型別（0 整數、2 長度＋內容）
class _Pb {
  final Uint8List b;
  int p, end;
  _Pb(this.b, [this.p = 0, int? end]) : end = end ?? b.length;
  bool get more => p < end;
  int varint() {
    var v = 0, s = 0;
    while (true) {
      final c = b[p++];
      v |= (c & 127) << s;
      if (c < 128) return v;
      s += 7;
    }
  }
  _Pb sub() { final n = varint(); final r = _Pb(b, p, p + n); p += n; return r; }
  void skip(int wire) {
    switch (wire) {
      case 0: varint();
      case 1: p += 8;
      case 2: final n = varint(); p += n;
      case 5: p += 4;
      default: throw const FormatException('圖磚格式錯誤');
    }
  }
  String text() => String.fromCharCodes(b, p, end); // 只比對英文代碼
}

List<RoadLine> _roads(Uint8List tile, int tx, int ty) {
  final r = _Pb(tile);
  while (r.more) {
    final t = r.varint();
    if (t != (3 << 3 | 2)) { r.skip(t & 7); continue; }
    final layer = r.sub();
    var name = '', extent = _extent;
    final keys = <String>[], values = <Object?>[], features = <_Pb>[];
    while (layer.more) {
      final k = layer.varint();
      switch (k) {
        case 10: name = layer.sub().text();
        case 18: features.add(layer.sub());
        case 26: keys.add(layer.sub().text());
        case 34: values.add(_value(layer.sub()));
        case 40: extent = layer.varint();
        default: layer.skip(k & 7);
      }
    }
    if (name != 'road') continue;
    final out = <RoadLine>[];
    for (final f in features) { _feature(f, keys, values, extent, tx, ty, out); }
    return out;
  }
  return const [];
}

Object? _value(_Pb v) {
  Object? o;
  while (v.more) {
    final k = v.varint();
    switch (k) {
      case 10: o = v.sub().text();
      case 32 || 40: o = v.varint();
      case 48: final n = v.varint(); o = (n >>> 1) ^ -(n & 1);
      case 21: o = ByteData.sublistView(v.b, v.p, v.p + 4).getFloat32(0, Endian.little).round(); v.p += 4;
      case 25: o = ByteData.sublistView(v.b, v.p, v.p + 8).getFloat64(0, Endian.little).round(); v.p += 8;
      default: v.skip(k & 7);
    }
  }
  return o;
}

void _feature(_Pb f, List<String> keys, List<Object?> values, int extent, int tx, int ty, List<RoadLine> out) {
  var kind = '', oneway = 0, level = 0, type = 0;
  _Pb? geo;
  while (f.more) {
    final k = f.varint();
    switch (k) {
      case 18:
        final t = f.sub();
        while (t.more) {
          final key = keys[t.varint()], v = values[t.varint()];
          switch (key) {
            case 'kind': kind = '$v';
            case 'oneway': oneway = v is int ? v : 0;
            case 'bridge': level = 1;
            case 'tunnel': level = -1;
          }
        }
      case 24: type = f.varint();
      case 34: geo = f.sub();
      default: f.skip(k & 7);
    }
  }
  if (type != 2 || geo == null || kind == 'pedestrian') return; // 行人徒步區不是車道
  final g = geo;
  var x = 0, y = 0;
  var line = <int>[];
  void flush() {
    if (line.length >= 4) out.add(RoadLine(kind, Int32List.fromList(line), oneway: oneway, level: level));
    line = [];
  }
  int zig() { final n = g.varint(); return (n >>> 1) ^ -(n & 1); }
  while (g.more) {
    final c = g.varint(), op = c & 7;
    if (op == 7) continue;
    for (var i = c >> 3; i > 0; i--) {
      if (op == 1) flush();
      x += zig(); y += zig();
      line..add(tx * _extent + (x * _extent / extent).round())..add(ty * _extent + (y * _extent / extent).round());
    }
  }
  flush();
}

/// 車子附近的道路。圖磚一張約 2.2 公里見方；快到邊界時先讀下一張
class MapRoadTiles {
  static const _keep = 9;
  String? _path;
  final _tiles = <(int, int), List<RoadLine>>{};
  final _loading = <(int, int)>{};

  static Set<(int, int)> _cover(double lat, double lon, double meters) {
    final u = meters / _metersPerUnit(lat), x = _ux(lon), y = _uy(lat);
    return {for (final dx in [-u, u]) for (final dy in [-u, u])
      (((x + dx) / _extent).floor(), ((y + dy) / _extent).floor())};
  }

  /// 目前位置的道路；圖磚還在讀 = null（這一筆先不畫，讀好後會沿路補上）
  List<RoadLine>? near(String path, double lat, double lon) {
    if (path != _path) { _path = path; _tiles.clear(); _loading.clear(); }
    for (final t in _cover(lat, lon, 500)) { if (!_tiles.containsKey(t)) unawaited(_load(path, t)); }
    final need = _cover(lat, lon, 80);
    if (!need.every(_tiles.containsKey)) return null;
    for (final t in need) { _tiles[t] = _tiles.remove(t)!; } // 最近用過的放最後
    while (_tiles.length > _keep) { _tiles.remove(_tiles.keys.first); }
    return [for (final l in _tiles.values) ...l];
  }

  Future<void> _load(String path, (int, int) t) async {
    if (!_loading.add(t)) return;
    List<RoadLine> r;
    try {
      r = await Isolate.run(() => readRoadTile(path, t.$1, t.$2));
    } catch (_) {
      r = const []; // 讀不到就當成沒有路：不畫，不影響地圖
    }
    if (path != _path) return;
    _loading.remove(t);
    _tiles[t] = r;
  }
}

double _metersPerUnit(double lat) => 40075016.686 * math.cos(lat * math.pi / 180) / _world;

// ───── 對到路上 ─────

const _touch = 1.5; // 公尺：圖磚座標會取整，端點差一點也算相連
double _hyp(double x, double y) => math.sqrt(x * x + y * y);

class _Seg {
  final RoadLine line;
  final int i; // 起點在 line.pts 的第幾個點
  final double ax, ay, bx, by, len;
  _Seg(this.line, this.i, this.ax, this.ay, this.bx, this.by) : len = _hyp(bx - ax, by - ay);
  bool get first => i == 0;
  bool get last => i == line.pts.length ~/ 2 - 2;

  /// 最近點：(距離, 比例 0～1)
  (double, double) near(double x, double y) {
    final dx = bx - ax, dy = by - ay;
    final t = len < 1e-6 ? 0.0 : (((x - ax) * dx + (y - ay) * dy) / (len * len)).clamp(0.0, 1.0).toDouble();
    return (_hyp(ax + dx * t - x, ay + dy * t - y), t);
  }

  /// 方向（度，正北 = 0；y 向南）
  double get dir => math.atan2(bx - ax, ay - by) * 180 / math.pi;
}

class _Cand {
  final _Seg s;
  final int k;
  final double t, d, score, x, y;
  double cost = 0;
  _Cand(this.s, this.k, this.t, this.d, this.score)
      : x = s.ax + (s.bx - s.ax) * t, y = s.ay + (s.by - s.ay) * t;
}

/// 路上的一點：可以沿著道路往前走
class RoadPoint {
  final double lat, lon;
  final RoadLine line;
  final int seg, dir; // dir：1 = 照點的順序開、-1 = 反向
  const RoadPoint(this.lat, this.lon, this.line, this.seg, this.dir);

  /// 行進方向（度）
  double get heading {
    final p = line.pts, i = seg * 2;
    return (math.atan2((p[i + 2] - p[i]) * dir, (p[i + 1] - p[i + 3]) * dir) * 180 / math.pi) % 360; // y 向南
  }

  /// 沿道路往前 [m] 公尺（負 = 倒車）；線段到盡頭就照最後的方向直走
  (double, double) ahead(double m) {
    if (m == 0) return (lat, lon);
    final u = _metersPerUnit(lat), p = line.pts;
    var x = _ux(lon), y = _uy(lat), left = m.abs() / u;
    final step = m > 0 ? dir : -dir;
    var next = step > 0 ? seg + 1 : seg; // 下一個點
    while (true) {
      final nx = p[next * 2].toDouble(), ny = p[next * 2 + 1].toDouble();
      final d = _hyp(nx - x, ny - y);
      final end = next + step < 0 || next + step >= p.length ~/ 2;
      if (left <= d && d > 0) { x += (nx - x) * left / d; y += (ny - y) * left / d; break; }
      if (end) {
        final from = next - step;
        final ex = nx - p[from * 2], ey = ny - p[from * 2 + 1], e = _hyp(ex, ey);
        final over = left - d;
        x = nx; y = ny;
        if (e > 0) { x += ex * over / e; y += ey * over / e; }
        break;
      }
      left -= d; x = nx; y = ny; next += step;
    }
    return (_toLat(y), _toLon(x));
  }
}

/// 把車子對到路上。每次更新（約 0.5 秒）呼叫 [update]
///   ・還沒貼：車速 3 m/s 以上，最近的路夠近、方向吻合、比別條路明顯近，而且這樣開了 [acquireM] → 貼上
///   ・貼著：只走接得到的路（從上一點沿路過去的長度要和實際走的距離差不多），所以不會跳到隔壁的平行道路、匝道、
///     上下層，也不會在停車場裡跳到旁邊的巷子
///   ・旁邊有接不到的平行道路（主路和輔路）：看一段時間的平均（[_lead]）。兩條分不出來就先不貼、照原本的位置畫；
///     另一條一直比較近 → 換過去。差 [farM] 以上（走上匝道）[switchS] 秒就換
///   ・收得到 GPS 時不會在隧道裡（[sky]）：上面的平面道路優先；定位斷了、旁邊有同方向的隧道 → [enterTunnel]
///   ・附近沒有合適的路（停車場、空地）：先不貼，走了 [lostM] 還沒接回來就放掉，之後重新來
class RoadSnap {
  /// 離道路中心線多遠以內算在路上（公尺）：寬的路半邊約 12 公尺，加上定位誤差
  static const maxOff = 22.0, acquireOff = 15.0;
  /// 巷道、停車場通道：路窄，放近一點
  static const maxOffService = 10.0;
  /// 分數（約等於公尺）差多少才算「明顯比較近」
  static const clearM = 7.0;
  static const farM = 10.0, switchS = 2.5;
  static const skyM = 6.0, tunnelOff = 25.0;
  static const acquireM = 25.0, lostM = 30.0;
  /// 平均：時間常數（秒）；高於 [onM] 才貼、低於 [offM] 不貼、低於 [swapM] 換到旁邊那條
  static const leadS = 6.0, onM = 7.0, offM = 4.0, swapM = -5.0, leadMax = 12.0;

  RoadPoint? _at; // 上一個路上的點
  double _since = 0; // 從 [_at] 之後走了多遠
  double _wrong = 0; // 旁邊的路近很多，持續幾秒
  double _lead = 0; // 目前這條比旁邊接不到的路近多少（平均，公尺）
  bool _show = false;
  (double, double)? _try; // 準備貼上的路
  double _tryM = 0;

  /// 目前認定的路上位置；分不清楚、沒有貼上時也有（隧道推算用）
  RoadPoint? get at => _at;

  void reset() { _at = null; _since = _wrong = _tryM = _lead = 0; _try = null; _show = false; }

  /// [heading]：車頭方向，不可靠 = null；[speed]：公尺/秒（不分前進倒車）；[moved]：從上一次更新走了幾公尺；[dt]：秒；
  /// [sky]：剛收到 GPS
  RoadPoint? update(double lat, double lon, {required double? heading, required double speed, required double moved,
      required double dt, required List<RoadLine> roads, bool sky = false}) {
    final m = _metersPerUnit(lat), ox = _ux(lon), oy = _uy(lat);
    var at = _at;
    _since += moved;
    if (at != null && speed < .3 && _since < .5) return _show ? at : null; // 停著：不跟著飄
    var px = at == null ? 0.0 : (_ux(at.lon) - ox) * m, py = at == null ? 0.0 : (_uy(at.lat) - oy) * m;
    if (_hyp(px, py) > 150) { reset(); at = null; px = py = 0; }

    // 附近的路段（公尺，原點 = 車子，x 向東、y 向南）
    const pad = 60.0;
    final x0 = math.min(0.0, px) - pad, x1 = math.max(0.0, px) + pad, y0 = math.min(0.0, py) - pad, y1 = math.max(0.0, py) + pad;
    final segs = <_Seg>[];
    for (final l in roads) {
      if ((l.minX - ox) * m > x1 || (l.maxX - ox) * m < x0 || (l.minY - oy) * m > y1 || (l.maxY - oy) * m < y0) continue;
      final p = l.pts;
      for (var i = 0; i + 3 < p.length; i += 2) {
        final ax = (p[i] - ox) * m, ay = (p[i + 1] - oy) * m, bx = (p[i + 2] - ox) * m, by = (p[i + 3] - oy) * m;
        if (math.min(ax, bx) > x1 || math.max(ax, bx) < x0 || math.min(ay, by) > y1 || math.max(ay, by) < y0) continue;
        segs.add(_Seg(l, i ~/ 2, ax, ay, bx, by));
      }
    }

    // 候選：每條路取最好的一點；方向差太多的不要
    final best = <RoadLine, _Cand>{};
    for (var k = 0; k < segs.length; k++) {
      final s = segs[k];
      if (s.len < 1e-6) continue;
      final service = s.line.kind == 'service' || s.line.kind == 'track';
      final (d, t) = s.near(0, 0);
      if (d > (service ? maxOffService : maxOff)) continue;
      var score = d + (service ? 5 : 0) + (sky && s.line.level < 0 ? skyM : 0);
      if (heading != null) {
        final diff = ((heading - s.dir + 540) % 360 - 180).abs(); // 0～180
        final axis = math.min(diff, 180 - diff);
        if (axis > (at == null ? 35 : 60)) continue;
        score += axis / 6;
        if (s.line.oneway == 1 && diff > 120 || s.line.oneway == -1 && diff < 60) score += 20; // 對向車道
      }
      if (score < (best[s.line]?.score ?? double.infinity)) best[s.line] = _Cand(s, k, t, d, score);
    }
    final cand = best.values.toList()..sort((a, b) => a.score.compareTo(b.score));
    if (cand.length > 8) cand.length = 8;

    RoadPoint take(_Cand c) {
      final diff = heading == null ? null : ((heading - c.s.dir + 540) % 360 - 180).abs();
      final dir = diff != null ? (diff <= 90 ? 1 : -1) : identical(_at?.line, c.s.line) ? _at!.dir : 1;
      _since = _tryM = 0;
      _try = null;
      return _at = RoadPoint(_toLat(oy + c.y / m), _toLon(ox + c.x / m), c.s.line, c.s.i, dir);
    }
    /// 比 [a] 以外、位置不同的路都明顯近
    bool clear(_Cand a) => cand.every((c) => identical(c, a) || _hyp(c.x - a.x, c.y - a.y) < 4 || c.score >= a.score + clearM);

    if (at != null) {
      _Cand? on, off; // 接得到、接不到
      if (cand.isNotEmpty) {
        final g = _Graph(segs, px, py, at.line.level, [for (final c in cand) (c.k, c.t)]);
        for (var i = 0; i < cand.length; i++) {
          final c = cand[i], far = _hyp(c.x - px, c.y - py), len = g.lengthTo(i);
          final ok = len <= _since * 1.4 + 15 || far <= _since + 12 && _alongRoad(segs, px, py, c.x, c.y, far);
          if (ok) {
            c.cost = c.score + (len.isFinite ? math.max(0.0, len - far) / 4 : 4);
            if (on == null || c.cost < on.cost) on = c;
          } else if (off == null || c.score < off.score) {
            off = c;
          }
        }
      }
      if (on != null) {
        // 旁邊不在同一個位置的路：[other] 不管接不接得到（剛分岔也算分不清）；[off] 接不到
        _Cand? other;
        for (final c in cand) {
          if (_hyp(c.x - on.x, c.y - on.y) >= 4 && c.score < (other?.score ?? double.infinity)) other = c;
        }
        final lead = other == null ? leadMax : (other.score - on.score).clamp(-leadMax, leadMax).toDouble();
        _lead += (lead - _lead) * (1 - math.exp(-dt / (other == null ? leadS / 4 : leadS)));
        final o = off != null && _hyp(off.x - on.x, off.y - on.y) >= 4 ? off : null;
        _wrong = o != null && heading != null && speed >= 3 && o.score - on.score <= -farM ? _wrong + dt : 0;
        if (o != null && (_wrong >= switchS || _lead < swapM && o.score < on.score)) {
          _wrong = 0;
          _lead = -_lead;
          on = o;
        }
        _show = _lead >= (_show ? offM : onM);
        final r = take(on);
        return _show ? r : null;
      }
      if (_since < lostM) return null;
      reset();
    }

    // 還沒貼：明顯在一條路上，而且開了一段
    final b = cand.firstOrNull;
    if (b == null || heading == null || speed < 3 || !clear(b) || b.score > acquireOff + 5 ||
        b.d > (b.s.line.kind == 'service' ? maxOffService : acquireOff)) {
      _try = null;
      _tryM = 0;
      return null;
    }
    final la = _toLat(oy + b.y / m), lo = _toLon(ox + b.x / m), t = _try;
    final cont = t != null && _hyp((_ux(t.$2) - ox) * m - b.x, (_uy(t.$1) - oy) * m - b.y) <= moved + 6;
    _tryM = cont ? _tryM + moved : 0;
    _try = (la, lo);
    if (_tryM < acquireM) return null;
    _lead = onM;
    _show = true;
    return take(b);
  }

  /// 定位斷了：附近有同方向的隧道（城市地下道上面常有平面道路）→ 認定開進去了
  bool enterTunnel(double lat, double lon, {required double heading, required List<RoadLine> roads}) {
    final m = _metersPerUnit(lat), ox = _ux(lon), oy = _uy(lat);
    (double, RoadPoint)? best;
    for (final l in roads) {
      if (l.level >= 0) continue;
      final p = l.pts;
      for (var i = 0; i + 3 < p.length; i += 2) {
        final s = _Seg(l, i ~/ 2, (p[i] - ox) * m, (p[i + 1] - oy) * m, (p[i + 2] - ox) * m, (p[i + 3] - oy) * m);
        if (s.len < 1e-6) continue;
        final (d, t) = s.near(0, 0);
        if (d > tunnelOff || d >= (best?.$1 ?? double.infinity)) continue;
        final diff = ((heading - s.dir + 540) % 360 - 180).abs();
        if (math.min(diff, 180 - diff) > 30 || l.oneway == 1 && diff > 90 || l.oneway == -1 && diff < 90) continue;
        final x = s.ax + (s.bx - s.ax) * t, y = s.ay + (s.by - s.ay) * t;
        best = (d, RoadPoint(_toLat(oy + y / m), _toLon(ox + x / m), l, i ~/ 2, diff <= 90 ? 1 : -1));
      }
    }
    if (best == null) return false;
    reset();
    _at = best.$2;
    _lead = onM;
    _show = true;
    return true;
  }

  /// 隧道推算：從 [at] 沿道路往前 [dist] 公尺；一條線走完接方向最直的下一條，沒有可以接的就停在盡頭（回傳 null）
  RoadPoint? walk(double dist, List<RoadLine> roads) {
    var at = _at;
    if (at == null) return null;
    final u = _metersPerUnit(at.lat);
    var x = _ux(at.lon), y = _uy(at.lat), left = dist / u, line = at.line, seg = at.seg, dir = at.dir;
    for (var guard = 0; guard < 500; guard++) {
      final p = line.pts, next = dir > 0 ? seg + 1 : seg, from = dir > 0 ? seg : seg + 1;
      final nx = p[next * 2].toDouble(), ny = p[next * 2 + 1].toDouble(), d = _hyp(nx - x, ny - y);
      if (left < d) {
        x += (nx - x) * left / d;
        y += (ny - y) * left / d;
        _since = 0;
        return _at = RoadPoint(_toLat(y), _toLon(x), line, seg, dir);
      }
      left -= d;
      final hx = nx - p[from * 2], hy = ny - p[from * 2 + 1];
      x = nx; y = ny;
      if (next > 0 && next < p.length ~/ 2 - 1) { seg += dir; continue; }
      // 這條線走完：碰到這一點的其他道路裡，方向最接近的
      (double, RoadLine, int, int, double, double)? best;
      final e = _touch / u;
      for (final l in roads) {
        if (identical(l, line) || x < l.minX - e || x > l.maxX + e || y < l.minY - e || y > l.maxY + e) continue;
        final q = l.pts;
        for (var i = 0; i + 3 < q.length; i += 2) {
          final s = _Seg(l, i ~/ 2, q[i].toDouble(), q[i + 1].toDouble(), q[i + 2].toDouble(), q[i + 3].toDouble());
          if (s.len < 1e-6) continue;
          final (off, t) = s.near(x, y);
          if (off > e) continue;
          for (final dr in [if (l.oneway != -1) 1, if (l.oneway != 1) -1]) {
            if ((dr > 0 ? 1 - t : t) * s.len < 1 && (dr > 0 ? s.last : s.first)) continue; // 也在盡頭，前面沒路
            final cos = (hx * (s.bx - s.ax) + hy * (s.by - s.ay)) * dr / math.max(1e-9, _hyp(hx, hy) * s.len);
            if (cos > .5 && cos > (best?.$1 ?? -1) + 1e-6) best = (cos, l, i ~/ 2, dr, s.ax + (s.bx - s.ax) * t, s.ay + (s.by - s.ay) * t);
          }
        }
      }
      if (best == null) return null;
      (_, line, seg, dir, x, y) = best;
    }
    return null;
  }

  /// 兩點直接連起來，整段都貼著道路（圖磚邊界的接縫）
  static bool _alongRoad(List<_Seg> segs, double ax, double ay, double bx, double by, double far) {
    if (far > 60) return false;
    final n = math.max(1, (far / 5).ceil());
    for (var i = 0; i <= n; i++) {
      final x = ax + (bx - ax) * i / n, y = ay + (by - ay) * i / n;
      if (!segs.any((s) => s.near(x, y).$1 < 2)) return false;
    }
    return true;
  }
}

/// 附近道路的路網：從上一點沿著道路走到各候選點的最短路線
class _Graph {
  final _x = <double>[], _y = <double>[];
  final _edges = <List<(int, double)>>[];
  final _goal = <int>[];
  late final List<double> _dist;

  int _node(double x, double y) { _x.add(x); _y.add(y); _edges.add([]); return _x.length - 1; }
  void _link(int a, int b) {
    final d = _hyp(_x[a] - _x[b], _y[a] - _y[b]);
    _edges[a].add((b, d)); _edges[b].add((a, d));
  }

  _Graph(List<_Seg> segs, double px, double py, int level, List<(int, double)> goals) {
    final cuts = List.generate(segs.length, (_) => <(double, int)>[]); // 每個路段上的節點：(比例, 節點)
    int cut(int k, double t) {
      final s = segs[k];
      final n = _node(s.ax + (s.bx - s.ax) * t, s.ay + (s.by - s.ay) * t);
      cuts[k].add((t, n));
      return n;
    }
    final vertex = <(RoadLine, int), int>{};
    for (var k = 0; k < segs.length; k++) {
      final s = segs[k];
      cuts[k].add((0, vertex.putIfAbsent((s.line, s.i), () => _node(s.ax, s.ay))));
      cuts[k].add((1, vertex.putIfAbsent((s.line, s.i + 1), () => _node(s.bx, s.by))));
    }
    // 不同道路相接的地方：同一層的交叉口，或端點接端點（橋接平面道路）
    for (var i = 0; i < segs.length; i++) {
      final a = segs[i];
      for (var j = i + 1; j < segs.length; j++) {
        final b = segs[j];
        if (identical(a.line, b.line)) continue;
        const e = _touch;
        if (math.min(a.ax, a.bx) > math.max(b.ax, b.bx) + e || math.max(a.ax, a.bx) < math.min(b.ax, b.bx) - e ||
            math.min(a.ay, a.by) > math.max(b.ay, b.by) + e || math.max(a.ay, a.by) < math.min(b.ay, b.by) - e) { continue; }
        void end(int k, double t, _Seg s, int o) {
          final (d, u) = segs[o].near(s.ax + (s.bx - s.ax) * t, s.ay + (s.by - s.ay) * t);
          if (d > e) return;
          final w = segs[o];
          final atEnd = w.first && u * w.len < e || w.last && (1 - u) * w.len < e;
          if (atEnd || a.line.level == b.line.level) _link(cut(k, t), cut(o, u));
        }
        if (a.first) end(i, 0, a, j);
        if (a.last) end(i, 1, a, j);
        if (b.first) end(j, 0, b, i);
        if (b.last) end(j, 1, b, i);
        if (a.line.level != b.line.level) continue;
        final rx = a.bx - a.ax, ry = a.by - a.ay, sx = b.bx - b.ax, sy = b.by - b.ay;
        final c = rx * sy - ry * sx;
        if (c.abs() < 1e-6) continue;
        final t = ((b.ax - a.ax) * sy - (b.ay - a.ay) * sx) / c, u = ((b.ax - a.ax) * ry - (b.ay - a.ay) * rx) / c;
        if (t >= -.001 && t <= 1.001 && u >= -.001 && u <= 1.001) {
          _link(cut(i, t.clamp(0.0, 1.0).toDouble()), cut(j, u.clamp(0.0, 1.0).toDouble()));
        }
      }
    }
    final start = _node(px, py);
    for (var k = 0; k < segs.length; k++) {
      final (d, t) = segs[k].near(px, py);
      if (d > _touch) continue;
      final s = segs[k];
      final atEnd = s.first && t * s.len < _touch || s.last && (1 - t) * s.len < _touch;
      if (s.line.level == level || atEnd) _link(start, cut(k, t));
    }
    for (final (k, t) in goals) { _goal.add(cut(k, t)); }
    for (final c in cuts) {
      c.sort((a, b) => a.$1.compareTo(b.$1));
      for (var i = 1; i < c.length; i++) { _link(c[i - 1].$2, c[i].$2); }
    }
    // Dijkstra（節點只有幾百個，直接找最小值）
    final n = _x.length;
    _dist = List.filled(n, double.infinity);
    final done = List.filled(n, false);
    final open = <int>{start};
    _dist[start] = 0;
    while (open.isNotEmpty) {
      var a = open.first;
      for (final o in open) { if (_dist[o] < _dist[a]) a = o; }
      open.remove(a);
      done[a] = true;
      for (final (b, d) in _edges[a]) {
        if (done[b] || _dist[a] + d >= _dist[b]) continue;
        _dist[b] = _dist[a] + d;
        open.add(b);
      }
    }
  }

  double lengthTo(int goal) => _dist[_goal[goal]];
}
