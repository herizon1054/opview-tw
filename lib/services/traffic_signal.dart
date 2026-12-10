// 紅綠燈燈色判讀（v2.0.13，2026-11-23）
//
// 參考 sunnypilot-carrot-cockpit-tw v0.6.5（MIT）：EfficientDet 找燈頭（COCO traffic light）→ 原生端 SignalReader.kt
// 分析框內發光像素判斷燈色與箭頭 → 這裡挑出「本車要看的那一個燈頭」，相鄰兩次辨識結果相同才顯示，過期就消失。
//   ・挑燈頭：框中心在畫面上方 65% 內，依「框高 × 分數」加權，離消失點（本車正前方）越遠扣越多
//     （cockpit 每張最多看 6 個燈頭、各自顯示；opview 3D 畫面只顯示一個）
//   ・相鄰兩次（同一組燈色 + 箭頭）相同才顯示；之後同一結果持續更新，存活時間同追蹤器（max(1.2 秒, 2.5 × 辨識間隔)）
// 只顯示，不影響 openpilot 控制，也不觸發綠燈起步提醒（那個仍由 openpilot / 前車判斷）。

import 'dart:math' as math;

enum SignalColor { red, yellow, green }

/// 燈的形狀：圓燈或 8 個方向的箭頭（SignalReader.kt 的 shape：color / up / up_right / right / … / up_left）
enum SignalShape { circle, up, upRight, right, downRight, down, downLeft, left, upLeft }

SignalColor? signalColorFromName(Object? n) => switch (n) {
  'red' => SignalColor.red,
  'yellow' => SignalColor.yellow,
  'green' => SignalColor.green,
  _ => null,
};

SignalShape? signalShapeFromName(Object? n) => switch (n) {
  'color' => SignalShape.circle,
  'up' => SignalShape.up,
  'up_right' => SignalShape.upRight,
  'right' => SignalShape.right,
  'down_right' => SignalShape.downRight,
  'down' => SignalShape.down,
  'down_left' => SignalShape.downLeft,
  'left' => SignalShape.left,
  'up_left' => SignalShape.upLeft,
  _ => null,
};

/// 箭頭方向（rad，0 = 朝上、順時針為正）；圓燈回傳 null
double? signalArrowAngle(SignalShape s) => switch (s) {
  SignalShape.circle => null,
  SignalShape.up => 0,
  SignalShape.upRight => math.pi / 4,
  SignalShape.right => math.pi / 2,
  SignalShape.downRight => math.pi * 3 / 4,
  SignalShape.down => math.pi,
  SignalShape.downLeft => -math.pi * 3 / 4,
  SignalShape.left => -math.pi / 2,
  SignalShape.upLeft => -math.pi / 4,
};

String signalLampLabel(SignalLamp l) {
  final c = switch (l.color) { SignalColor.red => '紅', SignalColor.yellow => '黃', SignalColor.green => '綠' };
  final s = switch (l.shape) {
    SignalShape.circle => '燈',
    SignalShape.up => '↑',
    SignalShape.upRight => '↗',
    SignalShape.right => '→',
    SignalShape.downRight => '↘',
    SignalShape.down => '↓',
    SignalShape.downLeft => '↙',
    SignalShape.left => '←',
    SignalShape.upLeft => '↖',
  };
  return '$c$s';
}

class SignalLamp {
  final SignalColor color;
  final SignalShape shape;
  const SignalLamp(this.color, this.shape);
  @override
  bool operator ==(Object other) => other is SignalLamp && other.color == color && other.shape == shape;
  @override
  int get hashCode => Object.hash(color, shape);
}

/// 一個燈頭（影像正規化座標）與判讀到的燈
class SignalHead {
  final double score, x0, y0, x1, y1;
  final List<SignalLamp> lamps;
  const SignalHead(this.score, this.x0, this.y0, this.x1, this.y1, this.lamps);
}

/// 原生端回傳的一個物件（cls == 'traffic light'）→ 燈頭；沒有判讀到燈回傳 null
SignalHead? signalHeadFromMap(Map o) {
  final raw = o['lamps'];
  if (raw is! List || raw.isEmpty) return null;
  final lamps = <SignalLamp>[];
  for (final l in raw) {
    if (l is! Map) continue;
    final c = signalColorFromName(l['color']), s = signalShapeFromName(l['shape']);
    if (c != null && s != null) lamps.add(SignalLamp(c, s));
  }
  if (lamps.isEmpty) return null;
  double n(Object? v) => v is num ? v.toDouble() : 0;
  return SignalHead(n(o['score']), n(o['x0']), n(o['y0']), n(o['x1']), n(o['y1']), lamps);
}

/// 畫面顯示的號誌（燈依 紅 → 黃 → 綠圓燈 → 箭頭（左 → 直 → 右）排列）
class TrafficSignalView {
  final List<SignalLamp> lamps;
  final DateTime at;
  const TrafficSignalView(this.lamps, this.at);
  String get key => signalKey(lamps);
  String get label => lamps.map(signalLampLabel).join(' ');
}

int _lampOrder(SignalLamp l) {
  final c = switch (l.color) { SignalColor.red => 0, SignalColor.yellow => 1, SignalColor.green => 2 };
  final a = signalArrowAngle(l.shape);
  return l.shape == SignalShape.circle ? c * 100 : 300 + c * 100 + ((a ?? 0) * 10).round() + 40;
}

