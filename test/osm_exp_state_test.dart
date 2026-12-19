// OsmExpState.wantsE2E：動態E2E模式-OSM判定要 comma 切實驗模式（右上角實驗模式符號，2026-12-18）
import 'package:flutter_test/flutter_test.dart';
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
  test('2026-12-19 左側標籤：號誌、測速、彎道；橘框只加在這次要 E2E 的那一個', () {
    expect(osmExpBadgeLabels(const OsmExpState(running: true)), isEmpty);
    expect(osmExpBadgeLabels(const OsmExpState(running: true, sigM: 85.4, kind: 'rail')), [('平交道 85 m', false)]);
    // 號誌要 E2E（沒有來源 = 舊行為，也加框）
    expect(osmExpBadgeLabels(const OsmExpState(running: true, sigM: 85, kind: 'signal', mode: 'blended')), [('號誌 85 m', true)]);
    final s = osmExpBadgeLabels(const OsmExpState(running: true, sigM: 120, kind: 'junction', mode: 'blended', cmdSrc: 'curve',
        camM: 280.4, camLimit: 60, curveM: 231, curveKph: 55.2, curveR: 150));
    expect(s, [('路口 120 m', false), ('測速 60 280 m', false), ('彎道 231 m 建議 55', true)]);
    expect(osmExpBadgeLabels(const OsmExpState(running: true, mode: 'blended', cmdSrc: 'spdcam', camM: 90, camLimit: 50)),
        [('測速 50 90 m', true)]);
    expect(osmExpBadgeLabels(const OsmExpState(running: true, camM: 90, camLimit: 50, camTest: true)), [('測速 50 90 m 測試', false)]);
    expect(osmExpBadgeLabels(const OsmExpState(running: true, mode: 'blended', cmdSrc: 'curve', curveM: 40, curveHold: true)),
        [('彎道 維持 40 m', true)]);
    // 已經過了 20 m 以上不顯示
    expect(osmExpBadgeLabels(const OsmExpState(running: true, sigM: -25, curveM: -30, curveKph: 50)), isEmpty);
  });
}
