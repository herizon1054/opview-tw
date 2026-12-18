// 地面高程判斷上下重疊（2026-12-16）：檔頭驗證（版本 / 點數 / roads_sha32 不合就不用）、偏差、連續 3 票選層
// 第二輪：各層各算地面高、選定後保持、偏差過期放寬門檻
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
      final h = StackHeightResolver(useGpsAlt: true);
      for (var i = 0; i < 12; i++) {
        h.observe(r, g, surface, 30 + (i % 3 - 1) * 0.5, 5, i.toDouble());
      }
      return h;
    }

    test('2026-12-17 預設不用 GPS 高度：高 7 m 連三票也不選，只記錄 gps_vote / above', () {
      final h = StackHeightResolver();
      for (var i = 0; i < 12; i++) {
        h.observe(r, g, surface, 30 + (i % 3 - 1) * 0.5, 5, i.toDouble());
      }
      for (var t = 13; t < 17; t++) {
        expect(h.resolve(r, g, amb, 37, 5, t.toDouble()), isNull);
      }
      expect([h.last.why, h.last.vote, h.last.gpsVote, h.last.src], ['gps_off', null, 'up', null]);
      expect(h.last.above, closeTo(7, .01));
      expect(h.last.toLog()['gps_vote'], 'up');
    });
    test('前提：平面路段可信、(300, 3) 分不出哪一層', () {
      expect([r.wayName(surface.way), surface.ambiguous, surface.stacked], ['仁愛路', false, 0]);
      expect(amb.ambiguous, isTrue);
    });
    test('偏差不夠（不到 10 筆）不投', () {
      final h = StackHeightResolver(useGpsAlt: true);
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
    // 2026-12-17（移植 osm_mapd height.go MaxPosErrM）
    test('定位跳動（GPS 和 EKF 差 > 25 m）：不投票、不累加票數；記錄 pos_err', () {
      final h = warmed();
      expect(h.resolve(r, g, amb, 37, 5, 13), isNull);
      expect(h.resolve(r, g, amb, 37, 5, 14, posErr: 30), isNull);
      expect([h.last.why, h.last.vote, h.last.streak], ['pos_err', null, 1]);
      expect(h.last.toLog()['pos_err'], 30.0);
      expect(h.resolve(r, g, amb, 37, 5, 15, posErr: 25), isNull); // 剛好 25 m 照常投（第 2 票）
      expect(h.last.streak, 2);
      final m = h.resolve(r, g, amb, 37, 5, 16, posErr: 3)!;
      expect([r.wayName(m.way), h.last.why, h.last.toLog()['pos_err']], ['市民高架道路', 'ok', 3.0]);
    });
    test('定位跳動：已經選定的層照常保持；沒有資料（null / NaN）不擋', () {
      final h = warmed();
      for (var t = 13; t < 16; t++) {
        h.resolve(r, g, amb, 31, 5, t.toDouble(), posErr: double.nan);
      }
      expect(h.last.why, 'ok');
      final m = h.resolve(r, g, amb, 37, 5, 16, posErr: 80)!; // 跳動中的高架票不算
      expect([r.wayName(m.way), h.last.why, h.last.held, h.last.vote], ['中山路', 'hold', true, null]);
    });
    test('已經靠連續性選定（不是 ambiguous）：不動', () {
      final h = warmed();
      expect(h.resolve(r, g, surface, 37, 5, 13), isNull);
    });
    // 2026-12-16 第二輪
    test('選定後保持：中間值、垂直精度差、沒有高度、反向票不到 3 票都不放掉', () {
      final h = warmed();
      for (var t = 13; t < 16; t++) {
        h.resolve(r, g, amb, 37, 5, t.toDouble());
      }
      expect(h.last.why, 'ok');
      var m = h.resolve(r, g, amb, 34, 5, 16)!; // 中間
      expect([r.wayName(m.way), h.last.why, h.last.held], ['市民高架道路', 'hold', true]);
      m = h.resolve(r, g, amb, 37, 20, 17)!; // 垂直精度差
      expect([r.wayName(m.way), h.last.why], ['市民高架道路', 'hold']);
      m = h.resolve(r, g, amb, null, 5, 18)!;
      expect(r.wayName(m.way), '市民高架道路');
      m = h.resolve(r, g, amb, 31, 5, 19)!; // 反向（平面）第 1 票
      expect([r.wayName(m.way), h.last.vote, h.last.streak, h.last.why], ['市民高架道路', 'down', 1, 'hold']);
      m = h.resolve(r, g, amb, 31, 5, 20)!;
      expect(r.wayName(m.way), '市民高架道路');
      m = h.resolve(r, g, amb, 31, 5, 21)!; // 第 3 票 → 換層
      expect([r.wayName(m.way), h.last.why], ['中山路', 'ok']);
    });
    test('保持最多 30 秒沒有確定票', () {
      final h = warmed();
      for (var t = 13; t < 16; t++) {
        h.resolve(r, g, amb, 37, 5, t.toDouble());
      }
      expect(h.resolve(r, g, amb, 34, 5, 44), isNotNull); // 最後確定票（15 s）後 29 s
      expect(h.resolve(r, g, amb, 34, 5, 46), isNull); // 31 s
      expect(h.last.why, 'mid');
    });
    test('同一種票延長保持（不必再等 3 票）', () {
      final h = warmed();
      for (var t = 13; t < 16; t++) {
        h.resolve(r, g, amb, 37, 5, t.toDouble());
      }
      h.resolve(r, g, amb, 37, 5, 40);
      expect(h.resolve(r, g, amb, 34, 5, 65), isNotNull); // 40 s 那票之後 25 s
    });
    test('各層各算地面高：高架跨過低窪處（底下地面 4 m、平面路 10 m），在平面路上不會被當成高架', () {
      final hi = r.wayFirst(6), hn = r.wayN(6);
      final g2 = OsmGround.parse(groundFile(r.nPts, sha, (i) => i >= hi && i < hi + hn ? 4 : 10),
          roadsSha32: r.sha32, roadsPoints: r.nPts).$1!;
      final h = warmed();
      RoadMatch? m;
      for (var t = 13; t < 16; t++) {
        m = h.resolve(r, g2, amb, 31, 5, t.toDouble()); // 比平面路地面高 1 m（比高架底下高 7 m）
      }
      expect([r.wayName(m!.way), h.last.vote], ['中山路', 'down']);
      final h2 = warmed();
      for (var t = 13; t < 16; t++) {
        m = h2.resolve(r, g2, amb, 37, 5, t.toDouble());
      }
      expect([r.wayName(m!.way), h2.last.vote], ['市民高架道路', 'up']);
    });
    test('各層各算地面高：高架在山坡側（底下地面 16 m、平面路 10 m），比平面路高 7 m 仍判高架', () {
      final hi = r.wayFirst(6), hn = r.wayN(6);
      final g2 = OsmGround.parse(groundFile(r.nPts, sha, (i) => i >= hi && i < hi + hn ? 16 : 10),
          roadsSha32: r.sha32, roadsPoints: r.nPts).$1!;
      final h = warmed();
      RoadMatch? m;
      for (var t = 13; t < 16; t++) {
        m = h.resolve(r, g2, amb, 37, 5, t.toDouble());
      }
      expect([r.wayName(m!.way), h.last.vote], ['市民高架道路', 'up']);
      expect(h.last.ground, 10); // log 的基準 = 平面候選的地面高
    });
    test('偏差保留 1 小時：超過 10 分鐘沒有新樣本 → stale、門檻放寬（高架 > 8 m、平面 < 2 m）', () {
      final h = warmed(); // 樣本 0～11 s
      expect(h.biasInfo(600).$3, isFalse);
      expect(h.biasInfo(700).$3, isTrue);
      expect(h.biasInfo(700).$1, 20);
      expect(h.resolve(r, g, amb, 37, 5, 700), isNull); // 高 7 m：stale 時不夠
      expect([h.last.why, h.last.stale], ['mid', true]);
      RoadMatch? m;
      for (var t = 701; t < 704; t++) {
        m = h.resolve(r, g, amb, 39, 5, t.toDouble()); // 高 9 m
      }
      expect(r.wayName(m!.way), '市民高架道路');
      final h2 = warmed();
      expect(h2.resolve(r, g, amb, 32.2, 5, 700), isNull); // 高 2.2 m：stale 時不算平面
      expect(h2.last.why, 'mid');
      expect(h2.biasInfo(3700).$1, isNull); // 超過 1 小時：樣本丟掉
    });
    test('高架 / 橋上的比對不拿來算偏差', () {
      final h = StackHeightResolver(useGpsAlt: true);
      final up = at(800, 6, 90, prevWay: 6);
      expect(r.wayName(up.way), '市民高架道路');
      for (var i = 0; i < 12; i++) {
        h.observe(r, g, up, 37, 5, i.toDouble());
      }
      expect(h.bias(12).$1, isNull);
    });
  });

  // 2026-12-16 第三輪：氣壓計、學習偏差
  group('氣壓計與學習偏差', () {
    final g = OsmGround.parse(groundFile(r.nPts, sha, (_) => 10), roadsSha32: r.sha32, roadsPoints: r.nPts).$1!;
    RoadMatch at(double x, double y, double hd) {
      final (la, lo) = ll(x, y);
      return r.match(la, lo, hd, 12)!;
    }
    final surface = at(1300, -8, 90);
    final amb = at(300, 3, 90);
    // 氣壓高度在平面路段 = 地面 10 m + 天氣偏移 35 m；GPS 偏差 +20 m
    StackHeightResolver warmed({double baroOff = 35, int n = 12, double t0 = 0, double step = 1}) {
      final h = StackHeightResolver(useGpsAlt: true);
      for (var i = 0; i < n; i++) {
        h.observe(r, g, surface, 30, 5, t0 + i * step, baroH: 10 + baroOff + (i % 3 - 1) * 0.2);
      }
      return h;
    }

    test('氣壓高 4.5 m（GPS 在灰色地帶 3 m）→ 氣壓投高架', () {
      final h = warmed();
      expect(h.baroBiasInfo(12).$1, closeTo(35, 0.01));
      RoadMatch? m;
      for (var t = 13; t < 16; t++) {
        m = h.resolve(r, g, amb, 33, 5, t.toDouble(), baroH: 49.5);
      }
      expect([r.wayName(m!.way), h.last.src, h.last.vote], ['市民高架道路', 'baro', 'up']);
      expect(h.last.bAbove, closeTo(4.5, 0.01));
    });
    test('氣壓高 1.5 m → 平面（GPS 說 7 m 也以氣壓為準）', () {
      final h = warmed();
      RoadMatch? m;
      for (var t = 13; t < 16; t++) {
        m = h.resolve(r, g, amb, 37, 5, t.toDouble(), baroH: 46.5);
      }
      expect([r.wayName(m!.way), h.last.src], ['中山路', 'baro']);
    });
    test('氣壓在灰色地帶（3 m）→ 換 GPS 投（GPS 7 m）', () {
      final h = warmed();
      RoadMatch? m;
      for (var t = 13; t < 16; t++) {
        m = h.resolve(r, g, amb, 37, 5, t.toDouble(), baroH: 48);
      }
      expect([r.wayName(m!.way), h.last.src], ['市民高架道路', 'gps']);
    });
    test('兩個都在灰色地帶 → 15 秒內爬升 > 3.5 m 投高架；都沒有就 mid', () {
      final h = warmed();
      RoadMatch? m;
      for (var t = 13; t < 16; t++) {
        m = h.resolve(r, g, amb, 34, 5, t.toDouble(), baroH: 48, baroD15: 4.2);
      }
      expect([r.wayName(m!.way), h.last.src], ['市民高架道路', 'd15']);
      final h2 = warmed();
      expect(h2.resolve(r, g, amb, 34, 5, 13, baroH: 48, baroD15: 1), isNull);
      expect(h2.last.why, 'mid');
    });
    test('沒有氣壓計：完全照原本（GPS）', () {
      final h = warmed();
      RoadMatch? m;
      for (var t = 13; t < 16; t++) {
        m = h.resolve(r, g, amb, 37, 5, t.toDouble());
      }
      expect([r.wayName(m!.way), h.last.src, h.last.baro], ['市民高架道路', 'gps', null]);
    });
    test('2026-12-17 預設不用 GPS 高度：氣壓照樣投；氣壓在灰色地帶時 GPS 7 m 不投（mid）', () {
      StackHeightResolver w() {
        final h = StackHeightResolver();
        for (var i = 0; i < 12; i++) {
          h.observe(r, g, surface, 30, 5, i.toDouble(), baroH: 45 + (i % 3 - 1) * 0.2);
        }
        return h;
      }
      final h = w();
      RoadMatch? m;
      for (var t = 13; t < 16; t++) {
        m = h.resolve(r, g, amb, 33, 5, t.toDouble(), baroH: 49.5);
      }
      expect([r.wayName(m!.way), h.last.src], ['市民高架道路', 'baro']);
      final h2 = w();
      for (var t = 13; t < 17; t++) {
        expect(h2.resolve(r, g, amb, 37, 5, t.toDouble(), baroH: 48), isNull);
      }
      expect([h2.last.why, h2.last.gpsVote], ['mid', 'up']);
    });
    test('氣壓漂移：用 DTM 校正，長高架上照漂移速度推；超過 20 分鐘不用', () {
      // 0～600 秒平面路段，氣壓偏差從 35 漂到 36.2（每秒 0.002 m = 7.2 m/h）
      final h = StackHeightResolver(useGpsAlt: true);
      for (var i = 0; i <= 60; i++) {
        final t = i * 10.0;
        h.observe(r, g, surface, 30, 5, t, baroH: 10 + 35 + t * 0.002);
      }
      final (b, n, stale, drift) = h.baroBiasInfo(600);
      expect(drift, closeTo(0.002, 0.0002));
      expect(b, closeTo(36.2, 0.2));
      // 上高架 10 分鐘後：偏差照漂移推到 ≈ 37.4
      expect(h.baroBiasInfo(1200).$1, closeTo(37.4, 0.3));
      expect([stale, n > 0], [false, true]);
      expect(h.baroBiasInfo(600 + StackHeightResolver.baroStaleS + 1).$1, isNull);
      expect(h.baroBiasInfo(600 + StackHeightResolver.baroStaleS + 1).$3, isTrue);
    });
    test('學習偏差：這趟樣本不夠時用，門檻放寬（8 / 2 m）', () {
      final h = StackHeightResolver(useGpsAlt: true);
      expect(h.resolve(r, g, amb, 37, 5, 1, learnedBias: 20), isNull); // 高 7 m：放寬後不夠
      expect([h.last.why, h.last.learned], ['mid', true]);
      RoadMatch? m;
      for (var t = 2; t < 5; t++) {
        m = h.resolve(r, g, amb, 39, 5, t.toDouble(), learnedBias: 20);
      }
      expect([r.wayName(m!.way), h.last.src], ['市民高架道路', 'gps_learn']);
      // 這趟樣本夠了 → 不再用學習值
      final h2 = StackHeightResolver(useGpsAlt: true);
      for (var i = 0; i < 12; i++) {
        h2.observe(r, g, surface, 30, 5, i.toDouble());
      }
      h2.resolve(r, g, amb, 37, 5, 13, learnedBias: 0);
      expect([h2.last.learned, h2.last.bias], [false, 20]);
    });
    test('2026-12-17 ④ comma 俯仰 15 秒爬升 4.2 m（沒有氣壓計、GPS 不用）→ 連三票選高架；下降 → 平面', () {
      StackHeightResolver w() {
        final h = StackHeightResolver(usePoseD15: true);
        for (var i = 0; i < 12; i++) {
          h.observe(r, g, surface, 30, 5, i.toDouble());
        }
        return h;
      }
      final h = w();
      expect(h.resolve(r, g, amb, 37, 5, 13, poseD15: 4.2, poseWhy: 'ok'), isNull);
      expect([h.last.vote, h.last.streak, h.last.why, h.last.src], ['up', 1, 'streak', 'pose']);
      RoadMatch? m;
      for (var t = 14; t < 16; t++) {
        m = h.resolve(r, g, amb, 37, 5, t.toDouble(), poseD15: 4.2, poseWhy: 'ok');
      }
      expect([r.wayName(m!.way), h.last.src, h.last.why], ['市民高架道路', 'pose', 'ok']);
      expect([h.last.toLog()['p_d15'], h.last.toLog()['p_why'], h.last.toLog()['src']], [4.2, 'ok', 'pose']);
      // 爬完之後 15 秒變化回到 0：保持
      expect(r.wayName(h.resolve(r, g, amb, 37, 5, 20, poseD15: 0.4, poseWhy: 'ok')!.way), '市民高架道路');
      expect(h.last.why, 'hold');
      final h2 = w();
      for (var t = 13; t < 16; t++) {
        m = h2.resolve(r, g, amb, 37, 5, t.toDouble(), poseD15: -3.8, poseWhy: 'ok');
      }
      expect([r.wayName(m!.way), h2.last.src, h2.last.vote], ['中山路', 'pose', 'down']);
    });
    test('2026-12-17 ④ 不投：變化不到 3.5 m、姿態不可用 / 斷了 / 歷史不夠、設定關掉；氣壓 15 秒變化優先', () {
      StackHeightResolver w({bool use = true}) {
        final h = StackHeightResolver(usePoseD15: use);
        for (var i = 0; i < 12; i++) {
          h.observe(r, g, surface, 30, 5, i.toDouble(), baroH: 45);
        }
        return h;
      }
      for (final (d, why) in [(3.0, 'ok'), (5.0, 'pose_bad'), (null, 'stale'), (null, 'short'), (null, 'no_pose'), (null, 'no_init'),
          (null, 'no_bias'), (null, 'no_dist')]) {
        final h = w();
        for (var t = 13; t < 17; t++) {
          expect(h.resolve(r, g, amb, 37, 5, t.toDouble(), poseD15: d, poseWhy: why), isNull, reason: why);
        }
        expect([h.last.vote, h.last.src, h.last.pWhy], [null, null, why]);
      }
      final off = w(use: false);
      for (var t = 13; t < 17; t++) {
        expect(off.resolve(r, g, amb, 37, 5, t.toDouble(), poseD15: 5, poseWhy: 'ok'), isNull);
      }
      expect([off.last.vote, off.last.toLog()['p_why']], [null, 'off']);
      // 氣壓 15 秒變化（③）優先：氣壓說下降、俯仰說爬升 → 照氣壓
      final hb = w();
      RoadMatch? m;
      for (var t = 13; t < 16; t++) {
        m = hb.resolve(r, g, amb, 37, 5, t.toDouble(), baroH: 48, baroD15: -4, poseD15: 4, poseWhy: 'ok');
      }
      expect([r.wayName(m!.way), hb.last.src], ['中山路', 'd15']);
    });
    test('2026-12-18 ④ 預設關：值照記（p_why = off），不投', () {
      final h = StackHeightResolver();
      expect(h.usePoseD15, isFalse);
      for (var i = 0; i < 12; i++) {
        h.observe(r, g, surface, 30, 5, i.toDouble());
      }
      for (var t = 13; t < 17; t++) {
        expect(h.resolve(r, g, amb, 37, 5, t.toDouble(), poseD15: 6.0, poseWhy: 'ok'), isNull);
      }
      expect([h.last.vote, h.last.toLog()['p_d15'], h.last.toLog()['p_why']], [null, 6.0, 'off']);
    });
    test('記錄欄位', () {
      final h = warmed();
      h.resolve(r, g, amb, 33, 5, 13, baroH: 49.5, baroD15: 0.3);
      final j = h.last.toLog();
      expect([j['src'], j['baro'], j['b_bias'], j['b_above'], j['d15']], ['baro', 49.5, 35.0, 4.5, 0.3]);
    });
  });
}
