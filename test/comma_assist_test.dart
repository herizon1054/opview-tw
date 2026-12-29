// 協助 comma 校時與提供 GPS 星曆：什麼時候送、送什麼、沒有端點 / 沒有網路時的行為
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opview/services/comma_assist.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final ubx = [0xB5, 0x62, ...List.filled(100, 1)];
  late DateTime now;
  late List<http.Request> comma;
  late int downloads;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    now = DateTime(2026, 12, 30, 8);
    comma = [];
    downloads = 0;
  });

  CommaAssist make({int status = 200, bool needTime = true, bool needAgps = true, bool internet = true, List<int>? body}) {
    final a = CommaAssist(clock: () => now, client: MockClient((r) async {
      if (r.url.host == 'github.com') {
        downloads++;
        if (!internet) throw http.ClientException('no internet');
        return http.Response.bytes(body ?? ubx, 200);
      }
      comma.add(r);
      return http.Response(jsonEncode({'time': '', 'need_time': needTime, 'need_agps': needAgps}), status);
    }));
    addTearDown(a.stop);
    return a;
  }

  /// start() 會先跑一次；等它做完（含背景下載），之後手動 tick
  Future<void> run(CommaAssist a, {String? host = '192.168.43.10'}) async {
    a.start(() => host);
    await pumpEventQueue();
  }

  Future<void> next(CommaAssist a, Duration d) async {
    now = now.add(d);
    await a.tick();
    await pumpEventQueue();
  }

  List<http.Request> posts() => [for (final r in comma) if (r.method == 'POST') r];

  test('sends the time at once and the ephemeris as soon as it is there', () async {
    final a = make();
    await run(a);
    await next(a, const Duration(seconds: 6));
    expect(downloads, 1);
    expect(posts(), isNotEmpty);
    expect(posts().first.url.toString(), 'http://192.168.43.10:5088/api/opview/assist');
    final last = jsonDecode(posts().last.body) as Map;
    expect(last['unix_ms'], now.millisecondsSinceEpoch);
    expect(base64Decode(last['agps'] as String), ubx);
  });

  test('nothing is sent when the comma has everything, and it is asked less often', () async {
    final a = make(needTime: false, needAgps: false);
    await run(a);
    await next(a, const Duration(seconds: 6));
    expect(comma.length, 1);
    expect(posts(), isEmpty);
    await next(a, const Duration(minutes: 1));
    expect(comma.length, 2);
  });

  test('the ephemeris stored earlier is used without internet, until it expires', () async {
    await run(make(), host: null);   // 有網路時先抓好
    expect(comma, isEmpty);
    expect(downloads, 1);
    now = now.add(const Duration(minutes: 90));
    final b = make(internet: false);
    await run(b);
    expect((jsonDecode(posts().last.body) as Map)['agps'], isNotNull);
    now = now.add(const Duration(hours: 1));
    comma.clear();
    await run(make(internet: false));
    expect((jsonDecode(posts().last.body) as Map).containsKey('agps'), false, reason: '過期');
  });

  test('web pages are not ephemeris; old comma branches are left alone', () async {
    final a = make(status: 404, body: utf8.encode('<html>login${' ' * 200}</html>'));
    await run(a);
    await next(a, const Duration(minutes: 2));
    expect(comma.length, 1);
    expect(posts(), isEmpty);
    expect((await SharedPreferences.getInstance()).getString('comma_agps_data'), isNull);
  });
}
