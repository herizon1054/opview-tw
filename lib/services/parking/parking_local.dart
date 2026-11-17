import 'dart:convert';
import 'dart:math' as math;

import 'package:csv/csv.dart';

import 'parking_model.dart';

/// Official public feeds only. Never pass TDX credentials to these hosts.
const localParkingCities = {'NewTaipei', 'Hsinchu', 'Taichung'};
const ntpcStaticUrl =
    'https://data.ntpc.gov.tw/api/datasets/B1464EF0-9C7C-4A6F-ABF7-6BDF32847E68/csv/file';
const ntpcLiveUrl =
    'https://data.ntpc.gov.tw/api/datasets/e09b35a5-a738-48cc-b0f5-570b67ad9c78/csv/file';

// 新北市改用開放資料平台的 JSON 分頁 API（每頁最多 1000 筆）。
// 實測：完整 CSV 下載（csv/file）會被新北伺服器以「Request Rejected」拒絕，JSON 分頁 API 可以正常取得。
//   位置（靜態）：約 1,000～2,000 筆 → 2 頁；即時剩餘車位：約 1,374 筆 → 2 頁（每 3 分鐘更新）
const ntpcStaticDataset = 'B1464EF0-9C7C-4A6F-ABF7-6BDF32847E68';
const ntpcLiveDataset = 'e09b35a5-a738-48cc-b0f5-570b67ad9c78';
const ntpcPageSize = 1000;
const ntpcMaxPages = 5; // 安全上限：最多 5,000 筆
String ntpcJsonUrl({required bool live, required int page}) =>
    'https://data.ntpc.gov.tw/api/datasets/${live ? ntpcLiveDataset : ntpcStaticDataset}'
    '/json?page=$page&size=$ntpcPageSize';
const hsinchuParkingUrl = 'https://hispark.hccg.gov.tw/OpenData/GetParkInfo';

// 臺中市：data.gov.tw 資料集 83931「臺中市路外剩餘車位」。
// 依市府 API 說明頁，此端點為「停車場靜態資訊(Opendata)」：名稱、經緯度、
// 總車位及滿車率燈號（AvailableCarRGB），沒有剩餘格數與來源時間。
// TDX 臺中「路外位置」目前回空資料，但「路外空位」有資料，因此：
//   位置 ← 市府 Opendata；空位 ← 先以原始 ID 向 TDX 路外空位查格數，查不到才用市府燈號。
const tcgParkingUrl =
    'https://motoretag.taichung.gov.tw/DataAPI/api/ParkingAPIV2/Opendata';

String localParkingUrl(String city, {required bool live}) => switch (city) {
  'NewTaipei' => live ? ntpcLiveUrl : ntpcStaticUrl,
  'Hsinchu' => hsinchuParkingUrl,
  'Taichung' => tcgParkingUrl,
  _ => throw ArgumentError('Unsupported local parking city'),
};

String _prefix(String city) => switch (city) {
  'NewTaipei' => 'ntpc',
  'Hsinchu' => 'hccg',
  'Taichung' => 'tcg',
  _ => throw ArgumentError('Unsupported local parking city'),
};

/// 'local:tcg:123' → '123'（向 TDX 以原始 CarParkID 查詢用）
String localRawId(String lotId) {
  final parts = lotId.split(':');
  return parts.length >= 3 ? parts.sublist(2).join(':') : lotId;
}

/// 臺中：接受 JSON 陣列，或包一層物件（取第一個陣列值），或 JSON 字串再包一次。
/// 欄位名稱一律轉大寫；ID 缺漏時改用 SeqNo，存成 '_ID'。
List<Map<String, dynamic>> _tcgRows(String body, bool live) {
  if (body.trimLeft().startsWith('<')) {
    throw const FormatException('臺中市停車資料不是 JSON（可能是錯誤頁或 XML）');
  }
  dynamic value = jsonDecode(body);
  if (value is String) value = jsonDecode(value);
  if (value is Map) {
    value = value.values.firstWhere((v) => v is List, orElse: () => null);
  }
  if (value is! List || value.isEmpty || value.any((e) => e is! Map)) {
    throw const FormatException('臺中市停車資料格式異常或空白');
  }
  final rows = <Map<String, dynamic>>[];
  for (final e in value) {
    final row = <String, dynamic>{
      for (final kv in (e as Map).entries)
        kv.key.toString().trim().toUpperCase(): kv.value,
    };
    final id = row['ID']?.toString().trim() ?? '';
    row['_ID'] = id.isNotEmpty ? id : (row['SEQNO']?.toString().trim() ?? '');
    rows.add(row);
  }
  final required = live
      ? ['AVAILABLECARRGB']
      : ['POSITION', 'LNG', 'LAT'];
  if (rows.any((r) => !required.every(r.containsKey))) {
    throw const FormatException('臺中市停車資料缺少必要欄位');
  }
  return rows;
}

