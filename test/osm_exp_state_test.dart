// OsmExpState.wantsE2E：動態E2E模式-OSM判定要 comma 切實驗模式（右上角實驗模式符號，2026-12-18）
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/common/i18n.dart';
import 'package:opview/selfdrive/ui/onroad/osm_exp_badge.dart';
import 'package:opview/services/osm/osm_exp_service.dart';

void main() {
  test('wantsE2E only when running, sending blended and not rejected by comma', () {
    expect(const OsmExpState().wantsE2E, false);
    expect(const OsmExpState(running: true).wantsE2E, false, reason: '不介入（null）');
    expect(const OsmExpState(running: true, mode: 'blended').wantsE2E, true, reason: '還沒送過也算');
    expect(const OsmExpState(running: true, mode: 'blended', commaOk: true).wantsE2E, true);
    expect(const OsmExpState(running: true, mode: 'blended', commaOk: false).wantsE2E, false,
        reason: 'comma 拒收（分支不支援 / 連不到）時 comma 不會切');
    expect(const OsmExpState(running: false, mode: 'blended', commaOk: true).wantsE2E, false);
  });
  test('標籤：第一行種類、第二行距離；沒有目標或過了 20 m 不顯示；中英文', () {
    expect(osmExpBadgeLabel(const OsmExpState(sigM: 85)), isNull, reason: '沒在跑');
    expect(osmExpBadgeLabel(const OsmExpState(running: true)), isNull);
    expect(osmExpBadgeLabel(const OsmExpState(running: true, sigM: 85.4, kind: 'rail')), ('平交道', '85 m'));
    expect(osmExpBadgeLabel(const OsmExpState(running: true, sigM: 85, kind: 'signal')), ('號誌', '85 m'));
    expect(osmExpBadgeLabel(const OsmExpState(running: true, sigM: -25, kind: 'signal')), isNull);
    AppLang.instance.debugSet(LangMode.en);
    addTearDown(() => AppLang.instance.debugSet(LangMode.zh));
    expect(osmExpBadgeLabel(const OsmExpState(running: true, sigM: 85, kind: 'junction')), ('Junction', '85 m'));
  });
}
