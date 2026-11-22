// TDX 語音播報（lib/services/tdx/tdx_voice.dart）：播報稿、距離分段、去重、間隔、優先序、回堵
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/tdx/tdx_voice.dart';

TdxVoiceItem _e(String id, int? code, double d, {String title = '', String desc = ''}) =>
    TdxVoiceItem(id: id, code: code, title: title, desc: desc, d: d);

void main() {
  final t0 = DateTime(2026, 11, 22, 8);
  DateTime at(int s) => t0.add(Duration(seconds: s));

  test('distance wording: 50 m steps under 1 km, 0.5 km steps above', () {
    expect(tdxVoiceDist(120), '100公尺');
    expect(tdxVoiceDist(340), '350公尺');
    expect(tdxVoiceDist(500), '500公尺');
    expect(tdxVoiceDist(960), '950公尺');
    expect(tdxVoiceDist(980), '1公里');
    expect(tdxVoiceDist(1240), '1公里');
    expect(tdxVoiceDist(1260), '1.5公里');
    expect(tdxVoiceDist(2000), '2公里');
    expect(tdxVoiceDist(20), '50公尺'); // 最少 50 公尺
  });

  test('phrases by EventType, overridden by clearer keywords in the title / description', () {
    expect(tdxVoiceText(_e('a', 1, 1000)), '前方1公里有事故，請減速注意');
    expect(tdxVoiceText(_e('a', 2, 500)), '前方500公尺道路施工，注意車道縮減');
    expect(tdxVoiceText(_e('a', 3, 1500)), '前方1.5公里壅塞，請注意前車');
    expect(tdxVoiceText(_e('a', 4, 1000)), '前方1公里有特殊狀況，請注意');
    expect(tdxVoiceText(_e('a', 5, 1000)), '前方1公里交通管制，請依指示行駛');
    expect(tdxVoiceText(_e('a', 6, 2000)), '前方2公里有災變，請小心駕駛');
    expect(tdxVoiceText(_e('a', null, 300)), '前方300公尺有路況，請注意');
    // 關鍵字優先
    expect(tdxVoiceText(_e('a', 4, 1000, title: '外側車道散落物')), '前方1公里有散落物，請注意閃避');
    expect(tdxVoiceText(_e('a', 6, 1000, desc: '邊坡落石')), '前方1公里有落石，請小心駕駛');
    expect(tdxVoiceText(_e('a', 3, 500, title: '出口壅塞')), '前方500公尺出口匝道壅塞，下交流道請提早變換車道');
    expect(tdxVoiceText(_e('a', 5, 1000, title: '道路封閉')), '前方1公里道路封閉，請注意改道');
    expect(tdxVoiceText(_e('a', 4, 1000, title: '車輛故障')), '前方1公里有故障車輛，請注意');
    expect(tdxVoiceText(_e('a', 4, 1000, title: '道路積水')), '前方1公里道路積水，請減速慢行');
    // 地名含「霧」不算濃霧（霧峰）
    expect(tdxVoiceText(_e('a', 2, 1000, title: '霧峰路段施工')), '前方1公里道路施工，注意車道縮減');
    // 優先序
    expect(tdxVoicePhrase(_e('a', 1, 0)).$2, 0);
    expect(tdxVoicePhrase(_e('a', 5, 0)).$2, 1);
    expect(tdxVoicePhrase(_e('a', 2, 0)).$2, 2);
    expect(tdxVoicePhrase(_e('a', 4, 0)).$2, 3);
    expect(tdxVoicePhrase(_e('a', 3, 0)).$2, 4);
    expect(tdxVoicePhrase(_e('a', 4, 0, title: '散落物')).$2, 0);
  });

  test('queue and drop wording', () {
    expect(tdxQueueVoiceText(1500, 3000, 25), '前方1.5公里回堵約3公里，車速約25公里');
    expect(tdxQueueVoiceText(800, 1300, 23, open: true), '前方800公尺回堵約1.5公里以上，車速約25公里');
    expect(tdxQueueVoiceText(800, 200, 2), '前方800公尺回堵約0.5公里，車速約5公里');
    expect(tdxDropVoiceText(1000, 32), '前方1公里車速驟降至30公里，請提早減速');
    expect(tdxDropVoiceText(30, 18), '已進入回堵路段，車速約20公里，請注意前車');
  });

  test('freeway: announce at 2 km, 1 km and 500 m, once each', () {
    final a = TdxVoiceAnnouncer();
    String? u(int s, double d) =>
        a.update(now: at(s), auth: 'Freeway', items: [_e('acc', 1, d)]);
    expect(u(0, 2600), isNull);                        // 還沒到 2 公里
    expect(u(1, 1980), '前方2公里有事故，請減速注意');
    expect(u(20, 1500), isNull);                       // 同一段不重複
    expect(u(40, 990), '前方1公里有事故，請減速注意');
    expect(u(60, 480), '前方500公尺有事故，請減速注意');
    expect(u(80, 200), isNull);                        // 已經播完最後一段
    expect(u(90, 60), isNull);
  });

  test('first seen inside a nearer tier: announce once with the real distance; not under 100 m', () {
    final a = TdxVoiceAnnouncer();
    expect(a.update(now: at(0), auth: 'Freeway', items: [_e('x', 2, 760)]), '前方750公尺道路施工，注意車道縮減');
    expect(a.update(now: at(20), auth: 'Freeway', items: [_e('x', 2, 700)]), isNull); // 同在 1 公里段
    expect(a.update(now: at(40), auth: 'Freeway', items: [_e('x', 2, 450)]), '前方450公尺道路施工，注意車道縮減');
    final b = TdxVoiceAnnouncer();
    expect(b.update(now: at(0), auth: 'City', items: [_e('y', 1, 90)]), isNull); // 不到 100 公尺
  });

  test('tiers depend on road type', () {
    expect(tdxVoiceTiers('Freeway'), [2000, 1000, 500]);
    expect(tdxVoiceTiers('Highway'), [1000, 500]);
    expect(tdxVoiceTiers('City'), [300]);
    expect(tdxVoiceTiers(null), [300]);
    final a = TdxVoiceAnnouncer();
    expect(a.update(now: at(0), auth: 'Highway', items: [_e('h', 2, 1500)]), isNull);
    expect(a.update(now: at(1), auth: 'Highway', items: [_e('h', 2, 950)]), isNotNull);
    expect(a.update(now: at(20), auth: 'Highway', items: [_e('h', 2, 400)]), isNotNull);
    final c = TdxVoiceAnnouncer();
    expect(c.update(now: at(0), auth: 'City', items: [_e('c', 1, 500)]), isNull);
    expect(c.update(now: at(1), auth: null, items: [_e('c', 1, 280)]), '前方300公尺有事故，請減速注意');
  });

  test('8 s gap, priority (accident before congestion), nearer first within the same priority', () {
    final a = TdxVoiceAnnouncer();
    final items = [_e('jam', 3, 900), _e('work', 2, 950), _e('acc', 1, 980)];
    expect(a.update(now: at(0), auth: 'Freeway', items: items), contains('事故'));
    expect(a.update(now: at(3), auth: 'Freeway', items: items), isNull);       // 間隔不到 8 秒
    expect(a.update(now: at(8), auth: 'Freeway', items: items), contains('施工'));
    expect(a.update(now: at(16), auth: 'Freeway', items: items), contains('壅塞'));
    expect(a.update(now: at(24), auth: 'Freeway', items: items), isNull);
    // 同優先序：近的先
    final b = TdxVoiceAnnouncer();
    final two = [_e('far', 2, 950), _e('near', 2, 600)];
    expect(b.update(now: at(0), auth: 'Freeway', items: two), '前方600公尺道路施工，注意車道縮減');
    expect(b.update(now: at(8), auth: 'Freeway', items: two), '前方950公尺道路施工，注意車道縮減');
  });

  test('busy (openpilot alert / other sound) postpones, then announces with the current distance', () {
    final a = TdxVoiceAnnouncer();
    expect(a.update(now: at(0), auth: 'Freeway', items: [_e('a', 1, 1900)], busy: true), isNull);
    expect(a.update(now: at(5), auth: 'Freeway', items: [_e('a', 1, 1700)]), '前方1.5公里有事故，請減速注意');
    // 其他地方播了（車速驟降）：算進 8 秒間隔
    final b = TdxVoiceAnnouncer();
    b.spokeElsewhere(at(0));
    expect(b.update(now: at(2), auth: 'Freeway', items: [_e('a', 1, 1900)]), isNull);
    expect(b.update(now: at(8), auth: 'Freeway', items: [_e('a', 1, 1800)]), isNotNull);
  });

  test('queue: once per episode on freeways, after more important events, 3 min apart', () {
    final a = TdxVoiceAnnouncer();
    const q = (d: 1500.0, len: 3000.0, avg: 25, open: false);
    expect(a.update(now: at(0), auth: 'Freeway', items: const [], queue: q), '前方1.5公里回堵約3公里，車速約25公里');
    expect(a.update(now: at(30), auth: 'Freeway', items: const [], queue: q), isNull); // 同一段不重複
    // 回堵消失 60 秒以上 → 新的一段，但距上次不到 3 分鐘
    expect(a.update(now: at(40), auth: 'Freeway', items: const []), isNull);
    expect(a.update(now: at(120), auth: 'Freeway', items: const []), isNull);
    expect(a.update(now: at(130), auth: 'Freeway', items: const [], queue: q), isNull);
    expect(a.update(now: at(181), auth: 'Freeway', items: const [], queue: q), isNotNull);
    // 太短（< 1 公里）、太遠（> 3 公里）、不是國道：不播
    final b = TdxVoiceAnnouncer();
    expect(b.update(now: at(0), auth: 'Freeway', items: const [], queue: (d: 500.0, len: 800.0, avg: 20, open: false)), isNull);
    expect(b.update(now: at(10), auth: 'Freeway', items: const [], queue: (d: 3500.0, len: 3000.0, avg: 20, open: false)), isNull);
    expect(b.update(now: at(20), auth: 'Highway', items: const [], queue: q), isNull);
    // 事故比回堵重要：先播事故，下一次再播回堵
    final c = TdxVoiceAnnouncer();
    expect(c.update(now: at(0), auth: 'Freeway', items: [_e('acc', 1, 1900)], queue: q), contains('事故'));
    expect(c.update(now: at(8), auth: 'Freeway', items: [_e('acc', 1, 1850)], queue: q), contains('回堵'));
  });

  test('events not seen for 15 minutes are forgotten', () {
    final a = TdxVoiceAnnouncer();
    expect(a.update(now: at(0), auth: 'City', items: [_e('z', 1, 250)]), isNotNull);
    expect(a.update(now: at(20), auth: 'City', items: [_e('z', 1, 200)]), isNull);
    expect(a.update(now: at(20 + 16 * 60), auth: 'City', items: const []), isNull);
    expect(a.update(now: at(21 + 16 * 60), auth: 'City', items: [_e('z', 1, 250)]), isNotNull);
  });

  test('pre-synthesized segments: every sentence is built from segments in tdxVoiceAllSegments', () {
    final all = tdxVoiceAllSegments();
    expect(all.length, 100);
    expect(all.toSet().length, all.length); // 不重複
    expect(all.take(4), ['前方2公里', '前方1公里', '前方500公尺', '前方300公尺']); // 常用的先合成
    final set = all.toSet();
    // 句子 = 片段接起來
    expect(tdxVoiceSegments(_e('a', 1, 1000)), ['前方1公里', '有事故，請減速注意']);
    expect(tdxQueueVoiceSegments(800, 1300, 23, open: true), ['前方800公尺', '回堵約1.5公里', '以上', '，車速約25公里']);
    expect(tdxDropVoiceSegments(30, 18), ['已進入回堵路段', '，車速約20公里', '，請注意前車']);
    expect(tdxDropVoiceSegments(1000, 32).join(), tdxDropVoiceText(1000, 32));
    // 回堵超過 15 公里：「15公里以上」
    expect(tdxQueueVoiceText(1000, 18000, 10), '前方1公里回堵約15公里以上，車速約10公里');
    // 掃過所有會播的情況：每個片段都有預先合成
    for (var d = 100.0; d <= 5000; d += 10) {
      for (final code in [1, 2, 3, 4, 5, 6, null]) {
        expect(set.containsAll(tdxVoiceSegments(_e('x', code, d))), isTrue, reason: 'event $code @ $d');
      }
      for (final title in ['散落物', '落石', '積水', '濃霧', '封閉', '故障', '強風', '出口壅塞']) {
        expect(set.containsAll(tdxVoiceSegments(_e('x', 4, d, title: title))), isTrue, reason: '$title @ $d');
      }
    }
    for (var d = 0.0; d <= 3000; d += 25) {
      for (var v = 0; v <= 60; v++) {
        expect(set.containsAll(tdxDropVoiceSegments(d, v)), isTrue, reason: 'drop $d $v');
        for (final len in [0.0, 400, 1000, 2600, 9800, 15000, 30000]) {
          expect(set.containsAll(tdxQueueVoiceSegments(d, len.toDouble(), v, open: len > 9000)), isTrue,
              reason: 'queue $d $len $v');
        }
      }
    }
    // 試聽稿也在裡面
    expect(set.containsAll(['前方1公里', '有事故，請減速注意']), isTrue);
  });

  test('announcer exposes the segments of what it returned', () {
    final a = TdxVoiceAnnouncer();
    final t = a.update(now: at(0), auth: 'Freeway', items: [_e('acc', 1, 990)]);
    expect(t, '前方1公里有事故，請減速注意');
    expect(a.lastSegments, ['前方1公里', '有事故，請減速注意']);
    expect(a.lastSegments.join(), t);
    final b = TdxVoiceAnnouncer();
    final q = b.update(now: at(0), auth: 'Freeway', items: const [], queue: (d: 1500.0, len: 3000.0, avg: 25, open: false));
    expect(b.lastSegments.join(), q);
  });

  test('parses tdxReport voice items', () {
    final items = TdxVoiceItem.listFrom([
      {'id': 'e1', 'code': 1, 'title': '事故', 'desc': '內線', 'd': 850.0},
      {'id': 'e2', 'code': null, 'title': '', 'desc': '', 'd': 1200},
      {'id': 3, 'd': 10.0},                 // id 不是字串
      {'id': 'e4', 'd': double.nan},        // 距離無效
      'junk',
    ]);
    expect(items.map((e) => e.id).toList(), ['e1', 'e2']);
    expect(items.first.code, 1);
    expect(items[1].d, 1200);
    expect(TdxVoiceItem.listFrom(null), isEmpty);
  });
}
