// 上下重疊道路的高度判斷（2026-12-16，依使用者「將高度 DTM 判定融入重疊道路的條件判斷」）
//
// 資料：opview-osm 每月 Release 的 tw_roads_ground.bin.gz（scripts/ground/build_tw_ground.py，取自 Candy osm_mapd）：
//   'TWGH'、version u16 = 1、pad u16、points u32（= tw_roads 的點數）、roads_sha32（tw_roads.bin.gz SHA-256 前 4 bytes），
//   接著 int16 × points（地面高程 0.1 m；-32768 = 未知）。內政部 20 m DTM 是地表（不含橋梁），所以高架底下取到的是平面道路的高度。
//   檔案沒有、檔頭不對、點數或 roads_sha32 和手機上的 tw_roads.bin.gz 不一致 → 不載入，重疊道路完全照原本的邏輯。
//
// 做法（參考 osm_mapd height.go，Dart 重寫；未逐行對照原始碼）：
//   1. 偏差：手機 GPS 高度是 WGS84 橢球高（台灣大地起伏約 +18～+25 m）、還有接收機偏差 →
//      在「可信的平面路段」（比對可信、不是上下重疊、高度層 0、不是橋 / 隧道、兩端點都有地面高）
//      累積「GPS 高度 − 地面高」，取最近 [biasKeep] 筆（[biasMaxAge] 內）的中位數當偏差。
//      至少 [biasMinN] 筆、而且離散度（MAD）<= [biasMaxMad] 才用。
//   2. 投票：上下重疊分不出哪一層（RoadMatch.ambiguous）時，算「比地面高多少」= GPS 高度 − 地面高 − 偏差：
//      > [elevatedM]（5 m）投高架、< [surfaceM]（2.5 m）投平面，中間不投；GPS 垂直精度差（> [maxVAccM]）不投。
//      同一種票連續 [needVotes]（3）票才採用；票型改變就重新計數。
//   3. 只用來解決分不出來的情況：比對已靠連續性選定（不是 ambiguous）就不動；採用的結果也不當成「可信比對」
//      （不會被連續性鎖住），之後每筆定位繼續投票。高架 = 候選中高度層最高的那條（要 > 0），平面 = 高度層 0 的那條。
//   4. 離開重疊路段 [voteResetS] 秒沒有投票 → 票數歸零（下一段重疊重新計）。
//
// 2026-12-16 第二輪（依使用者「評估實際台灣環境使用狀況去修 全部都改」）：
//   a. 各層各算地面高：DTM 在高架底下取到的是底下平面路的高度，但台灣不少重疊點兩層的投影點不在同一處
//      （台72 24K、台78 13K、台13 24.2K、觀音隧道一帶差 6～7 m；318 支重疊測速點有 19% 差 > 2.5 m）。
//      投平面：高度層 0 的候選裡，挑「GPS 高度 − 偏差 − 自己的地面高」最接近 0 的那條，落在 (−[underM], [surfaceM]) 才投；
//      投高架：比每一條平面候選都高 [surfaceM] 以上，而且（比每一條平面候選都高 > [elevatedM]，
//      或比高架候選自己底下的地面高 > [elevatedM]）才投；
//      （log 的 above 用高度層 0 候選中最高的地面高當基準，沒有平面候選才用高架候選底下的）
//      隧道 / 地下道的候選地面高是山頂 / 地表，不拿來當基準。
//   b. 地下層：有高度層 < 0 或隧道的候選，而且比平面基準低超過 [underM]（4 m，台灣市區地下道多半 5～7 m 深）→ 投地下。
//   c. 偏差保留 [biasKeepS]（1 小時）：五楊高架約 40 km、汐五高架 21 km、台61 長段高架，100 km/h 要 13～24 分鐘，
//      原本 10 分鐘就過期 → 整段高架沒有偏差可用。現在取「最新一筆往前 [biasMaxAge] 內」的樣本算中位數；
//      最新一筆已經超過 [biasMaxAge]（偏差可能漂了）→ 標 stale，門檻放寬為高架 > [elevatedStaleM]、平面 < [surfaceStaleM]。
//   d. 選定後保持：採用一層之後，只要那條路（或接續它的同層道路）還在候選裡、[holdS] 秒內，
//      中間值 / 垂直精度差 / 沒有高度 / 反向票還沒連續 [needVotes] 票都不放掉（why = hold）。
//      原本一票不確定就回到「每層都找」，測速照相會在兩層之間來回換。
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'package:opview/services/osm/osm_roads.dart';

