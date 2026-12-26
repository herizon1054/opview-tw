// 測速照相提前切 E2E（2026-12-16，依使用者：「高速上遇到測速照相，如果車速超過測速照相值，根據車速 110 公里提前 300 公尺、
// 中間插值、50 公里 50 公尺處切換到實驗模式」；同日第二版依使用者：「提前切換的距離請依照台灣駕駛習慣以及 opview 延遲
// 重新計算動態距離，離開的距離也請重新計算，應該要用秒判定，比如 2 秒或 3 秒車速距離」→ 改成下面的動態公式）
//
// 資料：opview-osm 每天發佈到固定 Release「cameras」（scripts/cameras/build_tw_cameras.py）：
//   tw_cameras_summary.json（sha256、size、筆數）→ sha256 和手機上的不同才下載 tw_cameras.json.gz（osm_update.dart）
//   tw_cameras.json.gz：{"schema":1, "cameras":[{id, lat, lon, limit_kph（0 = 未知）, bearing_deg（受拍攝車流的行進方位角，
//     -1 = 雙向 / 未知）, type（1 定點、2 區間）, section_len_m, freeway（國道 / 快速道路）, redlight, road, source, dest_text}]}
// 找前方測速點：比對到的道路（osm_roads.dart RoadMatch）沿行進方向往前走 [OsmCameras.searchM]，
//   每一段線段找 [OsmCameras.nearM] 內的測速點（投影在線段上）：
//   - 有方向（bearing_deg >= 0）：和這段的行進方向差 <= [OsmCameras.headingTolDeg] 才算（對向車道的不算）
//   - 雙向 / 未知方向：都算
//   - 測速點標 freeway（國道 / 快速道路）但這段不是 motorway / trunk（含 _link），而且測速點 [nearM] 內有
//     motorway / trunk → 不算（高架上的測速不讓底下平面道路觸發）
//   - 這段是高架 / 橋（高度層 > 0）但測速點沒標 freeway，而且測速點 [nearM] 內有平面 / 地下道路（高度層 <= 0）
//     → 不算（底下平面道路的測速不讓高架觸發）
//   2026-12-16 用 opview-osm 實際發佈的 tw_cameras.json.gz（2483 筆）驗證後放寬：原本上面兩條不看附近有沒有別的道路，
//     結果 42 支標 freeway 的（台 61 / 68 / 82 線在 OSM 標成 primary 的路段）、73 支在一般橋上的（含所有 OSM 來源的）
//     永遠不會觸發；改成附近真的有另一層道路才排除。「只在國道 / 快速道路」模式下，非 motorway / trunk 的路段
//     也會找標 freeway 的測速點（警政署把台 61 等快速公路標成 freeway）
//   - limit_kph = 0（不知道速限）：改用測速點所在道路的 OSM maxspeed（[CameraAhead.limitKph]、limitFromRoad）；
//     道路也沒標才不算（實際資料 394 支沒速限，全是 OSM 來源，約 230 支補得到）
//   - 區間長度超過 [maxSectionM] 視為資料錯誤，當定點處理（實際資料有一支台 61 線 148.1 km）
//   2026-12-16 第二輪（DTM × 測速審查，依使用者「評估實際台灣環境使用狀況去修，全部都改」）：
//   - 方向：警政署方向只有 8 個方位（0/90/180/270 為主），「南向 / 北向」是路線方向不是羅盤方位
//     （汐五高架南向 29.5K 道路實際往 285°）。30 m 內沒有任何道路和它差 <= [headingTolDeg]
//     → 這支的方向不可信（[OsmCameras.looseBearing]）；有道路對得上的照舊 45°
//     2026-12-25：方向不可信的原本一律當雙向，改成行進方向和它差 > [OsmCameras.looseTolDeg]（110°）的不算（明顯是對向）；
//     兩個方向都在 110° 內（道路和它接近垂直，分不出來）才當雙向。30 m 內（照單行道）沒有任何方向在 110° 內、
//     或地址寫「北孔 / 南孔」（隧道孔名被資料端當成行進方向）→ 維持當雙向（[OsmCameras.looseTol]）
//     實例：台 61 線 177 至 168.1 公里區間測速（北上、方位標 0°），該處北上車道 47.7°，差 48° 剛好超過 45°
//     → 被當雙向，南下（227.7°，差 132°）整段誤切 E2E。汐五高架南向 29.5K（標 180°、道路 285°，差 105°）照樣找得到
//   - 高架提示（[SpeedCamera.upHint]）：地址寫「高架、快速道路、快速公路、快道路」→ 當成高架 / 快速道路上的點
//     （水源快道路沒標 freeway）；「快速路」是桃園、台中的平面路名，不算
//   - 判斷「附近有沒有另一層道路」只算和目前這條路不相連的路（橋頭、上下橋同一條路接續的段不算另一層）
//   - 標 freeway / 高架提示的點：走的是平面一般道路、30 m 內有高架（高度層 > 0）→ 不收
//     （新竹東大高架、左營高架橋在 OSM 是 secondary / primary，底下平面路原本會觸發）
//   - 國道疊國道（五楊 / 汐五高架疊在國 1 平面上，同方向、不相連的 motorway）：地址寫「高架」的只給高架層；
//     標 freeway 但沒寫「高架」的只給平面那層（警政署五楊、汐五的點地址都有寫「高架」）。
//     只看同方向的另一層：一邊在橋上、另一邊在地面的雙向車道（對向）不算重疊
//   - 上下重疊分不出哪一層（[aheadStacked]）：每一層都找得到才當目標，取速限最高的；只有一層有 → 不當目標
//   - 區間測速離開道路（[leftSection]）：名稱 / ref 不同、不是匝道、[sectionNearM] 內沒有區間道路 → 已離開
//   用實際發佈的 2483 支模擬（每支、30 m 內每條路、兩個方向）：找得到的 2111 → 2254 支，只找國道 / 快速道路 307 → 367 支
// 判斷（CameraDecider）：
//   超速容許值（同日第三版依使用者：「測速照相設定加入車速超速誤差值 +10～−10，以 5 為單位，+5 就是可以容許車速高於測速 +5 km」）：
//     觸發速度 = 測速點速限 ＋ 容許值（−10 / −5 / 0 / +5 / +10，預設 0），提前距離公式裡「減到速限」也改成減到觸發速度
//   進入：車速 > 觸發速度，而且距離 <= 提前距離 [CameraDecider.enterM]：
//     提前距離 = 車速 × 延遲 2.0 s ＋ 減到速限的距離（v² − v限²）/（2 × 0.8 m/s²）＋ 速限車速 × 1.0 s（到測速點前已在速限）
//       延遲 2.0 s：GPS 位置未補償的延遲約 0.6 s（OSM_EXP_MODE 實測）＋ tick 0.1 s ＋ 防彈跳 0.5 s ＋ 送出 / HTTP 約 0.1 s
//                   ＋ comma 切實驗模式到開始減速約 0.7 s（估計，未實測）
//       0.8 m/s²：放油門加輕踩煞車的舒適減速（台灣駕駛看到測速告示牌後的習慣：提早慢慢降，不在測速點前急煞）
//     上限：國道 / 快速道路 600 m、一般道路 300 m（道路交通管理處罰條例第 7 條之 2：告示牌在測速點前
//           高速公路 / 快速公路 300～1000 m、一般道路 100～300 m——一般道路超過 300 m 時駕駛還看不到告示牌）
//   維持：進入後維持到通過測速點 [CameraDecider.exitM]（車速 × 3 s，至少 10 m）——中途降到速限以下也不解除。
//     第四版依使用者：「交回是過測速點才交回」→ 通過測速點之前不會因為任何車速條件交回
//     （避免在測速點前來回切換；3 s：部分測速照相通過後才拍車尾、GPS 位置誤差，依使用者「2 秒或 3 秒車速距離」取 3 秒）
//   區間測速（type 2、section_len_m > 0）：起點前照定點判斷；通過起點後，區間內「超過觸發速度就切、
//     降到觸發速度 − 3 km/h 以下就交回」，區間終點後再 [CameraDecider.exitM] 解除
//     （第四版曾改成區間內切了就維持到終點；第五版依使用者「區間測試改回降速交回」改回來）
//   防彈跳：進入 / 解除都要連續 0.5 s（和號誌的 ExpDecider 相同）
//   車速用 comma 的 vEgo（實際車速；儀表顯示通常高 2～5%）
// 和號誌 E2E 共存（osm_exp_service.dart）：任一個要 E2E 就送 'blended'；兩個都不要才交回 comma（null）。
//   測速照相沒有車速上限（號誌 80 / 90 km/h 以上不介入，測速照相照常）
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'package:opview/services/osm/osm_roads.dart';

