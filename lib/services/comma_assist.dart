// 協助 comma 的 GPS：補上正確時間與衛星星曆（2026-12-30）
//
// comma 有網路時會自己校時、自己下載星曆，不需要手機。沒有網路（例如手機連 comma 的熱點）、
// 或時鐘不準的裝置（C3L 等）剛開機時，由手機補上。只傳時間和星曆，不控制車輛。
//
//   GET  :5088/api/opview/assist → {"time": "gps"|"net"|"ntp"|"phone"|"", "need_time": bool, "need_agps": bool}
//   POST :5088/api/opview/assist   {"unix_ms": 手機時間, "agps": base64（有才帶）}
//     404 = comma 分支還沒有這個端點；409 = comma 端 opview 開關沒開
//   comma 端：openpilot/system/ubloxd/phone_assist.py（只在沒有其他校時來源時才用手機時間；只收 GPS 星曆）
//
// 星曆：opview-osm 的 Release「agps」（公開廣播星曆，每小時更新，約 2.4 KB），有網路時先抓好存在手機，
// 之後連上沒有網路的 comma 熱點也能送。約 2 小時過期，過期的不送（comma 也會再檢查）。

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'comma_host.dart';
import 'comma_models_api.dart' show commaSettingsPort;

class CommaAssist {
  CommaAssist({http.Client? client, DateTime Function()? clock}) : _client = client, _clock = clock ?? DateTime.now;
  static final CommaAssist instance = CommaAssist();

  static const agpsUrl = 'https://github.com/herizon1054/opview-osm/releases/download/agps/agps.ubx';
  static const refreshAfter = Duration(minutes: 40);
  static const maxAge = Duration(hours: 2);
  static const _retryDownload = Duration(minutes: 1);
  static const _busyEvery = Duration(seconds: 5);    // comma 還缺東西、或還沒連到
  static const _idleEvery = Duration(minutes: 1);    // 都有了
  static const _unreachableEvery = Duration(seconds: 15);
  static const _unsupportedEvery = Duration(minutes: 10);
  static const _prefData = 'comma_agps_data';
  static const _prefAt = 'comma_agps_at';

  final http.Client? _client;
  final DateTime Function() _clock;
  String? Function()? _host;
  Timer? _timer;
  bool _busy = false;
  bool _loaded = false;
  Uint8List? _agps;
  DateTime? _agpsAt;
  DateTime? _nextDownload;
  DateTime? _nextComma;
  String? _lastHost;
  bool _unreachable = false;

  /// [host]：目前或最近一次找到的 comma（沒有 = null）
  void start(String? Function() host) {
    _host = host;
    _timer?.cancel();
    _timer = Timer.periodic(_busyEvery, (_) => unawaited(tick()));
    unawaited(tick());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  @visibleForTesting
  Future<void> tick() async {
    if (_busy) return;
    _busy = true;
    try {
      await _load();
      // 下載不擋住送時間：comma 的熱點沒有網路時，下載要等到逾時
      unawaited(_refresh());
      await _help();
    } catch (e) {
      debugPrint('[opview] assist: $e');
    } finally {
      _busy = false;
    }
  }

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    final data = prefs.getString(_prefData), at = prefs.getInt(_prefAt);
    if (data == null || at == null) return;
    try {
      _agps = base64Decode(data);
      _agpsAt = DateTime.fromMillisecondsSinceEpoch(at);
    } on FormatException {
      _agps = null;
    }
  }

  /// 手機上的星曆，過期就是 null
  Uint8List? get _freshAgps {
    final at = _agpsAt;
    if (at == null) return null;
    final age = _clock().difference(at);
    return age.isNegative || age > maxAge ? null : _agps;
  }

  Future<void> _refresh() async {
    final now = _clock();
    final at = _agpsAt;
    if (at != null && !now.isBefore(at) && now.difference(at) < refreshAfter) return;
    if (_nextDownload != null && now.isBefore(_nextDownload!)) return;
    _nextDownload = now.add(_retryDownload);
    try {
      final r = await (_client?.get ?? http.get)(Uri.parse(agpsUrl)).timeout(const Duration(seconds: 20));
      final b = r.bodyBytes;
      // UBX 訊息以 B5 62 開頭；熱點登入頁之類的網頁不收
      if (r.statusCode != 200 || b.length < 76 || b.length > 12000 || b[0] != 0xB5 || b[1] != 0x62) return;
      _agps = b;
      _agpsAt = now;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefData, base64Encode(b));
      await prefs.setInt(_prefAt, now.millisecondsSinceEpoch);
      debugPrint('[opview] assist: 已下載 GPS 星曆 ${b.length} bytes');
    } catch (e) {
      debugPrint('[opview] assist: 星曆下載失敗（$e）');
    }
  }

  Future<void> _help() async {
    final host = _host?.call();
    if (host == null || host.isEmpty) return;
    final now = _clock();
    if (host != _lastHost) {
      _lastHost = host;
      _nextComma = null;
    }
    if (_nextComma != null && now.isBefore(_nextComma!)) return;
    try {
      _nextComma = now.add(await withCommaHost(host, _helpHost));
      _unreachable = false;
    } catch (e) {
      // 不在車上時會一直連不到：慢一點再試，只記一次
      _nextComma = now.add(_unreachableEvery);
      if (!_unreachable) debugPrint('[opview] assist: 連不到 comma（$e）');
      _unreachable = true;
    }
  }

  /// 回傳多久之後再問
  Future<Duration> _helpHost(String host) async {
    final uri = Uri(scheme: 'http', host: host, port: commaSettingsPort, path: '/api/opview/assist');
    final r = await (_client?.get ?? http.get)(uri).timeout(const Duration(seconds: 3));
    if (r.statusCode == 404 || r.statusCode == 409) return _unsupportedEvery;
    if (r.statusCode != 200) return _idleEvery;
    final s = jsonDecode(utf8.decode(r.bodyBytes));
    if (s is! Map) return _idleEvery;
    final needTime = s['need_time'] == true, needAgps = s['need_agps'] == true;
    final agps = needAgps ? _freshAgps : null;
    if (needTime || agps != null) {
      final p = await (_client?.post ?? http.post)(uri,
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'unix_ms': _clock().millisecondsSinceEpoch, if (agps != null) 'agps': base64Encode(agps)}))
          .timeout(const Duration(seconds: 3));
      debugPrint('[opview] assist: 送${needTime ? '時間' : ''}${agps != null ? '星曆' : ''}給 comma → ${p.statusCode}');
    }
    // 缺時間、或缺星曆而手機也還沒抓到：很快再問一次；其他情況久一點
    return needTime || (needAgps && agps == null) ? _busyEvery : _idleEvery;
  }
}
