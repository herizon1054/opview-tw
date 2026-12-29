// 動態 E2E（OSM）的前方目標標籤：道路畫面上「號誌 / 85 m」「平交道 / 60 m」「測速 / 280 m」「彎道 / 230 m」，有東西才出現。
//   2026-12-29：資料改由 comma 算好送來（selfdriveState.opviewOsm → UIState.osmTargets），手機只負責畫，不判斷也不控制。
//   第一行種類、第二行距離；橘色外框 = comma 正因為這一個切 E2E。
//   直向在道路畫面左側中上、橫向在右側實驗模式圖示下方；由上往下：號誌（路口 / 平交道）、測速、彎道。
import 'package:flutter/material.dart';
import 'package:opview/common/i18n.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';

class OsmExpBadge extends StatelessWidget {
  const OsmExpBadge({super.key, required this.targets, this.scale = 1, this.alignEnd = false});
  final List<OsmTarget> targets;
  final double scale;
  /// 橫向貼右邊：標籤靠右對齊
  final bool alignEnd;

  static const _gap = 6.0;

  /// [n] 個標籤的高度（右側其他元件讓位用）
  static double heightOf(double scale, int n) => n == 0 ? 0 : ((14 * 1.15 * 2 + 10) * n + _gap * (n - 1)) * scale;

  static String label(String kind) => switch (kind) {
    'junction' => tr('路口', 'Junction'),
    'rail' => tr('平交道', 'Rail'),
    'camera' => tr('測速', 'Camera'),
    'curve' => tr('彎道', 'Curve'),
    _ => tr('號誌', 'Signal'),
  };

  @override
  Widget build(BuildContext context) => IgnorePointer(child: Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
    children: [
      for (final (i, t) in targets.indexed) ...[
        if (i > 0) SizedBox(height: _gap * scale),
        _chip(label(t.kind), '${t.distM} m', t.e2e),
      ],
    ],
  ));

  Widget _chip(String kind, String dist, bool e2e) {
    final text = TextStyle(color: Colors.white, fontSize: 14 * scale, fontWeight: FontWeight.w600, height: 1.15,
        fontFeatures: const [FontFeature.tabularFigures()]);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10 * scale, vertical: 5 * scale),
      decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(14 * scale)),
      // 外框畫在內容上層：有沒有外框，標籤大小都一樣，不會跳動
      foregroundDecoration: e2e ? BoxDecoration(borderRadius: BorderRadius.circular(14 * scale),
          border: Border.all(color: const Color(0xFFFF9F0A), width: 2 * scale)) : null,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 12 * scale, height: 12 * scale,
            decoration: const BoxDecoration(color: Color(0xFF0A84FF), shape: BoxShape.circle)),
        SizedBox(width: 6 * scale),
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(kind, style: text), Text(dist, style: text),
        ]),
      ]),
    );
  }
}
