// 手機氣壓計（2026-12-16，依使用者「先確認讀不讀的到資料 讀的到就拿來用在高度跟導航判定 也一併紀錄」）
//
// 原生端：android/.../OpviewBarometer.kt（EventChannel org.dragonpilot.opview/baro，Sensor.TYPE_PRESSURE，不需權限）。
//   第一筆是感測器資訊 {has, name, vendor, res, range}，之後每筆 {p: hPa, t: 開機後奈秒}。
//   沒有氣壓計（或 iOS、測試環境）→ has = false，所有判斷完全照原本的 GPS 高度邏輯。
//
// 處理（BaroTrack）：
//   1. 氣壓 → 氣壓高度：h = 44330 × (1 − (p / 1013.25)^0.190263)（標準大氣；天氣造成的整體偏移由 DTM 偏差吸收，osm_ground.dart）
//   2. 每 1 秒取中位數（手機氣壓計單筆雜訊約 ±0.1 hPa ≈ ±1 m；開關車窗、冷氣風扇會有尖峰）
//   3. 相鄰兩秒差超過 [maxRateMps] × 間隔（預設 3 m/s；國道匝道爬升 6% × 25 m/s ≈ 1.5 m/s）→ 當成車內氣壓擾動，
//      把跳動扣掉（offset 累計），高度曲線保持連續
//   4. 超過 [gapS]（5 秒）沒有資料 → 換一段（epoch + 1），15 秒變化要等新的一段湊滿才算
//   5. 15 秒變化 d15 = 現在 − 15 秒前（同一段、15 秒前那一筆前後 3 秒內要有資料）
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:opview/services/app_platform.dart';

/// 氣壓（hPa）→ 標準大氣高度（m）
double pressureAltitudeM(double hPa) => 44330.0 * (1 - math.pow(hPa / 1013.25, 0.190263));

/// 氣壓高度追蹤（1 秒中位數、擾動扣除、15 秒變化）；時間都用秒（呼叫端給同一個時鐘）
class BaroTrack {
  BaroTrack({this.maxRateMps = 3.0, this.gapS = 5.0, this.d15S = 15.0, this.keepS = 60.0});
  final double maxRateMps, gapS, d15S, keepS;

  /// 這一秒還沒結束的原始高度
  final _raw = <double>[];
  int? _sec;
  double? _lastRawT;
  /// 1 秒中位數序列（時間 = 那一秒的結尾, 高度 = 扣擾動後）
  final _series = <(double, double)>[];
  double _offset = 0;
  double? _prevMed;
  double? _prevT;
  int epoch = 0;
  /// 擾動扣除次數 / 累計量（log 用）
  int jumps = 0;
  double get offset => _offset;
  /// 最近一筆原始氣壓（hPa）
  double? lastP;

  void reset() {
    _raw.clear();
    _sec = null;
    _lastRawT = null;
    _series.clear();
    _offset = 0;
    _prevMed = _prevT = null;
    epoch = 0;
    jumps = 0;
    lastP = null;
  }

  /// 一筆氣壓（hPa）、時間 [t]（秒）
  void add(double hPa, double t) {
    if (!hPa.isFinite || hPa < 300 || hPa > 1100) return;
    lastP = hPa;
    final h = pressureAltitudeM(hPa);
    if (!h.isFinite) return;
    if (_lastRawT != null && t - _lastRawT! > gapS) {
      _flush();
      _newEpoch();
    }
    _lastRawT = t;
    final s = t.floor();
    if (_sec != null && s != _sec) _flush();
    _sec = s;
    _raw.add(h);
  }

  void _newEpoch() {
    epoch++;
    _series.clear();
    _prevMed = _prevT = null;
  }

  void _flush() {
    final sec = _sec;
    if (sec == null || _raw.isEmpty) return;
    final s = List.of(_raw)..sort();
    final med = s[s.length ~/ 2];
    _raw.clear();
    final t = sec + 1.0;
    if (_prevMed != null && _prevT != null) {
      final dt = (t - _prevT!).clamp(1.0, gapS);
      final step = med - _prevMed!;
      if (step.abs() > maxRateMps * dt) {
        // 車內氣壓擾動（開窗、風扇、隧道口壓力波）：跳動扣掉
        _offset -= step;
        jumps++;
      }
    }
    _prevMed = med;
    _prevT = t;
    _series.add((t, med + _offset));
    while (_series.isNotEmpty && t - _series.first.$1 > keepS) {
      _series.removeAt(0);
    }
  }

  /// 最新的 1 秒中位數高度（扣擾動後；同一個標準大氣基準）；[now] 超過 [gapS] 沒資料 = null
  double? h(double now) {
    if (_lastRawT != null && now - _lastRawT! > gapS) return null;
    return _series.isEmpty ? null : _series.last.$2;
  }

  /// 15 秒高度變化（m；正 = 上升）。資料不夠 = null
  double? d15(double now) {
    final cur = h(now);
    if (cur == null) return null;
    final tl = _series.last.$1;
    final target = tl - d15S;
    (double, double)? best;
    for (final e in _series) {
      if ((e.$1 - target).abs() <= 3 && (best == null || (e.$1 - target).abs() < (best.$1 - target).abs())) best = e;
    }
    return best == null ? null : cur - best.$2;
  }

  /// 有沒有新資料（[maxAgeS] 秒內）
  bool fresh(double now, {double maxAgeS = 3}) => _lastRawT != null && now - _lastRawT! <= maxAgeS;
}

/// 氣壓計服務：opview 開著動態E2E-OSM 時才監聽
class BaroService {
  BaroService._();
  static final instance = BaroService._();
  static const _ch = EventChannel('org.dragonpilot.opview/baro');

  final track = BaroTrack();
  StreamSubscription<dynamic>? _sub;
  /// null = 還不知道；true / false = 原生端回報有沒有氣壓計
  bool? has;
  String? name, vendor;
  double? resolution;
  /// 收到幾筆氣壓
  int samples = 0;
  /// 原生端資訊回報時呼叫（記錄用）
  void Function(Map<String, Object?> info)? onInfo;
  String? error;

  static double nowS() => DateTime.now().millisecondsSinceEpoch / 1000;

  void start() {
    if (_sub != null) return;
    track.reset();
    samples = 0;
    error = null;
    if (kIsWeb || (defaultTargetPlatform != TargetPlatform.android && !isIosApp)) {
      has = false;
      onInfo?.call(info());
      return;
    }
    try {
      _sub = _ch.receiveBroadcastStream().listen(_onEvent, onError: (Object e) {
        error = '$e';
        has ??= false;
        debugPrint('[opview] 氣壓計錯誤：$e');
        onInfo?.call(info());
      });
    } catch (e) {
      error = '$e';
      has = false;
      onInfo?.call(info());
    }
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
    track.reset();
  }

  void _onEvent(dynamic e) {
    if (e is! Map) return;
    if (e.containsKey('has')) {
      has = e['has'] == true;
      name = e['name'] as String?;
      vendor = e['vendor'] as String?;
      resolution = (e['res'] as num?)?.toDouble();
      debugPrint('[opview] 氣壓計：${has! ? '有（$name / $vendor，解析度 $resolution hPa）' : '這支手機沒有'}');
      onInfo?.call(info());
      return;
    }
    final p = (e['p'] as num?)?.toDouble();
    if (p == null) return;
    samples++;
    track.add(p, nowS());
  }

  Map<String, Object?> info() => {'has': has, 'name': name, 'vendor': vendor, 'res': resolution, if (error != null) 'err': error};
}
