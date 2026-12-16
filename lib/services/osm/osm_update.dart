// OSM 號誌 / 道路資料自動更新（2026-12-07；2026-12-08 起只給「動態E2E模式-OSM判定」用）
//
// 資料由 GitHub repo（預設 herizon1054/opview-osm，設定可改）的 Actions 每月產生並發佈成 Release：
//   https://github.com/<repo>/releases/latest/download/tw_signals.json   更新資訊（OSM 時間、筆數、大小、SHA-256）
//   https://github.com/<repo>/releases/latest/download/tw_signals.bin    資料
// 流程：
//   1. 讀 tw_signals.json，OSM 時間比手機上的資料新才下載（[force] 也一樣要比較新；只是不受 7 天間隔限制）
//   2. 下載 .bin → 驗證：大小、SHA-256、檔頭（TWSG / 版本 / 筆數 / 長度）、和 json 的筆數一致
//   3. 寫到外部檔案目錄的暫存檔再改名成 tw_signals.bin（下載或驗證失敗不會蓋掉舊資料）
//   4. 通知 OSM 實驗模式服務下次啟動時重新載入（行駛中不換資料）
// 2026-12-08：tw_signals.json 有 roads 欄位時，一併下載道路資料 tw_roads.bin.gz（動態E2E模式-OSM判定用）：
//   手機上沒有、或 OSM 時間比較新才下載；驗證大小、SHA-256、解壓後檔頭與各段長度；旁邊存 tw_roads.json 記錄 OSM 時間
// 打開 App（2026-12-08 依使用者）：「動態E2E模式-OSM判定」開著時，打開 App 10 秒後與每次回到前景自動檢查並下載
//   （距離上次檢查至少 6 小時；手機上沒有道路資料時不受限）——功能關著不下載（道路資料數十 MB，別的 opview 使用者用不到）
// 自動檢查：OSM 實驗模式啟動時，距離上次檢查超過 7 天才檢查（背景）；手機上還沒有道路資料時啟動就檢查；設定頁可手動「立即檢查」
// 2026-12-16：
//   地面高程 tw_roads_ground.bin.gz（tw_signals.json 的 ground 欄位：file、size、sha256、points、roads_sha32）：
//     ground.roads_sha32 要等於同一版 roads.sha256 前 8 個 hex 才下載；手機上沒有或 sha256 不同才下載；驗證大小、SHA-256、
//     檔頭（TWGH / 版本 / 點數 / roads_sha32）。載入時再和手機上的 tw_roads.bin.gz 比一次（osm_ground.dart），不一致就不用
//   測速照相 tw_cameras.json.gz（固定 Release「cameras」，每天更新）：
//     https://github.com/<repo>/releases/download/cameras/tw_cameras_summary.json 的 sha256 和手機上的不同才下載；
//     驗證大小、SHA-256、內容（osm_cameras.dart OsmCameras.parse）。「測速照相提前 E2E」關閉時不下載
//   check() 先檢查號誌 / 道路 / 地面高程，再檢查測速照相，結果合併成一行
// 資料授權：ODbL 1.0，© OpenStreetMap contributors（關於 → 開源授權）
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:opview/services/osm/osm_cameras.dart';
import 'package:opview/services/osm/osm_ground.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/osm/osm_signals.dart';

/// 預設更新來源（帳號/repo）；設定頁「號誌資料」可改
const tlOsmRepoDefault = 'herizon1054/opview-osm';
const tlOsmAutoInterval = Duration(days: 7);
/// 打開 App / 回到前景時，距離上次檢查至少這麼久才再檢查
const tlOsmOpenInterval = Duration(hours: 6);
const _maxBytes = 32 * 1024 * 1024;
const _maxRoadsBytes = 256 * 1024 * 1024;
const tlRoadsInfoFile = 'tw_roads.json';
const _maxGroundBytes = 64 * 1024 * 1024;
const _maxCamerasBytes = 16 * 1024 * 1024;
/// 地面高程資訊（下載時寫：sha256、size、points、roads_sha32、known）
const tlGroundInfoFile = 'tw_roads_ground.json';
const _prefLastCheck = 'tl_osm_last_check_ms';
const _prefLastResult = 'tl_osm_last_result';

final _repoRe = RegExp(r'^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$');
bool tlOsmRepoValid(String r) => _repoRe.hasMatch(r.trim());

class OsmUpdater {
  OsmUpdater._();
  static final instance = OsmUpdater._();

