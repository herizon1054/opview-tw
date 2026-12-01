// TDX 金鑰共用處理（lib/services/tdx/tdx_auth.dart）
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/tdx/tdx_auth.dart';

void main() {
  test('清理金鑰：空白、換行、全形空白、零寬字元都去掉', () {
    expect(cleanTdxCredential(' abc-123\n'), 'abc-123');
    expect(cleanTdxCredential('ab​c　d\tE﻿'), 'abcdE');
    expect(cleanTdxCredential('a b\r\nc⁠'), 'abc');
    expect(cleanTdxCredential('plain-ID_01'), 'plain-ID_01');
  });

  test('解讀 Keycloak 錯誤', () {
    final (code, desc) = parseTdxTokenError('{"error":"invalid_client","error_description":"Invalid client credentials"}');
    expect(code, 'invalid_client');
    expect(desc, 'Invalid client credentials');
    expect(parseTdxTokenError('<html>'), ('', ''));
    expect(parseTdxTokenError(''), ('', ''));
  });

  test('給使用者的訊息依代碼區分', () {
    expect(tdxTokenErrorMessage(400, 'invalid_client'), contains('Client ID 或 Client Secret 不正確'));
    expect(tdxTokenErrorMessage(400, 'unauthorized_client'), contains('審核'));
    expect(tdxTokenErrorMessage(400, 'invalid_request'), contains('不完整'));
    expect(tdxTokenErrorMessage(401, ''), contains('認證失敗'));
    expect(tdxTokenErrorMessage(403, ''), contains('IP鎖定'));
    expect(tdxTokenErrorMessage(400, ''), 'TDX 金鑰錯誤或未授權（HTTP 400）');
    expect(tdxTokenErrorMessage(401, 'invalid_client'), contains('Client ID 或 Client Secret 不正確'));
    expect(tdxTokenErrorMessage(429, ''), 'TDX 額度已滿');
    expect(const TdxTokenException(400, 'invalid_client', 'x').toString(), 'Token HTTP 400 invalid_client（x）');
  });

  test('Token 請求判斷', () {
    expect(isTdxTokenRequest(Uri.https('tdx.transportdata.tw', tdxTokenPath)), isTrue);
    expect(isTdxTokenRequest(Uri.https('tdx.transportdata.tw', '/api/basic/v1/Parking/OffStreet/CarPark/City/Taipei')),
        isFalse);
  });
}