/// 測試用：回傳第一個非空 AvailableCarRGB 原始值，方便確認燈號格式。
String? tcgLightSample(String body) {
  for (final row in _tcgRows(body, true)) {
    final s = row['AVAILABLECARRGB']?.toString().trim() ?? '';
    // 只回傳短值（顏色碼／名稱），避免把整段回應內容寫進測試結果。
    if (s.isNotEmpty) return s.length <= 20 ? s : '${s.substring(0, 20)}…';
  }
  return null;
}

/// 測試用：AvailableCarRGB 各種原始值的筆數（最多 8 種，多的在前），例如「G×531、空白×812、Y×60」。
/// 用來判斷無法辨識的燈號是什麼值；只取短值，不把整段回應寫進結果。
String tcgLightStats(String body) {
  final counts = <String, int>{};
  for (final row in _tcgRows(body, true)) {
    var s = row['AVAILABLECARRGB']?.toString().trim() ?? '';
    if (s.isEmpty) s = '空白';
    if (s.length > 12) s = '${s.substring(0, 12)}…';
    counts[s] = (counts[s] ?? 0) + 1;
  }
  final list = counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  final shown = list.take(8).map((e) => '${e.key}×${e.value}').join('、');
  return list.length > 8 ? '$shown…（共 ${list.length} 種）' : shown;
}

List<Map<String, dynamic>> _rows(String city, String body, bool live) {
  if (city == 'Taichung') return _tcgRows(body, live);
  if (city == 'Hsinchu') {
    final value = jsonDecode(body);
    if (value is! List || value.isEmpty || value.any((e) => e is! Map)) {
      throw const FormatException('新竹市停車資料格式異常或空白');
    }
    final rows = value.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    if (rows.any(
      (e) =>
          !e.containsKey('PARKNO') ||
          !e.containsKey(live ? 'FREEQUANTITY' : 'LONGITUDE'),
    )) {
      throw const FormatException('新竹市停車資料缺少必要欄位');
    }
    return rows;
  }
  // 新北 JSON API：[{"ID": "...", "AVAILABLECAR": "..."}, ...]（v35 起使用；CSV 格式仍可解析）
  if (body.trimLeft().startsWith('[')) {
    final value = jsonDecode(body);
    if (value is! List || value.isEmpty || value.any((e) => e is! Map)) {
      throw const FormatException('新北市停車資料格式異常或空白');
    }
    final rows = [
      for (final e in value)
        {
          for (final kv in (e as Map).entries)
            kv.key.toString().trim().toUpperCase(): kv.value,
        },
    ];
    final required = live
        ? ['ID', 'AVAILABLECAR']
        : ['ID', 'NAME', 'TW97X', 'TW97Y', 'TOTALCAR'];
    if (rows.any((r) => !required.every(r.containsKey))) {
      throw const FormatException('新北市停車資料缺少必要欄位');
    }
    return rows;
  }
  final table = const CsvToListConverter(
    shouldParseNumbers: false,
    allowInvalid: false,
    eol: '\n',
  ).convert(body.replaceFirst('\uFEFF', '').replaceAll('\r\n', '\n'));
  if (table.length < 2) throw const FormatException('新北市停車資料格式異常或空白');
  final headers = table.first
      .map((e) => e.toString().trim().toUpperCase())
      .toList();
  final required = live
      ? ['ID', 'AVAILABLECAR']
      : ['ID', 'NAME', 'TW97X', 'TW97Y', 'TOTALCAR'];
  if (!required.every(headers.contains)) {
    throw const FormatException('新北市停車資料缺少必要欄位');
  }
  return table
      .skip(1)
      .where((r) => r.any((e) => e.toString().trim().isNotEmpty))
      .map((r) {
        if (r.length != headers.length) {
          throw const FormatException('新北市 CSV 列不完整');
        }
        return <String, dynamic>{
          for (var i = 0; i < headers.length; i++) headers[i]: r[i],
        };
      })
      .toList();
}

