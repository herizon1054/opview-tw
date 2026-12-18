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
//
// 2026-12-16 第三輪（依使用者「讀的到就拿來用在高度跟導航判定 也一併紀錄」「可以加入gps自動學習補償嗎?」選 2）：
//   e. 氣壓計（baro.dart）：手機有氣壓計時，可信平面路段另外累積「氣壓高度 − 地面高」當氣壓偏差（天氣 / 海平面氣壓差 / 感測器偏差），
//      取最新一筆往前 [baroBiasAge]（10 分鐘）的中位數，至少 [baroBiasMinN] 筆、MAD <= [baroBiasMaxMad]；
//      氣壓漂移自動校正：樣本跨 5 分鐘以上時，用最近 30 分鐘「新的一半 − 舊的一半」的中位數差估漂移速度
//      （上限 ±[baroMaxDriftMps]，約 ±7 m/h），長高架上沒有新樣本時偏差照漂移速度往後推；
//      最新一筆超過 [baroStaleS]（20 分鐘）就不用氣壓絕對高度（推太久不可靠）。
//      投票順序（每筆定位只投一票，前面的投不出來才換下一個）：
//        ① 氣壓絕對高度：比地面高 > [baroUpM]（4 m）高架、< [baroDownM]（2 m）平面、< −[underM] 地下（氣壓相對精度約 0.3 m，
//           誤差主要來自 DTM 與偏差，門檻比 GPS 窄）
//        ② GPS 高度（原本的做法，5 / 2.5 m；偏差過期 8 / 2 m）
//        ③ 氣壓 15 秒變化：前兩種都在灰色地帶 / 沒有時，15 秒內爬升 > [baroD15M]（3.5 m）投高架、下降 > 3.5 m 投平面
//           （上下匝道那幾秒；之後由「選定後保持」維持）
//      沒有氣壓計 → 只有 ②，和原本完全一樣。HeightInfo.src 記錄是哪一種投的（baro / gps / gps_learn / d15）
//   f. GPS 高度偏差的跨行程學習（osm_learn.dart）：這趟樣本不夠時，用呼叫端給的 learnedBias（0.1° 格子保存的值），
//      門檻用「偏差過期」那組（8 / 2 m）；這趟自己的偏差可用後就不再用學習值。
//
// 2026-12-17（依使用者「Gps高度就不要拿來用了」）：GPS 高度不再投票選層（[StackHeightResolver.useGpsAlt] 預設 false）。
//   原因：12/16 實車 log 手機 GPS 高度約 2/3 的行駛時間 20～120 秒不變，各手機差異也大。
//   ② 那一票照樣算出來，只記錄（HeightInfo.gpsVote → log 的 gps_vote、above），不採用；偏差樣本照樣累積（記錄用）。
//   現在會投票的只剩 ① 氣壓絕對高度、③ 氣壓 15 秒變化（手機有氣壓計才有）；都沒有 → 不投票（why = gps_off / mid），
//   保持中的層照舊（hold），沒有保持就維持「每層都找」（上下重疊）。
//
// 2026-12-17（依使用者「用 comma 俯仰算出的「15 秒內升降超過 3.5 m」來補這一票 照做並推送跑 ci」）：
//   ④ comma 俯仰 15 秒變化：前面都投不出來時，慣導（ins_service.dart heightD15，comma 俯仰 × 車速）15 秒內爬升 > [poseD15M]（3.5 m）
//      投高架、下降 > 3.5 m 投平面；和 ③ 一樣要同時有平面與高架候選、連 [needVotes] 票、選定後保持 [holdS]。
//      沒訂到姿態 / 姿態斷了 / 慣導重置 / 歷史不到 12 秒 / 窗內有姿態不可用 → 不投（記錄 p_why）。
//      設定 [StackHeightResolver.usePoseD15]（預設開）。記錄：exp.height 的 p_d15、p_why，投出來時 src = pose。
//
// 2026-12-18（依使用者「依照你建議的去修改程式並推ci」，見 opview慣導記錄分析_20261218.md 第 3、4 節）：
//   12/17 晚、12/18 早的記錄：comma 俯仰有約 +1.05° 偏差，平面路 15 秒「爬升」平均 +3.4～3.6 m，高速時原始 |d15| > 3.5 m 佔 94～100%，
//   ④ 一旦遇到分不出的上下重疊，多半會投錯成高架（這兩趟 ambiguous 從沒為 true，所以還沒出事）。
//   現在傳進來的 [poseD15] 改成 osm_exp_service 扣掉學到的俯仰偏差與地面高變化之後的值（osm_learn.dart PitchBiasLearner），
//   偏差還沒學到 → poseWhy = no_bias（不投）。修正後回放誤觸發剩 0.7～2.1%，但還沒在真正分不出的上下層實車確認過，
//   所以 [usePoseD15] 預設改成關：值照樣算、照樣記（p_d15、p_why = off），確認方向對了再打開。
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
      this.pick, this.why = '', this.stale = false, this.held = false, this.src, this.learned = false,
      this.baro, this.bBias, this.bBiasN = 0, this.bAbove, this.bDrift, this.bStale = false, this.d15, this.posErr, this.gpsVote,
      this.pD15, this.pWhy});
  /// comma 俯仰 15 秒變化（m）與原因（ok / no_pose / no_init / stale / short / pose_bad / off；呼叫端沒給 = null）
  final double? pD15;
  final String? pWhy;
  /// GPS 高度算出來的票（只記錄，[StackHeightResolver.useGpsAlt] = false 時不採用）：up / down / under / null
  final String? gpsVote;
  final double? ground, alt, vAcc, bias, above;
  /// GPS 和 EKF 預測位置差多少（m；沒有資料 = null）。超過 [StackHeightResolver.maxPosErrM] 不投票
  final double? posErr;
  /// 這票是誰投的：baro（氣壓絕對高度）/ gps / gps_learn（GPS ＋ 學習偏差）/ d15（氣壓 15 秒變化）/ pose（comma 俯仰 15 秒變化）/ null
  final String? src;
  /// GPS 偏差用的是跨行程學習值
  final bool learned;
  /// 氣壓高度、氣壓偏差、筆數、比地面高多少、漂移（m/s）、偏差過期、15 秒變化
  final double? baro, bBias, bAbove, bDrift, d15;
  final int bBiasN;
  final bool bStale;
  final int biasN, streak;
  /// 'up'（高架）/ 'down'（平面）/ 'under'（地下）/ null（不投）
  final String? vote;
  /// 採用的道路（沒採用 = null）
  final int? pick;
  /// 為什麼沒投票 / 沒採用：pos_err / no_ground / no_alt / vacc / bias / mid / gps_off / streak / no_layer / ok / hold
  final String why;
  /// 偏差最新一筆已經超過 [StackHeightResolver.biasMaxAge]（門檻放寬）
  final bool stale;
  /// 這次是保持上一次的選層（沒有新的確定票）
  final bool held;

  Map<String, Object?> toLog() {
    double? r(double? x) => x == null || !x.isFinite ? null : (x * 10).roundToDouble() / 10;
    return {'gnd': r(ground), 'alt': r(alt), 'vacc': r(vAcc), 'bias': r(bias), 'bias_n': biasN, 'above': r(above),
      'vote': vote, 'streak': streak, if (pick != null) 'pick': pick, 'why': why, if (stale) 'stale': true, if (held) 'held': true,
      if (src != null) 'src': src, if (learned) 'learn': true, if (posErr != null) 'pos_err': r(posErr),
      if (gpsVote != null) 'gps_vote': gpsVote,
      if (pWhy != null) ...{'p_d15': r(pD15), 'p_why': pWhy},
      if (baro != null) ...{
        'baro': r(baro), 'b_bias': r(bBias), 'b_n': bBiasN, 'b_above': r(bAbove),
        if (bDrift != null) 'b_drift_mh': r(bDrift! * 3600), if (bStale) 'b_stale': true, 'd15': r(d15),
      }};
  }
}