const tlCamerasFile = 'tw_cameras.json.gz';
/// 手機上的資料資訊（下載時寫入：sha256、size、筆數、產生時間）
const tlCamerasInfoFile = 'tw_cameras.json';

/// 設定「測速照相提前 E2E」：off 關閉、fast 只在國道 / 快速道路（motorway / trunk 含 _link，預設：依「高速上」）、all 所有道路
const camModes = ['off', 'fast', 'all'];
const camModeDefault = 'fast';
/// 設定「超速容許值」（km/h）：觸發速度 = 測速點速限 ＋ 這個值；+5 = 車速比速限高 5 km/h 以上才切
/// 2026-12-17（依使用者「車速改為 -5~+15 以5為單位」）：−5 / 0 / +5 / +10 / +15
/// 2026-12-26（依使用者「測試模式改為關閉（僅語音通知） 0 5 10 15 這五種」）：拿掉 −5，測試模式改名「關閉（僅語音通知）」
const camTolOptions = [camTolOff, 0, 5, 10, 15];
const camTolDefault = 0;
/// 關閉（僅語音通知）：測速照相不切 E2E。原名「測試模式」（2026-12-17，依使用者「追加測試選項不管車速多少就警示 但是不切換e2e」「測速不切換e2e就叫測試模式」）：
/// 不管車速多少，到提前距離就語音提示（同一支只播一次、不受「超過 40 km/h 不播」限制），但不送 E2E 指令
const camTolOff = 999; // 數值沿用測試模式的，之前選測試模式的人會直接變成「關閉」

