// 動態E2E模式-OSM判定的判斷記錄（2026-12-08）
//
// 設定「記錄判斷資料」或「只收集資料」開啟時，每次功能啟動（進入道路畫面、連上 comma）建立一個資料夾：
//   手機 Android/data/org.dragonpilot.opview/files/osm_logs/<開始時間>/<開始時間>.jsonl（每行一筆 JSON）
// 2026-12-16（依使用者）：
//   - 檔名改成跟資料夾同名（例 20261216-113000/20261216-113000.jsonl），貼給 AI 時才分得出是哪一趟；
//     舊的 exp.jsonl 照樣列出、分享（分享時 zip 內一樣改名成 <開始時間>.jsonl）。
//   - 只保留 3 天（[retention]，原本是保留 30 次）：開 App、開始記錄、打開分享清單時清掉開始時間超過 3 天的資料夾
//     （記錄中的那一次不刪）。
// 分享（2026-12-10 依使用者）：顯示設定 → 帳號與工具 →「OSM 判定記錄」選幾次記錄，打包成 zip
//   （Android 10 以上存到「下載/opview/opview-osm-*.zip」再開分享選單；見 MainActivity.shareZip）。
//   也可以用檔案管理員或 USB 從上面的資料夾取出。
//
// 記錄檔（<開始時間>.jsonl，舊版叫 exp.jsonl）的 type（時間 t 一律是手機 epoch 毫秒）：
//   session  開始：道路 / 號誌資料筆數與 OSM 日期、設定
//   exp      每 0.5 秒：GPS、車速、方向盤、比對到的道路（名稱、等級、高度層、上下重疊、分數）、
//            前方目標（到號誌 / 路口中心距離、種類、來源）、會送的指令、判斷狀態、相機狀態、HTTP 結果
//   exp_cmd  指令改變（只收集資料時是「會送的指令」）
//   cam      每張相機辨識：號誌框 [分數, x0, y0, x1, y1, 是否在前方]、路口判定、每張毫秒、模型、當時到號誌距離與位置
//   end      結束
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:opview/common/i18n.dart';
import 'package:path_provider/path_provider.dart';

/// 一次記錄（osm_logs/<開始時間>/）
class OsmLogSession {
  /// 資料夾名稱 yyyyMMdd-HHmmss
  final String name;
  final String dirPath;
  /// 記錄檔位元組數
  final int bytes;
  /// 正在記錄中
  final bool active;
  /// 記錄檔名（新版 `<name>.jsonl`；舊版 `exp.jsonl`）
  final String fileName;
  const OsmLogSession(this.name, this.dirPath, this.bytes, {this.active = false, String? fileName})
      : fileName = fileName ?? '$name.jsonl';

  String get filePath => '$dirPath/$fileName';

  /// 分享 zip 裡的檔名：一律 <開始時間>.jsonl（舊版 exp.jsonl 也改名），解壓後每趟檔名都不同
  String get shareName => '$name.jsonl';

  /// 顯示用：12/10 20:30:38
  String get label {
    final m = RegExp(r'^(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})$').firstMatch(name);
    if (m == null) return name;
    return '${int.parse(m[2]!)}/${int.parse(m[3]!)} ${m[4]}:${m[5]}:${m[6]}';
  }

  String get sizeText => bytes >= 1 << 20 ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB'
      : '${(bytes / 1024).ceil()} KB';
}

class OsmExpLog {
  OsmExpLog._();
  static final instance = OsmExpLog._();

  /// 記錄保留多久（開始時間超過就刪；2026-12-16 依使用者由「30 次」改成 3 天）
  static const retention = Duration(days: 3);

  /// 舊版記錄檔名（2026-12-16 前）
  static const legacyFileName = 'exp.jsonl';

  /// 資料夾 [name] 的記錄檔名
  static String fileNameFor(String name) => '$name.jsonl';

  /// 資料夾名稱 yyyyMMdd-HHmmss → 開始時間（手機當地時間）；格式不對回 null
  static DateTime? startTimeOf(String name) {
    final m = RegExp(r'^(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})$').firstMatch(name);
    if (m == null) return null;
    int g(int i) => int.parse(m[i]!);
    return DateTime(g(1), g(2), g(3), g(4), g(5), g(6));
  }

  IOSink? _sink;
  Directory? _dir;
  int _lines = 0;
  Future<void>? _opening;

  bool get active => _sink != null;
  String? get sessionPath => _dir?.path;

  static Future<Directory?> root() async {
    try {
      final ext = await getExternalStorageDirectory();
      if (ext == null) return null;
      return Directory('${ext.path}/osm_logs');
    } catch (_) {
      return null;
    }
  }

