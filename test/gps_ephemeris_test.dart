// 公開星曆 RINEX 2 / 3 / 4 → u-blox 格式。標準答案由 opview-osm 的 build_agps.py 產生，兩邊必須一模一樣
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:opview/services/gps_ephemeris.dart';

const _v2 = '''
 5 26 12 29 16  0  0.0-3.482731990516D-04-7.844391802792D-12 0.000000000000D+00
    4.500000000000D+01-8.856250000000D+01 4.386254134041D-09 1.234567890123D+00
   -4.516914486885D-06 1.234567890123D-02 8.268281817436D-06 5.153654321098D+03
    2.304000000000D+05 1.341104507446D-07-2.012345678901D+00-8.754432201385D-08
    9.654321098765D-01 2.153437500000D+02 8.123456789012D-01-7.987118403935D-09
   -2.142946405187D-10 1.000000000000D+00 2.451000000000D+03 0.000000000000D+00
    2.000000000000D+00 0.000000000000D+00 4.656612873077D-09 4.500000000000D+01
    2.232180000000D+05 4.000000000000D+00 0.000000000000D+00 0.000000000000D+00
''';
const _v3 = '''
G05 2026 12 29 16 00 00-3.482731990516E-04-7.844391802792E-12 0.000000000000E+00
     4.500000000000E+01-8.856250000000E+01 4.386254134041E-09 1.234567890123E+00
    -4.516914486885E-06 1.234567890123E-02 8.268281817436E-06 5.153654321098E+03
     2.304000000000E+05 1.341104507446E-07-2.012345678901E+00-8.754432201385E-08
     9.654321098765E-01 2.153437500000E+02 8.123456789012E-01-7.987118403935E-09
    -2.142946405187E-10 1.000000000000E+00 2.451000000000E+03 0.000000000000E+00
     2.000000000000E+00 0.000000000000E+00 4.656612873077E-09 4.500000000000E+01
     2.232180000000E+05 4.000000000000E+00 0.000000000000E+00 0.000000000000E+00
''';
const _v4 = '''
> EPH G05 LNAV
G05 2026 12 29 16 00 00-3.482731990516E-04-7.844391802792E-12 0.000000000000E+00
     4.500000000000E+01-8.856250000000E+01 4.386254134041E-09 1.234567890123E+00
    -4.516914486885E-06 1.234567890123E-02 8.268281817436E-06 5.153654321098E+03
     2.304000000000E+05 1.341104507446E-07-2.012345678901E+00-8.754432201385E-08
     9.654321098765E-01 2.153437500000E+02 8.123456789012E-01-7.987118403935E-09
    -2.142946405187E-10 1.000000000000E+00 2.451000000000E+03 0.000000000000E+00
     2.000000000000E+00 0.000000000000E+00 4.656612873077E-09 4.500000000000E+01
     2.232180000000E+05 4.000000000000E+00 0.000000000000E+00 0.000000000000E+00
''';
const _ubx = 'b56213004400010005000000000a2d0040380000bbff7996f4ffeef4f92f9c024d3287f65711'
    '3e2c52060d3c0da140384800237902aed1ffeb1a7ad25527a2121921a5a8ffffa8fd00001471';

/// 上面那筆星曆的 toe（GPS 時間）
final toe = DateTime.utc(2026, 12, 29, 16);

String rinex(int version, String body) =>
    '${'${'$version.04'.padLeft(9)}           NAVIGATION DATA'.padRight(60)}RINEX VERSION / TYPE\n${' ' * 60}END OF HEADER\n$body';

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final now = toe.subtract(const Duration(minutes: 30));

  test('all versions give the same message as build_agps.py', () {
    for (final (v, body) in [(2, _v2), (3, _v3), (4, _v4)]) {
      final best = pickEphemeris(parseRinex(rinex(v, body)), now);
      expect(best.map(ephemerisToUbx).map(hex).toList(), [_ubx], reason: 'RINEX $v');
    }
  });

  test('other records are skipped', () {
    final glo = 'R01 2026 12 29 15 15 00${' 1.0E-04'.padLeft(19) * 3}\n${'    ${' 1.0E+00'.padLeft(19) * 4}\n' * 3}';
    expect(parseRinex(rinex(3, glo + _v3 + glo + _v3)).length, 2);
    expect(parseRinex(rinex(4, _v4.replaceAll('LNAV', 'CNAV') + _v4)).length, 1);
    expect(() => parseRinex('<html>login</html>'), throwsFormatException);
    expect(() => parseRinex(''), throwsFormatException);
  });

  test('the newest valid record of a healthy satellite', () {
    final e = parseRinex(rinex(3, _v3)).single;
    expect(pickEphemeris([e], now.add(const Duration(hours: 3))), isEmpty);
    final newer = {...e, 'toe_abs': e['toe_abs']! + 3600, 'toe': e['toe']! + 3600};
    expect(pickEphemeris([newer, e], now).single['toe'], newer['toe']);
    expect(pickEphemeris([e, {...newer, 'health': 63.0}], now), isEmpty);
  });

  test('usable: valid time, checksum, and what is not ephemeris', () {
    final m = [for (var i = 0; i < _ubx.length; i += 2) int.parse(_ubx.substring(i, i + 2), radix: 16)];
    final broken = [...m];
    broken[20] ^= 1;
    final data = Uint8List.fromList([...utf8.encode('noise'), ...m, ...broken, ...m, ...m.take(30)]);
    final u = UsableEphemeris(data, now);
    expect((u.sats, u.enough, u.bytes.length), (2, false, 152));
    expect(u.remaining.inMinutes, 149); // 到 toe 後 2 小時；GPS 時間快 18 秒
    expect(UsableEphemeris(data, toe.add(const Duration(minutes: 119))).sats, 2);
    expect(UsableEphemeris(data, toe.add(const Duration(minutes: 121))).sats, 0);
    expect(UsableEphemeris(utf8.encode('<html>${' ' * 300}'), now).sats, 0);
  });

  test('files: gz, already unpacked, broken', () async {
    final text = latin1.encode(rinex(4, _v4));
    expect((await decodeRinex(Uint8List.fromList(gzip.encode(text)))).length, 1);
    expect((await decodeRinex(text)).length, 1);
    await expectLater(decodeRinex(utf8.encode('<html>')), throwsFormatException);
  });

  test('urls: also the day before', () {
    final u = ephemerisUrls(DateTime.utc(2027, 1, 1, 0, 30)).map((x) => x.toString()).toList();
    expect(u.length, 6);
    expect(u[0], 'https://igs.bkg.bund.de/root_ftp/IGS/BRDC/2027/001/BRDC00WRD_S_20270010000_01D_MN.rnx.gz');
    expect(u[2], 'https://igs.bkg.bund.de/root_ftp/IGS/BRDC/2026/365/BRDC00WRD_S_20263650000_01D_MN.rnx.gz');
    expect(u[4], 'https://noaa-cors-pds.s3.amazonaws.com/rinex/2027/001/brdc0010.27n.gz');
  });
}
