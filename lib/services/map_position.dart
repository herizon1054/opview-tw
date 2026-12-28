// 地圖上車子的位置（2026-12-28）：來源（EKF / 手機 GPS）→ 貼到道路（map_roads.dart RoadSnap）→ 平順
//
//   ・位置都是「現在」的位置：EKF 已補 GPS 延遲；GPS 由呼叫端用車速補到現在
//   ・來源切換、貼上 / 放開道路、定位修正時，差距用約 1 秒慢慢收掉，車子不會跳；差 100 公尺以上（剛開始、換地方）直接過去
//   ・[ahead]：幾秒後的位置，貼著路時沿著道路走。鏡頭滑動要 0.5 秒，所以只往前看 0.5 秒，滑到時剛好是當時的位置
//   ・[coast]：隧道裡沒有定位，沿著隧道照車速往前（地圖有畫隧道就可以，不需要路口資料）
//   ・[hold]：沒有定位也不能再推算 → 停在原地
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'map_roads.dart';

const _rad = math.pi / 180, _perLat = 111320.0;

class MapPosition {
  /// 收掉差距的時間常數（秒）
  static const settleS = 1.2;
  static const jumpM = 100.0;

  final _snap = RoadSnap();
  double? _rawLat, _rawLon; // 上一次的來源位置
  double? _lat, _lon; // 目標：路上的點，沒貼路 = 來源位置
  RoadPoint? _road;
  double _offN = 0, _offE = 0; // 畫面位置 − 目標（公尺）
  double _v = 0, _heading = 0, _yaw = 0;
  double? _t;
  bool _held = false;
  double _coastM = 0, _outM = 0; // 隧道推算走了多遠、離開隧道多遠

  bool get ready => _lat != null;
  bool get snapped => _road != null;
  @visibleForTesting
  RoadPoint? get road => _road;
  double get heading => _heading;
  double get speed => _v;
  /// 畫面上現在的位置（軌跡也用這個）
  double get lat => _lat! + _offN / _perLat;
  double get lon => _lon! + _offE / (_perLat * math.cos(_lat! * _rad));

  static double meters(double la1, double lo1, double la2, double lo2) {
    final y = (la2 - la1) * _perLat, x = (lo2 - lo1) * _perLat * math.cos(la1 * _rad);
    return math.sqrt(x * x + y * y);
  }

  /// [t]：秒；[speed]：公尺/秒，倒車為負；[heading]：null = 不可靠，維持原本的方向；
  /// [roads]：附近的道路，null = 沒有地圖、還在讀，或這個位置太不準（不貼路）；[sky]：剛收到 GPS
  void update(double t, {required double lat, required double lon, required double speed, double? heading, double yawRate = 0,
      List<RoadLine>? roads, bool sky = false}) {
    final last = _t, dt = last == null ? 0.0 : (t - last).clamp(0.0, 5.0).toDouble();
    if (roads == null) _snap.reset();
    final road = roads == null ? null : _snap.update(lat, lon, heading: heading, speed: speed.abs(),
        moved: speed.abs() * dt, // 走了多遠：看車速，不看位置差（定位修正、停著飄不算走路）
        dt: dt, roads: roads, sky: sky);
    _coastM = 0;
    _rawLat = lat; _rawLon = lon;
    _place(t, dt, road, lat, lon, speed, heading, yawRate);
  }

  void _place(double t, double dt, RoadPoint? road, double lat, double lon, double speed, double? heading, double yaw) {
    final pred = _lat == null || _held ? null : _walk(dt);
    final was = _lat == null ? null : (this.lat, this.lon);
    if (heading != null) _heading = heading % 360;
    _t = t; _v = speed; _yaw = yaw; _held = false;
    _road = road;
    _lat = road?.lat ?? lat;
    _lon = road?.lon ?? lon;
    final from = pred ?? was;
    if (from == null || meters(from.$1, from.$2, _lat!, _lon!) > jumpM) {
      _offN = _offE = 0;
      return;
    }
    final k = math.exp(-dt / settleS);
    _offN = (from.$1 - _lat!) * _perLat * k;
    _offE = (from.$2 - _lon!) * _perLat * math.cos(_lat! * _rad) * k;
    if (_offN.abs() < .2 && _offE.abs() < .2 && speed == 0) _offN = _offE = 0;
  }

  /// 隧道推算：最多這麼遠；離開隧道這麼遠還沒有定位就停
  static const coastMax = 20000.0, coastOut = 300.0;

  /// 定位中斷、目前在隧道裡 → 沿隧道照車速往前，回傳 true；不在隧道、超過上限 → false
  bool coast(double t, {required double speed, required List<RoadLine>? roads}) {
    final last = _t;
    if (last == null || _lat == null || roads == null || _held || !(speed >= 0)) return false;
    if (_coastM == 0 && (_snap.at?.line.level ?? 0) >= 0 && !_snap.enterTunnel(_rawLat!, _rawLon!, heading: _heading, roads: roads)) return false;
    if (_coastM == 0) _outM = 0;
    final dt = (t - last).clamp(0.0, 5.0).toDouble(), d = speed * dt;
    if (_outM > coastOut || _coastM > coastMax) return false;
    final r = _snap.walk(d, roads);
    if (r == null) return false;
    _outM = r.line.level < 0 ? 0 : _outM + d;
    _coastM += math.max(d, .01);
    _rawLat = r.lat; _rawLon = r.lon;
    _place(t, dt, r, r.lat, r.lon, speed, r.heading, 0);
    return true;
  }

  /// 沒有定位可用：停在 [s] 秒後的位置（鏡頭已經滑過去的地方，不往回跳）
  void hold(double s) {
    if (_lat == null || _held) return;
    final (la, lo, h) = ahead(s);
    _lat = la; _lon = lo; _heading = h;
    _offN = _offE = _v = _yaw = 0;
    _road = null;
    _snap.reset();
    _held = true;
  }

  (double, double) _walk(double s) {
    final d = _v * s;
    var la = _lat!, lo = _lon!;
    if (_road case final r? when d != 0) {
      (la, lo) = r.ahead(d);
    } else if (d != 0) {
      final h = (_heading + _yaw * s / 2 / _rad) * _rad;
      la += d * math.cos(h) / _perLat;
      lo += d * math.sin(h) / (_perLat * math.cos(la * _rad));
    }
    return (la + _offN / _perLat, lo + _offE / (_perLat * math.cos(la * _rad)));
  }

  /// [s] 秒後的位置與方向
  (double, double, double) ahead(double s) {
    final (la, lo) = _walk(s);
    return (la, lo, (_heading + _yaw * s / _rad) % 360);
  }
}