const tlGroundFile = 'tw_roads_ground.bin.gz';
const _noGround = -32768;

class OsmGround {
  OsmGround._(this._h, this.points, this.sha32, this.known);
  final Int16List _h;
  final int points;
  final String sha32;
  /// 有地面高的點數
  final int known;

  /// gzip 檔 → 資料。[roadsSha32]（hex 8 字元）與 [roadsPoints] 要和檔頭一致；不一致 / 格式不對 = (null, 原因)
  static (OsmGround?, String) parse(Uint8List gz, {required String? roadsSha32, required int roadsPoints}) {
    final Uint8List b;
    try {
      b = Uint8List.fromList(gzip.decode(gz));
    } catch (_) {
      return (null, 'gzip');
    }
    if (b.length < 16 || b[0] != 0x54 || b[1] != 0x57 || b[2] != 0x47 || b[3] != 0x48) return (null, 'magic'); // 'TWGH'
    final bd = ByteData.sublistView(b);
    if (bd.getUint16(4, Endian.little) != 1) return (null, 'version');
    final n = bd.getUint32(8, Endian.little);
    final sha = [for (var i = 12; i < 16; i++) b[i].toRadixString(16).padLeft(2, '0')].join();
    if (b.length != 16 + n * 2) return (null, 'size');
    if (n != roadsPoints) return (null, 'points');
    if (roadsSha32 == null || sha != roadsSha32.toLowerCase()) return (null, 'roads_sha');
    final h = Int16List(n);
    var known = 0;
    for (var i = 0; i < n; i++) {
      final v = bd.getInt16(16 + i * 2, Endian.little);
      h[i] = v;
      if (v != _noGround) known++;
    }
    return (OsmGround._(h, n, sha, known), 'ok');
  }

  /// 外部檔案目錄的 tw_roads_ground.bin.gz（[roads] 已載入）；回傳 (資料, 原因)
  static Future<(OsmGround?, String)> load(OsmRoads roads) async {
    try {
      final dir = await getExternalStorageDirectory();
      if (dir == null) return (null, 'no_dir');
      final f = File('${dir.path}/$tlGroundFile');
      if (!await f.exists()) return (null, 'no_file');
      final path = f.path, sha = roads.sha32, n = roads.nPts;
      return await Isolate.run(() => parse(File(path).readAsBytesSync(), roadsSha32: sha, roadsPoints: n));
    } catch (e) {
      debugPrint('[opview] 地面高程讀取失敗：$e');
      return (null, 'error');
    }
  }

  /// 點 [i] 的地面高（m）；未知 = null
  double? at(int i) {
    if (i < 0 || i >= points) return null;
    final v = _h[i];
    return v == _noGround ? null : v / 10;
  }

  /// 比對位置的地面高（線段兩端內插）；任一端未知 = null
  double? on(RoadMatch m) {
    final a = at(m.seg), b = at(m.seg + 1);
    if (a == null || b == null) return null;
    return a + (b - a) * m.t;
  }
}

/// 高度判斷結果（log 用）
class HeightInfo {
  const HeightInfo({this.ground, this.alt, this.vAcc, this.bias, this.biasN = 0, this.above, this.vote, this.streak = 0,
      this.pick, this.why = '', this.stale = false, this.held = false});
  final double? ground, alt, vAcc, bias, above;
  final int biasN, streak;
  /// 'up'（高架）/ 'down'（平面）/ 'under'（地下）/ null（不投）
  final String? vote;
  /// 採用的道路（沒採用 = null）
  final int? pick;
  /// 為什麼沒投票 / 沒採用：no_ground / no_alt / vacc / bias / mid / streak / no_layer / ok / hold
  final String why;
  /// 偏差最新一筆已經超過 [StackHeightResolver.biasMaxAge]（門檻放寬）
  final bool stale;
  /// 這次是保持上一次的選層（沒有新的確定票）
  final bool held;

  Map<String, Object?> toLog() {
    double? r(double? x) => x == null || !x.isFinite ? null : (x * 10).roundToDouble() / 10;
    return {'gnd': r(ground), 'alt': r(alt), 'vacc': r(vAcc), 'bias': r(bias), 'bias_n': biasN, 'above': r(above),
      'vote': vote, 'streak': streak, if (pick != null) 'pick': pick, 'why': why, if (stale) 'stale': true, if (held) 'held': true};
  }
}

