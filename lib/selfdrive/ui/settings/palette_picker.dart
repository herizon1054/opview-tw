// 介面配色選擇（主畫面「介面配色」按鈕開啟；2026-11-16 從顯示設定移到主畫面）
//
// 點色塊立即套用並記住（ViewerSettings.setPalette → viewer_palette）。
// 會換 / 不會換的範圍見 lib/selfdrive/ui/ui_palette.dart 與 UI_PALETTE_zh-TW.md。

import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/ui_palette.dart';
import 'package:opview/services/viewer_settings.dart';
import 'package:opview/selfdrive/ui/settings/help_text.dart';

const paletteHelp = '選擇 opview 介面的主色與深色底，點一下立即套用並記住。\n\n'
    '【會跟著換】\n'
    '・車速 / MAX 數字、LIVE、側欄與操作列、按鈕\n'
    '・儀表卡片、路況卡、停車面板的底色與邊框\n'
    '・前車鎖定框（20 公尺內固定亮紅色）\n'
    '・主畫面、設定頁的標題與開關\n\n'
    '【不會換（顏色本身有意義）】\n'
    '・警示列、方向燈、盲點、近距離警示\n'
    '・自動煞車維持紅綠、LINE 綠\n'
    '・TDX 壅塞分級、紅綠燈與起步提示\n'
    '・行駛預測線（與 openpilot 原版相同）、彩虹模式\n'
    '・E2E 模式琥珀色、openpilot 啟用狀態邊框\n\n'
    '【注意】\n'
    '・「青綠（預設）」與改版前的配色相同\n'
    '・橫向 HUD（吉米 / BMW / 賓士）的錶面用各自的配色，只有前車 L1 標記跟著主色';

Future<void> showPalettePicker(BuildContext context, ViewerSettings settings) => showDialog<void>(
  context: context,
  builder: (ctx) => ListenableBuilder(
    listenable: settings,
    builder: (ctx, _) => AlertDialog(
      title: const Row(children: [
        Icon(Icons.palette_outlined),
        SizedBox(width: 8),
        Text('介面配色'),
      ]),
      content: SizedBox(width: 420, child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          // 每格同寬：直向手機（寬度 < 360）一欄、較寬時兩欄；名稱靠左、色點靠右，選取時只換顏色，排版不會跳動
          LayoutBuilder(builder: (ctx, box) {
            const gap = 8.0;
            final cols = box.maxWidth >= 360 ? 2 : 1;
            final w = ((box.maxWidth - gap * (cols - 1)) / cols).floorToDouble();
            return Wrap(spacing: gap, runSpacing: gap, children: [
              for (final p in opPalettes)
                SizedBox(width: w, child: PaletteChip(palette: p, selected: settings.palette == p.id,
                  onTap: () => settings.setPalette(p.id))),
            ]);
          }),
          const SizedBox(height: 14),
          helpBody(ctx, paletteHelp),
        ]))),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('完成'))],
    ),
  ),
);

/// 配色色塊：用該配色的卡片底 + 主色圓點預覽，選中加主色框與勾號。
/// 選取 / 未選取尺寸完全相同（框線固定 2、字重固定、勾號位置永遠保留），避免排版跳動。
class PaletteChip extends StatelessWidget {
  final OpPalette palette;
  final bool selected;
  final VoidCallback onTap;
  const PaletteChip({super.key, required this.palette, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected, button: true, label: '介面配色：${palette.name}',
    child: Material(
      color: palette.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: selected ? palette.accent : palette.accent.withAlpha(70), width: 2)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(children: [
          // 名稱在前（靠左對齊），色點與勾號在後（靠右），每格對齊整齊
          Expanded(child: Text(palette.name, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600,
                  color: selected ? palette.accent : Colors.white70))),
          const SizedBox(width: 6),
          // 色點：單色配色一顆主色；多彩配色（糖果色）把每種顏色都排出來
          for (var i = 0; i < palette.swatch.length; i++)
            Padding(padding: EdgeInsets.only(left: i == 0 ? 0 : 2),
              child: Container(width: palette.swatch.length > 1 ? 9 : 14, height: palette.swatch.length > 1 ? 9 : 14,
                decoration: BoxDecoration(color: palette.swatch[i], shape: BoxShape.circle))),
          const SizedBox(width: 4),
          // 勾號位置永遠保留，只切換顯示
          Visibility(visible: selected, maintainSize: true, maintainAnimation: true, maintainState: true,
            child: Icon(Icons.check_rounded, size: 16, color: palette.accent)),
        ]))),
    ),
  );
}