class SpeedCamera {
  const SpeedCamera(this.id, this.lat, this.lon, this.limitKph, this.bearingDeg, this.type, this.sectionLenM,
      this.freeway, this.road);
  final String id;
  final double lat, lon;
  final int limitKph;
  /// 受拍攝車流的行進方位角（度）；< 0 = 雙向 / 未知
  final double bearingDeg;
  /// 1 定點、2 區間
  final int type;
  final double sectionLenM;
  final bool freeway;
  final String road;

  static final _upRe = RegExp(r'高架|快速道路|快速公路|快道路');
  static final _notUpRe = RegExp(r'橋下|高架下方|底下');
  /// 地址寫明在高架 / 快速道路上（不含「橋下、高架下方、底下」）
  bool get upHint => _upRe.hasMatch(road) && !_notUpRe.hasMatch(road);
  /// 屬於高架 / 快速道路那層：資料標 freeway 或地址寫明
  bool get elevated => freeway || upHint;
  /// 地址寫「高架」（不含「橋下、高架下方、底下」）：國道疊國道時分層用
  bool get viaductHint => road.contains('高架') && !_notUpRe.hasMatch(road);

  /// 區間測速最長幾公尺（超過視為資料錯誤，當定點；台灣最長的區間約 13 km）
  static const maxSectionM = 20000.0;

  bool get isSection => type == 2 && sectionLenM > 0 && sectionLenM <= maxSectionM;

  static SpeedCamera? fromJson(Object? o) {
    if (o is! Map) return null;
    final lat = (o['lat'] as num?)?.toDouble(), lon = (o['lon'] as num?)?.toDouble();
    final id = o['id'];
    if (lat == null || lon == null || !lat.isFinite || !lon.isFinite || id is! String) return null;
    if (lat < 20 || lat > 27.5 || lon < 117.5 || lon > 123) return null;
    return SpeedCamera(id, lat, lon, (o['limit_kph'] as num?)?.toInt() ?? 0, (o['bearing_deg'] as num?)?.toDouble() ?? -1,
        (o['type'] as num?)?.toInt() ?? 1, (o['section_len_m'] as num?)?.toDouble() ?? 0, o['freeway'] == true,
        o['road'] is String ? o['road'] as String : '');
  }
}

/// 前方測速點
class CameraAhead {
  CameraAhead(this.cam, this.d, this.off, this.way, {this.fast = false, int? limitKph, this.looseBearing = false})
      : limitKph = limitKph ?? cam.limitKph;
  /// 方向不可信、用放寬的角度判斷（[OsmCameras.looseBearing]、[OsmCameras.looseTolDeg]）
  final bool looseBearing;
  final SpeedCamera cam;
  /// 用來判斷的速限（km/h）：測速點的 limit_kph；資料沒有（0）時用所在道路的 OSM maxspeed
  final int limitKph;
  /// 速限取自道路 maxspeed（測速點資料沒有速限）
  bool get limitFromRoad => cam.limitKph <= 0;
  /// 沿道路到測速點的距離（m，從比對位置）
  final double d;
  /// 測速點在國道 / 快速道路（motorway / trunk 含 _link，或資料標 freeway）——決定提前距離上限
  final bool fast;
  /// 測速點離道路線形的橫向距離（m，log 用）
  final double off;
  /// 測速點所在的道路
  final int way;
}

class OsmCameras {
  OsmCameras(this.cameras, {this.generatedAt = ''}) {
    for (var i = 0; i < cameras.length; i++) {
      _grid.putIfAbsent(_cell(cameras[i].lat, cameras[i].lon), () => []).add(i);
    }
  }