int? _integer(Object? x) {
  final n = x is num ? x : num.tryParse(x?.toString().trim() ?? '');
  return parkingInt(n);
}

double? _double(Object? x) {
  final n = double.tryParse(x?.toString().trim() ?? '');
  return n != null && n.isFinite ? n : null;
}

/// Inverse Transverse Mercator, TWD97 / TM2 zone 121 (GRS80, EPSG:3826).
/// Reject mixed units/invalid coordinates rather than silently relocating a lot.
(double, double)? twd97ToWgs84(double x, double y) {
  if (!x.isFinite ||
      !y.isFinite ||
      x < 100000 ||
      x > 400000 ||
      y < 2400000 ||
      y > 2900000) {
    return null;
  }
  const a = 6378137.0, f = 1 / 298.257222101, k = 0.9999;
  const e2 = f * (2 - f), ep2 = e2 / (1 - e2);
  final mu =
      (y / k) / (a * (1 - e2 / 4 - 3 * e2 * e2 / 64 - 5 * e2 * e2 * e2 / 256));
  final e1 = (1 - math.sqrt(1 - e2)) / (1 + math.sqrt(1 - e2));
  final phi =
      mu +
      (3 * e1 / 2 - 27 * math.pow(e1, 3) / 32) * math.sin(2 * mu) +
      (21 * e1 * e1 / 16 - 55 * math.pow(e1, 4) / 32) * math.sin(4 * mu) +
      151 * math.pow(e1, 3) / 96 * math.sin(6 * mu) +
      1097 * math.pow(e1, 4) / 512 * math.sin(8 * mu);
  final sin = math.sin(phi), cos = math.cos(phi), tan = math.tan(phi);
  final n = a / math.sqrt(1 - e2 * sin * sin);
  final r = a * (1 - e2) / math.pow(1 - e2 * sin * sin, 1.5);
  final t = tan * tan, c = ep2 * cos * cos, d = (x - 250000) / (n * k);
  final lat =
      phi -
      n *
          tan /
          r *
          (d * d / 2 -
              (5 + 3 * t + 10 * c - 4 * c * c - 9 * ep2) * math.pow(d, 4) / 24 +
              (61 + 90 * t + 298 * c + 45 * t * t - 252 * ep2 - 3 * c * c) *
                  math.pow(d, 6) /
                  720);
  final lon =
      121 * math.pi / 180 +
      (d -
              (1 + 2 * t + c) * math.pow(d, 3) / 6 +
              (5 - 2 * c + 28 * t - 3 * c * c + 8 * ep2 + 24 * t * t) *
                  math.pow(d, 5) /
                  120) /
          cos;
  return (lat * 180 / math.pi, lon * 180 / math.pi);
}

// Published feeds can repeat IDs. Collapse identical identity fields; omit
// conflicting IDs entirely, never attach another lot's vacancy count.
List<Map<String, dynamic>> _uniqueRows(
  List<Map<String, dynamic>> rows,
  String idField,
  List<String> fields,
) {
  final unique = <String, Map<String, dynamic>>{};
  final conflicts = <String>{};
  for (final row in rows) {
    final id = row[idField]?.toString().trim() ?? '';
    if (id.isEmpty) throw const FormatException('地方停車場編號缺漏');
    final previous = unique[id];
    if (previous != null &&
        fields.any(
          (key) =>
              previous[key]?.toString().trim() != row[key]?.toString().trim(),
        )) {
      conflicts.add(id);
    }
    unique.putIfAbsent(id, () => row);
  }
  return unique.entries
      .where((e) => !conflicts.contains(e.key))
      .map((e) => e.value)
      .toList();
}

String _idField(String city) => switch (city) {
  'NewTaipei' => 'ID',
  'Taichung' => '_ID',
  _ => 'PARKNO',
};

