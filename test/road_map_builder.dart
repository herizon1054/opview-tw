// 測試用：直接組 TWRD 第 2 版（一格道路資料）與 .opj 檔，格式見 tool/roads/build_roads.py
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const kyM = 110540.0;

/// 一條路：[pts] = (緯度, 經度, 點旗標)
class TestWay {
  const TestWay(this.name, this.pts, {this.flags = 0, this.cls = 4, this.maxspeed = 0});
  final String name;
  final int flags, cls, maxspeed;
  final List<(double, double, int)> pts;
}

/// 往北的直線：從 [lat0] 起每 [step] 公尺一點
List<(double, double, int)> northLine(double lat0, double lon, double len, {double step = 50, Map<int, int> flags = const {}}) =>
    [for (var k = 0; k <= (len / step).round(); k++) (lat0 + k * step / kyM, lon, flags[k] ?? 0)];

Uint8List buildTile(List<TestWay> ways, {required double lat0, required double lon0}) {
  final kx = 111320.0 * math.cos(lat0 * math.pi / 180);
  final strs = [for (final w in ways) utf8.encode(w.name)];
  final nsb = strs.fold<int>(0, (a, s) => a + s.length);
  final pts = <(int, int, int)>[];
  final first = <int>[];
  for (final w in ways) {
    first.add(pts.length);
    for (final (la, lo, f) in w.pts) {
      pts.add(((la * 1e7).round(), (lo * 1e7).round(), f));
    }
  }
  final grid = <(int, int)>{};
  for (var wi = 0; wi < ways.length; wi++) {
    for (var i = first[wi]; i < first[wi] + ways[wi].pts.length - 1; i++) {
      final a = pts[i], b = pts[i + 1];
      for (var k = 0; k <= 20; k++) {
        final la = (a.$1 + (b.$1 - a.$1) * k / 20) / 1e7, lo = (a.$2 + (b.$2 - a.$2) * k / 20) / 1e7;
        grid.add((((la - lat0) * kyM / 100).floor() * 8192 + ((lo - lon0) * kx / 100).floor(), i));
      }
    }
  }
  final g = grid.toList()..sort((x, y) => x.$1 != y.$1 ? x.$1.compareTo(y.$1) : x.$2.compareTo(y.$2));
  final size = 52 + ways.length * 20 + pts.length * 9 + (ways.length + 1) * 4 + nsb + g.length * 8;
  final bd = ByteData(size);
  final b = bd.buffer.asUint8List();
  b.setAll(0, 'TWRD'.codeUnits);
  bd.setUint16(4, 2, Endian.little);
  for (final (o, v) in [(8, ways.length), (12, pts.length), (16, ways.length), (20, nsb), (24, g.length), (28, 0), (32, 0),
      (36, 1798000000), (40, 1797000000)]) {
    bd.setUint32(o, v, Endian.little);
  }
  bd.setInt32(44, (lat0 * 1e7).round(), Endian.little);
  bd.setInt32(48, (lon0 * 1e7).round(), Endian.little);
  var o = 52;
  for (var wi = 0; wi < ways.length; wi++) {
    bd.setUint32(o, first[wi], Endian.little);
    bd.setUint16(o + 4, ways[wi].pts.length, Endian.little);
    b[o + 6] = ways[wi].cls;
    b[o + 7] = ways[wi].flags;
    b[o + 9] = ways[wi].maxspeed;
    bd.setUint32(o + 12, wi, Endian.little);
    bd.setUint32(o + 16, 0xFFFFFFFF, Endian.little);
    o += 20;
  }
  for (final (la, lo, f) in pts) {
    bd.setInt32(o, la, Endian.little);
    bd.setInt32(o + 4, lo, Endian.little);
    b[o + 8] = f;
    o += 9;
  }
  var so = 0;
  for (var i = 0; i <= ways.length; i++) {
    bd.setUint32(o, so, Endian.little);
    o += 4;
    if (i < ways.length) so += strs[i].length;
  }
  for (final s in strs) {
    b.setAll(o, s);
    o += s.length;
  }
  for (final (c, s) in g) {
    bd.setUint32(o, c, Endian.little);
    bd.setUint32(o + 4, s, Endian.little);
    o += 8;
  }
  if (o != size) throw StateError('size $o != $size');
  return b;
}

/// 寫一個 .opj；[tiles] 的 key = (iy, ix)（0.5° 一格）。[osm] = OSM 時間（秒）
String writePack(String path, Map<(int, int), Uint8List> tiles, {int osm = 1797000000}) {
  final gz = {for (final e in tiles.entries) e.key: Uint8List.fromList(gzip.encode(e.value))};
  final out = BytesBuilder();
  final h = ByteData(24);
  h.buffer.asUint8List().setAll(0, 'OPJR'.codeUnits);
  h.setUint16(4, 1, Endian.little);
  h.setUint16(6, 2, Endian.little);
  h.setUint32(8, tiles.length, Endian.little);
  h.setUint32(12, 1798000000, Endian.little);
  h.setUint32(16, osm, Endian.little);
  out.add(h.buffer.asUint8List());
  var at = 24 + 20 * tiles.length;
  for (final e in gz.entries) {
    final z = e.value;
    final d = ByteData(20)
      ..setInt16(0, e.key.$1, Endian.little)
      ..setInt16(2, e.key.$2, Endian.little)
      ..setUint32(4, at, Endian.little)
      ..setUint32(8, z.length, Endian.little)
      ..setUint32(12, tiles[e.key]!.length, Endian.little)
      ..setUint32(16, ByteData.sublistView(z).getUint32(z.length - 8, Endian.little), Endian.little);
    out.add(d.buffer.asUint8List());
    at += z.length;
  }
  gz.values.forEach(out.add);
  File(path).writeAsBytesSync(out.toBytes());
  return path;
}