  final List<SpeedCamera> cameras;
  final String generatedAt;
  final _grid = <int, List<int>>{};
  /// 每支測速點附近有沒有 motorway / trunk、平面 / 地下道路（算一次記下來；換道路資料要用新的 OsmCameras）
  final _near = <int, bool>{};
  /// 方向不可信（30 m 內沒有道路和它差 <= [headingTolDeg]）的測速點
  final _loose = <int, bool>{};
  final _looseTol = <int, double>{};
  OsmRoads? _nearRoads;

  /// 格子約 220 m（0.002°）
  static const _cellDeg = 0.002;
  /// 往前找的距離：要大於提前距離上限（[CameraDecider.capFastM] 600 m），才不會晚發現
  static const searchM = 700.0;
  static const nearM = 30.0;
  static const headingTolDeg = 45.0;
  /// 方向不可信的測速點（[looseBearing]）：行進方向和它差超過這個 = 對向，不算（例外見 [looseTol]）
  static const looseTolDeg = 110.0;
  static const _fastClasses = {0, 1, 8, 9};

  int get length => cameras.length;

  static int _cell(double lat, double lon) => (lat / _cellDeg).floor() * 100000 + (lon / _cellDeg).floor();

  /// gzip 的 JSON → 資料；格式不對 = null
  static OsmCameras? parse(Uint8List gz) {
    try {
      final m = jsonDecode(utf8.decode(gzip.decode(gz)));
      if (m is! Map || m['schema'] != 1 || m['cameras'] is! List) return null;
      final out = <SpeedCamera>[];
      for (final c in m['cameras'] as List) {
        final s = SpeedCamera.fromJson(c);
        if (s != null) out.add(s);
      }
      return OsmCameras(out, generatedAt: m['generated_at'] is String ? m['generated_at'] as String : '');
    } catch (_) {
      return null;
    }
  }

  /// 外部檔案目錄的 tw_cameras.json.gz；沒有 / 格式不對 = null
  static Future<OsmCameras?> load() async {
    try {
      final dir = await getExternalStorageDirectory();
      if (dir == null) return null;
      final f = File('${dir.path}/$tlCamerasFile');
      if (!await f.exists()) return null;
      final path = f.path;
      return await Isolate.run(() => parse(File(path).readAsBytesSync()));
    } catch (e) {
      debugPrint('[opview] 測速照相資料讀取失敗：$e');
      return null;
    }
  }

  static double _angDiff(double a, double b) => ((a - b + 180) % 360 - 180).abs();

  /// 從比對位置 [m] 沿道路往前 [maxM] 內最近的測速點（規則見檔頭）；[fastOnly] = 只找國道 / 快速道路上的
  CameraAhead? ahead(OsmRoads roads, RoadMatch m, {double maxM = searchM, bool fastOnly = false, int maxHops = 10}) {
    CameraAhead? best;
    if (!identical(_nearRoads, roads)) {
      _nearRoads = roads;
      _near.clear();
      _loose.clear();
      _looseTol.clear();
      _stackedCache.clear();
    }
    roads.walkAhead(m, maxM, maxHops, (w, seg, dr, d0, len) {
      if (best != null && d0 > best!.d) return true;
      final fast = _fastClasses.contains(roads.wayClass(w));
      final la1 = roads.ptLat(seg), lo1 = roads.ptLon(seg), la2 = roads.ptLat(seg + 1), lo2 = roads.ptLon(seg + 1);
      final kx = 111320.0 * math.cos(la1 * math.pi / 180);
      const ky = 110540.0;
      final vx = (lo2 - lo1) * kx, vy = (la2 - la1) * ky;
      final l2 = vx * vx + vy * vy;
      final travel = ((math.atan2(vx, vy) * 180 / math.pi) + (dr > 0 ? 0 : 180)) % 360;
      // 線段外框（加 nearM）涵蓋的格子
      final pad = nearM / ky;
      final cy0 = ((math.min(la1, la2) - pad) / _cellDeg).floor(), cy1 = ((math.max(la1, la2) + pad) / _cellDeg).floor();
      final cx0 = ((math.min(lo1, lo2) - pad * 1.1) / _cellDeg).floor(), cx1 = ((math.max(lo1, lo2) + pad * 1.1) / _cellDeg).floor();
      for (var cy = cy0; cy <= cy1; cy++) {
        for (var cx = cx0; cx <= cx1; cx++) {
          for (final i in _grid[cy * 100000 + cx] ?? const <int>[]) {
            final c = cameras[i];
            final elev = c.elevated;
            if (fastOnly && !fast && !elev) continue;
            final lim = c.limitKph > 0 ? c.limitKph : roads.wayMaxspeed(w);
            if (lim <= 0) continue;
            if (!layerOk(i, roads, w, travel)) continue;
            final loose = looseBearing(i, roads);
            if (c.bearingDeg >= 0 && _angDiff(c.bearingDeg, travel) > (loose ? looseTol(i, roads) : headingTolDeg)) continue;
            final px = (c.lon - lo1) * kx, py = (c.lat - la1) * ky;
            final t = l2 == 0 ? 0.0 : ((px * vx + py * vy) / l2).clamp(0.0, 1.0).toDouble();
            final ex = vx * t - px, ey = vy * t - py;
            final off = math.sqrt(ex * ex + ey * ey);
            if (off > nearM) continue;
            final d = d0 + (dr > 0 ? t : 1 - t) * len;
            if (d < 0 || d > maxM) continue; // 已經在後面（剛通過的由服務端保留到通過 10 m）
            if (best == null || d < best!.d) {
              best = CameraAhead(c, d, off, w, fast: fast || elev, limitKph: lim, looseBearing: loose);
            }
          }
        }
      }
      return false;
    });
    return best;
  }

