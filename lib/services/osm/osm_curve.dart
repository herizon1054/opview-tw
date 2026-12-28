// 移植自 opview-tw newmain（d2bca3b，2026-12-28），算法與常數完全相同；和中國道路資料有關的差異寫在 osm_exp_service.dart 開頭
// 彎道建議車速與急彎前切 E2E（2026-12-17，移植 Candy0707/osm_mapd internal/matcher/upcoming.go）
//
// 曲率（和 osm_mapd 相同）：
//   沿比對到的道路往前展開路徑（接路規則照 opview [OsmRoads.walkAhead]：同名 < 60°、其他 < 45°，最多接 12 條路；
//   osm_mapd 是 < 75° 加路名 / 道路等級加權，見下方刻意分歧），每 1 m 線性內插取點（算到 550 m），
//   每點用前後各 10 m（跨距 20 m）三點算有號 Menger 曲率 k = 2 × 外積 / (a·b·c)（正 = 左彎，夾在 ±0.2；
//   任一邊 < 0.5 m 當 0；osm_mapd resampledCurvature / geo.SignedMengerCurvature）。
//   刻意分歧（2026-12-17，依使用者「用1和0.35g推ci」）：弦長隨車速加長 [OsmCurve.chordFor]：70 km/h 以下 ±10 m（和 osm_mapd 一樣），
//     70～90 km/h 線性加長到 ±50 m，90 km/h 以上 ±50 m。osm_mapd 固定 ±10 m，高速公路主線 OSM 畫線的 7～10° 折點
//     會量成半徑 55～90 m 的「急彎」而誤切；弦長拉長後折點量成半徑 200 m 以上或側向加速度不到門檻，
//     真的圓弧（弧長 > 2 × 弦長）量到的半徑不變，匝道環道照樣切。前方 [弦長] m 內量不到曲率（高速時提前距離遠大於這段）
//   目前曲率 = 第 [弦長] m 那點；700 m 內（2026-12-19 前 500 m）|k| 最大的點 → 建議過彎車速 √(2.0 / |k|)（|k| > 0.0025、半徑 < 400 m 才算；
//   上限 min(道路速限, 144 km/h)；osm_mapd computeCurvatureAndTurnSpeed，側向加速度預設 2.0 m/s²）。
//
// 急彎前切 E2E（opview 自己的判斷，osm_mapd 只把建議車速交給 sunnypilot 的速度控制、不切模式）：見 [CurveDecider]
//
// 2026-12-18（依使用者「依照你建議的去修改程式並推ci」）：OSM 折點過濾（[CurveDecider] _isJog，刻意分歧，osm_mapd 沒有）。
//   12/18 早國3 龍井交流道附近兩次誤切（08:10:55 32 m/s、08:32:58 29 m/s，各 blended 約 13 / 16 秒），重新查證後原因
//   不是路徑預測走進匝道（walkAhead 一直在主線：11513 → 102662 → 34638、34637 → 34640 → 102663），
//   而是主線橋頭 / 橋尾 60 m 左右的短 way 畫線左偏又偏回（實際車頭只轉 1～2°），50 m 弦長量成半徑 190 / 153 m。
//   高速公路 / 快速道路主線、70 km/h 以上：彎道前後各延伸 2 倍弦長算淨轉角，淨轉角 < 6° 而且這個彎轉不到 25° → 不算彎。
import 'dart:math' as math;

import 'osm_roads.dart';

class OsmCurve {
  /// 重取樣間距、弦長（m）（osm_mapd curvResampleM / curvChordM）
  static const resampleM = 1.0;
  static const chordM = 10.0;
  /// 弦長隨車速加長（刻意分歧，見檔頭）：[chordLowKph] 以下 [chordM]，到 [chordHighKph] 線性加長到 [chordMaxM]
  static const chordLowKph = 70.0;
  static const chordHighKph = 90.0;
  static const chordMaxM = 50.0;

