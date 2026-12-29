// 協助 comma 校時與提供 GPS 星曆：什麼時候送、送什麼、沒有端點 / 沒有網路時的行為
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opview/services/comma_assist.dart';
import 'package:opview/services/gps_ephemeris.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _record = '''
G05 2026 12 29 16 00 00-3.482731990516E-04-7.844391802792E-12 0.000000000000E+00
     4.500000000000E+01-8.856250000000E+01 4.386254134041E-09 1.234567890123E+00
    -4.516914486885E-06 1.234567890123E-02 8.268281817436E-06 5.153654321098E+03
     2.304000000000E+05 1.341104507446E-07-2.012345678901E+00-8.754432201385E-08
     9.654321098765E-01 2.153437500000E+02 8.123456789012E-01-7.987118403935E-09
    -2.142946405187E-10 1.000000000000E+00 2.451000000000E+03 0.000000000000E+00
     2.000000000000E+00 0.000000000000E+00 4.656612873077E-09 4.500000000000E+01
     2.232180000000E+05 4.000000000000E+00 0.000000000000E+00 0.000000000000E+00
''';

/// 直接下載的 RINEX 檔：衛星 1～count，toe = GPS 2026-12-29 16:00（可用到 18:00）
List<int> archive(int count) {
  final records = [for (var prn = 1; prn <= count; prn++) _record.replaceFirst('G05', 'G${'$prn'.padLeft(2, '0')}')].join();
  return gzip.encode(latin1.encode(
      '${'     3.04           NAVIGATION DATA'.padRight(60)}RINEX VERSION / TYPE\n${' ' * 60}END OF HEADER\n$records'));
}

/// GitHub 上轉好的：32 顆，toe 在 [t]
Uint8List converted(DateTime t) {
  final e = parseRinex(latin1.decode(gzip.decode(archive(1)))).single;
  final b = BytesBuilder();
  for (var prn = 1; prn <= 32; prn++) {
    b.add(ephemerisToUbx({...e, 'prn': prn.toDouble(), 'toe': gpsSeconds(t) % 604800}));
  }
  return b.toBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  late List<http.Request> comma;
  late List<String> downloads;   // 主機

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    now = DateTime.utc(2026, 12, 29, 15, 30);
    comma = [];
    downloads = [];
  });

  /// bkg / github：檔案內容，null = 連不到
  CommaAssist make({int status = 200, bool needTime = true, bool needAgps = true, List<int>? bkg, List<int>? github}) {
    final a = CommaAssist(clock: () => now, client: MockClient((r) async {
      if (r.url.scheme == 'https') {
        downloads.add(r.url.host);
        final body = switch (r.url.host) { 'igs.bkg.bund.de' => bkg, 'github.com' => github, _ => null };
        if (body == null) throw http.ClientException('no internet');
        return http.Response.bytes(body, 200);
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
    await a.refreshing;
  }

  Future<void> next(CommaAssist a, Duration d) async {
    now = now.add(d);
    await a.tick();
    await a.refreshing;
    await pumpEventQueue();
  }

  List<http.Request> posts() => [for (final r in comma) if (r.method == 'POST') r];

  int? sentSats(http.Request r) {
    final agps = (jsonDecode(r.body) as Map)['agps'] as String?;
    return agps == null ? null : UsableEphemeris(base64Decode(agps), now).sats;
  }

  test('sends the time at once, and the ephemeris straight from the archive as soon as it is there', () async {
    final a = make(bkg: archive(30), github: converted(now));
    await run(a);
    await next(a, const Duration(seconds: 6));
    expect(downloads, ['igs.bkg.bund.de'], reason: '一個檔案就夠，不用 GitHub');
    expect(posts().first.url.toString(), 'http://192.168.43.10:5088/api/opview/assist');
    expect((jsonDecode(posts().last.body) as Map)['unix_ms'], now.millisecondsSinceEpoch);
    expect(sentSats(posts().last), 30);
  });

  test('GitHub only when the archives cannot be used', () async {
    for (final bkg in [null, archive(3), utf8.encode('<html>login</html>')]) {
      SharedPreferences.setMockInitialValues({});
      comma.clear();
      downloads.clear();
      final a = make(bkg: bkg, github: converted(now));
      await run(a);
      await next(a, const Duration(seconds: 6));
      a.stop();
      expect(downloads.first, 'igs.bkg.bund.de');
      expect(downloads.where((h) => h == 'igs.bkg.bund.de').length, bkg == null ? 1 : 4, reason: '連不到就不再等同一台');
      expect(downloads.last, 'github.com');
      expect(sentSats(posts().last), 32);
    }
  });

  test('a late GitHub file is not sent', () async {
    final a = make(github: converted(now.subtract(const Duration(hours: 3))));
    await run(a);
    await next(a, const Duration(seconds: 6));
    expect(downloads.last, 'github.com');
    expect(posts(), isNotEmpty);
    expect(posts().map(sentSats).toSet(), {null});
  });

  test('downloaded again only when less than an hour is left, and not every minute', () async {
    final a = make(needTime: false, needAgps: false, bkg: archive(30));
    await run(a);
    await next(a, const Duration(minutes: 85));   // 16:55，還能用 65 分鐘
    expect(downloads.length, 1);
    await next(a, const Duration(minutes: 10));   // 17:05，來源還沒有更新的
    expect(downloads.length, 2);
    await next(a, const Duration(minutes: 5));
    expect(downloads.length, 2);
    await next(a, const Duration(minutes: 20));
    expect(downloads.length, 3);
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
    await run(make(bkg: archive(30)), host: null);   // 有網路時先抓好
    expect(comma, isEmpty);
    expect(downloads.length, 1);
    now = now.add(const Duration(minutes: 90));
    await run(make());
    expect(sentSats(posts().last), 30);
    now = now.add(const Duration(hours: 1));
    comma.clear();
    await run(make());
    expect(sentSats(posts().last), isNull, reason: '過期');
  });

  test('web pages are not ephemeris; old comma branches are left alone', () async {
    final page = utf8.encode('<html>login${' ' * 200}</html>');
    final a = make(status: 404, bkg: page, github: page);
    await run(a);
    await next(a, const Duration(minutes: 2));
    expect(comma.length, 1);
    expect(posts(), isEmpty);
    expect((await SharedPreferences.getInstance()).getString('comma_agps_data'), isNull);
  });
}
