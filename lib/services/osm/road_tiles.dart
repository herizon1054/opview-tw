// 路口資料檔（.opj）：一個地區一個檔，裡面是 0.5° 一格的道路資料（格式見 tool/roads/build_roads.py）
//
//   一個省解壓後有幾百 MB，不能整個讀進記憶體 → 開始時只讀各檔的目錄，之後依車子位置讀一格（解壓後通常 1～25 MB）。
//   每格四周多 2 公里，所以車子走出格子時先繼續用原本那格，新的在背景讀好、解壓完再換（onChanged）；
//   離開原本那格超過 [keepOutsideM] 還沒讀好就不再用舊的（邊緣外的路口可能不完整）。
//
// 檔案來源：
//   1. App 內下載的地區（RoadRegions，offline_map.dart 同一套下載 / 續傳 / 核對 SHA256）
//   2. 手動放的檔案：手機 Android/data/org.dragonpilot.opview/files/roads/*.opj（用 USB 從電腦複製；不經 App 核對 SHA256，
//      但每格讀的時候都會核對 CRC32）
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'package:opview/services/offline_map.dart';
import 'package:opview/services/osm/osm_roads.dart';

/// 目前位置有沒有路口資料：還不知道 / 手機裡沒有任何資料 / 這裡沒有 / 讀取中 / 可用 / 讀取失敗
enum RoadTileStatus { idle, noData, outside, loading, ready, error }

typedef RoadTileEntry = ({int iy, int ix, int offset, int size, int raw, int crc});

/// 一個資料檔的目錄
class RoadPack {
  RoadPack._(this.path, this.perDeg, this.osmAt, this._tiles);
  final String path;
  final int perDeg;
  final DateTime osmAt;
  final Map<(int, int), RoadTileEntry> _tiles;

  static const headerSize = 24, entrySize = 20;
  /// 一格解壓後的上限；超過就當成壞檔（不讓壞掉的檔案吃光記憶體）
  static const maxRaw = 128 << 20;

  String get name => path.split(RegExp(r'[/\\]')).last;
  int get length => _tiles.length;
  Iterable<RoadTileEntry> get entries => _tiles.values;

  RoadTileEntry? at(double lat, double lon) => _tiles[((lat * perDeg).floor(), (lon * perDeg).floor())];

  /// 讀檔頭與目錄；不是這種檔、或檔案不完整 = null
  static RoadPack? open(String path) {
    RandomAccessFile? f;
    try {
      f = File(path).openSync();
      final len = f.lengthSync();
      final h = f.readSync(headerSize);
      if (h.length < headerSize || h[0] != 0x4F || h[1] != 0x50 || h[2] != 0x4A || h[3] != 0x52) return null; // 'OPJR'
      final hd = ByteData.sublistView(h);
      final per = hd.getUint16(6, Endian.little), n = hd.getUint32(8, Endian.little);
      if (hd.getUint16(4, Endian.little) != 1 || per < 1 || per > 100 || n == 0 || headerSize + n * entrySize > len) return null;
      final d = ByteData.sublistView(f.readSync(n * entrySize));
      final tiles = <(int, int), RoadTileEntry>{};
      for (var i = 0; i < n; i++) {
        final o = i * entrySize;
        final e = (iy: d.getInt16(o, Endian.little), ix: d.getInt16(o + 2, Endian.little), offset: d.getUint32(o + 4, Endian.little),
            size: d.getUint32(o + 8, Endian.little), raw: d.getUint32(o + 12, Endian.little), crc: d.getUint32(o + 16, Endian.little));
        if (e.offset + e.size > len || e.raw > maxRaw) return null;
        tiles[(e.iy, e.ix)] = e;
      }
      return RoadPack._(path, per, DateTime.fromMillisecondsSinceEpoch(hd.getUint32(16, Endian.little) * 1000), tiles);
    } on FileSystemException catch (e) {
      debugPrint('[opview] 路口資料檔讀取失敗：$path $e');
      return null;
    } finally {
      f?.closeSync();
    }
  }