  /// 車速 [vMps]（m/s）用的弦長（m，取整數）
  static double chordFor(double vMps) {
    final kph = vMps.isFinite ? vMps * 3.6 : 0.0;
    if (kph <= chordLowKph) return chordM;
    if (kph >= chordHighKph) return chordMaxM;
    return (chordM + (chordMaxM - chordM) * (kph - chordLowKph) / (chordHighKph - chordLowKph)).roundToDouble();
  }
  /// 曲率算到多遠（m）、找最急彎到多遠（m）
  /// 2026-12-19：550 / 500 → 760 / 700（「長」上限 600 m ＋ 延遲距離，看得到才切得到；calcM = profileM ＋ 最長弦長 50 m ＋ 10 m）
  static const calcM = 760.0;
  static const profileM = 700.0;
  /// 顯著彎道門檻（|k|，半徑 400 m）
  static const sigK = 0.0025;
  /// 目標側向加速度（m/s²）、建議車速上限（m/s，144 km/h）
  static const latAccel = 2.0;
  static const capMps = 40.0;
  /// 最多接幾條路（osm_mapd traceUpcomingPath 12 段；2026-12-19 改 24：看 700 m，國道橋段常切成幾十 m 的短 way）
  static const maxHops = 24;
  /// 地球半徑（m，osm_mapd geo.EarthRadiusM）
  static const earthR = 6371008.8;

  /// 有號 Menger 曲率（1/m；正 = 左彎 / 逆時針；osm_mapd geo.SignedMengerCurvature，以 P2 為原點的局部平面座標）
  static double signedMenger(double lat1, double lon1, double lat2, double lon2, double lat3, double lon3) {
    final c2 = math.cos(lat2 * math.pi / 180);
    double x(double lon) => (lon - lon2) * math.pi / 180 * earthR * c2;
    double y(double lat) => (lat - lat2) * math.pi / 180 * earthR;
    final x1 = x(lon1), y1 = y(lat1), x3 = x(lon3), y3 = y(lat3);
    final a = math.sqrt(x1 * x1 + y1 * y1);
    final b = math.sqrt(x3 * x3 + y3 * y3);
    final c = math.sqrt((x3 - x1) * (x3 - x1) + (y3 - y1) * (y3 - y1));
    if (a < .5 || b < .5 || c < .5) return 0;
    final cross = (-x1) * y3 - (-y1) * x3;
    return (2 * cross / (a * b * c)).clamp(-.2, .2).toDouble();
  }

  /// 建議過彎車速（m/s；osm_mapd geo.CurveTargetSpeedMPS）
  static double turnSpeed(double absK, {double cap = capMps}) {
    if (absK < 1e-4) return cap;
    return math.min(math.sqrt(latAccel / absK), cap);
  }

  /// 從 [m] 沿路往前的路徑點（緯度, 經度, 距離 m）；第一點是 [m] 本身（距離 0）
  static List<(double, double, double)> samplePath(OsmRoads roads, RoadMatch m, {double maxM = calcM + 10}) {
    final (la0, lo0, _) = roads.positionOf(m);
    final out = <(double, double, double)>[(la0, lo0, 0)];
    roads.walkAhead(m, maxM, maxHops, (w, seg, dr, d0, len) {
      final end = dr > 0 ? seg + 1 : seg;
      final d = d0 + len;
      if (d > out.last.$3 + .2) out.add((roads.ptLat(end), roads.ptLon(end), d));
      return d >= maxM;
    });
    return out;
  }

  /// 每 [resampleM] 一點的曲率（osm_mapd resampledCurvature）；路徑不到 3 m → 空
  static List<double> resampled(List<(double, double, double)> s, {double chord = chordM}) {
    if (s.length < 2) return const [];
    final total = math.min(s.last.$3, calcM);
    final n = (total / resampleM).floor() + 1;
    if (n < 3) return const [];
    final lat = List<double>.filled(n, 0), lon = List<double>.filled(n, 0);
    var j = 0;
    for (var i = 0; i < n; i++) {
      final d = i * resampleM;
      while (j < s.length - 2 && s[j + 1].$3 < d) {
        j++;
      }
      final a = s[j], b = s[j + 1];
      final t = b.$3 > a.$3 ? ((d - a.$3) / (b.$3 - a.$3)).clamp(0.0, 1.0).toDouble() : 0.0;
      lat[i] = a.$1 + (b.$1 - a.$1) * t;
      lon[i] = a.$2 + (b.$2 - a.$2) * t;
    }
    final h = (chord / resampleM).round();
    return [
      for (var i = 0; i < n; i++)
        i >= h && i < n - h ? signedMenger(lat[i - h], lon[i - h], lat[i], lon[i], lat[i + h], lon[i + h]) : 0.0,
    ];
  }

