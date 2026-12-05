// 實驗模式開關：comma 端點 POST :5088/api/experimental_mode
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opview/services/comma_experimental_api.dart';
import 'package:opview/services/comma_host.dart';
import 'package:opview/services/comma_models_api.dart';

void main() {
  test('posts enabled flag to :5088 and returns the value comma reports', () async {
    late http.Request sent;
    final client = MockClient((r) async {
      sent = r;
      return http.Response('{"experimental_mode": true}', 200);
    });
    expect(await setCommaExperimentalMode('192.168.43.10', true, client: client), isTrue);
    expect(sent.method, 'POST');
    expect(sent.url.toString(), 'http://192.168.43.10:5088/api/experimental_mode');
    expect(jsonDecode(sent.body), {'enabled': true});
  });

  test('comma may refuse: value in reply wins', () async {
    final client = MockClient((_) async => http.Response('{"experimental_mode": false}', 200));
    expect(await setCommaExperimentalMode('h', true, client: client), isFalse);
  });

  test('404 means the comma branch has no endpoint yet', () async {
    final client = MockClient((_) async => http.Response('not found', 404));
    expect(() => setCommaExperimentalMode('h', true, client: client),
        throwsA(isA<CommaApiException>().having((e) => e.message, 'message', contains('請更新 comma 分支'))));
  });

  test('error message from comma is shown as-is', () async {
    final client = MockClient((_) async =>
        http.Response(jsonEncode({'error': '此車不支援 openpilot 縱向控制'}), 409,
            headers: {'content-type': 'application/json; charset=utf-8'}));
    expect(() => setCommaExperimentalMode('h', true, client: client),
        throwsA(isA<CommaApiException>().having((e) => e.message, 'message', '此車不支援 openpilot 縱向控制')));
  });

  // 串流沒連上時，按鈕改用 GET 讀 comma 目前狀態（2026-11-17）
  test('GET reads the current experimental mode from :5088', () async {
    late http.Request sent;
    final client = MockClient((r) async {
      sent = r;
      return http.Response('{"experimental_mode": true, "available": true, "confirmed": true}', 200);
    });
    expect(await getCommaExperimentalMode('192.168.43.10', client: client), isTrue);
    expect(sent.method, 'GET');
    expect(sent.url.toString(), 'http://192.168.43.10:5088/api/experimental_mode');
  });

  test('GET without a usable value throws', () async {
    final notFound = MockClient((_) async => http.Response('not found', 404));
    expect(() => getCommaExperimentalMode('h', client: notFound),
        throwsA(isA<CommaApiException>().having((e) => e.message, 'message', contains('請更新 comma 分支'))));
    final bad = MockClient((_) async => http.Response('{}', 200));
    expect(() => getCommaExperimentalMode('h', client: bad), throwsA(isA<CommaApiException>()));
  });

  // 2026-11-28（三個問題第 2 節）：GET 帶 available / reason，POST 不能開回 403
  http.Response utf8Json(Object body, int status) => http.Response.bytes(utf8.encode(jsonEncode(body)), status,
      headers: {'content-type': 'application/json; charset=utf-8'});

  test('GET reports available / reason', () async {
    final client = MockClient((_) async => utf8Json({'experimental_mode': false, 'available': false, 'confirmed': true,
        'reason': '此車未使用 openpilot 縱向控制，無法開啟 E2E 模式'}, 200));
    final st = await getCommaExperimentalStatus('h', client: client);
    expect(st.enabled, isFalse);
    expect(st.available, isFalse);
    expect(st.reason, contains('縱向'));
  });

  test('old comma without available keeps old behaviour; without reason gets a fallback text', () async {
    final noField = MockClient((_) async => utf8Json({'experimental_mode': false}, 200));
    expect((await getCommaExperimentalStatus('h', client: noField)).available, isNull);
    final noReason = MockClient((_) async => utf8Json({'experimental_mode': false, 'available': false}, 200));
    final st = await getCommaExperimentalStatus('h', client: noReason);
    expect(st.available, isFalse);
    expect(st.reason, experimentalUnavailableFallback);
  });

  // 2026-12-05：新版 upstream 移除實驗模式（sptest2），comma 回 long_control / toggle；路線顏色依 long_control 決定
  test('GET long_control: new comma reports it, old comma falls back to available', () async {
    final removed = MockClient((_) async => utf8Json({'experimental_mode': false, 'available': false, 'confirmed': false,
        'reason': '此版本 openpilot 已移除實驗模式開關', 'long_control': true, 'toggle': false}, 200));
    final st = await getCommaExperimentalStatus('h', client: removed);
    expect(st.available, isFalse);
    expect(st.longControl, isTrue); // available 為 false 不代表沒有縱向控制
    expect(st.reason, contains('移除'));

    final unknown = MockClient((_) async => utf8Json({'experimental_mode': false, 'available': false, 'long_control': null}, 200));
    expect((await getCommaExperimentalStatus('h', client: unknown)).longControl, isNull);

    final old = MockClient((_) async => utf8Json({'experimental_mode': false, 'available': true}, 200));
    expect((await getCommaExperimentalStatus('h', client: old)).longControl, isTrue);
    final oldNoLong = MockClient((_) async => utf8Json({'experimental_mode': false, 'available': false}, 200));
    expect((await getCommaExperimentalStatus('h', client: oldNoLong)).longControl, isFalse);
    final oldest = MockClient((_) async => utf8Json({'experimental_mode': false}, 200));
    expect((await getCommaExperimentalStatus('h', client: oldest)).longControl, isNull);
  });

  test('403 = cannot enable, 409 = not confirmed', () async {
    final c403 = MockClient((_) async => utf8Json({'error': '此車未使用 openpilot 縱向控制，無法開啟 E2E 模式'}, 403));
    expect(() => setCommaExperimentalMode('h', true, client: c403),
        throwsA(isA<CommaExperimentalRefused>().having((e) => e.unavailable, 'unavailable', isTrue)));
    final c409 = MockClient((_) async => utf8Json({'error': '請先在 comma 設定頁開啟一次 E2E 模式並確認說明'}, 409));
    expect(() => setCommaExperimentalMode('h', true, client: c409),
        throwsA(isA<CommaExperimentalRefused>().having((e) => e.unavailable, 'unavailable', isFalse)));
  });

  test('IPv6 host: known IPv4 is tried first, IPv6 URL has brackets', () async {
    final urls = <String>[];
    commaIPv4Fallback = () => '172.20.10.11';
    addTearDown(() => commaIPv4Fallback = null);
    final client = MockClient((r) async {
      urls.add(r.url.toString());
      return utf8Json({'experimental_mode': true}, 200);
    });
    await setCommaExperimentalMode('2001:b400::f90d', true, client: client);
    expect(urls, ['http://172.20.10.11:5088/api/experimental_mode']);
  });

  test('refused on the first address falls back to the next one', () async {
    final urls = <String>[];
    commaIPv4Fallback = () => '172.20.10.11';
    addTearDown(() => commaIPv4Fallback = null);
    final client = MockClient((r) async {
      urls.add(r.url.toString());
      if (r.url.host == '172.20.10.11') {
        throw http.ClientException('SocketException: Connection refused (OS Error: Connection refused, errno = 111)');
      }
      return utf8Json({'experimental_mode': true}, 200);
    });
    expect(await getCommaExperimentalMode('2001:b400::f90d', client: client), isTrue);
    expect(urls, ['http://172.20.10.11:5088/api/experimental_mode', 'http://[2001:b400::f90d]:5088/api/experimental_mode']);
  });

  test('comma answered (HTTP error) → no fallback', () async {
    var calls = 0;
    commaIPv4Fallback = () => '172.20.10.11';
    addTearDown(() => commaIPv4Fallback = null);
    final client = MockClient((_) async {
      calls++;
      return utf8Json({'error': 'x'}, 403);
    });
    await expectLater(setCommaExperimentalMode('2001:b400::f90d', true, client: client), throwsA(isA<CommaApiException>()));
    expect(calls, 1);
  });
}