  /// 設定頁顯示：目前資料＋上次檢查結果
  final status = ValueNotifier<String>('');
  bool _busy = false;
  bool get busy => _busy;
  bool _roadsTried = false;
  /// 號誌資料更新成功時呼叫
  VoidCallback? onUpdated;
  /// 道路資料更新成功時呼叫（OSM 實驗模式服務：下次啟動重新載入）
  VoidCallback? onRoadsUpdated;
  /// 2026-12-16：測速照相要不要下載（設定「測速照相提前 E2E」不是 off）
  bool camerasWanted = true;
  http.Client Function() clientFactory = http.Client.new;

  /// 重新整理狀態文字（不連網）
  Future<void> refresh() async {
    // 設定頁一打開就會呼叫：任何失敗（測試環境沒有外掛等）都不能丟出例外
    SharedPreferences? p;
    TlDataInfo? info;
    try {
      p = await SharedPreferences.getInstance();
    } catch (_) {}
    try {
      info = await OsmSignals.peek();
    } catch (_) {}
    final last = p?.getInt(_prefLastCheck);
    final res = p?.getString(_prefLastResult);
    Map<String, Object?>? roads;
    try {
      roads = await roadsLocal();
    } catch (_) {}
    Map<String, Object?>? ground, cams;
    try {
      ground = await _localInfo(tlGroundInfoFile, tlGroundFile);
      cams = await _localInfo(tlCamerasInfoFile, tlCamerasFile);
    } catch (_) {}
    status.value = [
      info == null ? '手機上沒有號誌資料' : '目前：OSM ${_day(info.osmAt)}，${info.count} 筆（${info.source}）',
      roads == null ? '手機上沒有道路資料（動態E2E模式用，檢查更新時下載）'
          : '道路資料：OSM ${_day(DateTime.fromMillisecondsSinceEpoch(((roads['osm_time'] as num?) ?? 0).toInt() * 1000))}，'
            '${roads['ways']} 條、路口中心 ${roads['centers']} 個（${((roads['size'] as num?) ?? 0) ~/ 1048576} MB）',
      if (roads != null) ground == null ? '地面高程：沒有（高架 / 平面重疊只靠連續性判斷）'
          : '地面高程：${ground['known']}/${ground['points']} 個道路點',
      cams == null ? '測速照相：沒有' : '測速照相：${cams['cameras']} 筆（${cams['generated_at'] ?? ''}）',
      if (last != null) '上次檢查 ${_day(DateTime.fromMillisecondsSinceEpoch(last), time: true)}${res == null ? '' : '：$res'}',
    ].join('\n');
  }

