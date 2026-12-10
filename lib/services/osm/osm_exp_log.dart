// 動態E2E模式-OSM判定的判斷記錄（2026-12-08）
//
// 設定「記錄判斷資料」或「只收集資料」開啟時，每次功能啟動（進入道路畫面、連上 comma）建立一個資料夾：
//   手機 Android/data/org.dragonpilot.opview/files/osm_logs/<開始時間>/exp.jsonl（每行一筆 JSON，最多保留 [keepSessions] 次）
// 分享（2026-12-10 依使用者）：顯示設定 → 帳號與工具 →「OSM 判定記錄」選幾次記錄，打包成 zip
//   （Android 10 以上存到「下載/opview/opview-osm-*.zip」再開分享選單；見 MainActivity.shareZip）。
//   也可以用檔案管理員或 USB 從上面的資料夾取出。
//
// exp.jsonl 的 type（時間 t 一律是手機 epoch 毫秒）：
//   session  開始：道路 / 號誌資料筆數與 OSM 日期、設定
//   exp      每 0.5 秒：GPS、車速、方向盤、比對到的道路（名稱、等級、高度層、上下重疊、分數）、TDX 提示、
//            前方目標（到號誌 / 路口中心距離、種類、來源）、會送的指令、判斷狀態、相機狀態、HTTP 結果
//   exp_cmd  指令改變（只收集資料時是「會送的指令」）
//   cam      每張相機辨識：號誌框 [分數, x0, y0, x1, y1, 是否在前方]、路口判定、每張毫秒、模型、當時到號誌距離與位置
//   end      結束
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// 一次記錄（osm_logs/<開始時間>/）
class OsmLogSession {
  /// 資料夾名稱 yyyyMMdd-HHmmss
  final String name;
  final String dirPath;
  /// exp.jsonl 位元組數
  final int bytes;
  /// 正在記錄中
  final bool active;
  const OsmLogSession(this.name, this.dirPath, this.bytes, {this.active = false});

  String get filePath => '$dirPath/exp.jsonl';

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

  /// 最多保留幾次的記錄（舊的自動刪除）
  static const keepSessions = 30;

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
      _sink = File('${d.path}/exp.jsonl').openWrite(mode: FileMode.append);
      _lines = 0;
      write('session', meta);
      debugPrint('[opview] OSM 實驗模式記錄：${d.path}');
      unawaited(_prune(r));
    } catch (e) {
      debugPrint('[opview] OSM 實驗模式記錄無法建立：$e');
      _sink = null;
    }
  }

  Future<void> _prune(Directory r) async {
    try {
      final dirs = (await r.list().toList()).whereType<Directory>().toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (var i = 0; i < dirs.length - keepSessions; i++) {
        await dirs[i].delete(recursive: true);
      }
    } catch (_) {}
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

  /// 所有記錄（新的在前；沒有 exp.jsonl 的資料夾略過）
  static Future<List<OsmLogSession>> sessions() async {
    final r = await root();
    if (r == null || !await r.exists()) return const [];
    final cur = instance.sessionPath;
    final out = <OsmLogSession>[];
    try {
      for (final d in (await r.list().toList()).whereType<Directory>()) {
        final f = File('${d.path}/exp.jsonl');
        if (!await f.exists()) continue;
        out.add(OsmLogSession(d.uri.pathSegments.where((x) => x.isNotEmpty).last, d.path, await f.length(),
            active: d.path == cur));
      }
    } catch (_) {}
    out.sort((a, b) => b.name.compareTo(a.name));
    return out;
  }

  static const _logChannel = MethodChannel('org.dragonpilot.opview/log');

  /// 把選的記錄打包成 zip 分享（zip 內為 <開始時間>/exp.jsonl）；回傳給設定畫面顯示的結果
  Future<String> share(List<OsmLogSession> list) async {
    if (list.isEmpty) return '沒有選擇記錄';
    // 記錄中的那一次：先寫入磁碟，分享到目前為止的內容
    try {
      await _sink?.flush();
    } catch (_) {}
    final name = list.length == 1 ? 'opview-osm-${list.first.name}.zip'
        : 'opview-osm-${list.last.name}_${list.first.name}.zip';
    try {
      final r = await _logChannel.invokeMethod<String>('shareZip', {
        'files': [for (final x in list) x.filePath],
        'entries': [for (final x in list) '${x.name}/exp.jsonl'],
        'name': name,
      }) ?? 'error';
      if (r.startsWith('ok:')) return '已存到 ${r.substring(3)}，並開啟分享';
      if (r.startsWith('saved:')) return 'Android 9 以下無法直接分享，已存到 ${r.substring(6)}';
      return '分享失敗：$r';
    } on PlatformException catch (e) {
      return '分享失敗：${e.message}';
    } on MissingPluginException {
      return '此平台不支援分享';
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
