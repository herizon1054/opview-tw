// 公開的 GPS 廣播星曆（RINEX）→ u-blox 輔助資料（UBX-MGA-GPS-EPH），手機直接下載轉檔（2026-12-30）
//
// 來源（都不用帳號）：
//   1. BKG（德國聯邦測繪局，IGS 資料中心）BRDC00WRD_S / _R：全球測站合併，當天持續更新
//   2. NOAA CORS brdcDDD0.YYn.gz：備援
// 和 opview-osm 的 build_agps.py、comma 端的 openpilot/system/ubloxd/broadcast_eph.py 是同一套算法，要改一起改。
// 只有 GPS；每顆健康的衛星一則 76 bytes 的訊息，每則自帶檢查碼。

import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

const _leapS = 18;
const _weekS = 604800;
const _maxAgeS = 2 * 3600; // |現在 - toe|：廣播星曆的有效範圍
const _messageLength = 76;

/// 少於這個數量不用（comma 端也是 8 顆才算夠）
const minSats = 8;

/// 到這個數量就不再下載其他檔案
const goodSats = 24;

const _uraM = [2.4, 3.4, 4.85, 6.85, 9.65, 13.65, 24.0, 48.0, 96.0, 192.0, 384.0, 768.0, 1536.0, 3072.0, 6144.0];
const _fields = [
  'af0', 'af1', 'af2', 'iode', 'crs', 'dn', 'm0', 'cuc', 'e', 'cus', 'sqrta', 'toe', 'cic', 'omega0', 'cis', //
  'i0', 'crc', 'omega', 'omegadot', 'idot', 'l2codes', 'week', 'l2p', 'acc', 'health', 'tgd', 'iodc', 'ttx', 'fit',
];

/// 一筆 RINEX 星曆：欄位名稱 → 數值（另有 prn、toc、toe_abs）
typedef Eph = Map<String, double>;

double gpsSeconds(DateTime t) => t.toUtc().difference(DateTime.utc(1980, 1, 6)).inMilliseconds / 1000;

List<Uri> ephemerisUrls(DateTime now) {
  final u = now.toUtc();
  final days = [
    for (final d in [u, u.subtract(const Duration(days: 1))]) // UTC 換日後，今天的檔案還很小，前一天的也要
      ('${d.year}', '${DateTime.utc(d.year, d.month, d.day).difference(DateTime.utc(d.year)).inDays + 1}'.padLeft(3, '0'))
  ];
  return [
    for (final (y, d) in days)
      for (final k in ['S', 'R'])
        Uri.parse('https://igs.bkg.bund.de/root_ftp/IGS/BRDC/$y/$d/BRDC00WRD_${k}_$y${d}0000_01D_MN.rnx.gz'),
    for (final (y, d) in days)
      for (final b in ['https://noaa-cors-pds.s3.amazonaws.com', 'https://geodesy.noaa.gov/corsdata'])
        Uri.parse('$b/rinex/$y/$d/brdc${d}0.${y.substring(2)}n.gz'),
  ];
}

/// 下載的檔案（gz，或已經被解壓縮的文字）→ 星曆。檔案解壓後約 6 MB，在背景 isolate 做，不卡畫面。
/// 看不懂的檔案丟出 FormatException
Future<List<Eph>> decodeRinex(Uint8List file) => compute(_decodeRinex, file);

List<Eph> _decodeRinex(Uint8List file) {
  final packed = file.length > 2 && file[0] == 0x1F && file[1] == 0x8B;
  return parseRinex(latin1.decode(packed ? gzip.decode(file) : file));
}

