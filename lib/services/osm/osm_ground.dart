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
      this.pick, this.why = ''});
  final double? ground, alt, vAcc, bias, above;
  final int biasN, streak;
  /// 'up'（高架）/ 'down'（平面）/ null（不投）
  final String? vote;
  /// 採用的道路（沒採用 = null）
  final int? pick;
  /// 為什麼沒投票 / 沒採用：no_ground / no_alt / vacc / bias / mid / streak / no_layer / ok
  final String why;

  Map<String, Object?> toLog() {
    double? r(double? x) => x == null || !x.isFinite ? null : (x * 10).roundToDouble() / 10;
    return {'gnd': r(ground), 'alt': r(alt), 'vacc': r(vAcc), 'bias': r(bias), 'bias_n': biasN, 'above': r(above),
      'vote': vote, 'streak': streak, if (pick != null) 'pick': pick, 'why': why};
  }
}

class StackHeightResolver {
  static const elevatedM = 5.0;
  static const surfaceM = 2.5;
  static const needVotes = 3;
  static const biasKeep = 120;
  static const biasMinN = 10;
  static const biasMaxMad = 4.0;
  static const biasMaxAge = 600.0;
  static const maxVAccM = 12.0;
  static const voteResetS = 30.0;

  /// (時間 s, GPS 高度 − 地面高)
  final _bias = <(double, double)>[];
  String? _lastVote;
  int _streak = 0;
  double _lastVoteT = -1e9;
  HeightInfo last = const HeightInfo(why: 'idle');

  void reset() {
    _bias.clear();
    _lastVote = null;
    _streak = 0;
    _lastVoteT = -1e9;
    last = const HeightInfo(why: 'idle');
  }

  static bool _altOk(double? alt, double? vAcc) =>
      alt != null && alt.isFinite && alt != 0 && !(vAcc != null && vAcc > maxVAccM);

  /// 偏差（中位數）與筆數；不夠 / 太散 = (null, n)
  (double?, int) bias(double now) {
    _bias.removeWhere((e) => now - e.$1 > biasMaxAge);
    final n = _bias.length;
    if (n < biasMinN) return (null, n);
    final s = [for (final e in _bias) e.$2]..sort();
    final med = s[n ~/ 2];
    final dev = [for (final x in s) (x - med).abs()]..sort();
    if (dev[n ~/ 2] > biasMaxMad) return (null, n);
    return (med, n);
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

  /// 上下重疊分不出來（[m].ambiguous）時投票；連續 [needVotes] 票同一種 → 回傳選定的候選（不是 ambiguous），否則 null
  RoadMatch? resolve(OsmRoads roads, OsmGround g, RoadMatch m, double? alt, double? vAcc, double now) {
    if (!m.ambiguous) return null;
    if (now - _lastVoteT > voteResetS) {
      _lastVote = null;
      _streak = 0;
    }
    final (b, bn) = bias(now);
    // 地面高：DTM 不含橋梁，各層候選取到的地面高幾乎相同；取第一個有值的
    double? gr;
    for (final c in [m, ...m.alts]) {
      gr = g.on(c);
      if (gr != null) break;
    }
    HeightInfo info(String? vote, String why, {double? above, int? pick}) =>
        last = HeightInfo(ground: gr, alt: alt, vAcc: vAcc, bias: b, biasN: bn, above: above, vote: vote, streak: _streak,
            pick: pick, why: why);
    if (gr == null) {
      info(null, 'no_ground');
      return null;
    }
    if (alt == null || !alt.isFinite || alt == 0) {
      info(null, 'no_alt');
      return null;
    }
    if (vAcc != null && vAcc > maxVAccM) {
      info(null, 'vacc');
      return null;
    }
    if (b == null) {
      info(null, 'bias');
      return null;
    }
    final above = alt - gr - b;
    final String? vote = above > elevatedM ? 'up' : above < surfaceM ? 'down' : null;
    if (vote == null) {
      info(null, 'mid', above: above);
      return null;
    }
    _lastVoteT = now;
    if (vote == _lastVote) {
      _streak++;
    } else {
      _lastVote = vote;
      _streak = 1;
    }
    if (_streak < needVotes) {
      info(vote, 'streak', above: above);
      return null;
    }
    final cands = [m, ...m.alts];
    RoadMatch? pick;
    if (vote == 'up') {
      for (final c in cands) {
        if (roads.level(c.way) > 0 && (pick == null || roads.level(c.way) > roads.level(pick.way))) pick = c;
      }
    } else {
      for (final c in cands) {
        if (roads.level(c.way) == 0 && (pick == null || c.score < pick.score)) pick = c;
      }
    }
    if (pick == null) {
      info(vote, 'no_layer', above: above);
      return null;
    }
    info(vote, 'ok', above: above, pick: pick.way);
    return RoadMatch(pick.way, pick.seg, pick.t, pick.dir, pick.d, pick.score, m.margin, m.n,
        stacked: m.stacked, adjacent: m.adjacent);
  }
}
