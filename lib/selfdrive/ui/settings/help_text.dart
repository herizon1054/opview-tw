// 設定說明（ⓘ）的內文排版，顯示設定與介面配色共用
//
// 說明文字格式：
//   第一段：一句話說明這個功能
//   【小標】：獨立一行，顯示為粗體小標（主色）
//   ・條列：一行一件事，換行時與文字對齊（懸掛縮排）
//   空行：段落間距
//   其他行：一般段落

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
