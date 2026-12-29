// 路口資料檔（.opj）：讀目錄、依位置換格子、換格子後找回同一條路與同一個路口、壞檔、沒有資料的地方
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/offline_map.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/osm/road_tiles.dart';
import 'road_map_builder.dart';

// 北京附近：格子 (79, 232) = 北緯 39.5～40.0、東經 116.0～116.5；北邊 (80, 232)
const _lon = 116.3, _edge = 40.0;
const _road = '中關村大街';

/// 往北跨過格線的一條路（格線南 1500 m → 北 1500 m），格線北 250 m 有號誌；南、北兩格都有（四周多 2 公里）。
/// 兩格的道路順序不同 → 編號不同
List<TestWay> _ways({required bool south}) {
  final main = TestWay(_road, northLine(_edge - 1500 / kyM, _lon, 3000, flags: {35: roadKindSignal}), cls: 3);
  final other = TestWay('別條路', northLine(_edge - 1500 / kyM, _lon + .01, 3000));
  return south ? [main, other] : [other, main];
}

Uint8List _south() => buildTile(_ways(south: true), lat0: 39.48, lon0: 115.97);
Uint8List _north() => buildTile(_ways(south: false), lat0: 39.98, lon0: 115.97);

Future<void> _until(bool Function() ok) async {
  for (var i = 0; i < 200 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ok(), isTrue);
}

