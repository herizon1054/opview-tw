// 地面高程判斷上下重疊（2026-12-16）：檔頭驗證（版本 / 點數 / roads_sha32 不合就不用）、偏差、連續 3 票選層
// 地圖：osm_roads_test.dart 的合成地圖（市民高架道路在中山路北邊 6 m、(300, 3) 分不出是哪一層）
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/osm/osm_ground.dart';
import 'package:opview/services/osm/osm_roads.dart';

import 'osm_roads_test.dart' as roads_test;

const _lat0 = 25.05, _lon0 = 121.50;
final _kx = 111320 * math.cos(_lat0 * math.pi / 180);
(double, double) ll(double x, double y) => (_lat0 + y / 110540, _lon0 + x / _kx);

/// 地面高程檔：每個點 [h]（m），[unknown] 的點標未知
Uint8List groundFile(int points, String sha32Hex, double Function(int i) h, {int version = 1}) {
  final b = BytesBuilder()
    ..add(ascii.encode('TWGH'))
    ..add((ByteData(8)
          ..setUint16(0, version, Endian.little)
          ..setUint16(2, 0, Endian.little)
          ..setUint32(4, points, Endian.little))
        .buffer
        .asUint8List());
  for (var i = 0; i < 4; i++) {
    b.addByte(int.parse(sha32Hex.substring(i * 2, i * 2 + 2), radix: 16));
  }
  final d = ByteData(points * 2);
  for (var i = 0; i < points; i++) {
    final v = h(i);
    d.setInt16(i * 2, v.isNaN ? -32768 : (v * 10).round(), Endian.little);
  }
  b.add(d.buffer.asUint8List());
  return Uint8List.fromList(gzip.encode(b.toBytes()));
}

void main() {
  final gzRoads = base64Decode(roads_test.testRoadsGz);
  final r = OsmRoads.parse(gzRoads)!;
  final sha = sha256.convert(gzRoads).toString().substring(0, 8);

  test('道路資料的 sha32 = tw_roads.bin.gz 的 SHA-256 前 4 bytes', () {
    expect(r.sha32, sha);
  });

  test('檔頭驗證：版本、點數、roads_sha32 不合就不用（完全照舊）', () {
    final ok = OsmGround.parse(groundFile(r.nPts, sha, (_) => 10), roadsSha32: r.sha32, roadsPoints: r.nPts);
    expect([ok.$1?.known, ok.$2], [r.nPts, 'ok']);
    expect(OsmGround.parse(groundFile(r.nPts, 'deadbeef', (_) => 10), roadsSha32: r.sha32, roadsPoints: r.nPts).$2,
        'roads_sha');
    expect(OsmGround.parse(groundFile(r.nPts - 1, sha, (_) => 10), roadsSha32: r.sha32, roadsPoints: r.nPts).$2, 'points');
    expect(OsmGround.parse(groundFile(r.nPts, sha, (_) => 10, version: 2), roadsSha32: r.sha32, roadsPoints: r.nPts).$2,
        'version');
    expect(OsmGround.parse(groundFile(r.nPts, sha, (_) => 10), roadsSha32: null, roadsPoints: r.nPts).$2, 'roads_sha');
    expect(OsmGround.parse(Uint8List.fromList([1, 2, 3]), roadsSha32: r.sha32, roadsPoints: r.nPts).$2, 'gzip');
  });

  group('高度投票', () {
    // 地面高 10 m；GPS 是橢球高，偏差 +20 m（大地起伏）
    final g = OsmGround.parse(groundFile(r.nPts, sha, (_) => 10), roadsSha32: r.sha32, roadsPoints: r.nPts).$1!;
    RoadMatch at(double x, double y, double hd, {int? prevWay}) {
      final (la, lo) = ll(x, y);
      return r.match(la, lo, hd, 12,
          prev: prevWay == null ? null : RoadMatch(prevWay, 0, 0, 1, 0, 0, null, 1), prevTrusted: prevWay != null)!;
    }
    final surface = at(1300, -8, 90); // 可信的平面路段（仁愛路，上面沒有高架；中山路整段都在高架底下，不算偏差）
    final amb = at(300, 3, 90);
    StackHeightResolver warmed() {
      final h = StackHeightResolver();
      for (var i = 0; i < 12; i++) {
        h.observe(r, g, surface, 30 + (i % 3 - 1) * 0.5, 5, i.toDouble());
      }
      return h;
    }

    test('前提：平面路段可信、(300, 3) 分不出哪一層', () {
      expect([r.wayName(surface.way), surface.ambiguous, surface.stacked], ['仁愛路', false, 0]);
      expect(amb.ambiguous, isTrue);
    });
    test('偏差不夠（不到 10 筆）不投', () {
      final h = StackHeightResolver();
      for (var i = 0; i < 5; i++) {
        h.observe(r, g, surface, 30, 5, i.toDouble());
      }
      expect(h.resolve(r, g, amb, 37, 5, 10), isNull);
      expect(h.last.why, 'bias');
    });
    test('比地面高 7 m 連續 3 票 → 市民高架道路', () {
      final h = warmed();
      expect(h.bias(12).$1, 30 - 10);
      expect(h.resolve(r, g, amb, 37, 5, 13), isNull);
      expect(h.resolve(r, g, amb, 37, 5, 14), isNull);
      final m = h.resolve(r, g, amb, 37, 5, 15)!;
      expect([r.wayName(m.way), m.ambiguous, h.last.why, h.last.vote], ['市民高架道路', false, 'ok', 'up']);
      expect(h.last.above, closeTo(7, .01));
    });
    test('和地面差 1 m 連續 3 票 → 中山路', () {
      final h = warmed();
      RoadMatch? m;
      for (var t = 13; t < 16; t++) {
        m = h.resolve(r, g, amb, 31, 5, t.toDouble());
      }
      expect([r.wayName(m!.way), m.ambiguous, h.last.vote], ['中山路', false, 'down']);
    });
    test('中間（3～5 m）、票型改變、垂直精度差、沒有高度：不選', () {
      final h = warmed();
      expect(h.resolve(r, g, amb, 34, 5, 13), isNull);
      expect(h.last.why, 'mid');
      h.resolve(r, g, amb, 37, 5, 14);
      h.resolve(r, g, amb, 37, 5, 15);
      expect(h.resolve(r, g, amb, 31, 5, 16), isNull); // 改投平面：重新計數
      expect(h.last.streak, 1);
      expect(h.resolve(r, g, amb, 37, 20, 17), isNull);
      expect(h.last.why, 'vacc');
      expect(h.resolve(r, g, amb, null, 5, 18), isNull);
      expect(h.last.why, 'no_alt');
    });
    test('地面高未知的點：不投', () {
      final g2 = OsmGround.parse(groundFile(r.nPts, sha, (_) => double.nan), roadsSha32: r.sha32, roadsPoints: r.nPts).$1!;
      final h = warmed();
      expect(h.resolve(r, g2, amb, 37, 5, 13), isNull);
      expect(h.last.why, 'no_ground');
    });
    test('已經靠連續性選定（不是 ambiguous）：不動', () {
      final h = warmed();
      expect(h.resolve(r, g, surface, 37, 5, 13), isNull);
    });
    test('高架 / 橋上的比對不拿來算偏差', () {
      final h = StackHeightResolver();
      final up = at(800, 6, 90, prevWay: 6);
      expect(r.wayName(up.way), '市民高架道路');
      for (var i = 0; i < 12; i++) {
        h.observe(r, g, up, 37, 5, i.toDouble());
      }
      expect(h.bias(12).$1, isNull);
    });
  });
}