class StackHeightResolver {
  static const elevatedM = 5.0;
  static const surfaceM = 2.5;
  /// 偏差過期（stale）時的門檻：台灣手機 GPS 高度偏差 10 分鐘以上可能漂 2～3 m，放寬避免選錯層
  static const elevatedStaleM = 8.0;
  static const surfaceStaleM = 2.0;
  /// 比平面基準低這麼多才投地下（市區地下道多半 5～7 m 深；GPS 在深的地下道常斷訊）
  static const underM = 4.0;
  static const needVotes = 3;
  static const biasKeep = 120;
  static const biasMinN = 10;
  static const biasMaxMad = 4.0;
  /// 算偏差用的樣本：最新一筆往前這麼多秒
  static const biasMaxAge = 600.0;
  /// 偏差樣本最多保留（s）：長高架（五楊 40 km）開完還有偏差可用
  static const biasKeepS = 3600.0;
  static const maxVAccM = 12.0;
  static const voteResetS = 30.0;
  /// 選定一層後最多保持多久沒有確定票（s）：100 km/h 約 830 m；手機定位 1～5 秒一筆，至少有幾筆可以投
  static const holdS = 30.0;

  /// (時間 s, GPS 高度 − 地面高)
  final _bias = <(double, double)>[];
  String? _lastVote;
  int _streak = 0;
  double _lastVoteT = -1e9;
  /// 目前保持的選層：道路、票型、最後確認時間
  int? _holdWay;
  String? _holdVote;
  double _holdT = -1e9;
  HeightInfo last = const HeightInfo(why: 'idle');

  void reset() {
    _bias.clear();
    _lastVote = null;
    _streak = 0;
    _lastVoteT = -1e9;
    _holdWay = null;
    _holdVote = null;
    _holdT = -1e9;
    last = const HeightInfo(why: 'idle');
  }

  static bool _altOk(double? alt, double? vAcc) =>
      alt != null && alt.isFinite && alt != 0 && !(vAcc != null && vAcc > maxVAccM);

  /// 偏差（中位數）、筆數、是否過期；不夠 / 太散 = (null, n, …)
  (double?, int, bool) biasInfo(double now) {
    _bias.removeWhere((e) => now - e.$1 > biasKeepS);
    if (_bias.isEmpty) return (null, 0, false);
    final newest = _bias.last.$1;
    final stale = now - newest > biasMaxAge;
    final s = [for (final e in _bias) if (newest - e.$1 <= biasMaxAge) e.$2]..sort();
    final n = s.length;
    if (n < biasMinN) return (null, n, stale);
    final med = s[n ~/ 2];
    final dev = [for (final x in s) (x - med).abs()]..sort();
    if (dev[n ~/ 2] > biasMaxMad) return (null, n, stale);
    return (med, n, stale);
  }

  /// 偏差（中位數）與筆數（相容舊呼叫）
  (double?, int) bias(double now) {
    final (b, n, _) = biasInfo(now);
    return (b, n);
  }

  /// 可信的平面路段：累積偏差樣本。[m] 是這筆定位的比對結果（已確定不是 ambiguous 才呼叫）
  void observe(OsmRoads roads, OsmGround g, RoadMatch m, double? alt, double? vAcc, double now) {
    if (m.ambiguous || m.stacked > 0 || roads.level(m.way) != 0 || roads.isBridgeOrTunnel(m.way)) return;
    if (!_altOk(alt, vAcc)) return;
    final gr = g.on(m);
    if (gr == null) return;
    _bias.add((now, alt! - gr));
    while (_bias.length > biasKeep) {
      _bias.removeAt(0);
    }
  }

  static bool _under(OsmRoads roads, int w) => roads.level(w) < 0 || roads.isTunnel(w);

  /// 保持中的那一層在這次候選裡的對應：同一條路，或接續它、同一種層（高架 / 平面 / 地下）的路
  RoadMatch? _heldIn(OsmRoads roads, List<RoadMatch> cands, double now) {
    final hw = _holdWay;
    if (hw == null || now - _holdT > holdS) return null;
    for (final c in cands) {
      if (c.way == hw) return c;
    }
    int kind(int w) => _under(roads, w) ? -1 : roads.level(w) > 0 ? 1 : 0;
    final k = kind(hw);
    for (final c in cands) {
      if (kind(c.way) == k && roads.connected(c.way, hw)) return c;
    }
    return null;
  }

  RoadMatch _out(RoadMatch pick, RoadMatch m) =>
      RoadMatch(pick.way, pick.seg, pick.t, pick.dir, pick.d, pick.score, m.margin, m.n, stacked: m.stacked, adjacent: m.adjacent);