List<ParkingLot> localParkingLots(String city, String body) {
  final ntpc = city == 'NewTaipei', tcg = city == 'Taichung';
  final idField = _idField(city);
  final nameField = ntpc ? 'NAME' : tcg ? 'POSITION' : 'PARKINGNAME';
  final xField = ntpc ? 'TW97X' : tcg ? 'LNG' : 'LONGITUDE';
  final yField = ntpc ? 'TW97Y' : tcg ? 'LAT' : 'LATITUDE';
  final rows = _uniqueRows(_rows(city, body, false), idField, [
    nameField,
    xField,
    yField,
  ]);
  final result = <ParkingLot>[];
  final seen = <String>{};
  for (final row in rows) {
    final id = row[idField]?.toString().trim() ?? '';
    if (id.isEmpty || !seen.add(id)) {
      throw const FormatException('地方停車場編號缺漏或重複');
    }
    final total = _integer(
      row[ntpc ? 'TOTALCAR' : tcg ? 'TOTALCAR' : 'TOTALQUANTITY'],
    );
    // 臺中欄位缺漏時不排除；明確 0（純機車場）才排除。
    if (tcg ? (total != null && total <= 0) : (total ?? 0) <= 0) continue;
    final x = _double(row[xField]);
    final y = _double(row[yField]);
    if (x == null || y == null) continue;
    (double, double)? p;
    if (ntpc) {
      p = twd97ToWgs84(x, y);
    } else if (tcg && x > 1000 && y > 1000) {
      p = twd97ToWgs84(x, y); // 防範臺中改提供 TWD97
    } else if (tcg && x < 30 && y > 100) {
      p = (x, y); // 經緯度欄位對調
    } else {
      p = (y, x);
    }
    if (p == null || p.$1 < 21.5 || p.$1 > 26.5 || p.$2 < 119 || p.$2 > 123) {
      continue;
    }
    final name = row[nameField]?.toString().trim() ?? '';
    if (name.isEmpty) continue;
    result.add(
      ParkingLot(
        'local:${_prefix(city)}:$id',
        city,
        name,
        row['ADDRESS']?.toString() ?? '',
        p.$1,
        p.$2,
      ),
    );
  }
  if (result.isEmpty) throw const FormatException('地方停車資料無有效汽車場地，保留舊快取');
  return result;
}

DateTime? _taiwanTime(Object? value) {
  var s = value?.toString().trim() ?? '';
  if (s.isEmpty) return null;
  if (!RegExp(r'(Z|[+-]\d\d:\d\d)$').hasMatch(s)) s += '+08:00';
  return DateTime.tryParse(s)?.toUtc();
}

Map<String, ParkingAvailability> localParkingAvailability(
  String city,
  String body,
  DateTime fetchedAt,
) {
  final result = <String, ParkingAvailability>{};
  final ntpc = city == 'NewTaipei', tcg = city == 'Taichung';
  final idField = _idField(city);
  final rows = _uniqueRows(
    _rows(city, body, true),
    idField,
    ntpc
        ? ['AVAILABLECAR']
        : tcg
        ? ['AVAILABLECARRGB']
        : ['FREEQUANTITY', 'TOTALQUANTITY', 'UPDATETIME'],
  );
  for (final row in rows) {
    final id = row[idField]?.toString().trim() ?? '';
    final key = 'local:${_prefix(city)}:$id';
    if (id.isEmpty || result.containsKey(key)) {
      throw const FormatException('地方空位編號缺漏或重複');
    }
    if (tcg) {
      // 只有燈號、沒有來源時間：以取得時間判斷 5 分鐘內有效。
      result[key] = ParkingAvailability(
        null,
        null,
        null,
        null,
        receivedAt: fetchedAt,
        reportWithoutTime: true,
        light: parseParkingLight(row['AVAILABLECARRGB']),
      );
      continue;
    }
    final n = _integer(row[ntpc ? 'AVAILABLECAR' : 'FREEQUANTITY']);
    final total = ntpc ? null : _integer(row['TOTALQUANTITY']);
    final cars =
        n != null && n >= 0 && (total == null || total < 0 || n <= total)
        ? n
        : null;
    result[key] = ParkingAvailability(
      cars,
      null,
      null,
      ntpc ? null : _taiwanTime(row['UPDATETIME']),
      receivedAt: fetchedAt,
      reportWithoutTime: ntpc,
    );
  }
  return result;
}

/// Keep TDX-only lots; replace exact-name nearby duplicates with local stable IDs.
List<ParkingLot> mergeLocalParking(
  List<ParkingLot> base,
  List<ParkingLot> local,
) {
  String normalized(String s) =>
      s.replaceAll(RegExp(r'\s+'), '').replaceAll('台', '臺');
  return [
    ...base.where(
      (a) =>
          a.onStreet ||
          !local.any(
            (b) =>
                a.city == b.city &&
                normalized(a.name) == normalized(b.name) &&
                parkingDistance(a.lat, a.lon, b.lat, b.lon) < 80,
          ),
    ),
    ...local,
  ];
}
