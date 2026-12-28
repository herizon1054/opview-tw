// 動態E2E模式-OSM判定的小標籤：道路畫面上顯示前方的號誌 / 平交道 / 路口與距離（移植自 opview-tw newmain）
//   第一行種類、第二行距離，例如「號誌 / 120 m」；前方沒有目標就不顯示。
//   圓點：藍 = comma 已收到指令，灰 = 沒收下；橘色外框 = 正在要求 E2E（comma 1.5 秒沒收到新指令自動失效）。
//   直向在道路畫面左側中上，橫向在右上角實驗模式圖示下方。
//   和 newmain 不同（刻意）：沒有測速、彎道標籤；文字有中英文。
import 'package:flutter/material.dart';
import 'package:opview/common/i18n.dart';
import 'package:opview/services/osm/osm_exp_service.dart';

class OsmExpBadge extends StatelessWidget {
  const OsmExpBadge({super.key, this.scale = 1});
  final double scale;

  /// 標籤高度（排版讓位用）
  static double heightOf(double scale) => (14 * 1.15 * 2 + 10) * scale;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<OsmExpState>(
    valueListenable: OsmExpService.instance.state,
    builder: (context, s, _) {
      final label = osmExpBadgeLabel(s);
      if (label == null) return const SizedBox.shrink();
      final text = TextStyle(color: Colors.white, fontSize: 14 * scale, fontWeight: FontWeight.w600, height: 1.15,
          fontFeatures: const [FontFeature.tabularFigures()]);
      return IgnorePointer(child: Container(
        padding: EdgeInsets.symmetric(horizontal: 10 * scale, vertical: 5 * scale),
        decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(14 * scale),
            border: s.mode == 'blended' ? Border.all(color: const Color(0xFFFF9F0A), width: 2 * scale) : null),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 12 * scale, height: 12 * scale, decoration: BoxDecoration(
              color: s.commaOk == true ? const Color(0xFF0A84FF) : const Color(0xFF9E9E9E), shape: BoxShape.circle)),
          SizedBox(width: 6 * scale),
          Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label.$1, style: text), Text(label.$2, style: text),
          ]),
        ]),
      ));
    },
  );
}

/// (種類, 距離)；沒有目標、或已經過了 20 m = null
(String, String)? osmExpBadgeLabel(OsmExpState s) {
  final d = s.sigM;
  if (!s.running || d == null || d < -20) return null;
  final name = switch (s.kind) {
    'junction' => tr('路口', 'Junction'), 'rail' => tr('平交道', 'Rail'), _ => tr('號誌', 'Signal') };
  return (name, '${d.round()} m');
}