/// RINEX 2 / 3 / 4 導航檔裡的 GPS LNAV
List<Eph> parseRinex(String text) {
  final lines = const LineSplitter().convert(text);
  final version = lines.isEmpty ? null : double.tryParse(_cut(lines[0], 0, 9));
  final start = lines.indexWhere((l) => l.length > 60 && l.startsWith('END OF HEADER', 60)) + 1;
  if (version == null || start == 0) throw const FormatException('not a RINEX file');
  // 數值欄位寬 19：第一行從第 22（RINEX 2）/ 23 欄開始，後面 7 行從第 3 / 4 欄開始
  final (first, cont) = version < 3 ? (22, 3) : (23, 4);
  final head = RegExp(version < 3 ? r'^ ?\d{1,2} +\d{1,2} ' : r'^G\d\d \d{4} ');
  final lnav = RegExp(r'^> EPH G\d\d LNAV');
  final out = <Eph>[];
  var i = start;
  while (i + 7 < lines.length) {
    final line = lines[i];
    if (!head.hasMatch(line) || (version >= 4 && !lnav.hasMatch(lines[i - 1]))) {
      i++;
      continue;
    }
    final raw = [
      for (var k = 0; k < 3; k++) _cut(line, first + 19 * k, first + 19 * (k + 1)),
      for (var n = 1; n < 8; n++)
        for (var k = 0; k < 4; k++) _cut(lines[i + n], cont + 19 * k, cont + 19 * (k + 1)),
    ];
    try {
      final int prn;
      final DateTime epoch;
      if (version < 3) {
        final p = _cut(line, 0, 22).trim().split(RegExp(r' +'));
        final y = int.parse(p[1]);
        prn = int.parse(p[0]);
        epoch = DateTime.utc(y + (y < 80 ? 2000 : 1900), int.parse(p[2]), int.parse(p[3]), int.parse(p[4]), int.parse(p[5]),
            double.parse(p[6]).toInt());
      } else {
        final p = [for (final s in _cut(line, 4, 23).trim().split(RegExp(r' +'))) int.parse(s)];
        prn = int.parse(line.substring(1, 3));
        epoch = DateTime.utc(p[0], p[1], p[2], p[3], p[4], p[5]);
      }
      final Eph e = {
        for (var k = 0; k < _fields.length; k++) _fields[k]: _number(raw[k]),
        'prn': prn.toDouble(),
        'toc': gpsSeconds(epoch) % _weekS, // RINEX 的 GPS 時刻就是 GPS 時間
      };
      e['toe_abs'] = e['week']! * _weekS + e['toe']!;
      out.add(e);
      i += 8;
    } on FormatException {
      i++;
    } on RangeError {
      i++;
    }
  }
  return out;
}

String _cut(String s, int from, int to) => from >= s.length ? '' : s.substring(from, math.min(to, s.length));

double _number(String s) {
  final t = s.trim().toUpperCase().replaceAll('D', 'E');
  return t.isEmpty ? 0 : double.parse(t);
}

bool _sane(Eph e) {
  final a = e['sqrta']! * e['sqrta']!;
  return e['prn']! >= 1 && e['prn']! <= 32 && e['health'] == 0 && a > 26.0e6 && a < 27.1e6 && e['e']! >= 0 && e['e']! < 0.05 &&
      e['i0']! > 0.85 && e['i0']! < 1.05 && e['af0']!.abs() < 2e-3 && e['toe']! >= 0 && e['toe']! < _weekS &&
      (e['iodc']!.toInt() & 0xFF) == e['iode']!.toInt();
}

/// 每顆衛星取 toe 最新、而且現在有效的那一筆（最新的能用最久）。最新一筆不健康的衛星不用。
List<Eph> pickEphemeris(List<Eph> ephs, DateTime now) {
  final t = gpsSeconds(now) + _leapS;
  final best = <int, Eph>{};
  for (final e in ephs) {
    if ((e['toe_abs']! - t).abs() > _maxAgeS) continue;
    final prn = e['prn']!.toInt();
    final b = best[prn];
    if (b == null || e['toe_abs']! > b['toe_abs']! || (e['toe_abs'] == b['toe_abs'] && e['ttx']! > b['ttx']!)) best[prn] = e;
  }
  return best.values.where(_sane).toList()..sort((a, b) => a['prn']!.compareTo(b['prn']!));
}