  static String _stamp(DateTime n) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${n.year}${two(n.month)}${two(n.day)}-${two(n.hour)}${two(n.minute)}${two(n.second)}';
  }

  /// 開始一次記錄；[meta] 寫進 session 那一行
  Future<void> start(Map<String, Object?> meta) => _opening ??= _start(meta);

  Future<void> _start(Map<String, Object?> meta) async {
    try {
      final r = await root();
      if (r == null) return;
      final d = Directory('${r.path}/${_stamp(DateTime.now())}');
      await d.create(recursive: true);
      _dir = d;
      final name = d.uri.pathSegments.where((x) => x.isNotEmpty).last;
      _sink = File('${d.path}/${fileNameFor(name)}').openWrite(mode: FileMode.append);
      _lines = 0;
      write('session', meta);
      debugPrint('[opview] OSM 實驗模式記錄：${d.path}');
      unawaited(prune(r, DateTime.now(), keepPath: d.path));
    } catch (e) {
      debugPrint('[opview] OSM 實驗模式記錄無法建立：$e');
      _sink = null;
    }
  }

  /// 開 App 時呼叫：清掉超過 3 天的記錄（沒有外部儲存或沒有記錄就什麼都不做）
  static Future<void> pruneOld() async {
    try {
      final r = await root();
      if (r == null || !await r.exists()) return;
      await prune(r, DateTime.now(), keepPath: instance.sessionPath);
    } catch (_) {}
  }

  /// 刪掉 [r] 底下開始時間早於 [now] − [retention] 的記錄資料夾；回傳刪掉的資料夾名稱。
  /// 開始時間看資料夾名稱（yyyyMMdd-HHmmss）；名稱不是這個格式的看資料夾修改時間。
  /// [keepPath]（記錄中的那一次）一律不刪。
  @visibleForTesting
  static Future<List<String>> prune(Directory r, DateTime now, {String? keepPath}) async {
    final cutoff = now.subtract(retention);
    final removed = <String>[];
    try {
      for (final d in (await r.list().toList()).whereType<Directory>()) {
        if (keepPath != null && d.path == keepPath) continue;
        final name = d.uri.pathSegments.where((x) => x.isNotEmpty).last;
        final t = startTimeOf(name) ?? (await d.stat()).modified;
        if (!t.isBefore(cutoff)) continue;
        try {
          await d.delete(recursive: true);
          removed.add(name);
        } catch (_) {}
      }
    } catch (_) {}
    return removed;
  }

  /// 寫一行
  void write(String type, Map<String, Object?> data) {
    final s = _sink;
    if (s == null) return;
    try {
      s.writeln(jsonEncode({'type': type, 't': DateTime.now().millisecondsSinceEpoch, ...data}));
      _lines++;
    } catch (e) {
      debugPrint('[opview] OSM 實驗模式記錄寫入失敗：$e');
    }
  }

  /// 所有記錄（新的在前；先清掉超過 3 天的；沒有記錄檔的資料夾略過）
  static Future<List<OsmLogSession>> sessions() async {
    final r = await root();
    if (r == null || !await r.exists()) return const [];
    await prune(r, DateTime.now(), keepPath: instance.sessionPath);
    return list(r, activePath: instance.sessionPath);
  }

  /// [r] 底下的記錄（新的在前）：記錄檔找 <資料夾名稱>.jsonl，沒有再找舊版 exp.jsonl
  @visibleForTesting
  static Future<List<OsmLogSession>> list(Directory r, {String? activePath}) async {
    final out = <OsmLogSession>[];
    try {
      for (final d in (await r.list().toList()).whereType<Directory>()) {
        final name = d.uri.pathSegments.where((x) => x.isNotEmpty).last;
        for (final fn in [fileNameFor(name), legacyFileName]) {
          final f = File('${d.path}/$fn');
          if (!await f.exists()) continue;
          out.add(OsmLogSession(name, d.path, await f.length(), active: d.path == activePath, fileName: fn));
          break;
        }
      }
    } catch (_) {}
    out.sort((a, b) => b.name.compareTo(a.name));
    return out;
  }

  static const _logChannel = MethodChannel('org.dragonpilot.opview/log');

  /// 把選的記錄打包成 zip 分享（zip 內為 <開始時間>.jsonl，不分資料夾）；回傳給設定畫面顯示的結果
  Future<String> share(List<OsmLogSession> list) async {
    if (list.isEmpty) return tr('沒有選擇記錄', 'No log selected');
    // 記錄中的那一次：先寫入磁碟，分享到目前為止的內容
    try {
      await _sink?.flush();
    } catch (_) {}
    final name = list.length == 1 ? 'opview-osm-${list.first.name}.zip'
        : 'opview-osm-${list.last.name}_${list.first.name}.zip';
    try {
      final r = await _logChannel.invokeMethod<String>('shareZip', {
        'files': [for (final x in list) x.filePath],
        'entries': [for (final x in list) x.shareName],
        'name': name,
      }) ?? 'error';
      if (r.startsWith('ok:')) return tr('已存到 ${r.substring(3)}，並開啟分享', 'Saved to ${r.substring(3)} and opened share');
      if (r.startsWith('saved:')) return tr('Android 9 以下無法直接分享，已存到 ${r.substring(6)}', 'Android 9 and older can\'t share directly, saved to ${r.substring(6)}');
      return tr('分享失敗：$r', 'Share failed: $r');
    } on PlatformException catch (e) {
      return tr('分享失敗：${e.message}', 'Share failed: ${e.message}');
    } on MissingPluginException {
      return tr('此平台不支援分享', 'Sharing isn\'t supported here');
    }
  }

  Future<void> stop(Map<String, Object?> data) async {
    final s = _sink;
    if (s == null) return;
    write('end', {...data, 'lines': _lines});
    _sink = null;
    _opening = null;
    try {
      await s.flush();
      await s.close();
    } catch (_) {}
    debugPrint('[opview] OSM 實驗模式記錄結束（$_lines 行）');
  }
}
