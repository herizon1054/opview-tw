// 2026-12-22：路口相機偵測距離依車速和辨識延遲拉長；背景偵測分數門檻 0.3（osm_exp_service.dart、traffic_signal.dart）
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/object_detection.dart';
import 'package:opview/services/osm/osm_exp_service.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/traffic_signal.dart';

void main() {
  test('相機：開始掃描 = 進入距離 + 車速 ×（延遲 + 啟動），200–300 m；確認上限 130–160 m', () {
    for (final kph in [30.0, 50.0, 70.0, 90.0]) {
      final v = kph / 3.6;
      final e = ExpDecider.enterM(v);
      expect(OsmExpService.camScanM(v, latS: 1.0), closeTo((e + v * 3).clamp(200, 300), 1e-9));
      expect(OsmExpService.camConfM(v, latS: 1.0), closeTo((e + v).clamp(130, 160), 1e-9));
    }
    expect(OsmExpService.camScanM(90 / 3.6, latS: 1.0), greaterThan(OsmExpService.cameraAheadM), reason: '高速提早開始');
    expect(OsmExpService.camConfM(30 / 3.6, latS: 1.0), OsmExpService.camConfirmMaxM, reason: '低速照舊 130 m');
  });

  test('號誌框分數門檻：預設 0.4（3D 畫面），背景偵測 0.3', () {
    bool box(double s, {double? min}) =>
        min == null ? IntersectionCue.aheadBox(s, .45, .2, .55, .3) : IntersectionCue.aheadBox(s, .45, .2, .55, .3, minScore: min);
    expect(box(.35), isFalse);
    expect(box(.4), isTrue);
    expect(box(.3, min: ObjectDetectionService.signalOnlyMinScore), isTrue);
    expect(box(.29, min: ObjectDetectionService.signalOnlyMinScore), isFalse);
  });
}
