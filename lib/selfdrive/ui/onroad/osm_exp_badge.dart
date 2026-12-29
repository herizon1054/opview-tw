// 前方提示的小標籤：道路畫面上「號誌 / 85 m」「平交道 / 60 m」「測速 / 280 m」，各自有東西才出現。
//   只顯示種類（第一行）和距離（第二行）。直向在道路畫面左側中上、橫向在右側圖示下方；由上往下：號誌、測速、彎道。
//   2026-12-29：手機不再控制 E2E，拿掉「正在要求 E2E」的橘色外框和「comma 已收到」的藍點。
import 'package:flutter/material.dart';
import 'package:opview/services/osm/osm_exp_service.dart';

class OsmExpBadge extends StatelessWidget {
  const OsmExpBadge({super.key, this.scale = 1, this.alignEnd = false});
  final double scale;
  /// 橫向貼右邊：標籤靠右對齊
  final bool alignEnd;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<OsmExpState>(
    valueListenable: OsmExpService.instance.state,
    builder: (context, s, _) {
      if (!s.running) return const SizedBox.shrink();
      final chips = osmExpBadgeLabels(s);
      if (chips.isEmpty) return const SizedBox.shrink();
      return IgnorePointer(child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < chips.length; i++) ...[
            if (i > 0) SizedBox(height: 6 * scale),
            _chip(chips[i].$1, chips[i].$2),
          ],
        ],
      ));
    },
  );

  Widget _chip(String kind, String dist) => Container(
    padding: EdgeInsets.symmetric(horizontal: 10 * scale, vertical: 5 * scale),
    decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(14 * scale)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 12 * scale, height: 12 * scale, decoration: const BoxDecoration(color: Color(0xFF0A84FF), shape: BoxShape.circle)),
      SizedBox(width: 6 * scale),
      // 第一行種類、第二行距離（2026-12-19）
      Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(kind, style: TextStyle(color: Colors.white, fontSize: 14 * scale, fontWeight: FontWeight.w600, height: 1.15)),
        Text(dist, style: TextStyle(color: Colors.white, fontSize: 14 * scale, fontWeight: FontWeight.w600, height: 1.15,
            fontFeatures: const [FontFeature.tabularFigures()])),
      ]),
    ]),
  );
}

/// 左側標籤：(種類, 距離)（由上往下：號誌、測速、彎道），測試用
List<(String, String)> osmExpBadgeLabels(OsmExpState s) {
  final out = <(String, String)>[];
  final d = s.sigM;
  if (d != null && d >= -20) {
    out.add((s.kind == 'junction' ? '路口' : s.kind == 'rail' ? '平交道' : '號誌', '${d.round()} m'));
  }
  final cm = s.camM;
  if (cm != null) out.add(('測速', '${cm.round()} m'));
  final vm = s.curveM;
  if (vm != null && vm >= -20) out.add(('彎道', '${vm.round()} m'));
  return out;
}
