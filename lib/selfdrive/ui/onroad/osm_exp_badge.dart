// 前方提示的小標籤：道路畫面上顯示前方的號誌 / 平交道與距離（移植自 opview-tw newmain）
//   第一行種類、第二行距離，例如「號誌 / 120 m」；前方沒有目標就不顯示。
//   直向在道路畫面左側中上，橫向在右上角實驗模式圖示下方（靠右對齊）。
//   2026-12-29：手機不再控制 E2E，拿掉「正在要求 E2E」的橘色外框和「comma 已收到」的圓點顏色。
//   和 newmain 不同（刻意）：沒有測速標籤；文字有中英文。
import 'package:flutter/material.dart';
import 'package:opview/common/i18n.dart';
import 'package:opview/services/osm/osm_exp_service.dart';

class OsmExpBadge extends StatelessWidget {
  const OsmExpBadge({super.key, this.scale = 1, this.alignEnd = false});
  final double scale;
  /// 橫向貼右邊：標籤靠右對齊
  final bool alignEnd;

  static const _gap = 6.0;

  /// [n] 個標籤的高度（排版讓位用）
  static double heightOf(double scale, [int n = 1]) => ((14 * 1.15 * 2 + 10) * n + _gap * (n - 1)) * scale;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<OsmExpState>(
    valueListenable: OsmExpService.instance.state,
    builder: (context, s, _) {
      final labels = osmExpBadgeLabels(s);
      if (labels.isEmpty) return const SizedBox.shrink();
      return IgnorePointer(child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          for (final (i, l) in labels.indexed) ...[
            if (i > 0) SizedBox(height: _gap * scale),
            _chip(l.$1, l.$2),
          ],
        ],
      ));
    },
  );

  Widget _chip(String kind, String dist) {
    final text = TextStyle(color: Colors.white, fontSize: 14 * scale, fontWeight: FontWeight.w600, height: 1.15,
        fontFeatures: const [FontFeature.tabularFigures()]);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10 * scale, vertical: 5 * scale),
      decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(14 * scale)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 12 * scale, height: 12 * scale, decoration: const BoxDecoration(color: Color(0xFF0A84FF), shape: BoxShape.circle)),
        SizedBox(width: 6 * scale),
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(kind, style: text), Text(dist, style: text),
        ]),
      ]),
    );
  }
}

/// (種類, 距離)，由上往下：號誌、彎道；沒有目標、或已經過了 20 m 的不列
List<(String, String)> osmExpBadgeLabels(OsmExpState s) {
  if (!s.running) return const [];
  final d = s.sigM, c = s.curveM;
  return [
    if (d != null && d >= -20)
      (switch (s.kind) {
        'junction' => tr('路口', 'Junction'), 'rail' => tr('平交道', 'Rail'), _ => tr('號誌', 'Signal') },
        '${d.round()} m'),
    if (c != null && c >= -20) (tr('彎道', 'Curve'), '${c.round()} m'),
  ];
}