  /// 讀一格並解壓；檢查碼不符或解壓失敗 = null
  static Uint8List? readRaw(String path, RoadTileEntry e) {
    try {
      final f = File(path).openSync();
      final Uint8List gz;
      try {
        f.setPositionSync(e.offset);
        gz = f.readSync(e.size);
      } finally {
        f.closeSync();
      }
      // 目錄裡的 CRC（解壓後內容）要和 gzip 結尾的一致；內容本身由 gzip.decode 核對
      if (gz.length != e.size || gz.length < 18 || ByteData.sublistView(gz).getUint32(gz.length - 8, Endian.little) != e.crc) return null;
      final out = gzip.decode(gz);
      if (out.length != e.raw) return null;
      return out is Uint8List ? out : Uint8List.fromList(out);
    } catch (_) {
      return null;
    }
  }
}

/// 依位置換格子
class RoadTiles {
  RoadTiles();
  static final instance = RoadTiles();

  /// 走出原本那格多遠以內還可以用它（格子四周多 2 公里，往前最多看 600 m）
  static const keepOutsideM = 1200.0;
  /// 走出原本那格超過這麼多才換到隔壁（沿著格線開時不會來回換）
  static const switchOutsideM = 60.0;

  List<RoadPack> packs = const [];
  OsmRoads? roads;
  RoadTileStatus status = RoadTileStatus.idle;
  /// 換了格子、或狀態改變
  void Function()? onChanged;

  RoadPack? _pack;
  RoadTileEntry? _tile;
  (String, int, int)? _loading, _bad;
  (double, double)? _at;
  int _gen = 0;

  int get tileCount => packs.fold(0, (n, p) => n + p.length);
  String? get tileLabel => _tile == null ? null : '${_pack!.name}:${_tile!.iy}_${_tile!.ix}';

  @visibleForTesting
  Future<List<String>> Function() filesFactory = _files;

  /// 手動放檔案的資料夾（沒有外部儲存 = null）
  static Future<Directory?> manualDir() async {
    try {
      final d = await getExternalStorageDirectory();
      return d == null ? null : Directory('${d.path}/roads');
    } catch (_) {
      return null;
    }
  }

  static Future<List<String>> _files() async {
    final out = <String>[];
    final m = OfflineMap.roads;
    await m.load();
    for (final r in m.state.value.installed) {
      out.add(m.pathOf(r));
    }
    return out..addAll(await scanManual());
  }

  /// 手動放的檔案（設定畫面顯示用）
  static final manual = ValueNotifier<List<String>>(const []);

  static Future<List<String>> scanManual() async {
    final d = await manualDir();
    if (d == null) return manual.value = const [];
    try {
      if (!d.existsSync()) d.createSync(recursive: true); // 先建好，從電腦上才找得到
      return manual.value = [for (final f in d.listSync().whereType<File>()) if (f.path.endsWith('.opj')) f.path];
    } on FileSystemException catch (e) {
      debugPrint('[opview] 路口資料夾讀取失敗：$e');
      return manual.value = const [];
    }
  }

  /// 讀各檔目錄；App 內下載 / 刪除地區後會自動重讀
  Future<void> start() async {
    OfflineMap.roads.state.removeListener(_onRegions);
    await rescan();
    OfflineMap.roads.state.addListener(_onRegions);
  }

  List<MapRegion>? _seen;
  void _onRegions() {
    final now = OfflineMap.roads.state.value.installed;
    if (identical(now, _seen)) return;
    unawaited(rescan());
  }

  Future<void> rescan() async {
    final gen = ++_gen;
    _seen = OfflineMap.roads.state.value.installed;
    final files = await filesFactory();
    if (gen != _gen) return;
    _seen = OfflineMap.roads.state.value.installed;
    // 同一格有好幾個檔（省界、手動放了舊檔）：用 OSM 日期新的
    packs = [for (final f in files) if (RoadPack.open(f) case final p?) p]..sort((a, b) => b.osmAt.compareTo(a.osmAt));
    debugPrint('[opview] 路口資料：${packs.length} 個檔、$tileCount 格（${files.length - packs.length} 個檔不能用）');
    _loading = _bad = null;
    final p = _pack;
    if (p != null && !packs.any((x) => x.path == p.path)) _drop(); // 正在用的檔被刪掉了
    final at = _at;
    if (packs.isEmpty) {
      _drop();
      _setStatus(RoadTileStatus.noData);
    } else if (at != null) {
      moveTo(at.$1, at.$2);
    } else {
      _setStatus(RoadTileStatus.loading); // 還沒有定位
    }
  }

