// 測速照相提前 E2E（2026-12-16）：動態提前距離（延遲 + 減速 + 緩衝）、離開距離（車速 × 3 秒）、超速才切、維持到通過、
// 區間測速、沿路找測速點
// 地圖：和 osm_roads_test.dart 同一張合成地圖（中山路 y = 0 東西向雙向；市民高架道路 y = 6 東行單向、trunk、高架）
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/alert_sound.dart' show speedCameraSpeech;
import 'package:opview/services/osm/osm_cameras.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/viewer_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'osm_roads_test.dart' as roads_test;

const _lat0 = 25.05, _lon0 = 121.50;
final _kx = 111320 * math.cos(_lat0 * math.pi / 180);
(double, double) ll(double x, double y) => (_lat0 + y / 110540, _lon0 + x / _kx);

Map<String, Object?> cam(String id, double x, double y, int limit,
    {double bearing = -1, int type = 1, double sec = 0, bool freeway = false, String road = ''}) {
  final (la, lo) = ll(x, y);
  return {'id': id, 'lat': la, 'lon': lo, 'limit_kph': limit, 'bearing_deg': bearing, 'type': type,
    'section_len_m': sec, 'freeway': freeway, 'road': road, 'source': 'test'};
}

Uint8List gz(List<Map<String, Object?>> cams, {int schema = 1}) =>
    Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode({'schema': schema, 'generated_at': 't', 'cameras': cams}))));

/// 以固定車速從 [start] m 開到 -200 m，回傳（第一次要 E2E 的距離, 最後一次要 E2E 的距離）
(int, int)? approach(double kph, int limit,
    {double start = 700, double sec = 0, bool fast = true, int tol = 0, double Function(double pos)? speedAt}) {
  final d = CameraDecider();
  var pos = start;
  double? first, last;
  while (pos > -200 - sec) {
    final v = (speedAt?.call(pos) ?? kph) / 3.6;
    pos -= v * .05;
    d.update(.05, pos, v, id: 'a', limitKph: limit, sectionLenM: sec, fast: fast, tolKph: tol);
    if (d.command != null) {
      first ??= pos;
      last = pos;
    }
  }
  return first == null ? null : (first.round(), last!.round());
}