  /// 測速點 [i] 可不可以給道路 [w] 用（上下重疊分層，規則見檔頭）
  bool layerOk(int i, OsmRoads roads, int w, double travel) {
    final c = cameras[i];
    final fast = _fastClasses.contains(roads.wayClass(w));
    final lv = roads.level(w);
    if (c.elevated && !fast) {
      // 標 freeway / 高架提示的點，走的是一般道路：附近有快速道路或高架 → 是那一層的
      if (_nearOther(i, roads, w, _kFast)) return false;
      if (lv <= 0 && _nearOther(i, roads, w, _kUp)) return false;
    }
    if (c.freeway && _motorClasses.contains(roads.wayClass(w))) {
      // 國道疊國道（同方向的另一層 motorway）：寫「高架」的只給高架層，沒寫的只給平面那層
      if (lv <= 0 && c.viaductHint && _stackedMotorway(i, roads, w, travel, true)) return false;
      if (lv > 0 && !c.viaductHint && _stackedMotorway(i, roads, w, travel, false)) return false;
    }
    // 高架 / 橋上：沒標 freeway 也沒寫高架的點，附近有平面 / 地下道路 → 是底下那層的
    if (lv > 0 && !c.elevated && _nearOther(i, roads, w, _kGround)) return false;
    return true;
  }

  static const _kFast = 0, _kUp = 1, _kGround = 2;
  static const _motorClasses = {0, 8};
  final _stackedCache = <int, bool>{};

  /// 測速點 [i] 的 [nearM] 內，有沒有和 [w] 不相連、行進方向和 [travel] 差 <= 30° 的另一層 motorway
  /// （[up]：高度層 > 0；否則 <= 0）
  bool _stackedMotorway(int i, OsmRoads roads, int w, double travel, bool up) {
    final key = ((i * 400000 + w) * 8 + (travel / 45).floor() % 8) * 2 + (up ? 1 : 0);
    final hit = _stackedCache[key];
    if (hit != null) return hit;
    final c = cameras[i];
    var found = false;
    final kx = 111320.0 * math.cos(c.lat * math.pi / 180);
    const ky = 110540.0;
    for (final s in roads.segsNear(c.lat, c.lon)) {
      final w2 = roads.wayOf(s);
      if (w2 == w || !_motorClasses.contains(roads.wayClass(w2))) continue;
      if ((roads.level(w2) > 0) != up || roads.connected(w, w2)) continue;
      final la1 = roads.ptLat(s), lo1 = roads.ptLon(s), la2 = roads.ptLat(s + 1), lo2 = roads.ptLon(s + 1);
      final vx = (lo2 - lo1) * kx, vy = (la2 - la1) * ky, l2 = vx * vx + vy * vy;
      final h = (math.atan2(vx, vy) * 180 / math.pi) % 360;
      final f = roads.wayFlags(w2);
      final sameDir = f & 1 != 0
          ? _angDiff(h, travel) <= 30
          : f & 2 != 0
              ? _angDiff(h + 180, travel) <= 30
              : _angDiff(h, travel) <= 30 || _angDiff(h + 180, travel) <= 30;
      if (!sameDir) continue;
      final px = (c.lon - lo1) * kx, py = (c.lat - la1) * ky;
      final t = l2 == 0 ? 0.0 : ((px * vx + py * vy) / l2).clamp(0.0, 1.0).toDouble();
      final ex = vx * t - px, ey = vy * t - py;
      if (ex * ex + ey * ey <= nearM * nearM) {
        found = true;
        break;
      }
    }
    return _stackedCache[key] = found;
  }