/// UBX-MGA-GPS-EPH（0x13 0x00，type 1，68 bytes）。數值比例和 GPS 導航電文（IS-GPS-200）相同，角度單位是半圓。
Uint8List ephemerisToUbx(Eph e) {
  int s(String name, int exp, {bool angle = false}) => (e[name]! / (angle ? math.pi : 1) * math.pow(2.0, -exp)).round();
  final ura = _uraM.indexWhere((m) => e['acc']! <= m);
  final p = ByteData(68);
  const le = Endian.little;
  p
    ..setUint8(0, 1)
    ..setUint8(2, e['prn']!.toInt())
    ..setUint8(4, e['fit']! > 4 ? 1 : 0)
    ..setUint8(5, ura < 0 ? 15 : ura)
    ..setUint8(6, e['health']!.toInt())
    ..setInt8(7, s('tgd', -31))
    ..setUint16(8, e['iodc']!.toInt(), le)
    ..setUint16(10, (e['toc']! / 16).round(), le)
    ..setInt8(13, s('af2', -55))
    ..setInt16(14, s('af1', -43), le)
    ..setInt32(16, s('af0', -31), le)
    ..setInt16(20, s('crs', -5), le)
    ..setInt16(22, s('dn', -43, angle: true), le)
    ..setInt32(24, s('m0', -31, angle: true), le)
    ..setInt16(28, s('cuc', -29), le)
    ..setInt16(30, s('cus', -29), le)
    ..setUint32(32, s('e', -33), le)
    ..setUint32(36, s('sqrta', -19), le)
    ..setUint16(40, (e['toe']! / 16).round(), le)
    ..setInt16(42, s('cic', -29), le)
    ..setInt32(44, s('omega0', -31, angle: true), le)
    ..setInt16(48, s('cis', -29), le)
    ..setInt16(50, s('crc', -5), le)
    ..setInt32(52, s('i0', -31, angle: true), le)
    ..setInt32(56, s('omega', -31, angle: true), le)
    ..setInt32(60, s('omegadot', -43, angle: true), le)
    ..setInt16(64, s('idot', -43, angle: true), le);
  final body = [0x13, 0x00, 68, 0, ...p.buffer.asUint8List()];
  return Uint8List.fromList([0xB5, 0x62, ...body, ..._checksum(body)]);
}

List<int> _checksum(List<int> body) {
  var a = 0, b = 0;
  for (final x in body) {
    a = (a + x) & 0xFF;
    b = (b + a) & 0xFF;
  }
  return [a, b];
}

/// 一批 UBX 星曆裡現在還有效的部分，以及還能用多久（中位數）。網頁之類的內容、過期的都會濾掉。
class UsableEphemeris {
  UsableEphemeris(Uint8List data, DateTime now) {
    final t = (gpsSeconds(now) + _leapS) % _weekS;
    final left = <double>[];
    final out = BytesBuilder();
    for (var i = 0; i + _messageLength <= data.length;) {
      final m = Uint8List.sublistView(data, i, i + _messageLength);
      final sum = _checksum(Uint8List.sublistView(m, 2, _messageLength - 2));
      if (m[0] != 0xB5 || m[1] != 0x62 || m[2] != 0x13 || m[3] != 0 || m[4] != 68 || m[5] != 0 || m[6] != 1 ||
          m[_messageLength - 2] != sum[0] || m[_messageLength - 1] != sum[1]) {
        i++;
        continue;
      }
      final toe = ByteData.sublistView(m).getUint16(46, Endian.little) * 16;
      final d = (toe - t + _weekS / 2) % _weekS - _weekS / 2; // 跨週
      if (d.abs() <= _maxAgeS) {
        out.add(m);
        left.add(d + _maxAgeS);
      }
      i += _messageLength;
    }
    left.sort();
    sats = left.length;
    bytes = out.toBytes();
    remaining = Duration(seconds: left.isEmpty ? 0 : left[left.length ~/ 2].toInt());
  }

  late final int sats;
  late final Uint8List bytes;
  late final Duration remaining;

  bool get enough => sats >= minSats;
}
