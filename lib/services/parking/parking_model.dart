import 'dart:math' as math;

int parkingRadius(double speedKph) =>
    (300 + (speedKph.isFinite ? speedKph.clamp(0, 200) : 0) * 10)
        .clamp(300, 1000)
        .round();

double parkingDistance(double lat1, double lon1, double lat2, double lon2) {
  const r = math.pi / 180;
  final a =
      math.pow(math.sin((lat2 - lat1) * r / 2), 2) +
      math.cos(lat1 * r) *
          math.cos(lat2 * r) *
          math.pow(math.sin((lon2 - lon1) * r / 2), 2);
  return 6371000 * 2 * math.asin(math.sqrt(a.clamp(0, 1)));
}

int? parkingInt(Object? value) {
  if (value is! num || !value.isFinite || value != value.round()) return null;
  return value.toInt();
}

class ParkingLot {
  final String id, city, name, address;
  final double lat, lon;
  final bool onStreet;
  ParkingAvailability? availability;
  ParkingLot(
    this.id,
    this.city,
    this.name,
    this.address,
    this.lat,
    this.lon, {
    this.onStreet = false,
  });
  bool get isLocal => id.startsWith('local:');
  String get sourceLabel => id.startsWith('local:ntpc:')
      ? '新北市政府'
      : id.startsWith('local:hccg:')
      ? '新竹市政府'
      : id.startsWith('local:tcg:')
      ? '臺中市政府'
      : 'TDX';
  String get key => '$city/${onStreet ? 'on' : 'off'}/$id';

  Map<String, dynamic> toJson() => {
    'id': id,
    'city': city,
    'name': name,
    'address': address,
    'lat': lat,
    'lon': lon,
    'onStreet': onStreet,
  };
  factory ParkingLot.fromJson(Map<String, dynamic> data) {
    final lat = (data['lat'] as num).toDouble(),
        lon = (data['lon'] as num).toDouble();
    if (!lat.isFinite || !lon.isFinite || lat.abs() > 90 || lon.abs() > 180) {
      throw const FormatException('position');
    }
    return ParkingLot(
      data['id'] as String,
      data['city'] as String,
      data['name'] as String,
      data['address'] as String,
      lat,
      lon,
      onStreet: data['onStreet'] == true,
    );
  }
  static ParkingLot? parse(Map<String, dynamic> data, {bool onStreet = false}) {
    final p = data[onStreet ? 'ParkingSegmentPosition' : 'CarParkPosition'];
    if (p is! Map || data['IsMotorcycle'] == 1) return null;
    final lat = p['PositionLat'], lon = p['PositionLon'];
    if (lat is! num ||
        lon is! num ||
        !lat.isFinite ||
        !lon.isFinite ||
        lat.abs() > 90 ||
        lon.abs() > 180 ||
        (lat == 0 && lon == 0)) {
      return null;
    }
    final id = data[onStreet ? 'ParkingSegmentID' : 'CarParkID'],
        city = data['City'];
    if (id is! String || id.isEmpty || city is! String || city.isEmpty) {
      return null;
    }
    final n = data[onStreet ? 'ParkingSegmentName' : 'CarParkName'];
    return ParkingLot(
      id,
      city,
      n is Map ? (n['Zh_tw'] ?? n['En'] ?? id).toString() : id,
      data[onStreet ? 'Description' : 'Address']?.toString() ?? '',
      lat.toDouble(),
      lon.toDouble(),
      onStreet: onStreet,
    );
  }
}

/// 滿車率燈號（臺中市政府 AvailableCarRGB）。只有燈號、沒有格數時使用。
enum ParkingLight { available, nearlyFull, full }

