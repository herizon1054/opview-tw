// TDX 語音播報（v2.0.11，顯示設定 → TDX → 語音播報）
//
// 播什麼：
//   ・路況事件（TDX LiveEvent）：「前方{距離}＋事件＋提醒」。依 EventType 分類，標題 / 說明有更明確的關鍵字時改用關鍵字的說法
//   ・前方回堵（國道）：「前方{距離}回堵約{長度}公里，車速約{N}公里」
//   ・車速驟降（國道，取代嗶聲）：「前方{距離}車速驟降至{N}公里，請提早減速」
// 什麼時候播：
//   ・距離分段：國道 2 公里 / 1 公里 / 500 公尺、省道 1 公里 / 500 公尺、市區（及不在路段上）300 公尺。
//     事件每跨過一段播一次；第一次看到時已經在比較近的段，只播目前這段。距離照實際（不到 1 公里以 50 公尺、以上以 0.5 公里四捨五入）
//   ・不到 100 公尺不播（已經到了）
//   ・兩則至少間隔 8 秒；同時有好幾則時依優先序（事故 / 災變 / 散落物 → 管制 / 故障 → 施工 → 特殊事件 → 壅塞），同序取近的
//   ・openpilot 警示顯示中，或其他提醒聲音（起步、近距離、巡航解除、自動煞車維持）剛播過 4 秒內 → 先不播，之後再補
//   ・回堵：回堵起點在前方 3 公里內、長度 ≥ 1 公里時播一次；回堵消失 60 秒以上才算新的一段，且距上次至少 3 分鐘
//   ・15 分鐘沒再出現的事件忘掉
// 壅塞事件不報車速：TDX 事件本身沒有車速，前方車速是另外的路段資料、位置不一定對得上；車速改由「回堵」播報。
// 預先合成（2026-11-22，參考前車起步提醒）：每句由「片段」組成（「前方1公里」＋「有事故，請減速注意」），
//   App 打開時把所有可能的片段（[tdxVoiceAllSegments]，約 100 段）預先合成成 WAV 存在手機（之後打開不用重做），
//   播放時把片段接起來播（MainActivity tdxSpeak）；有片段還沒合成好就改用即時語音。
// 這個檔不碰 Flutter / 平台，全部邏輯可以單元測試；播放在 app.dart（alert_sound.dart playTdxVoice）。

import 'dart:math' as math;

/// 語音用的事件（tdxReport 的 'voice'）
class TdxVoiceItem {
  final String id;
  final int? code;
  final String title, desc;
  /// 沿路徑的距離（m）
  final double d;
  const TdxVoiceItem({required this.id, required this.code, required this.title, required this.desc, required this.d});

  static List<TdxVoiceItem> listFrom(Object? v) => [
    if (v is List)
      for (final e in v)
        if (e is Map && e['id'] is String && e['d'] is num && (e['d'] as num).isFinite)
          TdxVoiceItem(id: e['id'] as String, code: (e['code'] as num?)?.toInt(),
              title: e['title'] is String ? e['title'] as String : '', desc: e['desc'] is String ? e['desc'] as String : '',
              d: (e['d'] as num).toDouble()),
  ];
}

/// 距離分段（m，由遠到近）
List<double> tdxVoiceTiers(String? auth) => switch (auth) {
  'Freeway' => const [2000, 1000, 500],
  'Highway' => const [1000, 500],
  _ => const [300],
};

/// 不到這個距離不播
const tdxVoiceMinD = 100.0;
/// 兩則之間至少間隔
const tdxVoiceGap = Duration(seconds: 8);
/// 其他提醒聲音播過後多久內不播
const tdxVoiceAfterOther = Duration(seconds: 4);
/// 沒再出現多久就忘掉
const tdxVoiceForget = Duration(minutes: 15);

/// 播報用的距離：不到 1 公里四捨五入到 50 公尺（「350公尺」），以上四捨五入到 0.5 公里（「1公里」「1.5公里」）
String tdxVoiceDist(double d) {
  if (d < 975) return '${math.max(50, (d / 50).round() * 50)}公尺';
  final km = (d / 500).round() / 2;
  return km == km.roundToDouble() ? '${km.toInt()}公里' : '$km公里';
}