  /// 測速點 [i] 的 [nearM] 內，有沒有和 [w] 不相連的 [kind] 道路：
  /// _kFast motorway / trunk（含 _link）、_kUp 高度層 > 0、_kGround 高度層 <= 0
  bool _nearOther(int i, OsmRoads roads, int w, int kind) {
    final key = (i * 400000 + w) * 8 + kind;
    final hit = _near[key];
    if (hit != null) return hit;
    final c = cameras[i];
    var found = false;
    final kx = 111320.0 * math.cos(c.lat * math.pi / 180);
    const ky = 110540.0;
    for (final s in roads.segsNear(c.lat, c.lon)) {
      final w2 = roads.wayOf(s);
      if (w2 == w) continue;
      final f2 = _fastClasses.contains(roads.wayClass(w2));
      final l2v = roads.level(w2);
      final ok = switch (kind) {
        _kFast => f2,
        _kUp => l2v > 0,
        _ => l2v <= 0,
      };
      if (!ok || roads.connected(w, w2)) continue;
      final la1 = roads.ptLat(s), lo1 = roads.ptLon(s), la2 = roads.ptLat(s + 1), lo2 = roads.ptLon(s + 1);
      final vx = (lo2 - lo1) * kx, vy = (la2 - la1) * ky, l2 = vx * vx + vy * vy;
      final px = (c.lon - lo1) * kx, py = (c.lat - la1) * ky;
      final t = l2 == 0 ? 0.0 : ((px * vx + py * vy) / l2).clamp(0.0, 1.0).toDouble();
      final ex = vx * t - px, ey = vy * t - py;
      if (ex * ex + ey * ey <= nearM * nearM) {
        found = true;
        break;
      }
    }
    return _near[key] = found;
  }

  /// 上下重疊分不出哪一層時（2026-12-16 第二輪）：每一層都往前找；有任何一層找不到 → 不當目標（回傳 best = null，
  /// miss = 找不到的層數、seen = 找到的那支裡最近的，log 用）；每層都有 → 取速限最高的，同速限取最近的。
  /// 台灣的上下層測速點多半只裝在其中一層（五楊高架 / 國1、台61 高架 / 平面、市區高架 / 底下平面路）
  ({CameraAhead? best, int miss, CameraAhead? seen}) aheadStacked(OsmRoads roads, List<RoadMatch> layers,
      {bool fastOnly = false}) {
    CameraAhead? best, seen;
    var miss = 0;
    for (final c in layers) {
      final a = ahead(roads, c, fastOnly: fastOnly);
      if (a == null) {
        miss++;
        continue;
      }
      if (seen == null || a.d < seen.d) seen = a;
      if (best == null || a.limitKph > best.limitKph || (a.limitKph == best.limitKph && a.d < best.d)) best = a;
    }
    return (best: miss > 0 ? null : best, miss: miss, seen: seen);
  }

  /// 兩條路是不是同一條路（2026-12-16 第二輪，區間測速離開道路判斷用）：ref 有交集（台9;台9甲 拆開比），
  /// 或名稱相同。兩條都沒有 ref 也沒有名稱 → 不算相同
  static bool sameRoad(OsmRoads roads, int a, int b) {
    if (a == b) return true;
    final ra = _refs(roads.wayRef(a)), rb = _refs(roads.wayRef(b));
    if (ra.isNotEmpty && rb.isNotEmpty && ra.any(rb.contains)) return true;
    final na = roads.wayName(a).trim(), nb = roads.wayName(b).trim();
    return na.isNotEmpty && na == nb;
  }

