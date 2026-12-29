// 動態E2E模式-OSM判定的小標籤（2026-12-08）：道路畫面上、實驗模式圖示下方
//   前方有號誌時顯示「號誌 85 m」（路口：「路口 85 m」）；comma 有收下時點是藍色，沒收下是灰色；沒有號誌不顯示。
//   2026-12-08 第二版：手機正在要求實驗模式時加橘色外框；comma 收到後照做（1.5 秒沒收到新指令自動失效）。
// 2026-12-19（依使用者「遇到號誌平交道橫向直向畫面左邊會有顯示 加入彎道與測速的顯示」）：
//   同一個位置往下多兩個標籤，各自有東西才出現（依使用者「只需要顯示號誌 平交道 彎道 測速 以及距離其他數值都不需要
//   位置不做變動」：只寫種類和距離，速限、建議車速等都不顯示）：
//   依使用者「距離改成第二行」：第一行種類、第二行距離，例如「號誌 / 120 m」。
//   ・測速：「測速 / 280 m」（前方 700 m 內有測速照相）
//   ・彎道：「彎道 / 230 m」（前方有會切 E2E 的急彎：預估側向加速度超過門檻的點，距離 = 到最急那點；
//     已經在彎道 E2E 維持中、前面沒有新的急彎點時，距離 = 維持到哪裡）
//   橘色外框只加在「這次要 E2E 的那一個」（號誌 / 測速 / 彎道），原本號誌標籤是只要在 E2E 就加框。
//   直向在道路畫面左側中上、橫向在實驗模式圖示下方（位置照舊），多個標籤由上往下：號誌、測速、彎道。
import 'package:flutter/material.dart';
import 'package:opview/services/app_platform.dart';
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
      final dot = s.commaOk == true ? const Color(0xFF0A84FF) : const Color(0xFF9E9E9E);
      return IgnorePointer(child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < chips.length; i++) ...[
            if (i > 0) SizedBox(height: 6 * scale),
            _chip(chips[i].$1, chips[i].$2, chips[i].$3, dot),
          ],
        ],
      ));
    },
  );

  Widget _chip(String kind, String dist, bool e2e, Color dot) => Container(
    padding: EdgeInsets.symmetric(horizontal: 10 * scale, vertical: 5 * scale),
    decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(14 * scale),
        border: e2e ? Border.all(color: const Color(0xFFFF9F0A), width: 2 * scale) : null),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 12 * scale, height: 12 * scale, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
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

/// 左側標籤：(種類, 距離, 是否加橘框)（由上往下：號誌、測速、彎道），測試用
List<(String, String, bool)> osmExpBadgeLabels(OsmExpState s) {
  final out = <(String, String, bool)>[];
  final e2e = osmControlAllowed && s.mode == 'blended';
  final d = s.sigM;
  if (d != null && d >= -20) {
    final name = s.kind == 'junction' ? '路口' : s.kind == 'rail' ? '平交道' : '號誌';
    // cmdSrc null（沒有來源）時照舊：在 E2E 就加框
    out.add((name, '${d.round()} m', e2e && (s.cmdSrc == null || s.cmdSrc == 'signal')));
  }
  final cm = s.camM;
  if (cm != null) {
    out.add(('測速', '${cm.round()} m', e2e && s.cmdSrc == 'spdcam'));
  }
  final vm = s.curveM;
  if (vm != null && vm >= -20) {
    out.add(('彎道', '${vm.round()} m', e2e && s.cmdSrc == 'curve'));
  }
  return out;
}