/// 關鍵字（標題或說明含有）→ (說法, 優先序)。依序比對，先符合的用
/// 優先序：0 最高（危險物、事故、災變）… 4 最低（壅塞）
const _keywords = <(List<String>, String, int)>[
  (['散落物', '掉落物', '落物'], '有散落物，請注意閃避', 0),
  (['落石', '坍方'], '有落石，請小心駕駛', 0),
  (['淹水', '積水'], '道路積水，請減速慢行', 0),
  (['濃霧'], '有濃霧，請開啟霧燈、保持車距', 0),
  (['事故', '車禍'], '有事故，請減速注意', 0),
  (['封閉', '封路'], '道路封閉，請注意改道', 1),
  (['故障'], '有故障車輛，請注意', 1),
  (['強風'], '有強風，請握穩方向盤', 1),
  (['出口壅塞', '匝道壅塞'], '出口匝道壅塞，下交流道請提早變換車道', 4),
];

/// EventType → (說法, 優先序)
(String, int) _byCode(int? code) => switch (code) {
  1 => ('有事故，請減速注意', 0),
  6 => ('有災變，請小心駕駛', 0),
  5 => ('交通管制，請依指示行駛', 1),
  2 => ('道路施工，注意車道縮減', 2),
  4 => ('有特殊狀況，請注意', 3),
  3 => ('壅塞，請注意前車', 4),
  _ => ('有路況，請注意', 3),
};

/// 事件的說法與優先序（不含距離）
(String, int) tdxVoicePhrase(TdxVoiceItem e) {
  final s = '${e.title} ${e.desc}';
  for (final (words, phrase, pri) in _keywords) {
    if (words.any(s.contains)) return (phrase, pri);
  }
  return _byCode(e.code);
}

/// 完整播報稿的片段：「前方1公里」＋「有事故，請減速注意」
List<String> tdxVoiceSegments(TdxVoiceItem e) => ['前方${tdxVoiceDist(e.d)}', tdxVoicePhrase(e).$1];
/// 完整播報稿：「前方1公里有事故，請減速注意」
String tdxVoiceText(TdxVoiceItem e) => tdxVoiceSegments(e).join();

/// 回堵長度（公里，0.5 為單位）與車速（5 為單位）的四捨五入
String _km(double l) => l == l.roundToDouble() ? '${l.toInt()}' : '$l';
int _kph(int v) => math.max(5, (v / 5).round() * 5);
/// 預先合成涵蓋的範圍：回堵長度 0.5–15 公里（更長說「15公里以上」）、車速 5–60 公里、距離 50 公尺–5 公里
const _maxQueueKm = 15.0, _maxKph = 60, _maxDistKm = 5.0;

/// 回堵的片段：「前方1.5公里」＋「回堵約3公里」（＋「以上」）＋「，車速約25公里」
/// （open = 回堵到路徑盡頭仍未結束，或超過 15 公里 →「以上」）
List<String> tdxQueueVoiceSegments(double d, double len, int avg, {bool open = false}) {
  final l = math.max(0.5, (len / 500).round() / 2);
  final over = l > _maxQueueKm;
  return [
    '前方${tdxVoiceDist(d)}', '回堵約${_km(over ? _maxQueueKm : l)}公里', if (open || over) '以上', '，車速約${_kph(avg)}公里',
  ];
}
String tdxQueueVoiceText(double d, double len, int avg, {bool open = false}) =>
    tdxQueueVoiceSegments(d, len, avg, open: open).join();

/// 車速驟降（取代嗶聲）的片段：「前方1公里」＋「車速驟降至30公里，請提早減速」；
/// 已經進入回堵（< 100 m）：「已進入回堵路段」＋「，車速約30公里」＋「，請注意前車」
List<String> tdxDropVoiceSegments(double d, int minKph) => d < tdxVoiceMinD
    ? ['已進入回堵路段', '，車速約${_kph(minKph)}公里', '，請注意前車']
    : ['前方${tdxVoiceDist(d)}', '車速驟降至${_kph(minKph)}公里，請提早減速'];
String tdxDropVoiceText(double d, int minKph) => tdxDropVoiceSegments(d, minKph).join();

