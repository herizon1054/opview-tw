// Auto Hold 按鈕（opview 直向道路畫面下方）：暫停 / 恢復 comma 端的豐田自動煞車維持
//
// opview 本身只接收 webrtcd 的資料，寫入需要 comma 端端點（與車型選擇、實驗模式同一個服務，port 5088）：
//   dp 分支：dragonpilot/dashy/serverd.py；sunnypilot 分支：openpilot/sunnypilot/opview/opviewd.py
//
//   POST /api/auto_hold   body {"paused": true | false}
//     200 {"paused": bool, "available": bool, "holding": bool}   寫入後的狀態
//     400 / 409 {"error": "<原因>"}                              例如 comma 端自動煞車維持未啟用
//     404                                                      comma 端尚未加入此端點（分支未更新）
//
// 按鈕顯示的狀態一律以 webrtcd 附在 carState 的 opviewAutoHold 為準（UIState.autoHold*），不以 HTTP 回應為準：
//   comma card 每 0.1 秒讀 OpviewAutoHoldPaused 交給 carcontroller，再把實際狀態寫入 OpviewAutoHoldState，
//   webrtcd 每 0.2 秒讀一次附在 carState 送出。

import 'dart:convert';
import 'package:http/http.dart' as http;

import 'comma_host.dart';
import 'comma_models_api.dart' show CommaApiException, commaSettingsPort;

/// 送出暫停 / 恢復；回傳 comma 寫入後的 paused（回應沒有帶值時回傳 [paused]）
Future<bool> setCommaAutoHoldPaused(String host, bool paused, {http.Client? client}) =>
    withCommaHost(host, (host) => _setPaused(host, paused, client));

Future<bool> _setPaused(String host, bool paused, http.Client? client) async {
  final post = client?.post ?? http.post;
  final r = await post(Uri(scheme: 'http', host: host, port: commaSettingsPort, path: '/api/auto_hold'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'paused': paused}))
      .timeout(const Duration(seconds: 5));
  Object? body;
  try {
    body = jsonDecode(utf8.decode(r.bodyBytes));
  } catch (_) {
    body = null;
  }
  if (r.statusCode == 404) {
    throw CommaApiException('comma 端沒有 Auto Hold 控制（請更新 comma 分支）');
  }
  if (r.statusCode != 200) {
    final err = body is Map && body['error'] is String ? body['error'] as String : '';
    throw CommaApiException(err.isNotEmpty ? err : '切換失敗（${r.statusCode}）');
  }
  final v = body is Map ? body['paused'] : null;
  return v is bool ? v : paused;
}
