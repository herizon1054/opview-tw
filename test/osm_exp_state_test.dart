// OsmExpState.wantsE2E：動態E2E模式-OSM判定要 comma 切實驗模式（右上角實驗模式符號，2026-12-18）
import 'package:flutter_test/flutter_test.dart';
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
}