void main() {
  test('提前距離：車速 × 2 秒 + 減到速限（0.8 m/s²）+ 速限車速 × 1 秒；國道 600 m、一般道路 300 m 封頂', () {
    double e(int kph, int limit, {bool fast = true}) => CameraDecider.enterM(kph / 3.6, limitKph: limit, fast: fast);
    expect([e(105, 100), e(110, 100), e(120, 100), e(130, 100), e(150, 100), e(110, 90)].map((x) => x.round()).toList(),
        [136, 190, 307, 433, 600, 279]);
    expect([e(70, 60, fast: false), e(80, 60, fast: false), e(130, 60, fast: false)].map((x) => x.round()).toList(),
        [118, 196, 300]);
    expect(e(110, 0).round(), 92); // 速限未知：只算延遲 + 緩衝（判斷時不會用到：速限未知不切）
    expect(e(0, 100), 0);
  });

  test('離開距離：車速 × 3 秒，至少 10 m', () {
    expect([for (final k in [0, 10, 50, 100, 110]) CameraDecider.exitM(k / 3.6).round()], [10, 10, 42, 83, 92]);
  });

  test('超速才切；沒超速不切', () {
    expect(approach(110, 100), (174, -107)); // 190 m − 0.5 秒（約 15 m）；通過 92 m + 0.5 秒
    expect(approach(120, 100)!.$1, inInclusiveRange(286, 290));
    expect(approach(70, 60, fast: false), (108, -68));
    expect(approach(80, 60, fast: false)!.$1, inInclusiveRange(182, 186));
    expect(approach(130, 60, fast: false)!.$1, inInclusiveRange(280, 284)); // 一般道路 300 m 封頂
    expect(approach(80, 90), isNull);
    expect(approach(90, 90), isNull); // 等於速限不算超速
    expect(approach(110, 0), isNull); // 速限未知不算
  });

  test('超速容許值：觸發速度 = 速限 ＋ 容許值，提前距離減到觸發速度', () {
    // 速限 100
    expect([approach(105, 100, tol: 5), approach(110, 100, tol: 5), approach(115, 100, tol: 5)],
        [null, (126, -107), (183, -111)]); // +5：105 不切；110 從 142 m − 0.5 秒開始
    expect([approach(110, 100, tol: 10), approach(115, 100, tol: 10)], [null, (131, -111)]); // +10：110 不切
    expect([approach(95, 100, tol: -5), approach(95, 100, tol: -10)], [null, (109, -92)]); // −10：95 就切
    expect(approach(105, 100, tol: -5), (166, -101));
    expect(approach(110, 100), (174, -107)); // 0：和沒有容許值相同
    // 區間測速：區間內用觸發速度判斷
    final d = CameraDecider();
    void run(double kph, int tol) {
      for (var k = 0; k < 20; k++) {
        d.update(.05, -100, kph / 3.6, id: 's', limitKph: 70, sectionLenM: 1000, tolKph: tol);
      }
    }
    run(74, 5);
    expect([d.command, d.why], [null, 'under']); // 觸發 75
    run(78, 5);
    expect(d.command, 'blended');
    run(73, 5);
    expect([d.command, d.why], ['blended', 'section']); // 75 − 3 = 72 以上維持
    run(71, 5);
    expect([d.command, d.why], [null, 'under']); // 第五版改回：區間內降到 72 以下交回
  });

  test('切了之後在測速點前停下來 / 慢到 10 km/h：通過測速點之前都不交回', () {
    final d = CameraDecider();
    for (var k = 0; k < 20; k++) {
      d.update(.05, 150, 110 / 3.6, id: 'a', limitKph: 90);
    }
    expect(d.command, 'blended');
    for (final kph in [60.0, 30.0, 10.0, 0.0]) {
      for (var k = 0; k < 40; k++) {
        d.update(.05, 20, kph / 3.6, id: 'a', limitKph: 90);
      }
      expect([d.command, d.why], ['blended', 'hold']);
    }
    for (var k = 0; k < 20; k++) {
      d.update(.05, -5, 10 / 3.6, id: 'a', limitKph: 90); // 通過 5 m（離開距離 10 m 內）
    }
    expect(d.command, 'blended');
    for (var k = 0; k < 20; k++) {
      d.update(.05, -12, 10 / 3.6, id: 'a', limitKph: 90); // 通過 12 m：交回
    }
    expect(d.command, isNull);
  });

  test('切了之後減速到速限以下：維持到通過車速 × 3 秒', () {
    final r = approach(0, 90, speedAt: (pos) => pos > 200 ? 110 : 70)!;
    expect(r.$1, inInclusiveRange(261, 265)); // 110 km/h、速限 90：279 m − 0.5 秒
    expect(r.$2, inInclusiveRange(-70, -66)); // 70 km/h × 3 秒 = 58 m + 解除也要 0.5 秒（約 10 m）
  });

  test('區間測速：區間內超速就切、降到觸發速度 −3 以下交回、終點後車速 × 3 秒解除', () {
    // 起點超速 → 一路維持到區間終點 + 車速 × 3 秒
    final r = approach(90, 70, sec: 1000)!;
    expect(r.$2, inInclusiveRange(-1090, -1086)); // 終點 + 75 m（90 km/h × 3 秒）+ 0.5 秒（約 12.5 m）
    // 區間內降到 68（速限 −3 = 67 以上）→ 維持；降到 65 → 交回（第五版改回第三版）
    final d = CameraDecider();
    void run(double pos, double kph, int n) {
      for (var k = 0; k < n; k++) {
        d.update(.05, pos, kph / 3.6, id: 's', limitKph: 70, sectionLenM: 1000);
      }
    }
    run(-100, 80, 20);
    expect(d.command, 'blended');
    run(-200, 68, 20);
    expect([d.command, d.why], ['blended', 'section']);
    run(-300, 65, 20);
    expect([d.command, d.why], [null, 'under']);
    run(-400, 75, 20); // 區間內又超速：再切
    expect(d.command, 'blended');
    run(-1060, 80, 20); // 區間終點 + 60 m（80 km/h × 3 秒 = 67 m 內）：維持
    expect(d.command, 'blended');
    run(-1080, 80, 20); // 區間終點 + 80 m：解除
    expect([d.command, d.why], [null, 'passed']);
  });

  test('超速語音提示文字：限速用測速點的速限', () {
    expect(speedCameraSpeech(100), '前方測速照相，限速100公里，您已超速，請調整巡航車速');
    expect(speedCameraSpeech(60), '前方測速照相，限速60公里，您已超速，請調整巡航車速');
    expect(speedCameraSpeech(60, over: false), '前方測速照相，限速60公里'); // 僅語音通知、沒超速
  });

  test('設定關閉 / 沒有測速點：不切', () {
    final d = CameraDecider();
    for (var k = 0; k < 20; k++) {
      d.update(.05, 100, 120 / 3.6, id: 'a', limitKph: 90, enabled: false);
    }
    expect([d.command, d.why], [null, 'off']);
    for (var k = 0; k < 20; k++) {
      d.update(.05, null, 120 / 3.6);
    }
    expect([d.command, d.why], [null, 'none']);
  });

  test('防彈跳：要連續 0.5 秒', () {
    final d = CameraDecider();
    for (var k = 0; k < 10; k++) {
      d.update(.05, 100, 110 / 3.6, id: 'a', limitKph: 90); // 第一筆開始計時，之後 9 筆 = 0.45 秒
    }
    expect(d.command, isNull);
    d.update(.05, 100, 110 / 3.6, id: 'a', limitKph: 90);
    expect(d.command, 'blended');
  });

  group('沿路找測速點', () {
    final r = OsmRoads.parse(base64Decode(roads_test.testRoadsGz))!;
    RoadMatch at(double x, double y, double hd, {int? prevWay}) {
      final (la, lo) = ll(x, y);
      return r.match(la, lo, hd, 20,
          prev: prevWay == null ? null : RoadMatch(prevWay, 0, 0, 1, 0, 0, null, 1), prevTrusted: prevWay != null)!;
    }
    final c = OsmCameras.parse(gz([
      cam('east', 350, -3, 50, bearing: 90), // 中山路，拍東行
      cam('west', 650, 3, 50, bearing: 270), // 中山路，拍西行
      cam('both', 900, 0, 60), // 中山路，雙向 / 未知方向
      cam('nolimit', 250, 0, 0), // 速限未知：不算
      cam('far', 450, 40, 50), // 離道路 40 m：不算
      cam('fw', 500, 6, 70, bearing: 90, freeway: true), // 市民高架道路（國道 / 快速道路）
    ]))!;
    test('解析', () {
      expect(c.length, 6);
      expect(OsmCameras.parse(gz([cam('x', 0, 0, 50)], schema: 2)), isNull);
      expect(OsmCameras.parse(Uint8List.fromList([1, 2, 3])), isNull);
    });
    test('方向：只算行進方向的；雙向的都算', () {
      final e = c.ahead(r, at(150, -2, 90, prevWay: 0))!;
      expect([e.cam.id, e.d.round()], ['east', 200]);
      final w = c.ahead(r, at(850, 1, 270, prevWay: 1))!;
      expect([w.cam.id, w.d.round()], ['west', 200]);
      final b = c.ahead(r, at(700, 0, 90, prevWay: 1))!;
      expect([b.cam.id, b.d.round()], ['both', 200]);
    });
    test('高架上的國道測速點不讓底下平面道路觸發；只找國道 / 快速道路時平面道路不找', () {
      final m = at(400, -1, 90, prevWay: 1);
      expect(r.wayName(m.way), '中山路');
      expect(c.ahead(r, m)?.cam.id, isNot('fw'));
      expect(c.ahead(r, m, fastOnly: true), isNull);
      final up = at(300, 6, 90, prevWay: 6);
      expect(r.wayName(up.way), '市民高架道路');
      final f = c.ahead(r, up, fastOnly: true)!; // 底下中山路的 east（離高架 9 m、沒標 freeway）不算
      expect([f.cam.id, f.d.round()], ['fw', 200]);
      expect([f.fast, c.ahead(r, m)!.fast], [true, false]); // 國道 / 快速道路：提前距離上限 600 m；平面道路 300 m
    });
    test('超過搜尋距離不算', () {
      expect(c.ahead(r, at(100, 0, 90, prevWay: 0), maxM: 200), isNull);
    });
    // 2026-12-16 用 opview-osm 實際發佈的資料驗證後放寬（見 osm_cameras.dart 檔頭）
    test('速限未知：用所在道路的 maxspeed；道路也沒標才不算', () {
      final c2 = OsmCameras.parse(gz([
        cam('nolim_up', 500, 6, 0, bearing: 90, freeway: true), // 市民高架道路 maxspeed 70
        cam('nolim_flat', 250, 0, 0), // 中山路沒標 maxspeed
      ]))!;
      final a = c2.ahead(r, at(300, 6, 90, prevWay: 6))!;
      expect([a.cam.id, a.limitKph, a.limitFromRoad], ['nolim_up', 70, true]);
      expect(c2.ahead(r, at(100, 0, 90, prevWay: 0)), isNull);
      expect(c.ahead(r, at(150, -2, 90, prevWay: 0))!.limitFromRoad, isFalse);
    });
    test('標 freeway 的測速點在非國道 / 快速道路上：附近沒有國道 / 快速道路才算（台 61 線在 OSM 標 primary 的路段）', () {
      final c2 = OsmCameras.parse(gz([
        cam('t61', 1300, -8, 90, bearing: 90, freeway: true), // 仁愛路（primary、平面，附近沒有高架）
        cam('local', 1600, -8, 50, bearing: 90), // 仁愛路，一般測速點
      ]))!;
      final m = at(1150, -8, 90, prevWay: 7);
      expect(r.wayName(m.way), '仁愛路');
      final a = c2.ahead(r, m)!;
      expect([a.cam.id, a.d.round(), a.fast], ['t61', 150, true]);
      // 只找國道 / 快速道路：標 freeway 的照找，一般測速點不找
      expect(c2.ahead(r, m, fastOnly: true)?.cam.id, 't61');
      expect(c2.ahead(r, at(1400, -8, 90, prevWay: 7), fastOnly: true), isNull);
      expect(c2.ahead(r, at(1400, -8, 90, prevWay: 7))?.cam.id, 'local');
    });
    // 2026-12-16 第二輪
    test('方向不可信（附近 30 m 內沒有任何道路方向在 45° 內，例如警政署 8 方位 / 路線方向）、和道路垂直 → 當雙向', () {
      final c2 = OsmCameras.parse(gz([cam('n', 650, 3, 50, bearing: 0)]))!; // 中山路東西向，資料寫「北向」
      final e = c2.ahead(r, at(450, -1, 90, prevWay: 1))!;
      expect([e.cam.id, e.looseBearing], ['n', true]);
      expect(c2.ahead(r, at(850, 1, 270, prevWay: 1))?.cam.id, 'n');
      // 方向對得上道路的照舊只算行進方向
      expect(c.ahead(r, at(850, 1, 270, prevWay: 1))!.looseBearing, isFalse);
      expect(c.ahead(r, at(150, -2, 90, prevWay: 0))!.cam.id, 'east');
    });
    // 2026-12-25：台 61 線 177 至 168.1 公里區間測速（北上）在南下誤觸發
    test('方向不可信但分得出哪一邊（差 48° / 132°）→ 只算接近的方向；差 75° / 105° 分不出來 → 兩個方向都算', () {
      // 中山路東西向：方位 42° → 往東差 48°、往西差 132°
      final c2 = OsmCameras.parse(gz([cam('t61', 650, 3, 90, bearing: 42, type: 2, sec: 8900)]))!;
      final e = c2.ahead(r, at(450, -1, 90, prevWay: 1))!;
      expect([e.cam.id, e.looseBearing, e.cam.isSection], ['t61', true, true]);
      expect(c2.ahead(r, at(850, 1, 270, prevWay: 1)), isNull);
      // 方位 345° → 往東差 105°、往西差 75°（汐五高架南向 29.5K 那種）
      final c3 = OsmCameras.parse(gz([cam('s5', 650, 3, 90, bearing: 345)]))!;
      expect(c3.ahead(r, at(450, -1, 90, prevWay: 1))?.cam.id, 's5');
      expect(c3.ahead(r, at(850, 1, 270, prevWay: 1))?.cam.id, 's5');
      // 地址是隧道孔名：方位不是行進方向 → 照舊兩個方向都算
      final c4 = OsmCameras.parse(gz([cam('bore', 650, 3, 60, bearing: 42, road: '過港隧道北孔(前鎮往旗津方向)')]))!;
      expect(c4.ahead(r, at(850, 1, 270, prevWay: 1))?.cam.id, 'bore');
    });
    test('道路名稱寫高架 / 快速道路（沒標 freeway）：附近有高架或快速道路時，底下平面路不觸發；高架上觸發、算快速', () {
      final c2 = OsmCameras.parse(gz([
        cam('up', 500, 3, 70, bearing: 90, road: '市民高架道路往東'),
        cam('under', 700, 3, 50, bearing: 90, road: '市民高架橋下中山路'),
      ]))!;
      expect(c2.cameras[0].upHint, isTrue);
      expect(c2.cameras[1].upHint, isFalse); // 「橋下」不算
      final m = at(400, -1, 90, prevWay: 1);
      expect(r.wayName(m.way), '中山路');
      expect(c2.ahead(r, m)?.cam.id, 'under');
      final up = at(300, 6, 90, prevWay: 6);
      final a = c2.ahead(r, up, fastOnly: true)!;
      expect([a.cam.id, a.fast], ['up', true]);
    });
    test('高架上：附近有平面道路的一般測速點（沒標 freeway、名稱沒寫高架）不觸發', () {
      final c2 = OsmCameras.parse(gz([cam('flat', 500, 4, 50, bearing: 90)]))!;
      expect(c2.ahead(r, at(300, 6, 90, prevWay: 6)), isNull);
      expect(c2.ahead(r, at(400, -1, 90, prevWay: 1))?.cam.id, 'flat');
    });
    test('區間測速離開道路：同名 / 同 ref 或 40 m 內有區間道路就還在；匝道不算離開', () {
      final zs = at(400, -1, 90, prevWay: 1); // 中山路
      expect(r.wayName(zs.way), '中山路');
      expect(OsmCameras.sameRoad(r, 0, 1), isTrue);
      expect(OsmCameras.leftSection(r, zs, 0), isFalse);
      final ra = at(1150, -8, 90, prevWay: 7);
      expect(r.wayName(ra.way), '仁愛路');
      expect(OsmCameras.leftSection(r, ra, 0), isTrue);
      final ms = at(400, -150, 0, prevWay: 2); // 民生路，離中山路 150 m
      expect(r.wayName(ms.way), '民生路');
      expect(OsmCameras.leftSection(r, ms, 1), isTrue);
      final near = at(400, -30, 0, prevWay: 2); // 民生路，離中山路 30 m（路口附近）
      expect(OsmCameras.leftSection(r, near, 1), isFalse);
    });
    test('上下重疊分不出哪一層：每層都有測速點才當目標（取速限最高的）；只有一層有 → 不切', () {
      final (la, lo) = ll(300, 3);
      final amb = r.match(la, lo, 90, 20)!;
      expect(amb.ambiguous, isTrue);
      final layers = [amb, ...amb.alts];
      final both = c.aheadStacked(r, layers);
      expect([both.best?.cam.id, both.miss], ['fw', 0]); // 中山路 east 50、高架 fw 70 → 取 70
      final c2 = OsmCameras.parse(gz([cam('east', 350, -3, 50, bearing: 90)]))!;
      final one = c2.aheadStacked(r, layers);
      expect([one.best, one.miss, one.seen?.cam.id], [null, 1, 'east']);
    });
    test('區間長度超過 20 km 視為資料錯誤，當定點', () {
      const ok = SpeedCamera('a', 25, 121, 90, 0, 2, 8900, true, '');
      const bad = SpeedCamera('b', 25, 121, 90, 0, 2, 148100, true, '台61線177至168.1公里');
      expect([ok.isSection, bad.isSection], [true, false]);
    });
  });

  group('容許值第三版（2026-12-26）：關閉（僅語音通知）/ 0 / +5 / +10 / +15', () {
    test('選項五種，預設 0', () {
      expect(camTolOptions, [camTolOff, 0, 5, 10, 15]);
      expect(camTolDefault, 0);
    });
    test('+15：速限 100，115 以下不切、120 會切', () {
      expect(approach(114, 100, tol: 15), isNull);
      expect(approach(120, 100, tol: 15), isNotNull);
    });
    /// 僅語音通知：回傳（第一次 active 的距離, 有沒有送過 E2E）
    (int?, bool) alertRun(double kph, int limit, {double sec = 0}) {
      final d = CameraDecider();
      var pos = 700.0;
      double? first;
      var sent = false;
      while (pos > -200 - sec) {
        final v = kph / 3.6;
        pos -= v * .05;
        d.update(.05, pos, v, id: 'a', limitKph: limit, sectionLenM: sec, alertOnly: true);
        if (d.active) first ??= pos;
        if (d.command != null) sent = true;
      }
      return (first?.round(), sent);
    }
    test('僅語音通知：沒超速也會進入（給語音提示），但從不送 E2E', () {
      final (slow, slowSent) = alertRun(60, 100);
      expect(slow, isNotNull);
      expect(slowSent, isFalse);
      // 沒超速：提前距離 = 車速 × 2 秒 ＋ 車速 × 1 秒（60 km/h 約 50 m），扣掉 0.5 秒確認
      expect(slow!, inInclusiveRange(35, 50));
      final (fast, fastSent) = alertRun(150, 100);
      expect(fast, isNotNull);
      expect(fastSent, isFalse);
      expect(fast!, closeTo(CameraDecider.enterM(150 / 3.6, limitKph: 100) - 150 / 3.6 * .5, 5));
      final (_, secSent) = alertRun(60, 70, sec: 1000);
      expect(secSent, isFalse);
    });
    test('設定：舊的 −5 / −10 讀成 0、測試模式變成關閉、不認得的值回到 0', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      Future<int> tolOf(Map<String, Object> init) async {
        SharedPreferences.setMockInitialValues(init);
        final a = ViewerSettings();
        await a.load();
        final t = a.osmCameraTol;
        a.dispose();
        return t;
      }
      expect(await tolOf({}), 0);
      expect(await tolOf({'viewer_osm_camera_tol': -10}), 0);
      expect(await tolOf({'viewer_osm_camera_tol': -5}), 0);
      expect(await tolOf({'viewer_osm_camera_tol': 999}), camTolOff); // 之前選測試模式
      expect(await tolOf({'viewer_osm_camera_tol': 10}), 10);
      expect(await tolOf({'viewer_osm_camera_tol': 7}), 0);
      SharedPreferences.setMockInitialValues({});
      final a = ViewerSettings();
      await a.load();
      a.setOsmCameraTol(camTolOff);
      a.setOsmCameraTol(-5); // 已經不是選項：不存
      expect(a.osmCameraTol, camTolOff);
      final b = ViewerSettings();
      await b.load();
      expect(b.osmCameraTol, camTolOff);
      a.dispose();
      b.dispose();
    });
  });
}