class StackHeightResolver {
  /// [useGpsAlt]：GPS 高度要不要投票（2026-12-17 起預設不用，見檔頭）
  StackHeightResolver({this.useGpsAlt = false, this.usePoseD15 = false});
  final bool useGpsAlt;
  /// [usePoseD15]：comma 俯仰 15 秒變化要不要投票（2026-12-17 預設開；2026-12-18 改預設關，等扣偏差後的值實車確認，見檔頭）
  final bool usePoseD15;
  /// ④ comma 俯仰 15 秒變化的門檻（m），和氣壓 15 秒變化同一個值
  static const poseD15M = 3.5;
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
  /// 2026-12-17（移植 osm_mapd height.go MaxPosErrM）：GPS 和 EKF 預測差超過這麼多 = 定位在跳，這筆不投票選層
  /// （已經選定的層照常保持；連續票數不歸零也不累加）
  static const maxPosErrM = 25.0;
  // 氣壓計（2026-12-16 第三輪）
  static const baroUpM = 4.0;
  static const baroDownM = 2.0;
  static const baroD15M = 3.5;
  static const baroBiasAge = 600.0;
  static const baroBiasMinN = 5;
  static const baroBiasMaxMad = 1.5;
  static const baroKeep = 600;
  /// 漂移估計：樣本最少跨幾秒、用最近多久的樣本
  static const baroDriftMinSpanS = 300.0;
  static const baroDriftWindowS = 1800.0;
  /// 漂移速度上限（m/s；約 7 m/h ≈ 0.85 hPa/h，鋒面過境的量級）
  static const baroMaxDriftMps = 0.002;
  /// 氣壓偏差最新一筆超過這麼久就不用氣壓絕對高度
  static const baroStaleS = 1200.0;

