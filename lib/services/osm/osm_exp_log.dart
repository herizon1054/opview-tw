// OSM 號誌 → 動態實驗模式的判斷記錄（2026-12-08）
//
// 設定「記錄判斷資料」或「只收集資料」開啟時，每次功能啟動（進入道路畫面、連上 comma）建立一個資料夾：
//   手機 Android/data/org.dragonpilot.opview/files/osm_logs/<開始時間>/exp.jsonl（每行一筆 JSON，最多保留 [keepSessions] 次）
// 「匯出」把最近幾次打包成 zip 存到「下載/opview/」並開啟分享（原生端 OsmLogExport.kt）。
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

class OsmExpLog {
  OsmExpLog._();
  static final instance = OsmExpLog._();

  /// 最多保留幾次的記錄（舊的自動刪除）
  static const keepSessions = 30;
  static const _channel = MethodChannel('org.dragonpilot.opview/osmlog');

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

  /// 記錄的次數與總大小（設定頁顯示）
  static Future<(int sessions, int bytes)> usage() async {
    final r = await root();
    if (r == null || !await r.exists()) return (0, 0);
    var n = 0, bytes = 0;
    await for (final e in r.list(recursive: true)) {
      if (e is Directory && e.parent.path == r.path) n++;
      if (e is File) bytes += await e.length();
    }
    return (n, bytes);
  }

  /// 匯出最近 [sessions] 次記錄：原生端打包 zip → 下載/opview/ → 開啟分享。回傳給使用者看的結果文字
  static Future<String> export({int sessions = 5}) async {
    try {
      final r = await root();
      if (r == null || !await r.exists()) return '沒有記錄';
      await instance._sink?.flush(); // 記錄中的這次也匯出到目前為止的內容
      final res = await _channel.invokeMethod<String>('exportLogs', {'root': r.path, 'sessions': sessions}) ?? 'error';
      if (res.startsWith('ok:')) return '已存到 ${res.substring(3)}，並開啟分享';
      return '匯出失敗：${res.replaceFirst('error: ', '')}';
    } on PlatformException catch (e) {
      return '匯出失敗：${e.message}';
    } on MissingPluginException {
      return '此平台不支援';
    }
  }

  /// 刪除全部記錄（記錄中的這次保留）
  static Future<void> clear() async {
    final r = await root();
    if (r == null || !await r.exists()) return;
    final cur = instance._dir?.path;
    await for (final e in r.list()) {
      if (e is Directory && e.path != cur) {
        try {
          await e.delete(recursive: true);
        } catch (_) {}
      }
    }
  }
}
