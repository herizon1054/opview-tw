// TDX 金鑰（Keycloak OIDC client credentials）共用處理（v2.0.16，路況與停車查詢共用）
//
// 使用者回報：3 天內每次換 Token 都是 HTTP 400，路況與停車都不能用，但 log 只有狀態碼、看不出原因；
// 停車查詢還把 Token 的 400 誤報成「不接受此查詢條件」。
//   1. 送出前清理金鑰：Client ID / Secret 本身不會有空白，去掉所有空白、換行、全形空白、零寬字元
//      （trim() 去不掉字串中間的字元，也去不掉 U+200B 這類零寬字元）
//   2. Token 失敗時解讀 Keycloak 回的 error / error_description，寫進 log（只記代碼與英文說明，不記金鑰）
//   3. 給使用者看的訊息依代碼區分；路況與停車用同一份對照，訊息一致

import 'dart:convert';

/// Token 端點（路況、停車都用這個）
const tdxTokenPath = '/auth/realms/TDXConnect/protocol/openid-connect/token';

/// 是不是 Token 請求（錯誤要走金鑰訊息，不能套用資料 API 的「400 = 查詢條件錯誤」）
bool isTdxTokenRequest(Uri url) => url.path.contains('/openid-connect/token');

final _junk = RegExp('[\\s​‌‍⁠﻿　]');

/// 去掉金鑰裡所有空白、換行、全形空白、零寬字元
String cleanTdxCredential(String s) => s.replaceAll(_junk, '');

/// Keycloak 錯誤回應：{"error":"invalid_client","error_description":"Invalid client credentials"}
/// 讀不到時兩個都是空字串
(String code, String desc) parseTdxTokenError(String body) {
  try {
    final j = jsonDecode(body);
    if (j is Map) {
      final code = j['error'], desc = j['error_description'];
      return (code is String ? code : '', desc is String ? desc : '');
    }
  } catch (_) {}
  return ('', '');
}

const tdxAuthFailedMessage = 'TDX 認證失敗，請檢查 Client ID 與 Client Secret';
const tdxForbiddenMessage = '查詢失敗／IP鎖定：請確認 IP 或帳戶權限（403 不一定代表 IP 已鎖定）';

/// Token 失敗時給使用者看的訊息
String tdxTokenErrorMessage(int status, String code) {
  if (status == 429) return 'TDX 額度已滿';
  return switch (code) {
    'invalid_client' => 'TDX 金鑰錯誤：Client ID 或 Client Secret 不正確（請確認沒有對調，重新從 TDX 會員中心複製）',
    'unauthorized_client' => 'TDX 金鑰沒有權限：帳號可能還在審核中，或這組金鑰已停用',
    'invalid_request' => 'TDX 金鑰欄位不完整：請確認兩個欄位都有填',
    // 沒有 Keycloak 錯誤代碼時：401 / 403 沿用停車查詢原本的訊息（路況與停車一致）
    _ when status == 401 => tdxAuthFailedMessage,
    _ when status == 403 => tdxForbiddenMessage,
    _ => 'TDX 金鑰錯誤或未授權（HTTP $status）',
  };
}

/// 換 Token 失敗
class TdxTokenException implements Exception {
  final int status;
  /// Keycloak 的 error（invalid_client 等）；讀不到為空字串
  final String code;
  final String description;
  const TdxTokenException(this.status, this.code, [this.description = '']);

  /// 給使用者看的訊息
  String get message => tdxTokenErrorMessage(status, code);

  @override
  String toString() => 'Token HTTP $status${code.isEmpty ? '' : ' $code'}${description.isEmpty ? '' : '（$description）'}';
}