  /// 上下重疊分不出來（[m].ambiguous）時投票；連續 [needVotes] 票同一種 → 回傳選定的候選（不是 ambiguous），否則 null。
  /// 已經選定的層在沒有新的確定票時保持（[holdS]）
  RoadMatch? resolve(OsmRoads roads, OsmGround g, RoadMatch m, double? alt, double? vAcc, double now) {
    if (!m.ambiguous) return null;
    if (now - _lastVoteT > voteResetS) {
      _lastVote = null;
      _streak = 0;
    }
    final cands = [m, ...m.alts];
    final (b, bn, stale) = biasInfo(now);
    // 各候選的地面高（隧道 / 地下的不算：DTM 取到的是上方地表）
    final gnd = <int, double>{};
    for (final c in cands) {
      if (_under(roads, c.way)) continue;
      final v = g.on(c);
      if (v != null) gnd[c.way] = v;
    }
    double? ref; // 平面基準：高度層 0 候選中最高的地面高；沒有就用高架候選底下的
    for (final c in cands) {
      final v = gnd[c.way];
      if (v != null && roads.level(c.way) == 0 && (ref == null || v > ref)) ref = v;
    }
    if (ref == null) {
      for (final v in gnd.values) {
        if (ref == null || v > ref) ref = v;
      }
    }
    final held = _heldIn(roads, cands, now);
    HeightInfo info(String? vote, String why, {double? above, int? pick, bool hold = false}) =>
        last = HeightInfo(ground: ref, alt: alt, vAcc: vAcc, bias: b, biasN: bn, above: above, vote: vote, streak: _streak,
            pick: pick, why: why, stale: stale, held: hold);
    RoadMatch? keep(String? vote, String why, {double? above}) {
      if (held != null) {
        info(vote, 'hold', above: above, pick: held.way, hold: true);
        _holdWay = held.way;
        return _out(held, m);
      }
      info(vote, why, above: above);
      return null;
    }
    if (ref == null) return keep(null, 'no_ground');
    if (alt == null || !alt.isFinite || alt == 0) return keep(null, 'no_alt');
    if (vAcc != null && vAcc > maxVAccM) return keep(null, 'vacc');
    if (b == null) return keep(null, 'bias');
    final upM = stale ? elevatedStaleM : elevatedM, downM = stale ? surfaceStaleM : surfaceM;
    final above = alt - ref - b;
    String? vote;
    RoadMatch? pick;
    // 平面：高度層 0 的候選各自比對自己的地面高，取最接近的
    double? bestA, minA;
    for (final c in cands) {
      final v = gnd[c.way];
      if (v == null || roads.level(c.way) != 0) continue;
      final a = alt - v - b;
      if (minA == null || a < minA) minA = a;
      if (bestA == null || a.abs() < bestA.abs()) {
        bestA = a;
        pick = c;
      }
    }
    if (bestA != null && bestA < downM && bestA > -underM) {
      vote = 'down';
    } else {
      pick = null;
      // 高架：比每一條平面候選都高 downM 以上，而且（比每一條平面候選都高 upM 以上，或比高架自己底下的地面高 upM 以上）；
      // 取高度層最高的。沒有平面候選的地面高 → 只看高架自己底下的
      if (minA == null || minA >= downM) {
        for (final c in cands) {
          if (roads.level(c.way) <= 0 || _under(roads, c.way)) continue;
          final a = alt - (gnd[c.way] ?? ref) - b;
          if ((a > upM || (minA != null && minA > upM)) && (pick == null || roads.level(c.way) > roads.level(pick.way))) pick = c;
        }
        if (pick != null) vote = 'up';
      }
      if (vote == null && above < -underM) {
        for (final c in cands) {
          if (_under(roads, c.way) && (pick == null || roads.level(c.way) < roads.level(pick.way))) pick = c;
        }
        if (pick != null) vote = 'under';
      }
    }
    if (vote == null) return keep(null, 'mid', above: above);
    _lastVoteT = now;
    if (vote == _lastVote) {
      _streak++;
    } else {
      _lastVote = vote;
      _streak = 1;
    }
    if (pick == null) return keep(vote, 'no_layer', above: above);
    // 保持中的層和這票同一種 → 直接更新（不必再等三票）
    if (held != null && vote == _holdVote) {
      _holdWay = pick.way;
      _holdT = now;
      info(vote, 'ok', above: above, pick: pick.way);
      return _out(pick, m);
    }
    if (_streak < needVotes) return keep(vote, 'streak', above: above);
    _holdWay = pick.way;
    _holdVote = vote;
    _holdT = now;
    info(vote, 'ok', above: above, pick: pick.way);
    return _out(pick, m);
  }
}