/// 所有可能用到的片段（App 打開時依序預先合成，常用的在前）：
/// 分段距離（2 公里、1 公里、500、300 公尺）與事件說法先合成，再來其他距離、回堵、車速。共 100 段（重複的只算一次）
List<String> tdxVoiceAllSegments() {
  final out = <String>{
    for (final t in const ['前方2公里', '前方1公里', '前方500公尺', '前方300公尺']) t,
    for (final c in const [1, 2, 3, 4, 5, 6, null]) _byCode(c).$1,
    for (final (_, phrase, _) in _keywords) phrase,
    for (var m = 50; m < 1000; m += 50) '前方$m公尺',
    for (var k = 1.0; k <= _maxDistKm; k += .5) '前方${_km(k)}公里',
    for (var l = .5; l <= _maxQueueKm; l += .5) '回堵約${_km(l)}公里',
    '以上',
    for (var v = 5; v <= _maxKph; v += 5) '，車速約$v公里',
    for (var v = 5; v <= _maxKph; v += 5) '車速驟降至$v公里，請提早減速',
    '已進入回堵路段', '，請注意前車',
  };
  return out.toList();
}

/// 跨過幾段（d ≤ 段距離的段數）
int _crossed(double d, List<double> tiers) => tiers.where((t) => d <= t).length;

/// 播報排程（每次 TDX 更新呼叫 [update]，回傳這次要播的一句或 null）
class TdxVoiceAnnouncer {
  /// [update] 最近一次回傳的播報稿的片段（預先合成的語音用片段接起來播）
  List<String> lastSegments = const [];
  final _done = <String, int>{};      // 事件 ID → 已播到第幾段
  final _seen = <String, DateTime>{}; // 事件 ID → 最後一次出現
  DateTime? _lastSpoke;
  // 回堵
  DateTime? _queueSeen, _queueSpoke;
  bool _queueAnnounced = false;

  void reset() {
    _done.clear();
    _seen.clear();
    _lastSpoke = null;
    _queueSeen = _queueSpoke = null;
    _queueAnnounced = false;
  }

  /// 其他聲音（車速驟降）由外面播了：算進間隔
  void spokeElsewhere(DateTime now) => _lastSpoke = now;

  /// [busy]：openpilot 警示中或其他提醒剛播過 → 這次不播（事件保留，之後再補）
  String? update({required DateTime now, required String? auth, required List<TdxVoiceItem> items,
      ({double d, double len, int avg, bool open})? queue, bool busy = false}) {
    // 忘掉太久沒出現的事件
    for (final e in items) {
      _seen[e.id] = now;
    }
    _seen.removeWhere((id, t) {
      final old = now.difference(t) > tdxVoiceForget;
      if (old) _done.remove(id);
      return old;
    });

    // 回堵：消失 60 秒以上算結束
    if (queue != null && queue.d <= 3000 && queue.len >= 1000) {
      _queueSeen = now;
    } else if (_queueSeen != null && now.difference(_queueSeen!) > const Duration(seconds: 60)) {
      _queueSeen = null;
      _queueAnnounced = false;
    }

    if (busy) return null;
    if (_lastSpoke != null && now.difference(_lastSpoke!) < tdxVoiceGap) return null;

    // 事件：跨過新的一段、且還沒到（≥ 100 m）
    final tiers = tdxVoiceTiers(auth);
    TdxVoiceItem? best;
    var bestPri = 99, bestCrossed = 0;
    for (final e in items) {
      if (e.d < tdxVoiceMinD) continue;
      final c = _crossed(e.d, tiers);
      if (c == 0 || c <= (_done[e.id] ?? 0)) continue;
      final pri = tdxVoicePhrase(e).$2;
      if (best == null || pri < bestPri || (pri == bestPri && e.d < best.d)) {
        best = e;
        bestPri = pri;
        bestCrossed = c;
      }
    }

    // 回堵（國道）：優先序同壅塞（4）；事件比較重要就先播事件
    final q = queue;
    final queueDue = auth == 'Freeway' && q != null && !_queueAnnounced && _queueSeen != null &&
        q.d <= 3000 && q.len >= 1000 &&
        (_queueSpoke == null || now.difference(_queueSpoke!) >= const Duration(minutes: 3));
    if (q != null && queueDue && (best == null || bestPri >= 4)) { // q != null：讓 Dart 型別提升（queueDue 已含此條件）
      _queueAnnounced = true;
      _queueSpoke = now;
      _lastSpoke = now;
      lastSegments = tdxQueueVoiceSegments(q.d, q.len, q.avg, open: q.open);
      return lastSegments.join();
    }

    if (best == null) return null;
    _done[best.id] = bestCrossed;
    _lastSpoke = now;
    lastSegments = tdxVoiceSegments(best);
    return lastSegments.join();
  }
}
