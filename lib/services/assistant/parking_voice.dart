// 語音查附近停車場（2026-11-24，Gemini 語音助理的 find_nearby_parking / navigate_to_parking）
// 完全沿用 opview 現有的停車查詢（lib/services/parking/）：同一組 TDX 金鑰、同一個冷卻時間與額度
// （parkingGate，和直向停車面板的「查詢」按鈕共用），同樣的縣市判斷、本地場地資料、搜尋半徑。
//   冷卻中（剛查過）：不送即時空位請求，只用本地場地資料依距離排序（沒有空位數），並告知幾秒後可再查
// 查到的結果記在 [last]，「帶我去第一個」用 navigate_to_parking 開 Google 地圖導航。
// 注意：語音查詢的結果不會顯示在直向的停車面板上（面板有自己的查詢狀態）。
import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:opview/services/parking/parking_catalog.dart' show parkingCities;
import 'package:opview/services/parking/parking_config.dart';
import 'package:opview/services/parking/parking_location.dart';
import 'package:opview/services/parking/parking_model.dart';
import 'package:opview/services/parking/parking_quota_store.dart' show parkingGate, parkingApi;

class ParkingVoice {
  ParkingVoice._();
  static final instance = ParkingVoice._();

  /// 上一次語音查到的停車場（依距離排序）與查詢時間
  List<ParkingLot> last = const [];
  DateTime? lastAt;

  /// 空位文字（同直向停車面板）
  static String availabilityText(ParkingLot lot, DateTime now) {
    final raw = lot.availability?.label(now);
    return switch (raw) {
      null || '無空位資料' || '空位未知' => '無空位資料',
      '汽車已滿' => '無空位',
      _ => raw.replaceFirstMapped(RegExp(r'^汽車 (\d+) 位$'), (m) => '剩餘 ${m[1]} 格'),
    };
  }

  Future<Map<String, dynamic>> nearest({int count = 3}) async {
    final cfg = ParkingConfig.instance;
    await cfg.load();
    if (!cfg.hasCredentials) return {'available': false, 'reason': '還沒設定 TDX 金鑰（顯示設定 → TDX 金鑰）'};
    if (!cfg.enabled) return {'available': false, 'reason': '附近停車場功能沒有開啟（顯示設定 → 附近停車場）'};
    final n = count.clamp(1, 5);
    try {
      final p = await parkingPosition();
      final city = await parkingCity(p, cfg.city);
      final cache = await parkingApi.cached(city);
      if (cache == null) {
        return {'available': false, 'reason': '${parkingCities[city] ?? city}還沒有停車場位置資料（自動更新中）'};
      }
      final wait = await parkingGate.remaining(dataSlots: 2);
      List<ParkingLot> lots;
      String? note;
      if (wait > 0) {
        // 冷卻中：只用本地場地資料（沒有即時空位）
        lots = cache.lots.where((e) => !e.onStreet &&
            parkingDistance(p.latitude, p.longitude, e.lat, e.lon) <= cfg.radius).toList();
        note = '剛查過，即時空位要 $wait 秒後才能再查，這次只有位置沒有空位數';
      } else {
        final r = await parkingApi.nearby(city: city, id: cfg.clientId, secret: cfg.clientSecret,
            lat: p.latitude, lon: p.longitude, radius: cfg.radius);
        // 路邊停車格只留有空位的（同直向停車面板）
        lots = r.lots.where((lot) {
          final a = lot.availability;
          return !lot.onStreet || ((a?.cars ?? a?.unclassified ?? 0) > 0);
        }).toList();
        note = r.warning;
      }
      double dist(ParkingLot l) => parkingDistance(p.latitude, p.longitude, l.lat, l.lon);
      lots.sort((a, b) => dist(a).compareTo(dist(b)));
      last = lots.take(n).toList();
      lastAt = DateTime.now();
      final now = DateTime.now();
      debugPrint('[opview] 語音助理：停車查詢 ${parkingCities[city] ?? city} 半徑 ${cfg.radius} m，'
          '${lots.length} 筆${wait > 0 ? '（冷卻中，只用本地資料）' : ''}');
      if (last.isEmpty) {
        return {'available': true, 'radius_m': cfg.radius, 'lots': '半徑 ${cfg.radius} 公尺內沒有找到停車場',
          if (note != null) 'note': note};
      }
      return {
        'available': true,
        'city': parkingCities[city] ?? city,
        'radius_m': cfg.radius,
        'lots': [
          for (var i = 0; i < last.length; i++)
            {
              'index': i + 1,
              'name': last[i].name,
              'type': last[i].onStreet ? '路邊停車格' : '停車場',
              'straight_line_distance_m': dist(last[i]).round(),
              if (last[i].address.isNotEmpty) 'address': last[i].address,
              'spaces': wait > 0 ? '未查即時空位' : availabilityText(last[i], now),
            },
        ],
        if (note != null && note.isNotEmpty) 'note': note,
        'can_navigate': '可以呼叫 navigate_to_parking 用 Google 地圖導航到其中一個（index）',
      };
    } on StateError catch (e) {
      return {'available': false, 'reason': e.message};
    } catch (e) {
      debugPrint('[opview] 語音助理：停車查詢失敗 ${e.runtimeType}');
      final msg = e.toString();
      return {'available': false, 'reason': msg.length > 80 ? '停車查詢失敗' : msg};
    }
  }

  /// 導航到上一次查到的第 [index] 個（1 起算）
  Future<String> navigate(int index) async {
    if (last.isEmpty) return '請先查附近停車場';
    if (index < 1 || index > last.length) return '只有 ${last.length} 個停車場可以選';
    final lot = last[index - 1];
    final url = Uri.https('www.google.com', '/maps/dir/', {
      'api': '1',
      'destination': '${lot.lat},${lot.lon}',
      'travelmode': 'driving',
    });
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) {
        debugPrint('[opview] 語音助理：導航到停車場（第 $index 個）');
        return '開始導航到${lot.name}';
      }
    } catch (_) {}
    return '無法開啟地圖導航';
  }

  /// 沒有 Gemini 時直接念的一句話
  static String spokenSummary(Map<String, dynamic> r) {
    if (r['available'] != true) return '${r['reason'] ?? '查不到停車場'}';
    final lots = r['lots'];
    if (lots is! List || lots.isEmpty) return lots is String ? lots : '附近沒有找到停車場';
    final a = lots.first as Map;
    final b = StringBuffer('最近的是${a['name']}，直線${a['straight_line_distance_m']}公尺');
    final sp = a['spaces'];
    if (sp is String && sp != '未查即時空位') b.write('，$sp');
    if (lots.length > 1) {
      final c = lots[1] as Map;
      b.write('。其次是${c['name']}，${c['straight_line_distance_m']}公尺');
    }
    final note = r['note'];
    if (note is String && note.startsWith('剛查過')) b.write('。$note');
    return b.toString();
  }
}