  void stop() {
    _gen++;
    OfflineMap.roads.state.removeListener(_onRegions);
    onChanged = null;
    _drop();
    packs = const [];
    _loading = _bad = null;
    _at = null;
    status = RoadTileStatus.idle;
  }

  void _drop() {
    roads = null;
    _pack = null;
    _tile = null;
  }

  void _setStatus(RoadTileStatus s, {bool changed = false}) {
    if (s == status && !changed) return;
    status = s;
    onChanged?.call();
  }

  /// 離格子多遠（m；在裡面 = 0）
  static double outsideM(RoadPack p, RoadTileEntry e, double lat, double lon) {
    double over(double v, int i) => math.max(0.0, math.max(i / p.perDeg - v, v - (i + 1) / p.perDeg));
    final dy = over(lat, e.iy) * 110540.0, dx = over(lon, e.ix) * 111320.0 * math.cos(lat * math.pi / 180);
    return math.sqrt(dx * dx + dy * dy);
  }

  /// 每次定位呼叫：需要換格子就在背景讀，讀好後換掉 [roads] 並呼叫 [onChanged]
  void moveTo(double lat, double lon) {
    _at = (lat, lon);
    if (packs.isEmpty) return;
    final cur = _tile, cp = _pack;
    final out = cur == null || cp == null ? double.infinity : outsideM(cp, cur, lat, lon);
    if (out <= switchOutsideM && packs.contains(cp)) {
      _setStatus(RoadTileStatus.ready);
      return;
    }
    RoadPack? p;
    RoadTileEntry? e;
    for (final x in packs) {
      e = x.at(lat, lon);
      if (e != null) {
        p = x;
        break;
      }
    }
    final usable = roads != null && out <= keepOutsideM;
    if (p == null || e == null) {
      if (!usable) {
        final had = roads != null;
        _drop();
        _setStatus(RoadTileStatus.outside, changed: had);
      }
      return;
    }
    final key = (p.path, e.iy, e.ix);
    if (key == _bad) {
      if (!usable) {
        final had = roads != null;
        _drop();
        _setStatus(RoadTileStatus.error, changed: had);
      }
      return;
    }
    if (!usable) {
      final had = roads != null;
      _drop();
      _setStatus(RoadTileStatus.loading, changed: had);
    }
    if (key == _loading) return;
    _loading = key;
    unawaited(_load(_gen, p, e, key));
  }

  Future<void> _load(int gen, RoadPack p, RoadTileEntry e, (String, int, int) key) async {
    final path = p.path;
    final sw = Stopwatch()..start();
    Uint8List? raw;
    try {
      raw = await Isolate.run(() => RoadPack.readRaw(path, e));
    } catch (x) {
      debugPrint('[opview] 路口資料讀取失敗：$x');
    }
    if (gen != _gen || key != _loading) return; // 停止了、或已經改讀別格
    _loading = null;
    final r = raw == null ? null : OsmRoads.parseRaw(raw, source: p.name);
    if (r == null) {
      debugPrint('[opview] 路口資料壞掉：${p.name} ${e.iy}_${e.ix}');
      _bad = key;
      if (roads == null) _setStatus(RoadTileStatus.error);
      return;
    }
    roads = r;
    _pack = p;
    _tile = e;
    debugPrint('[opview] 路口資料換到 $tileLabel：${r.nWays} 條路、${(raw!.length / 1048576).toStringAsFixed(1)} MB、${sw.elapsedMilliseconds} ms');
    _setStatus(RoadTileStatus.ready, changed: true);
  }
}