  /// (時間 s, 氣壓高度 − 地面高)
  final _bBias = <(double, double)>[];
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
    _bBias.clear();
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

  /// 氣壓偏差：(偏差 m（已照漂移推到 [now]）, 筆數, 過期, 漂移 m/s)。不夠 / 太散 / 太久 = (null, …)
  (double?, int, bool, double?) baroBiasInfo(double now) {
    _bBias.removeWhere((e) => now - e.$1 > biasKeepS);
    if (_bBias.isEmpty) return (null, 0, false, null);
    final newest = _bBias.last.$1;
    final stale = now - newest > baroStaleS;
    final recent = [for (final e in _bBias) if (newest - e.$1 <= baroBiasAge) e];
    final n = recent.length;
    if (n < baroBiasMinN) return (null, n, stale, null);
    final v = [for (final e in recent) e.$2]..sort();
    final med = v[n ~/ 2];
    final dev = [for (final x in v) (x - med).abs()]..sort();
    if (dev[n ~/ 2] > baroBiasMaxMad) return (null, n, stale, null);
    // 漂移：最近 30 分鐘的樣本分新舊兩半，中位數差 ÷ 中位時間差
    double? drift;
    final win = [for (final e in _bBias) if (newest - e.$1 <= baroDriftWindowS) e];
    if (win.length >= 2 * baroBiasMinN && win.last.$1 - win.first.$1 >= baroDriftMinSpanS) {
      final half = win.length ~/ 2;
      double medOf(List<(double, double)> xs, int i) {
        final s = [for (final e in xs) i == 0 ? e.$1 : e.$2]..sort();
        return s[s.length ~/ 2];
      }
      final a = win.sublist(0, half), b = win.sublist(half);
      final dt = medOf(b, 0) - medOf(a, 0);
      if (dt > 60) drift = ((medOf(b, 1) - medOf(a, 1)) / dt).clamp(-baroMaxDriftMps, baroMaxDriftMps).toDouble();
    }
    final tMed = ([for (final e in recent) e.$1]..sort())[n ~/ 2];
    final ext = (now - tMed).clamp(0.0, baroStaleS);
    final bias = med + (drift ?? 0) * ext;
    if (stale) return (null, n, true, drift);
    return (bias, n, false, drift);
  }