/// 容錯解析燈號：顏色名稱（green/綠…）、#RRGGBB、#RGB、rgb(r,g,b)、r,g,b。
/// 無法辨識（含灰／黑／白、純數字代碼）一律回傳 null，不猜測。
ParkingLight? parseParkingLight(Object? value) {
  final s = value?.toString().trim().toLowerCase() ?? '';
  if (s.isEmpty) return null;
  if (RegExp(r'green|綠|^g$').hasMatch(s)) return ParkingLight.available;
  if (RegExp(r'yellow|orange|amber|黃|橙|橘|^y$|^o$').hasMatch(s)) {
    return ParkingLight.nearlyFull;
  }
  if (RegExp(r'red|紅|^r$').hasMatch(s)) return ParkingLight.full;
  int r, g, b;
  final hex6 = RegExp(r'^#?([0-9a-f]{6})$').firstMatch(s);
  final hex3 = RegExp(r'^#?([0-9a-f]{3})$').firstMatch(s);
  final nums = RegExp(r'\d+').allMatches(s).map((m) => int.parse(m[0]!)).toList();
  if (hex6 != null) {
    final v = int.parse(hex6[1]!, radix: 16);
    r = v >> 16 & 0xff;
    g = v >> 8 & 0xff;
    b = v & 0xff;
  } else if (hex3 != null) {
    final h = hex3[1]!;
    r = int.parse(h[0] * 2, radix: 16);
    g = int.parse(h[1] * 2, radix: 16);
    b = int.parse(h[2] * 2, radix: 16);
  } else if (nums.length == 3 && nums.every((n) => n <= 255)) {
    r = nums[0];
    g = nums[1];
    b = nums[2];
  } else {
    return null;
  }
  final hi = [r, g, b].reduce((a, c) => a > c ? a : c);
  final lo = [r, g, b].reduce((a, c) => a < c ? a : c);
  if (hi < 96 || hi - lo < 40) return null; // 黑、灰、白：視為無資料
  if (r >= 160 && g >= 120 && b < g) return ParkingLight.nearlyFull;
  if (g > r && g >= b) return ParkingLight.available;
  if (r > g && r >= b) return ParkingLight.full;
  return null;
}

class ParkingAvailability {
  final int? cars, unclassified, serviceStatus;
  final DateTime? sourceTime, receivedAt;
  final bool reportWithoutTime;
  final ParkingLight? light;
  ParkingAvailability(
    this.cars,
    this.unclassified,
    this.serviceStatus,
    this.sourceTime, {
    this.receivedAt,
    this.reportWithoutTime = false,
    this.light,
  });

  factory ParkingAvailability.parse(Map<String, dynamic> data) {
    final list = data['Availabilities'];
    int? cars;
    if (list is List) {
      final matches = list
          .whereType<Map>()
          .where((x) => x['SpaceType'] == 1)
          .toList();
      // Duplicate type entries may overlap: do not sum uncertain counts.
      if (matches.length == 1) {
        final n = parkingInt(matches.single['AvailableSpaces']);
        final total = parkingInt(matches.single['NumberOfSpaces']);
        if (n != null && n >= 0 && (total == null || total < 0 || n <= total)) {
          cars = n;
        }
      }
    }
    final n = parkingInt(data['AvailableSpaces']);
    return ParkingAvailability(
      cars,
      n != null && n >= 0 ? n : null,
      parkingInt(data['ServiceStatus']),
      DateTime.tryParse(data['DataCollectTime']?.toString() ?? ''),
    );
  }

  bool fresh(DateTime now) =>
      sourceTime != null &&
      now.difference(sourceTime!).inSeconds >= -60 &&
      now.difference(sourceTime!).inSeconds <= 300;

  String label(DateTime now) {
    if (reportWithoutTime && sourceTime == null) {
      if (receivedAt == null ||
          now.difference(receivedAt!).inSeconds < -60 ||
          now.difference(receivedAt!).inSeconds > 300) {
        return '資料過期';
      }
      if (cars != null) return '回報 $cars 位*';
      return switch (light) {
        ParkingLight.available => '燈號 有位*',
        ParkingLight.nearlyFull => '燈號 將滿*',
        ParkingLight.full => '燈號 已滿*',
        null => '無空位資料',
      };
    }
    if (!fresh(now)) return sourceTime == null ? '時間不明' : '資料過期';
    if (serviceStatus != null && serviceStatus != 1) return '非營業中';
    if (cars != null) return cars == 0 ? '汽車已滿' : '汽車 $cars 位';
    // Total may include motorcycles, reserved or monthly rental spaces.
    if (unclassified != null) return '未分類 $unclassified 位';
    return '空位未知';
  }
}