  /// 前方曲率與建議過彎車速；比對不到 / 路太短 → null；[chord] 弦長（m，[chordFor]）
  static CurveInfo? analyze(OsmRoads roads, RoadMatch m, {double chord = chordM}) {
    final path = samplePath(roads, m);
    final k = resampled(path, chord: chord);
    if (k.isEmpty) return null;
    final h = (chord / resampleM).round();
    final cur = k.length > h ? k[h] : 0.0;
    var maxAbs = 0.0, maxSigned = 0.0, maxD = 0.0;
    for (var i = 0; i < k.length; i++) {
      final d = i * resampleM;
      if (d <= profileM && k[i].abs() > maxAbs) {
        maxAbs = k[i].abs();
        maxSigned = k[i];
        maxD = d;
      }
    }
    final lim = roads.wayMaxspeed(m.way);
    double? tsl;
    if (maxAbs > sigK) {
      final cap = lim > 0 && lim / 3.6 < capMps ? lim / 3.6 : capMps;
      tsl = turnSpeed(maxAbs, cap: cap);
    }
    final cls = roads.wayClass(m.way);
    return CurveInfo(curK: cur, maxK: maxSigned, maxD: maxD, tslMps: tsl, pathM: path.last.$3, k: k, limitKph: lim, chordM: chord,
        fastRoad: cls == 0 || cls == 1);
  }
}

class CurveInfo {
  const CurveInfo({required this.curK, required this.maxK, required this.maxD, required this.tslMps,
      required this.pathM, required this.k, this.limitKph = 0, this.chordM = OsmCurve.chordM, this.fastRoad = false});
  /// 目前曲率（第 [chordM] m；1/m，正 = 左彎）
  final double curK;
  /// [OsmCurve.profileM]（700 m）內最急的曲率（有號）與距離（m）
  final double maxK, maxD;
  /// 建議過彎車速（m/s；|k| <= 0.0025 = null）
  final double? tslMps;
  /// 展開的路徑長（m）
  final double pathM;
  /// 每 1 m 的曲率（第 i 個 = 前方 i m）
  final List<double> k;
  /// 目前道路速限（km/h；0 = 不知道）
  final int limitKph;
  /// 這次用的弦長（m）
  final double chordM;
  /// 目前在高速公路 / 快速道路主線（道路等級 0 / 1；2026-12-18 折點過濾只在這種路上用）
  final bool fastRoad;
}

/// 急彎點（[CurveDecider] 用）：在里程 [odo]（m）、曲率 [k]、建議車速 [vt]（m/s，不受速限限制）
class CurvePt {
  const CurvePt(this.odo, this.k, this.vt);
  final double odo, k, vt;
}