void main() {
  late Directory dir;
  late RoadTiles t;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('opview_roads');
    OfflineMap.roads.debugReset(const MapState());
    t = RoadTiles();
  });
  tearDown(() {
    t.stop();
    dir.deleteSync(recursive: true);
  });
  double at(double northM) => _edge + northM / kyM;

  test('讀目錄；格式不對、被截斷的檔不採用', () {
    final p = writePack('${dir.path}/a.opj', {(79, 232): _south(), (80, 232): _north()});
    final pack = RoadPack.open(p)!;
    expect(pack.length, 2);
    expect(pack.at(39.9, 116.4), isNotNull);
    expect(pack.at(39.9, 116.6), isNull);
    expect(OsmRoads.parseRaw(RoadPack.readRaw(p, pack.at(39.9, 116.4)!)!)!.nWays, 2);
    final b = File(p).readAsBytesSync();
    File('${dir.path}/cut.opj').writeAsBytesSync(b.sublist(0, b.length - 50));
    expect(RoadPack.open('${dir.path}/cut.opj'), isNull);
    File('${dir.path}/x.opj').writeAsStringSync('not a pack, but long enough to have a header');
    expect(RoadPack.open('${dir.path}/x.opj'), isNull);
    expect(RoadPack.open('${dir.path}/none.opj'), isNull);
    // 內容被改過（傳輸壞掉）：那一格讀不出來
    b[b.length - 200] ^= 0xFF;
    File('${dir.path}/bad.opj').writeAsBytesSync(b);
    final bad = RoadPack.open('${dir.path}/bad.opj')!;
    expect(RoadPack.readRaw(bad.path, bad.at(40.1, 116.4)!), isNull);
    expect(RoadPack.readRaw(bad.path, bad.at(39.9, 116.4)!), isNotNull);
  });

  test('車子開過格線：先用原本那格，讀好才換；同一條路、同一個路口接得上', () async {
    final p = writePack('${dir.path}/beijing.opj', {(79, 232): _south(), (80, 232): _north()});
    t.filesFactory = () async => [p];
    await t.start();
    expect(t.status, RoadTileStatus.loading); // 還沒有定位
    t.moveTo(at(-400), _lon);
    await _until(() => t.status == RoadTileStatus.ready);
    final a = t.roads!;
    expect(t.tileLabel, 'beijing.opj:79_232');
    final m = a.match(at(20), _lon, 0, 15)!;
    expect(a.wayName(m.way), _road);
    final sa = a.ahead(m)!;
    expect(sa.d, closeTo(230, 1));
    // 格線北 20 m：還不換（沿著格線開時不會來回換）
    t.moveTo(at(20), _lon);
    expect(identical(t.roads, a), isTrue);
    // 過了 60 m 開始讀北邊那格；讀好之前照用原本的
    var changes = 0;
    t.onChanged = () => changes++;
    t.moveTo(at(80), _lon);
    expect(identical(t.roads, a), isTrue);
    expect(t.status, RoadTileStatus.ready);
    await _until(() => !identical(t.roads, a));
    expect(changes, 1);
    final b = t.roads!;
    expect(t.tileLabel, 'beijing.opj:80_232');
    final r = b.remap(a, m)!;
    expect(b.wayName(r.way), _road);
    expect(r.way == m.way, isFalse, reason: '編號不同，靠坐標找回來');
    final sb = b.ahead(r)!;
    expect(sb.d, closeTo(sa.d, .5));
    expect(b.idOf(sb), a.idOf(sa), reason: '同一個路口，E2E 目標不會中斷');
    expect(b.positionOf(r).$1, closeTo(a.positionOf(m).$1, 1e-7));
  });

  test('沒有檔案 / 這裡沒有資料 / 那一格壞掉', () async {
    t.filesFactory = () async => const [];
    await t.start();
    expect(t.status, RoadTileStatus.noData);
    t.moveTo(at(0), _lon);
    expect(t.status, RoadTileStatus.noData);

    final p = writePack('${dir.path}/a.opj', {(79, 232): _south()});
    t.filesFactory = () async => [p];
    await t.rescan();
    await _until(() => t.status != RoadTileStatus.loading);
    t.moveTo(at(-400), _lon);
    await _until(() => t.status == RoadTileStatus.ready);
    t.moveTo(at(500), _lon); // 出了資料範圍 500 m：四周多的 2 公里還能用
    expect(t.roads, isNotNull);
    t.moveTo(at(1300), _lon);
    expect([t.roads, t.status], [null, RoadTileStatus.outside]);

    final b = File(p).readAsBytesSync();
    b[b.length - 100] ^= 0xFF;
    File('${dir.path}/b.opj').writeAsBytesSync(b);
    t.filesFactory = () async => ['${dir.path}/b.opj'];
    await t.rescan();
    t.moveTo(at(-400), _lon);
    await _until(() => t.status == RoadTileStatus.error);
    expect(t.roads, isNull);
  });

  test('同一格有兩個檔：用 OSM 日期新的；正在用的檔被刪掉就換另一個', () async {
    final old = writePack('${dir.path}/old.opj', {(79, 232): _south()}, osm: 1790000000);
    final now = writePack('${dir.path}/new.opj', {(79, 232): _south()});
    var files = [old, now];
    t.filesFactory = () async => files;
    await t.start();
    t.moveTo(at(-400), _lon);
    await _until(() => t.status == RoadTileStatus.ready);
    expect(t.tileLabel, startsWith('new.opj'));
    files = [old];
    await t.rescan();
    await _until(() => t.status == RoadTileStatus.ready);
    expect(t.tileLabel, startsWith('old.opj'));
  });

  test('outsideM：在格子裡 0，外面算最近邊', () {
    final p = RoadPack.open(writePack('${dir.path}/a.opj', {(79, 232): _south()}))!;
    final e = p.at(39.9, 116.4)!;
    expect(RoadTiles.outsideM(p, e, 39.9, 116.4), 0);
    expect(RoadTiles.outsideM(p, e, at(300), 116.4), closeTo(300, 1));
    expect(RoadTiles.outsideM(p, e, 39.9, 116.51), closeTo(.01 * 111320 * math.cos(39.9 * math.pi / 180), 2));
  });

  test('不再使用的路口資料：App 內下載的資料夾會刪掉，其他檔案不動', () async {
    final d = Directory.systemTemp.createTempSync('opview_support');
    addTearDown(() => d.deleteSync(recursive: true));
    File('${d.path}/roads/beijing.opj').createSync(recursive: true);
    File('${d.path}/map/beijing.pmtiles').createSync(recursive: true);
    await OfflineMap.removeRoadData(support: d);
    expect(Directory('${d.path}/roads').existsSync(), isFalse);
    expect(File('${d.path}/map/beijing.pmtiles').existsSync(), isTrue);
    await OfflineMap.removeRoadData(support: d); // 已經沒有了：不出錯
  });
}
