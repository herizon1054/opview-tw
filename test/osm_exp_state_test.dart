// 道路畫面左側的前方提示標籤（2026-12-29：手機不再控制 E2E，只剩種類與距離）
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/selfdrive/ui/onroad/osm_exp_badge.dart';
import 'package:opview/services/osm/osm_exp_service.dart';

void main() {
  test('左側標籤：第一行種類（號誌、平交道、測速、彎道）、第二行距離', () {
    expect(osmExpBadgeLabels(const OsmExpState(running: true)), isEmpty);
    expect(osmExpBadgeLabels(const OsmExpState(running: true, sigM: 85.4, kind: 'rail')), [('平交道', '85 m')]);
    expect(osmExpBadgeLabels(const OsmExpState(running: true, sigM: 85, kind: 'signal')), [('號誌', '85 m')]);
    expect(osmExpBadgeLabels(const OsmExpState(running: true, sigM: 120, kind: 'signal',
        camM: 280.4, camLimit: 60, curveM: 231, curveKph: 55.2, curveR: 150)),
        [('號誌', '120 m'), ('測速', '280 m'), ('彎道', '231 m')]);
    // 已經過了 20 m 以上不顯示
    expect(osmExpBadgeLabels(const OsmExpState(running: true, sigM: -25, curveM: -30, curveKph: 50)), isEmpty);
  });
}
