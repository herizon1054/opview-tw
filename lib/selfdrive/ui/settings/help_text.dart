// 設定說明（ⓘ）的內文排版與說明視窗，顯示設定、停車設定、介面配色共用
//
// ── 說明文字格式（2026-11-19 統一）──
//   1. 第一段：一句話說明這個功能，句號結尾
//   2. 其餘一律「【小標】＋・條列」，不寫零散段落；條列一行一件事，結尾不加句號
//   3. 小標固定用以下幾個，依此順序出現（用不到的省略）：
//        【選項】【樣式】【顯示位置】【觸發條件】【出現條件】【提醒方式】【需要】【流程】【注意】
//      內容需要分類時可加自己的小標（例如【原版顏色】【會跟著換】），放在【注意】之前
//      【注意】一律放最後；「直向、橫向都有」這類適用範圍放在【注意】
//   4. 數字寫實際值與單位：車速 km/h、距離 公尺 / 公里、時間 秒 / 分鐘
//   5. 每個設定項目都有說明，用 [showHelpDialog] 顯示，標題 = 項目名稱。
//      顯示設定（2026-12-10 改版）：長按該列、或子頁右上角「？」；停車設定仍用 ⓘ（[helpButton]）
//
// 排版：【小標】粗體主色、・條列懸掛縮排、空行為段距，其餘行為一般段落（格式 1 的第一段）。

import 'package:flutter/material.dart';

/// 說明內文排版：【小標】粗體、・條列懸掛縮排、空行為段距，其餘為一般段落
Widget helpBody(BuildContext context, String text) {
  const body = TextStyle(fontSize: 14, height: 1.45);
  final head = TextStyle(fontSize: 14, height: 1.3, fontWeight: FontWeight.w700,
      color: Theme.of(context).colorScheme.primary);
  final children = <Widget>[];
  for (final line in text.split('\n')) {
    if (line.trim().isEmpty) {
      children.add(const SizedBox(height: 10));
    } else if (line.startsWith('【') && line.endsWith('】')) {
      children.add(Padding(padding: const EdgeInsets.only(bottom: 2),
          child: Text(line.substring(1, line.length - 1), style: head)));
    } else if (line.startsWith('・')) {
      children.add(Padding(padding: const EdgeInsets.only(left: 2, bottom: 2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('・', style: body),
          Expanded(child: Text(line.substring(1), style: body)),
        ])));
    } else {
      children.add(Text(line, style: body));
    }
  }
  return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: children);
}

/// 說明視窗（標題 = 設定項目名稱，按「知道了」關閉）
Future<void> showHelpDialog(BuildContext context, String title, String text) => showDialog<void>(
  context: context,
  builder: (ctx) => AlertDialog(
    title: Text(title.replaceAll('\n', '')),
    content: SingleChildScrollView(child: helpBody(ctx, text)),
    actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('知道了'))],
  ));

/// 設定項目右側的 ⓘ 按鈕（所有設定頁同一個樣式）
Widget helpButton(BuildContext context, String title, String text) => IconButton(
  tooltip: '說明：${title.replaceAll('\n', '')}', visualDensity: VisualDensity.compact,
  // 36 寬（原本 compact 仍約 40–48）：設定列名稱欄多一點空間（v2.0.12）
  constraints: const BoxConstraints.tightFor(width: 36, height: 40), padding: EdgeInsets.zero,
  icon: const Icon(Icons.info_outline, size: 20, color: Colors.white60),
  onPressed: () => showHelpDialog(context, title, text));

/// TDX 金鑰（顯示設定與停車設定共用）
const helpTdxKey = '交通部 TDX 的 Client ID / Client Secret，TDX 路況與停車查詢共用。\n\n'
    '【需要】\n'
    '・自行到交通部 TDX 申請會員金鑰，不提供匿名模式\n\n'
    '【注意】\n'
    '・只開路況、不開停車查詢也可以儲存金鑰\n'
    '・路況與停車合計每分鐘 5 次額度\n'
    '・使用手機定位與手機網路，不需要 comma 分支支援\n'
    '・金鑰存在手機的安全儲存區，不寫入 log';
