// 前方號誌提示的標籤（2026-12-29：手機不再控制 E2E，沒有橘框與「comma 已收到」）
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/common/i18n.dart';
import 'package:opview/selfdrive/ui/onroad/osm_exp_badge.dart';
import 'package:opview/services/osm/osm_exp_service.dart';

void main() {
  test('標籤：第一行種類、第二行距離；沒在跑、沒有目標、過了 20 m 不顯示；中英文', () {
    expect(osmExpBadgeLabels(const OsmExpState(sigM: 85)), isEmpty, reason: '沒在跑');
    expect(osmExpBadgeLabels(const OsmExpState(running: true)), isEmpty);
    expect(osmExpBadgeLabels(const OsmExpState(running: true, sigM: 85.4, kind: 'rail')), [('平交道', '85 m')]);
    expect(osmExpBadgeLabels(const OsmExpState(running: true, sigM: 120, kind: 'signal')), [('號誌', '120 m')]);
    expect(osmExpBadgeLabels(const OsmExpState(running: true, sigM: -25, kind: 'signal')), isEmpty);
    AppLang.instance.debugSet(LangMode.en);
    addTearDown(() => AppLang.instance.debugSet(LangMode.zh));
    expect(osmExpBadgeLabels(const OsmExpState(running: true, sigM: 85, kind: 'junction')), [('Junction', '85 m')]);
  });
}