/// 急彎前切 E2E（2026-12-17，opview 自己的判斷）
///   急彎（2026-12-17 第三版，依使用者「彎道很急、車速又太快就提前切」）：
///     一個彎 = 同方向、|k| >= [OsmCurve.sigK]（半徑 400 m 內）連成的一段；整段轉角 Σ|k|·1 m >= [minTurnDeg]（6°）才算彎，
///     彎裡半徑 <= [sharpR]（200 m，|k| >= 0.005）的點都拿來判斷（最急那點的建議車速最低，最先觸發）
///     （OSM 畫線的小折點通常只轉 1～4°：±10 m 弦長下 3° 折角的尖峰也有 |k| ≈ 0.005，所以用轉角濾掉）
///     刻意分歧：第一、二版是「|k| >= 0.005 連續 15 m 以上」，那是看彎多長不是多急，
///       瑞竹路、建國路橋上下這種轉 7～11° 的短彎都被擋掉；使用者要求改看急度
///   進入（2026-12-17 第三版，依使用者「先換側向 g」）：用地圖曲率和目前車速預估的側向加速度 v² × |k|
///     超過 [latAccelMax]（[latAccelMaxG] 0.35 g × 9.80665 ≈ 3.43 m/s²），而且距離 <= 進入距離
///     （第一、二版是「車速比建議車速 √(2.0 / |k|) 快 5 km/h」，換算約 2.3～2.7 m/s²，隨半徑變；改成一個 g 門檻比較好懂、好調；使用者先定 2.5 m/s²、改 2.0 m/s²，再定 0.3 g、試過 0.25 g，2026-12-17 改回 0.3 g，同日改 0.35 g 並加長高速弦長）
///     提前距離照舊用建議車速 √(2.0 / |k|) 算（門檻只決定切不切）
///     預估值不是量到的 g：量到的要進彎才有，那時已經來不及提前切
///     進入距離 = 車速 × [latencyS] 2 s ＋ (v² − vt²) / (2 × [decelMps2] 0.8)，上限 [capM] 400 m（和測速照相同一套算法，沒有緩衝秒數）
///     2026-12-19 起改成「延遲距離 ＋ 比例 × 預留距離」，見 [curveDistParams] 上方說明
///   維持：進入後維持到通過「符合條件的最遠那點」[passM]（10 m）；中途減速也不解除；彎道還沒過、車速還高 → 一路延長
///   解除：通過、設定關、上下重疊分不出哪一層（[block]）→ 交回 comma
///   防彈跳：進入 / 解除都要連續 [confirmS]（0.5 s）
/// 設定「彎道提前 E2E 距離」（2026-12-17 第二版）：off 關閉（預設）、short 短、mid 中（第一版的算法）、long 長
const curveDistOptions = ['off', 'short', 'mid', 'long'];
const curveDistDefault = 'off';

/// 各距離選項（2026-12-19，依使用者「彎道前e2e距離似乎短中長被延遲影響很大 目前長距離會被延遲影響到跟短距離一樣
/// 幫我按比例重新設定並納入延遲計算」）：
///   提前距離 = 車速 × 延遲秒數 ＋ min(比例 × 預留距離, 上限)
///   預留距離 = 車速 × [CurveDecider.reactS] 1 s ＋ (v² − vt²) / (2 × [CurveDecider.decelMps2] 0.8)（= 舊版「中」扣掉 1 秒）
///   延遲秒數（三段相同，另外加，不吃掉比例）= 防彈跳 [CurveDecider.confirmS] 0.5 s ＋ 判斷週期 [CurveDecider.evalS] 0.1 s
///     ＋ 指令送到 comma 的來回時間（實測中位數，還沒量到用 [CurveDecider.rttDefaultS] 0.15 s）＋ comma 反應 [CurveDecider.commaReactS] 0.6 s
///   短 / 中 / 長 = 預留距離 × 0.6 / 1.0 / 1.5，上限 240 / 400 / 600 m（也是 0.6 : 1 : 1.5）
///   舊版：短 1 秒 1.2 m/s² 最多 250 m、中 2 秒 0.8 m/s² 最多 400 m、長 3 秒 0.6 m/s² 最多 500 m。
///   問題：① 長的上限 500 m 剛好等於找急彎的範圍 500 m，90 km/h 以上長和中幾乎一樣遠；
///         ② 防彈跳、送指令、comma 反應這些延遲沒有算進去，三段都被同樣的秒數吃掉，記錄裡實際切換比算的晚約 0.5～1.8 秒。
typedef CurveDistParams = ({double ratio, double capM});
const curveDistParams = <String, CurveDistParams>{
  'short': (ratio: 0.6, capM: 240.0),
  'mid': (ratio: 1.0, capM: 400.0),
  'long': (ratio: 1.5, capM: 600.0),
};