  /// 距離上次檢查超過 [tlOsmAutoInterval] 才檢查（背景）
  /// 打開 App / 回到前景（app.dart）：功能開著才檢查；至少隔 [tlOsmOpenInterval]，手機上沒有道路資料時不受限
  Future<void> appOpenCheck({required bool enabled, required String repo}) async {
    if (!enabled || _busy || !tlOsmRepoValid(repo)) return;
    try {
      final p = await SharedPreferences.getInstance();
      final last = p.getInt(_prefLastCheck);
      var due = last == null || DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(last)) >= tlOsmOpenInterval;
      if (!due) due = await roadsLocal() == null;
      if (!due) return;
      debugPrint('[opview] OSM 資料：打開 App 自動檢查更新');
      await refresh();
      await check(repo);
    } catch (e) {
      debugPrint('[opview] OSM 資料：自動檢查失敗：$e');
    }
  }

  Future<void> maybeCheck(String repo) async {
    if (!tlOsmRepoValid(repo)) return;
    final p = await SharedPreferences.getInstance();
    final last = p.getInt(_prefLastCheck);
    var due = last == null || DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(last)) >= tlOsmAutoInterval;
    // 手機上還沒有道路資料：這次 App 執行期間先檢查一次（不受 7 天限制）
    if (!due && !_roadsTried) {
      _roadsTried = true;
      try {
        due = await roadsLocal() == null;
      } catch (_) {}
    }
    if (!due) return;
    await check(repo);
  }

  /// 檢查並更新；回傳結果文字
  Future<String> check(String repo) async {
    if (_busy) return '檢查中';
    repo = repo.trim();
    if (!tlOsmRepoValid(repo)) return _finish('更新來源格式不對（要像 帳號/repo）', save: false);
    _busy = true;
    status.value = '檢查更新中…';
    final client = clientFactory();
    try {
      final main = await _checkMain(client, repo);
      final cam = camerasWanted ? await _cameras(client, repo) : null;
      return await _finish(cam == null ? main : '$main；$cam');
    } finally {
      client.close();
      _busy = false;
    }
  }

  /// 號誌 / 道路 / 地面高程；回傳結果文字（不丟例外）
  Future<String> _checkMain(http.Client client, String repo) async {
    try {
      final base = 'https://github.com/$repo/releases/latest/download';
      final r = await client.get(Uri.parse('$base/tw_signals.json')).timeout(const Duration(seconds: 15));
      if (r.statusCode == 404) return ('來源還沒有任何版本（repo 不存在、是私有的、或 Actions 還沒跑過）');
      if (r.statusCode != 200) return ('檢查失敗：HTTP ${r.statusCode}');
      final m = jsonDecode(utf8.decode(r.bodyBytes));
      if (m is! Map) return ('更新資訊格式不對');
      final osmTime = (m['osm_time'] as num?)?.toInt();
      final count = (m['count'] as num?)?.toInt();
      final size = (m['size'] as num?)?.toInt();
      final sha = m['sha256'];
      if (m['format'] != 1 || osmTime == null || count == null || size == null || sha is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha) || size != 20 + count * 12 || size > _maxBytes) {
        return ('更新資訊格式不對（format ${m['format']}）');
      }
      final remoteAt = DateTime.fromMillisecondsSinceEpoch(osmTime * 1000);
      var roadsMsg = m['roads'] is Map ? await _roads(client, base, Map<String, Object?>.from(m['roads'] as Map), osmTime) : null;
      if (m['roads'] is Map && m['ground'] is Map) {
        final g = await _ground(client, base, Map<String, Object?>.from(m['ground'] as Map),
            (m['roads'] as Map)['sha256'] as String?);
        if (g != null) roadsMsg = roadsMsg == null ? g : '$roadsMsg；$g';
      }
      final cur = await OsmSignals.peek();
      if (cur != null && !remoteAt.isAfter(cur.osmAt)) {
        return ('號誌已是最新（OSM ${_day(cur.osmAt)}）${roadsMsg == null ? '' : '；$roadsMsg'}');
      }

      status.value = '下載號誌資料 OSM ${_day(remoteAt)}（${(size / 1024).round()} KB）…';
      final b = await client.get(Uri.parse('$base/tw_signals.bin')).timeout(const Duration(seconds: 120));
      if (b.statusCode != 200) return ('下載失敗：HTTP ${b.statusCode}');
      final bytes = b.bodyBytes;
      if (bytes.length != size) return ('下載不完整（${bytes.length} / $size bytes），保留舊資料');
      if (sha256.convert(bytes).toString() != sha) return ('檔案驗證失敗（SHA-256 不符），保留舊資料');
      final info = TlDataInfo.fromHeader(bytes, bytes.length, '外部檔案');
      if (info == null || info.count != count) return ('檔案格式不對，保留舊資料');

      final dir = await getExternalStorageDirectory();
      if (dir == null) return ('找不到 App 外部檔案目錄');
      final tmp = File('${dir.path}/$tlSignalsFile.download');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename('${dir.path}/$tlSignalsFile');
      onUpdated?.call();
      return ('已更新到 OSM ${_day(remoteAt)}（${info.count} 筆），下次進入道路畫面生效${roadsMsg == null ? '' : '；$roadsMsg'}');
    } on TimeoutException {
      return '逾時，請確認網路';
    } catch (e) {
      return '失敗：$e';
    }
  }

  /// 手機上的道路資料資訊（下載時存的 tw_roads.json；檔案不在就是 null）
  static Future<Map<String, Object?>?> roadsLocal() async {
    final dir = await getExternalStorageDirectory();
    if (dir == null) return null;
    final f = File('${dir.path}/$tlRoadsFile'), j = File('${dir.path}/$tlRoadsInfoFile');
    if (!await f.exists() || !await j.exists()) return null;
    final m = jsonDecode(await j.readAsString());
    return m is Map ? Map<String, Object?>.from(m) : null;
  }

  /// 下載道路資料；回傳結果文字（不丟例外）
  Future<String> _roads(http.Client client, String base, Map<String, Object?> r, int osmTime) async {
    try {
      final size = (r['size'] as num?)?.toInt(), sha = r['sha256'], file = r['file'];
      if (r['format'] != 1 || file != tlRoadsFile || size == null || size <= 0 || size > _maxRoadsBytes ||
          sha is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) {
        return '道路資料更新資訊格式不對（format ${r['format']}）';
      }
      final local = await roadsLocal();
      if (local != null && ((local['osm_time'] as num?) ?? 0) >= osmTime && local['sha256'] == sha) return '道路資料已是最新';
      status.value = '下載道路資料（${(size / 1048576).toStringAsFixed(1)} MB）…';
      final b = await client.get(Uri.parse('$base/$tlRoadsFile')).timeout(const Duration(seconds: 600));
      if (b.statusCode != 200) return '道路資料下載失敗：HTTP ${b.statusCode}';
      final bytes = b.bodyBytes;
      if (bytes.length != size) return '道路資料下載不完整（${bytes.length} / $size bytes），保留舊資料';
      if (sha256.convert(bytes).toString() != sha) return '道路資料驗證失敗（SHA-256 不符），保留舊資料';
      final ok = await compute(_roadsValid, bytes);
      if (ok == null) return '道路資料格式不對，保留舊資料';
      final dir = await getExternalStorageDirectory();
      if (dir == null) return '找不到 App 外部檔案目錄';
      final tmp = File('${dir.path}/$tlRoadsFile.download');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename('${dir.path}/$tlRoadsFile');
      await File('${dir.path}/$tlRoadsInfoFile').writeAsString(jsonEncode({
        'osm_time': osmTime, 'sha256': sha, 'size': size, 'ways': ok.$1, 'centers': ok.$2,
        'downloaded': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      }), flush: true);
      onRoadsUpdated?.call();
      return '道路資料已更新（${ok.$1} 條道路、路口中心 ${ok.$2} 個）';
    } on TimeoutException {
      return '道路資料下載逾時';
    } catch (e) {
      return '道路資料更新失敗：$e';
    }
  }

  /// 手機上的資料資訊 json（資料檔與資訊檔都在才回傳）
  static Future<Map<String, Object?>?> _localInfo(String infoName, String dataName) async {
    final dir = await getExternalStorageDirectory();
    if (dir == null) return null;
    final f = File('${dir.path}/$dataName'), j = File('${dir.path}/$infoName');
    if (!await f.exists() || !await j.exists()) return null;
    final m = jsonDecode(await j.readAsString());
    return m is Map ? Map<String, Object?>.from(m) : null;
  }

  static final _shaRe = RegExp(r'^[0-9a-f]{64}$');

  /// 地面高程（2026-12-16）；回傳結果文字（不需要更新 = null；不丟例外）
  Future<String?> _ground(http.Client client, String base, Map<String, Object?> g, String? roadsSha) async {
    try {
      final size = (g['size'] as num?)?.toInt(), sha = g['sha256'], pts = (g['points'] as num?)?.toInt();
      final r32 = g['roads_sha32'], file = g['file'];
      if (file != tlGroundFile || size == null || size <= 0 || size > _maxGroundBytes || sha is! String || !_shaRe.hasMatch(sha) ||
          pts == null || r32 is! String || !RegExp(r'^[0-9a-f]{8}$').hasMatch(r32)) {
        return '地面高程更新資訊格式不對';
      }
      if (roadsSha == null || !roadsSha.startsWith(r32)) return '地面高程和道路資料版本不一致，略過';
      final local = await _localInfo(tlGroundInfoFile, tlGroundFile);
      if (local != null && local['sha256'] == sha) return null;
      status.value = '下載地面高程（${(size / 1048576).toStringAsFixed(1)} MB）…';
      final b = await client.get(Uri.parse('$base/$tlGroundFile')).timeout(const Duration(seconds: 300));
      if (b.statusCode != 200) return '地面高程下載失敗：HTTP ${b.statusCode}';
      final bytes = b.bodyBytes;
      if (bytes.length != size) return '地面高程下載不完整，保留舊資料';
      if (sha256.convert(bytes).toString() != sha) return '地面高程驗證失敗（SHA-256 不符），保留舊資料';
      final (gd, why) = await compute(_groundValid, (bytes, r32, pts));
      if (gd == null) return '地面高程格式不對（$why），保留舊資料';
      final dir = await getExternalStorageDirectory();
      if (dir == null) return '找不到 App 外部檔案目錄';
      final tmp = File('${dir.path}/$tlGroundFile.download');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename('${dir.path}/$tlGroundFile');
      await File('${dir.path}/$tlGroundInfoFile').writeAsString(jsonEncode({
        'sha256': sha, 'size': size, 'points': pts, 'roads_sha32': r32, 'known': gd,
        'downloaded': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      }), flush: true);
      onRoadsUpdated?.call();
      return '地面高程已更新（$gd/$pts 個道路點）';
    } on TimeoutException {
      return '地面高程下載逾時';
    } catch (e) {
      return '地面高程更新失敗：$e';
    }
  }

  static (int?, String) _groundValid((Uint8List, String, int) a) {
    final (g, why) = OsmGround.parse(a.$1, roadsSha32: a.$2, roadsPoints: a.$3);
    return (g?.known, why);
  }

  /// 測速照相（2026-12-16，固定 Release「cameras」每天更新）；回傳結果文字（不丟例外）
  Future<String> _cameras(http.Client client, String repo) async {
    try {
      final base = 'https://github.com/$repo/releases/download/cameras';
      final r = await client.get(Uri.parse('$base/tw_cameras_summary.json')).timeout(const Duration(seconds: 15));
      if (r.statusCode == 404) return '測速照相：來源還沒有資料';
      if (r.statusCode != 200) return '測速照相檢查失敗：HTTP ${r.statusCode}';
      final m = jsonDecode(utf8.decode(r.bodyBytes));
      if (m is! Map) return '測速照相更新資訊格式不對';
      final size = (m['size'] as num?)?.toInt(), sha = m['sha256'], n = (m['cameras'] as num?)?.toInt();
      if (m['file'] != tlCamerasFile || size == null || size <= 0 || size > _maxCamerasBytes || sha is! String ||
          !_shaRe.hasMatch(sha)) {
        return '測速照相更新資訊格式不對';
      }
      final local = await _localInfo(tlCamerasInfoFile, tlCamerasFile);
      if (local != null && local['sha256'] == sha) return '測速照相已是最新（${local['cameras']} 筆）';
      status.value = '下載測速照相（${(size / 1024).round()} KB）…';
      final b = await client.get(Uri.parse('$base/$tlCamerasFile')).timeout(const Duration(seconds: 120));
      if (b.statusCode != 200) return '測速照相下載失敗：HTTP ${b.statusCode}';
      final bytes = b.bodyBytes;
      if (bytes.length != size) return '測速照相下載不完整，保留舊資料';
      if (sha256.convert(bytes).toString() != sha) return '測速照相驗證失敗（SHA-256 不符），保留舊資料';
      final ok = await compute(_camerasValid, bytes);
      if (ok == null) return '測速照相格式不對，保留舊資料';
      final dir = await getExternalStorageDirectory();
      if (dir == null) return '找不到 App 外部檔案目錄';
      final tmp = File('${dir.path}/$tlCamerasFile.download');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename('${dir.path}/$tlCamerasFile');
      await File('${dir.path}/$tlCamerasInfoFile').writeAsString(jsonEncode({
        'sha256': sha, 'size': size, 'cameras': ok.$1, 'summary_cameras': n, 'generated_at': ok.$2,
        'downloaded': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      }), flush: true);
      onCamerasUpdated?.call();
      return '測速照相已更新（${ok.$1} 筆）';
    } on TimeoutException {
      return '測速照相檢查逾時';
    } catch (e) {
      return '測速照相更新失敗：$e';
    }
  }

  static (int, String)? _camerasValid(Uint8List gz) {
    final c = OsmCameras.parse(gz);
    return c == null || c.length == 0 ? null : (c.length, c.generatedAt);
  }

  /// 測速照相更新成功時呼叫（動態E2E 服務：下次啟動重新載入）
  VoidCallback? onCamerasUpdated;

  static (int, int)? _roadsValid(Uint8List gz) {
    final r = OsmRoads.parse(gz);
    return r == null ? null : (r.nWays, r.nCenters);
  }

  Future<String> _finish(String msg, {bool save = true}) async {
    debugPrint('[opview] 號誌資料更新：$msg');
    if (save) {
      final p = await SharedPreferences.getInstance();
      await p.setInt(_prefLastCheck, DateTime.now().millisecondsSinceEpoch);
      await p.setString(_prefLastResult, msg);
    }
    _busy = false;
    await refresh();
    return msg;
  }

  static String _day(DateTime t, {bool time = false}) {
    String two(int v) => v.toString().padLeft(2, '0');
    final d = '${t.year}-${two(t.month)}-${two(t.day)}';
    return time ? '$d ${two(t.hour)}:${two(t.minute)}' : d;
  }
}