  /// 可信的平面路段：累積偏差樣本。[m] 是這筆定位的比對結果（已確定不是 ambiguous 才呼叫）；
  /// [baroH] = 氣壓高度（沒有氣壓計 / 沒有新資料 = null）
  void observe(OsmRoads roads, OsmGround g, RoadMatch m, double? alt, double? vAcc, double now, {double? baroH}) {
    if (m.ambiguous || m.stacked > 0 || roads.level(m.way) != 0 || roads.isBridgeOrTunnel(m.way)) return;
    final gr = g.on(m);
    if (gr == null) return;
    if (baroH != null && baroH.isFinite) {
      _bBias.add((now, baroH - gr));
      while (_bBias.length > baroKeep) {
        _bBias.removeAt(0);
      }
    }
    if (!_altOk(alt, vAcc)) return;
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

  /// 一種高度來源投一票：[h] 高度、[b] 偏差、[upM] / [downM] 門檻。回傳 (票, 選的候選, 比平面基準高多少)
  (String?, RoadMatch?, double) _vote(OsmRoads roads, List<RoadMatch> cands, Map<int, double> gnd, double ref,
      double h, double b, double upM, double downM) {
    final above = h - ref - b;
    String? vote;
    RoadMatch? pick;
    // 平面：高度層 0 的候選各自比對自己的地面高，取最接近的
    double? bestA, minA;
    for (final c in cands) {
      final v = gnd[c.way];
      if (v == null || roads.level(c.way) != 0) continue;
      final a = h - v - b;
      if (minA == null || a < minA) minA = a;
      if (bestA == null || a.abs() < bestA.abs()) {
        bestA = a;
        pick = c;
      }
    }
    if (bestA != null && bestA < downM && bestA > -underM) return ('down', pick, above);
    pick = null;
    // 高架：比每一條平面候選都高 downM 以上，而且（比每一條平面候選都高 upM 以上，或比高架自己底下的地面高 upM 以上）；
    // 取高度層最高的。沒有平面候選的地面高 → 只看高架自己底下的
    if (minA == null || minA >= downM) {
      for (final c in cands) {
        if (roads.level(c.way) <= 0 || _under(roads, c.way)) continue;
        final a = h - (gnd[c.way] ?? ref) - b;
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
    return (vote, vote == null ? null : pick, above);
  }

  /// 15 秒變化投票用的候選：(最高的高架候選, 地面高最高的平面候選)；隧道 / 地下不算
  (RoadMatch?, RoadMatch?) _rampCands(OsmRoads roads, List<RoadMatch> cands, Map<int, double> gnd) {
    RoadMatch? up, down;
    for (final c in cands) {
      final lv = roads.level(c.way);
      if (lv > 0 && !_under(roads, c.way) && (up == null || lv > roads.level(up.way))) up = c;
      if (lv == 0 && !_under(roads, c.way)) {
        final gv = gnd[c.way];
        // 平面候選有多條時取地面高最高的那條（離高架最近的那層平面）
        if (down == null || (gv != null && (gnd[down.way] == null || gv > gnd[down.way]!))) down = c;
      }
    }
    return (up, down);
  }

  /// 上下重疊分不出來（[m].ambiguous）時投票；連續 [needVotes] 票同一種 → 回傳選定的候選（不是 ambiguous），否則 null。
  /// 已經選定的層在沒有新的確定票時保持（[holdS]）。
  /// [baroH] / [baroD15]：氣壓高度與 15 秒變化（沒有氣壓計 = null）；[learnedBias]：跨行程學習的 GPS 偏差（這趟樣本不夠時用）
  /// [posErr]：GPS 和 EKF 預測位置的距離（m；沒有 = null，不擋）
  /// [poseD15] / [poseWhy]：comma 俯仰 15 秒變化與原因（InsService.heightD15；只有 why = ok 才投）
  RoadMatch? resolve(OsmRoads roads, OsmGround g, RoadMatch m, double? alt, double? vAcc, double now,
      {double? baroH, double? baroD15, double? learnedBias, double? posErr, double? poseD15, String? poseWhy}) {
    final pWhy = poseWhy == null ? null : (usePoseD15 ? poseWhy : 'off');
    if (!m.ambiguous) return null;
    if (now - _lastVoteT > voteResetS) {
      _lastVote = null;
      _streak = 0;
    }
    final cands = [m, ...m.alts];
    var (b, bn, stale) = biasInfo(now);
    var learned = false;
    if (b == null && learnedBias != null && learnedBias.isFinite) {
      b = learnedBias;
      learned = true;
    }
    final hasBaro = baroH != null && baroH.isFinite;
    final (bb, bbn, bStale, bDrift) = hasBaro ? baroBiasInfo(now) : (null, 0, false, null);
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
    double? above, bAbove;
    String? src, gpsVote;
    HeightInfo info(String? vote, String why, {int? pick, bool hold = false}) =>
        last = HeightInfo(ground: ref, alt: alt, vAcc: vAcc, bias: b, biasN: bn, above: above, vote: vote, streak: _streak,
            pick: pick, why: why, stale: stale || learned, held: hold, src: src, learned: learned,
            baro: hasBaro ? baroH : null, bBias: bb, bBiasN: bbn, bAbove: bAbove, bDrift: bDrift, bStale: bStale,
            d15: hasBaro ? baroD15 : null, posErr: posErr != null && posErr.isFinite ? posErr : null, gpsVote: gpsVote,
            pD15: poseD15 != null && poseD15.isFinite ? poseD15 : null, pWhy: pWhy);
    RoadMatch? keep(String? vote, String why) {
      if (held != null) {
        info(vote, 'hold', pick: held.way, hold: true);
        _holdWay = held.way;
        return _out(held, m);
      }
      info(vote, why);
      return null;
    }
    // 定位在跳（osm_mapd decideUpper：PositionError > MaxPosErrM → 不判斷）：這筆不投票，保持中的層照舊
    if (posErr != null && posErr.isFinite && posErr > maxPosErrM) return keep(null, 'pos_err');
    if (ref == null) return keep(null, 'no_ground');
    String? vote;
    RoadMatch? pick;
    // ① 氣壓絕對高度
    if (hasBaro && bb != null) {
      final r = _vote(roads, cands, gnd, ref, baroH, bb, baroUpM, baroDownM);
      bAbove = r.$3;
      if (r.$1 != null) {
        (vote, pick) = (r.$1, r.$2);
        src = 'baro';
      }
    }
    // ② GPS 高度（學習偏差 → 門檻放寬）。2026-12-17 起預設只記錄（useGpsAlt = false），不投票
    String gpsWhy = '';
    if (vote == null) {
      if (alt == null || !alt.isFinite || alt == 0) {
        gpsWhy = 'no_alt';
      } else if (vAcc != null && vAcc > maxVAccM) {
        gpsWhy = 'vacc';
      } else if (b == null) {
        gpsWhy = 'bias';
      } else {
        final loose = stale || learned;
        final r = _vote(roads, cands, gnd, ref, alt, b, loose ? elevatedStaleM : elevatedM, loose ? surfaceStaleM : surfaceM);
        above = r.$3;
        gpsVote = r.$1;
        gpsWhy = useGpsAlt ? 'mid' : 'gps_off';
        if (r.$1 != null && useGpsAlt) {
          (vote, pick) = (r.$1, r.$2);
          src = learned ? 'gps_learn' : 'gps';
        }
      }
    }
    // ③ 氣壓 15 秒變化（上下匝道那幾秒）：要同時有平面與高架候選
    if (vote == null && hasBaro && baroD15 != null && baroD15.isFinite && baroD15.abs() > baroD15M) {
      final (up, down) = _rampCands(roads, cands, gnd);
      if (up != null && down != null) {
        vote = baroD15 > 0 ? 'up' : 'down';
        pick = baroD15 > 0 ? up : down;
        src = 'd15';
      }
    }
    // ④ comma 俯仰 15 秒變化（2026-12-17）：條件同 ③，姿態要可用（why = ok）
    if (vote == null && pWhy == 'ok' && poseD15 != null && poseD15.isFinite && poseD15.abs() > poseD15M) {
      final (up, down) = _rampCands(roads, cands, gnd);
      if (up != null && down != null) {
        vote = poseD15 > 0 ? 'up' : 'down';
        pick = poseD15 > 0 ? up : down;
        src = 'pose';
      }
    }
    if (vote == null) {
      // 沒有任何一種投得出來：原因照 GPS 那條（氣壓在灰色地帶也算 mid）
      final why = bAbove != null && (gpsWhy == '' || gpsWhy == 'no_alt' || gpsWhy == 'vacc' || gpsWhy == 'bias' || gpsWhy == 'gps_off')
          ? 'mid' : !useGpsAlt ? 'gps_off' : gpsWhy;
      return keep(null, why.isEmpty ? 'mid' : why);
    }
    _lastVoteT = now;
    if (vote == _lastVote) {
      _streak++;
    } else {
      _lastVote = vote;
      _streak = 1;
    }
    if (pick == null) return keep(vote, 'no_layer');
    // 保持中的層和這票同一種 → 直接更新（不必再等三票）
    if (held != null && vote == _holdVote) {
      _holdWay = pick.way;
      _holdT = now;
      info(vote, 'ok', pick: pick.way);
      return _out(pick, m);
    }
    if (_streak < needVotes) return keep(vote, 'streak');
    _holdWay = pick.way;
    _holdVote = vote;
    _holdT = now;
    info(vote, 'ok', pick: pick.way);
    return _out(pick, m);
  }
}