class CurveDecider {
  static const sharpR = 200.0;
  static const sharpK = 1 / sharpR;
  /// 一個彎至少要轉幾度才算（第三版）
  static const minTurnDeg = 6.0;
  /// OSM 折點過濾（2026-12-18）：弦長加長時（> [OsmCurve.chordM]），彎道前後各延伸 [jogExtChords] 倍弦長算「淨轉角」，
  /// 淨轉角 < [minTurnDeg]（或方向相反）而且這個彎本身轉不到 [jogMaxTurnDeg] → 當成 OSM 畫線的折點（左一下右一下），不算彎
  static const jogExtChords = 2.0;
  static const jogMaxTurnDeg = 25.0;
  /// 預估側向加速度門檻：[latAccelMaxG] 0.35 g，換算成 m/s²（× 標準重力 9.80665）≈ 3.43 m/s²；超過就切 E2E
  static const latAccelMaxG = 0.35;
  static const gravity = 9.80665;
  static const latAccelMax = latAccelMaxG * gravity;
  /// 預留距離的反應時間與減速度（2026-12-19；「中」= 舊版扣掉延遲的部分）
  static const reactS = 1.0;
  static const decelMps2 = .8;
  static const passM = 10.0;
  static const confirmS = .5;
  /// 延遲（2026-12-19）：判斷週期（osm_exp_service 每 0.1 s 一次）、送指令來回時間預設、comma 反應
  /// commaReactS = comma 規劃器讀到指令（20 Hz）＋ E2E 開始減速的時間，估計值（opview 收不到 comma 的回報，量不到）
  static const evalS = .1;
  static const rttDefaultS = .15;
  static const rttMaxS = 1.0;
  static const commaReactS = .6;
  /// 延遲秒數（[rttS] = 實測送指令來回時間，null = 用預設）
  static double delayS({double? rttS}) {
    final rtt = rttS == null || !rttS.isFinite ? rttDefaultS : rttS.clamp(0.0, rttMaxS).toDouble();
    return confirmS + evalS + rtt + commaReactS;
  }

  bool active = false;
  bool _pending = false;
  double _pendingT = 0;
  /// 維持到這個里程 ＋ [passM]
  double? holdOdo;
  /// log：over（要切）/ hold（維持中）/ far（還沒到進入距離）/ under（車速不夠快）/ none（前方沒有急彎）/ off / stacked 等
  String why = 'none';
  /// 這次判斷最急迫的點（log、送 comma 用）
  CurvePt? crit;

  /// 預留距離（m，還沒乘比例、不含延遲）
  static double leadM(double v, double vt) {
    final vv = math.max(v, 0.0);
    return vv * reactS + math.max(0.0, vv * vv - vt * vt) / (2 * decelMps2);
  }

  /// 延遲距離（m）：車速 × [delayS]
  static double delayM(double v, {double? rttS}) => math.max(v, 0.0) * delayS(rttS: rttS);

  /// 提前距離（m）：[v] 車速、[vt] 建議過彎車速（m/s）；[dist] 距離選項（short / mid / long，其他當 mid）；
  /// [rttS] 送指令來回時間（秒，null = 預設）。= 延遲距離 ＋ min(比例 × 預留距離, 上限)
  static double enterM(double v, double vt, {String dist = 'mid', double? rttS}) {
    final pr = curveDistParams[dist] ?? curveDistParams['mid']!;
    return delayM(v, rttS: rttS) + math.min(pr.ratio * leadM(v, vt), pr.capM);
  }

  /// 用地圖曲率 [k]（1/m）和車速 [v]（m/s）預估的側向加速度（m/s²）
  static double latAccel(double v, double k) => v * v * k.abs();

  void reset() {
    active = _pending = false;
    _pendingT = 0;
    holdOdo = null;
    crit = null;
    why = 'none';
  }

  /// 從曲率陣列挑出急彎點（第三版）：同號、|k| >= [OsmCurve.sigK] 連成一段，整段轉角 >= [minTurnDeg]，
  /// 取段內 |k| >= [sharpK] 的點；[odo0] = 陣列第 0 點的里程
  static List<CurvePt> sharpPoints(CurveInfo info, double odo0) {
    final k = info.k;
    final out = <CurvePt>[];
    final minTurn = minTurnDeg * math.pi / 180;
    var i = 0;
    while (i < k.length) {
      if (k[i].abs() < OsmCurve.sigK || i * OsmCurve.resampleM > OsmCurve.profileM) {
        i++;
        continue;
      }
      var j = i;
      var turn = k[i].abs() * OsmCurve.resampleM;
      while (j + 1 < k.length && k[j + 1].abs() >= OsmCurve.sigK && k[j + 1].sign == k[i].sign) {
        j++;
        turn += k[j].abs() * OsmCurve.resampleM;
      }
      if (turn >= minTurn - 1e-9 && !_isJog(info, i, j, turn)) {
        for (var p = i; p <= j; p++) {
          if (p * OsmCurve.resampleM > OsmCurve.profileM) break;
          if (k[p].abs() < sharpK) continue;
          out.add(CurvePt(odo0 + p * OsmCurve.resampleM, k[p], OsmCurve.turnSpeed(k[p].abs())));
        }
      }
      i = j + 1;
    }
    return out;
  }

