// 實驗模式開關（opview 側欄 / 直向操作列第一顆按鈕）
//
// opview 本身只接收 webrtcd 的資料，沒有寫入 comma 參數的管道，所以需要 comma 端提供端點
// （與車型選擇同一個服務：dp dashy serverd / sp opviewd，port 5088）：
//
//   GET  /api/experimental_mode
//     200 {"experimental_mode": bool, "available": bool, "confirmed": bool, "reason": "<不能開的原因>"}
//         （available / reason 是 2026-11-28 加的；舊版 comma 沒有 reason，舊舊版連 available 都沒有）
//   POST /api/experimental_mode   body {"enabled": true | false}
//     200 {"experimental_mode": true | false}            寫入後的實際值
//     403 {"error": "<原因>"}                             不能開（車輛不支援 openpilot 縱向控制、尚未取得車輛資訊）
//     409 {"error": "<原因>"}                             尚未在 comma 設定頁確認實驗模式說明（舊版 comma 不能開時也回 409）
//     404                                                comma 端尚未加入此端點（分支未更新）
//
// comma 端應比照 openpilot 設定頁 / onroad 按鈕的條件：只有 openpilot 縱向控制可用時才允許開啟，
// 並寫入 ExperimentalMode；尚未在 comma 設定頁確認過實驗模式說明（ExperimentalModeConfirmed）時拒絕開啟，
// 不代替使用者確認（見 COMMA_EXPERIMENTAL_ENDPOINT_zh-TW.md）。
// 實際是否開啟以 selfdriveState.experimentalMode 為準（UIState.experimentalMode），按鈕依它顯示。
// 位址：IPv4 優先，IPv6 連不到時改試已知的 IPv4（comma_host.dart）。

import 'dart:convert';
import 'package:http/http.dart' as http;

import 'comma_host.dart';
import 'comma_models_api.dart' show CommaApiException, commaSettingsPort;

/// GET /api/experimental_mode 的結果
class CommaExperimentalStatus {
  final bool enabled;
  /// comma 回報能不能開；null = 舊版 comma 沒有這個欄位（按鈕維持原本行為）
  final bool? available;
  /// 不能開的原因（available == false 時才有意義）
  final String reason;
  /// openpilot 縱向控制是否可用（2026-12-05 的 long_control；舊版 comma 沒有時用 available 代替）；null = 不知道
  final bool? longControl;
  const CommaExperimentalStatus(this.enabled, this.available, this.reason, [this.longControl]);
}

/// comma 回報不能開、但沒有附原因時顯示的文字
const experimentalUnavailableFallback = '此車目前無法開啟 E2E 模式（未使用 openpilot 縱向控制，或尚未發動過）';

Uri _uri(String host) => Uri(scheme: 'http', host: host, port: commaSettingsPort, path: '/api/experimental_mode');

Object? _json(http.Response r) {
  try {
    return jsonDecode(utf8.decode(r.bodyBytes));
  } catch (_) {
    return null;
  }
}

/// 讀取 comma 目前的實驗模式與能不能開（dp serverd 與 sp opviewd 都有）
Future<CommaExperimentalStatus> getCommaExperimentalStatus(String host, {http.Client? client}) {
  final get = client?.get ?? http.get;
  return withCommaHost(host, (h) async {
    final r = await get(_uri(h)).timeout(const Duration(seconds: 3));
    if (r.statusCode == 404) {
      throw CommaApiException('comma 端沒有 E2E 模式設定（請更新 comma 分支）');
    }
    final body = _json(r);
    final v = body is Map ? body['experimental_mode'] : null;
    if (r.statusCode != 200 || v is! bool) {
      throw CommaApiException('讀不到 comma 的 E2E 模式狀態（${r.statusCode}）');
    }
    final m = body as Map;
    final available = m['available'] is bool ? m['available'] as bool : null;
    var reason = m['reason'] is String ? (m['reason'] as String).trim() : '';
    // 有 available 但沒有 reason 的 comma 版本（2026-11-28 以前）：available 的判斷相同，只是沒附原因
    if (available == false && reason.isEmpty) reason = experimentalUnavailableFallback;
    // long_control：新版 comma 才有（新版 upstream 移除了實驗模式開關，available 一律 false，不能拿來判斷縱向控制）
    final longControl = m.containsKey('long_control')
        ? (m['long_control'] is bool ? m['long_control'] as bool : null)
        : available;
    return CommaExperimentalStatus(v, available, reason, longControl);
  });
}

/// 讀取 comma 目前的 ExperimentalMode。影像串流沒連上時（selfdriveState 收不到）用它決定按鈕要切成開或關。
Future<bool> getCommaExperimentalMode(String host, {http.Client? client}) async =>
    (await getCommaExperimentalStatus(host, client: client)).enabled;

/// comma 拒絕開啟（403 不能開 / 409 尚未確認說明）
class CommaExperimentalRefused extends CommaApiException {
  final int status;
  CommaExperimentalRefused(this.status, super.message);
  /// 403：這台車目前不能開（按鈕應變灰）
  bool get unavailable => status == 403;
}

/// 送出開關；回傳 comma 寫入後的值（回應沒有帶值時回傳 [enabled]）
Future<bool> setCommaExperimentalMode(String host, bool enabled, {http.Client? client}) {
  final post = client?.post ?? http.post;
  return withCommaHost(host, (h) async {
    final r = await post(_uri(h), headers: {'Content-Type': 'application/json'}, body: jsonEncode({'enabled': enabled}))
        .timeout(const Duration(seconds: 5));
    final body = _json(r);
    if (r.statusCode == 404) {
      throw CommaApiException('comma 端沒有 E2E 模式設定（請更新 comma 分支）');
    }
    if (r.statusCode != 200) {
      final err = body is Map && body['error'] is String ? body['error'] as String : '';
      final msg = err.isNotEmpty ? err : '切換失敗（${r.statusCode}）';
      if (r.statusCode == 403 || r.statusCode == 409) throw CommaExperimentalRefused(r.statusCode, msg);
      throw CommaApiException(msg);
    }
    final v = body is Map ? body['experimental_mode'] : null;
    return v is bool ? v : enabled;
  });
}
