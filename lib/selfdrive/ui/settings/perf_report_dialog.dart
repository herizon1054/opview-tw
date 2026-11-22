// 車型 3D 辨識效能測試的報告對話框（v2.0.11；離線測試畫面用）
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:opview/services/detector_perf.dart' show PerfReport;
import 'package:opview/services/viewer_settings.dart';

/// 顯示報告：可複製；建議的辨識性能和目前設定不同時可一鍵套用
Future<void> showPerfReportDialog(BuildContext context, PerfReport r, ViewerSettings? settings) {
  final text = r.toText();
  return showDialog<void>(context: context, builder: (ctx) => AlertDialog(
    title: Text('效能測試：${r.summary}', style: const TextStyle(fontSize: 17)),
    content: SingleChildScrollView(child: SelectableText(text, style: const TextStyle(fontSize: 13, height: 1.35))),
    actions: [
      TextButton(onPressed: () {
        Clipboard.setData(ClipboardData(text: text));
        ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(const SnackBar(content: Text('已複製效能測試報告'),
          duration: Duration(seconds: 2)));
      }, child: const Text('複製')),
      TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('關閉')),
      if (settings != null && r.recommended != null && r.recommended != settings.detectorMode)
        FilledButton(onPressed: () {
          settings.setDetectorMode(r.recommended!);
          Navigator.of(ctx).pop();
        }, child: Text('套用「${r.recommendedLabel}」')),
    ]));
}