List<SignalLamp> sortLamps(Iterable<SignalLamp> lamps) =>
    (lamps.toSet().toList()..sort((a, b) => _lampOrder(a).compareTo(_lampOrder(b))));

String signalKey(List<SignalLamp> lamps) =>
    sortLamps(lamps).map((l) => '${l.color.name}:${l.shape.name}').join(',');

/// 挑本車要看的燈頭：框中心在畫面上方 65% 內；權重 = 框高 × 分數 × (1 − 離消失點的水平距離 × 1.6)
SignalHead? pickSignalHead(List<SignalHead> heads, {double centerX = .5}) {
  SignalHead? best;
  var bestW = 0.0;
  for (final h in heads) {
    if (h.lamps.isEmpty || (h.y0 + h.y1) / 2 > .65) continue;
    final off = ((h.x0 + h.x1) / 2 - centerX).abs();
    final w = (h.y1 - h.y0) * h.score * (1 - math.min(1.0, off * 1.6));
    if (w > bestW) { bestW = w; best = h; }
  }
  return best;
}

class TrafficSignalTracker {
  /// 結果存活時間（服務依辨識間隔調整，同 ObjectTracker.ttl）
  Duration ttl = const Duration(milliseconds: 1200);
  TrafficSignalView? _shown;
  String? _candKey;
  int _candN = 0;

  /// 一次辨識的燈頭（[heads] 可以是空的：這張沒看到 → 維持到過期）
  void update(List<SignalHead> heads, DateTime now, {double centerX = .5}) {
    final h = pickSignalHead(heads, centerX: centerX);
    if (h == null) {
      _candKey = null;
      _candN = 0;
      return;
    }
    final lamps = sortLamps(h.lamps);
    final key = signalKey(lamps);
    if (key == _candKey) {
      _candN++;
    } else {
      _candKey = key;
      _candN = 1;
    }
    // 相鄰兩次相同才顯示；已顯示的同一結果直接更新時間
    if (_candN >= 2 || _shown?.key == key) _shown = TrafficSignalView(lamps, now);
  }

  TrafficSignalView? view(DateTime now) {
    final s = _shown;
    if (s == null || now.difference(s.at) > ttl) return null;
    return s;
  }

  void clear() {
    _shown = null;
    _candKey = null;
    _candN = 0;
  }
}

// ── 號誌路口偵測（v2.0.13，2026-11-23 依使用者：燈號不用顯示，用來判斷前方是不是路口）──
//
// 只用車型辨識模型的「traffic light」框（不判讀燈色，原生端不再解碼燈頭）：
//   ・框中心在畫面上 65%、離消失點水平距離 ≤ 0.3（畫面寬）、高度 ≥ 1.2%、分數 ≥ 0.4
//   ・連續兩張都看到才算（單張誤判不算）；兩張的時間窗口 [IntersectionCue.window]（實際間隔 × 2.5，至少 1.5 秒）
//   ・最後一次看到後，本車再開 [junctionSignalKeep] m 就失效（停等紅燈時不前進，不會失效）
//
// 用途（lane_model_view.dart）：
//   ・打方向燈的路口畫面：有號誌時不必等模型路徑轉 30°，一打方向燈就進入；剛進入預設十字路口
//   ・轉彎車道：有號誌時路徑轉 10° 就啟用（沒有號誌 15°）

/// 看到號誌後保留的行駛距離（m）
const junctionSignalKeep = 50.0;

class IntersectionCue {
  DateTime? _cand, _seen, _tick;
  /// 「連續兩張」的時間窗口（2026-12-08：辨識服務依實際間隔 × 2.5 設定，至少 1.5 秒）
  Duration window = const Duration(milliseconds: 1500);
  /// 最後一次看到後本車開過的距離（m）
  double _since = double.infinity;

  /// 是否為「前方路口的號誌」：[x0]–[y1] 正規化座標
  /// [minH]：框最小高度（整張畫面比例）；[maxBottom]：框下緣最低位置（背景號誌偵測：地平線，排除高架上看到的平面號誌）
  static bool aheadBox(double score, double x0, double y0, double x1, double y1,
          {double centerX = .5, double minH = .012, double maxBottom = 1.0}) =>
      score >= .4 && (y0 + y1) / 2 <= .65 && ((x0 + x1) / 2 - centerX).abs() <= .3 && (y1 - y0) >= minH && y1 <= maxBottom;

  /// 一次辨識：[seen] = 這張有沒有看到前方號誌
  void observe(bool seen, DateTime now) {
    if (!seen) return;
    final c = _cand;
    if (c != null && now.difference(c) <= window) {
      _seen = now;
      _since = 0;
    }
    _cand = now;
  }

  /// 每次畫面更新：依本車車速累積距離
  void tick(DateTime now, double vEgo) {
    final last = _tick;
    _tick = now;
    if (last == null || _since.isInfinite) return;
    final dt = (now.difference(last).inMicroseconds / 1e6).clamp(0.0, .5).toDouble();
    _since += vEgo.abs() * dt;
  }

  /// 前方有號誌路口
  bool get active => _seen != null && _since <= junctionSignalKeep;

  void clear() {
    _cand = _seen = _tick = null;
    _since = double.infinity;
  }
}
