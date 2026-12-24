// 動態E2E模式-OSM判定：路口號誌 E2E 切換三選一（2026-12-23）
//
// 只管「號誌 / 平交道 / 路口」這一塊；測速照相、彎道照各自的設定，總開關仍是「動態E2E模式-OSM判定」。
//   off    關閉：號誌、平交道、路口都不切 E2E，也不為路口開背景相機（給 comma 的 jn_m 照送）
//   signal 號誌、平交道、路口偵測（原本的行為，預設）：有號誌的路口 / 行人穿越號誌 / 平交道照距離切；
//          沒標號誌的路口開背景相機，兩次看到號誌才算；上下重疊 / 相鄰道路 >= 70 km/h 要相機確認
//   all    全部路口（不做相機偵測）：有號誌的目標＋所有沒標號誌的路口都照距離切 E2E，完全不開背景相機。
//          上下重疊分不出哪一層時不加沒標號誌的路口（避免高架上被橋下巷口觸發）；
//          上下重疊 / 相鄰道路 >= 70 km/h 沒有相機可確認 → 不切（同 comma 端 osm_e2ed 沒相機時的做法）
//
// 設定存在 SharedPreferences 'viewer_osm_signal_mode'（'off' / 'signal' / 'all'）；沒存過 = signal（舊版行為）。
import 'package:opview/services/osm/osm_roads.dart';

enum OsmSignalMode {
  off,
  signal,
  all;

  /// 號誌類目標會切 E2E（不是關閉）
  bool get enabled => this != OsmSignalMode.off;

  /// 全部路口：沒標號誌的路口直接當 E2E 目標、不開相機
  bool get allJunctions => this == OsmSignalMode.all;

  /// 會為路口開背景相機（只有「號誌、平交道、路口偵測」）
  bool get usesCamera => this == OsmSignalMode.signal;

  static const defaultMode = OsmSignalMode.signal;

  /// 設定值 → 模式；沒存過 / 認不得 → 預設（signal，舊版行為）
  static OsmSignalMode parse(String? s) {
    for (final m in OsmSignalMode.values) {
      if (m.name == s) return m;
    }
    return defaultMode;
  }

  /// 設定畫面的選項文字（繁體中文）
  String get label => switch (this) {
        OsmSignalMode.off => '關閉',
        OsmSignalMode.signal => '號誌、平交道、路口偵測（預設）',
        OsmSignalMode.all => '全部路口（不用相機）',
      };

  /// 設定列右邊的簡短文字
  String get short => switch (this) {
        OsmSignalMode.off => '關閉',
        OsmSignalMode.signal => '號誌＋路口偵測',
        OsmSignalMode.all => '全部路口',
      };

  /// 選項文字（英文）
  String get labelEn => switch (this) {
        OsmSignalMode.off => 'Off',
        OsmSignalMode.signal => 'Signals, rail crossings, junction detection (default)',
        OsmSignalMode.all => 'All junctions (no camera)',
      };
}

/// 依模式選 E2E 目標（純函式，方便測試）。
/// [sig]：前方最近的號誌 / 行人穿越號誌 / 平交道；[jn]：前方最近的沒標號誌路口（國道上的已經排除）；
/// [stacked]：上下重疊分不出哪一層。
/// - off：沒有目標
/// - signal：只算 [sig]（沒標號誌的路口交給相機確認）
/// - all：[jn] 比 [sig] 近就用 [jn]；上下重疊時不用 [jn]
RoadAhead? pickE2eTarget(RoadAhead? sig, RoadAhead? jn, {required OsmSignalMode mode, bool stacked = false}) {
  if (!mode.enabled) return null;
  if (mode.allJunctions && !stacked && jn != null && (sig == null || jn.d < sig.d)) return jn;
  return sig;
}

/// 沒標號誌的路口要不要開相機確認（只有 signal 模式；[jn] 比 [sig] 近）
bool junctionNeedsCamera(RoadAhead? sig, RoadAhead? jn, {required OsmSignalMode mode}) =>
    mode.usesCamera && jn != null && (sig == null || jn.d < sig.d);

/// 2026-12-24：預先找好的「下一個」目標（純函式，方便測試）。
/// [cands]：各候選道路（上下重疊時每一層）往前依序找到的號誌 / 路口（[OsmRoads.aheadList]）；
/// [first]：這次選出的目標（[pickE2eTarget]）；[idOf]：同一個路口的識別（有路口中心用中心，否則用號誌點）。
/// 回傳比 [first] 遠、而且不是同一個路口的最近一個；沒有 = null。
/// 規則和 [pickE2eTarget] 一樣：off 沒有；signal 只算號誌類（呼叫端傳號誌類的清單）；all 另含沒標號誌的路口（上下重疊時不算）。
RoadAhead? pickNextE2eTarget(Iterable<RoadAhead> cands, RoadAhead? first, String Function(RoadAhead) idOf,
    {required OsmSignalMode mode, bool stacked = false}) {
  if (!mode.enabled || first == null) return null;
  final firstId = idOf(first);
  RoadAhead? best;
  for (final c in cands) {
    if (c.kind == roadKindJunction && !(mode.allJunctions && !stacked)) continue;
    if (c.d <= first.d || idOf(c) == firstId) continue;
    if (best == null || c.d < best.d) best = c;
  }
  return best;
}