  /// OSM 折點（2026-12-18，依使用者「依照你建議的去修改程式並推ci」）：國3 龍井交流道附近兩次誤切（12/18 早 08:10:55、08:32:58）
  /// 不是路徑走進匝道，而是主線在橋頭 / 橋尾有一段 60 m 左右的短 way，OSM 畫線左偏 10～19° 又偏回來
  /// （way 102662 航向 46.7°、前後 36.7° / 約 37°；way 34640 航向 231.6°、前後 212.6° / 218.1°），實際車頭只轉 1～2°，
  /// 50 m 弦長量成半徑 190 m / 153 m。真的彎前後延伸兩倍弦長，淨轉角還是整個彎的角度；折點左右抵消，淨轉角接近 0。
  /// 只在高速公路 / 快速道路主線（[CurveInfo.fastRoad]）、弦長加長時（70 km/h 以上）用，市區 ±10 m 弦長、一般道路、匝道照舊；
  /// 轉 [jogMaxTurnDeg]（25°）以上的彎不過濾。限制原因：只看地圖分不出「很短的真 S 彎」和「畫線折點」，
  /// 山路的 S 彎（各轉 30°、半徑 120 m）在 50 m 弦長下也會左右抵消；高速公路主線沒有這種彎
  static bool _isJog(CurveInfo info, int i, int j, double turn) {
    if (!info.fastRoad || info.chordM <= OsmCurve.chordM + 1e-9) return false;
    if (turn >= jogMaxTurnDeg * math.pi / 180) return false;
    final k = info.k;
    final ext = (info.chordM * jogExtChords / OsmCurve.resampleM).round();
    final a = math.max(0, i - ext), b = math.min(k.length - 1, j + ext);
    var net = 0.0;
    for (var p = a; p <= b; p++) {
      net += k[p] * OsmCurve.resampleM;
    }
    final sgn = k[i].sign;
    return net * sgn < minTurnDeg * math.pi / 180;
  }

  /// [odo]：現在里程；[v]：m/s；[pts]：急彎點（[sharpPoints]）；[dist]：距離選項（off = 關閉）；[block]：不判斷的原因（null = 照常）
  void update(double dt, double odo, double v, List<CurvePt> pts, {String dist = 'mid', String? block, double? rttS}) {
    var cand = false;
    crit = null;
    if (dist == 'off' || !curveDistParams.containsKey(dist)) {
      why = 'off';
    } else if (block != null) {
      why = block;
    } else {
      CurvePt? best;
      var bestNeed = -double.infinity;
      double? far;
      var anyFast = false;
      for (final p in pts) {
        final r = p.odo - odo;
        if (r < -passM) continue;
        if (latAccel(v, p.k) <= latAccelMax) continue;
        anyFast = true;
        final need = enterM(v, p.vt, dist: dist, rttS: rttS) - r;
        if (need >= 0) {
          cand = true;
          if (far == null || p.odo > far) far = p.odo;
        }
        if (need > bestNeed) {
          bestNeed = need;
          best = p;
        }
      }
      crit = best;
      if (cand) {
        why = 'over';
        holdOdo = holdOdo == null ? far : math.max(holdOdo!, far!);
      } else if (active && holdOdo != null && odo <= holdOdo! + passM) {
        cand = true;
        why = 'hold';
      } else {
        why = pts.isEmpty ? 'none' : anyFast ? 'far' : 'under';
      }
    }
    if (cand == _pending) {
      _pendingT += dt;
    } else {
      _pending = cand;
      _pendingT = 0;
    }
    if (_pending != active && _pendingT >= confirmS - 1e-6) active = _pending;
    if (!active && !cand) holdOdo = null;
  }

  String? get command => active ? 'blended' : null;
}
