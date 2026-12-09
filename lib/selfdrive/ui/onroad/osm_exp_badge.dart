// 動態E2E模式-OSM判定的小標籤（2026-12-08）：道路畫面上、實驗模式圖示下方
//   前方有號誌時顯示「號誌 85 m」（路口：「路口 85 m」）；comma 有收下時點是藍色，沒收下是灰色；沒有號誌不顯示。
//   2026-12-08 第二版：手機正在要求實驗模式時加橘色外框；comma 收到後照做（1.5 秒沒收到新指令自動失效）。
import 'package:flutter/material.dart';
import 'package:opview/services/osm/osm_exp_service.dart';

class OsmExpBadge extends StatelessWidget {
  const OsmExpBadge({super.key, this.scale = 1});
  final double scale;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<OsmExpState>(
    valueListenable: OsmExpService.instance.state,
    builder: (context, s, _) {
      final d = s.sigM;
      if (!s.running || d == null || d < -20) return const SizedBox.shrink();
      final c = s.commaOk == true ? const Color(0xFF0A84FF) : const Color(0xFF9E9E9E);
      return IgnorePointer(child: Container(
        padding: EdgeInsets.symmetric(horizontal: 10 * scale, vertical: 5 * scale),
        decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(14 * scale),
            border: s.mode == 'blended' ? Border.all(color: const Color(0xFFFF9F0A), width: 2 * scale) : null),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 12 * scale, height: 12 * scale, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          SizedBox(width: 6 * scale),
          Text('${s.kind == 'junction' ? '路口' : s.kind == 'rail' ? '平交道' : '號誌'} ${d.round()} m', style: TextStyle(color: Colors.white,
              fontSize: 14 * scale, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
      ));
    },
  );
}