  static Set<String> _refs(String r) =>
      r.split(RegExp(r'[;；]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();

  static bool _hasIdent(OsmRoads roads, int w) => roads.wayRef(w).trim().isNotEmpty || roads.wayName(w).trim().isNotEmpty;

  /// 區間測速中，比對到的 [m] 已經離開區間所在的道路 [hostWay]（2026-12-16 第二輪）：
  /// 目前的路有 ref 或名稱而且和區間道路不同、不是匝道（_link）、[sectionNearM] 內也沒有區間道路的路段。
  /// 區間道路沒有 ref 也沒有名稱 → 判斷不了，一律 false（照舊保留到區間終點）
  static bool leftSection(OsmRoads roads, RoadMatch m, int hostWay) {
    if (!_hasIdent(roads, hostWay) || !_hasIdent(roads, m.way)) return false;
    if (roads.wayClass(m.way) >= 8) return false;
    if (sameRoad(roads, m.way, hostWay)) return false;
    final (lat, lon, _) = roads.positionOf(m);
    final kx = 111320.0 * math.cos(lat * math.pi / 180);
    const ky = 110540.0;
    for (final s in roads.segsNear(lat, lon)) {
      final w2 = roads.wayOf(s);
      if (!sameRoad(roads, w2, hostWay)) continue;
      final la1 = roads.ptLat(s), lo1 = roads.ptLon(s), la2 = roads.ptLat(s + 1), lo2 = roads.ptLon(s + 1);
      final vx = (lo2 - lo1) * kx, vy = (la2 - la1) * ky, l2 = vx * vx + vy * vy;
      final px = (lon - lo1) * kx, py = (lat - la1) * ky;
      final t = l2 == 0 ? 0.0 : ((px * vx + py * vy) / l2).clamp(0.0, 1.0).toDouble();
      final ex = vx * t - px, ey = vy * t - py;
      if (ex * ex + ey * ey <= sectionNearM * sectionNearM) return false;
    }
    return true;
  }

  /// [leftSection]：區間道路在這個距離內就當還在區間上（平行側車道、GPS 偏移）
  static const sectionNearM = 40.0;

  static final _boreRe = RegExp(r'[東西南北]孔');

  /// 方向不可信的測速點 [i]：行進方向和它差多少以內才算。一般 [looseTolDeg]；
  /// 隧道孔名（北孔 / 南孔）、或 [nearM] 內照單行道沒有任何方向在 [looseTolDeg] 內 → 180（兩個方向都算）
  double looseTol(int i, OsmRoads roads) {
    final hit = _looseTol[i];
    if (hit != null) return hit;
    final c = cameras[i];
    if (_boreRe.hasMatch(c.road)) return _looseTol[i] = 180;
    final kx = 111320.0 * math.cos(c.lat * math.pi / 180);
    const ky = 110540.0;
    for (final s in roads.segsNear(c.lat, c.lon)) {
      final la1 = roads.ptLat(s), lo1 = roads.ptLon(s), la2 = roads.ptLat(s + 1), lo2 = roads.ptLon(s + 1);
      final vx = (lo2 - lo1) * kx, vy = (la2 - la1) * ky, l2 = vx * vx + vy * vy;
      final px = (c.lon - lo1) * kx, py = (c.lat - la1) * ky;
      final t = l2 == 0 ? 0.0 : ((px * vx + py * vy) / l2).clamp(0.0, 1.0).toDouble();
      final ex = vx * t - px, ey = vy * t - py;
      if (ex * ex + ey * ey > nearM * nearM) continue;
      final h = (math.atan2(vx, vy) * 180 / math.pi) % 360;
      final f = roads.wayFlags(roads.wayOf(s)); // bit0 順向單行、bit1 逆向單行
      if ((f & 2 == 0 && _angDiff(c.bearingDeg, h) <= looseTolDeg) ||
          (f & 1 == 0 && _angDiff(c.bearingDeg, h + 180) <= looseTolDeg)) {
        return _looseTol[i] = looseTolDeg;
      }
    }
    return _looseTol[i] = 180;
  }

  /// 測速點 [i] 的方向不可信：[nearM] 內沒有任何道路（兩個方向）和它的方向差 <= [headingTolDeg]
  bool looseBearing(int i, OsmRoads roads) {
    final hit = _loose[i];
    if (hit != null) return hit;
    final c = cameras[i];
    if (c.bearingDeg < 0) return _loose[i] = false;
    final kx = 111320.0 * math.cos(c.lat * math.pi / 180);
    const ky = 110540.0;
    var anyRoad = false;
    for (final s in roads.segsNear(c.lat, c.lon)) {
      final la1 = roads.ptLat(s), lo1 = roads.ptLon(s), la2 = roads.ptLat(s + 1), lo2 = roads.ptLon(s + 1);
      final vx = (lo2 - lo1) * kx, vy = (la2 - la1) * ky, l2 = vx * vx + vy * vy;
      final px = (c.lon - lo1) * kx, py = (c.lat - la1) * ky;
      final t = l2 == 0 ? 0.0 : ((px * vx + py * vy) / l2).clamp(0.0, 1.0).toDouble();
      final ex = vx * t - px, ey = vy * t - py;
      if (ex * ex + ey * ey > nearM * nearM) continue;
      anyRoad = true;
      final h = (math.atan2(vx, vy) * 180 / math.pi) % 360;
      if (_angDiff(c.bearingDeg, h) <= headingTolDeg || _angDiff(c.bearingDeg, h + 180) <= headingTolDeg) {
        return _loose[i] = false;
      }
    }
    return _loose[i] = anyRoad;
  }
}

/// 測速照相判斷（規則見檔頭）
class CameraDecider {
  /// opview 從「該切」到 comma 開始減速的延遲（s）：GPS 未補償 0.6 ＋ tick 0.1 ＋ 防彈跳 0.5 ＋ 送出 0.1 ＋ comma 切換到減速 0.7（估計）
  static const latencyS = 2.0;
  /// 舒適減速度（m/s²）：放油門加輕踩煞車
  static const decelMps2 = 0.8;
  /// 到測速點前已經在速限的時間（s）：用速限車速算
  static const bufferS = 1.0;
  /// 提前距離上限（m）：國道 / 快速道路、一般道路（告示牌距離，見檔頭）
  static const capFastM = 600.0;
  static const capM = 300.0;
  /// 通過測速點（區間：區間終點）多少秒的車速距離才解除
  static const exitS = 3.0;
  /// 解除距離下限；另外「已經通過這麼遠」就不再新進入
  static const passM = 10.0;
  static const confirmS = 0.5;
  /// 區間內：降到「觸發速度 − 這個」以下才交回
  static const sectionHystKph = 3.0;

  bool active = false;
  bool _pending = false;
  double _pendingT = 0;
  /// 目前維持中的測速點 id
  String? activeId;
  /// log：over（超速）/ under（沒超速）/ far（還沒到提前距離）/ none（前方沒有）/ hold（維持中）/ section（區間內）/ off
  String why = 'none';

  /// 提前距離（m）：[v] m/s；[limitKph] 要減到的速度（觸發速度 = 速限 ＋ 容許值；0 = 不知道：只算延遲和緩衝）；[fast] 國道 / 快速道路（上限 600 m，否則 300 m）
  static double enterM(double v, {int limitKph = 0, bool fast = true}) {
    final vv = math.max(v, 0.0);
    final vl = limitKph > 0 ? math.min(limitKph / 3.6, vv) : vv;
    final d = vv * latencyS + (vv * vv - vl * vl) / (2 * decelMps2) + vl * bufferS;
    return math.min(d, fast ? capFastM : capM);
  }

  /// 離開距離（m）：通過測速點（區間：區間終點）後 [exitS] 秒的車速距離，至少 [passM]
  static double exitM(double v) => math.max(passM, math.max(v, 0.0) * exitS);

  void reset() {
    active = _pending = false;
    activeId = null;
    _pendingT = 0;
    why = 'none';
  }

  /// [d]：到測速點的距離（推算到現在；通過後為負；沒有 = null）；[v]：m/s；[limitKph]：測速點速限；
  /// [sectionLenM]：區間長度（定點 = 0）；[fast]：國道 / 快速道路；[tolKph]：超速容許值（觸發速度 = 速限 ＋ 這個值）；
  /// [enabled]：設定開著；[alertOnly]：關閉（僅語音通知，camTolOff）：不管車速多少都進入（只給語音提示用），[command] 不送 E2E
  void update(double dt, double? d, double v,
      {String? id, int limitKph = 0, double sectionLenM = 0, bool fast = true, int tolKph = 0, bool enabled = true,
       bool alertOnly = false}) {
    this.alertOnly = alertOnly;
    final kph = v * 3.6;
    // 僅語音通知：觸發速度 0（有在動就算），提前距離照「減到速限」算
    final trig = limitKph <= 0 ? 0 : alertOnly ? 0 : math.max(limitKph + tolKph, 1);
    final out = exitM(v);
    final same = active && id != null && id == activeId;
    bool cand;
    if (!enabled) {
      cand = false;
      why = 'off';
    } else if (d == null || limitKph <= 0) {
      cand = false;
      why = 'none';
    } else if (sectionLenM > 0 && d < 0) {
      // 區間內（通過起點後）：超過觸發速度才要（維持中允許降到觸發速度 − 3 km/h；第五版改回）
      cand = d >= -sectionLenM - (same ? out : 0) && kph > trig - (same ? sectionHystKph : 0);
      why = cand ? 'section' : d < -sectionLenM - (same ? out : 0) ? 'passed' : 'under';
    } else if (same) {
      cand = d >= -out;
      why = cand ? 'hold' : 'passed';
    } else if (kph <= trig) {
      cand = false;
      why = 'under';
    } else if (d > enterM(v, limitKph: alertOnly ? limitKph : trig, fast: fast)) {
      cand = false;
      why = 'far';
    } else {
      cand = d >= -passM;
      why = 'over';
    }
    if (cand == _pending) {
      _pendingT += dt;
    } else {
      _pending = cand;
      _pendingT = 0;
    }
    if (_pending != active && _pendingT >= confirmS - 1e-6) active = _pending;
    if (!active) {
      activeId = null;
    } else if (activeId == null || (cand && id != activeId)) {
      activeId = id;
    }
  }

  /// 僅語音通知（不切換 e2e）：active 照常（語音提示用），但不送指令
  bool alertOnly = false;

  String? get command => active && !alertOnly ? 'blended' : null;
}
