// webrtcd API client
// POST /stream to negotiate WebRTC session
// ported from openpilot system/webrtc/webrtcd.py

import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:opview/data/models.dart';

// everything the stock UI subscribes to
const bridgeServicesOut = [
  'carState',
  'selfdriveState',
  'controlsState',
  'modelV2',
  'liveCalibration',
  'radarState',
  'longitudinalPlan',
  'deviceState',
  'roadCameraState',
];

// TDX 路況已內建在 opview（lib/services/tdx/），不再向 comma 訂閱 tdx service，
// 所以也不需要「帶 optional service 失敗再退回」的重試。

class WebrtcdHttpException implements Exception {
  final int statusCode;
  final String body;
  /// 新格式請求被拒（HTTP 500），comma 端 webrtcd 可能是更新前的舊版
  final bool outdatedServer;
  WebrtcdHttpException(this.statusCode, this.body, {this.outdatedServer = false});
  @override
  String toString() => 'webrtcd returned $statusCode: $body';
}

/// 2026-12-17：comma 姿態（俯仰角，動態E2E-OSM 高度記錄用，見 lib/services/osm/pose.dart）。
/// 分支不同名稱不同：openpilot / dragonpilot 系叫 livePose（herizon1054/openpilot dplcc），upstream 新版改名
/// deviceMotion（Candy0707/openpilot update）。comma 端 webrtcd 收到不認得的 service 會讓整個 /stream 回 500，
/// 所以依序試：帶 livePose → 帶 deviceMotion → 都不帶（= 原本的請求）。成功的那個記住（每台 comma 一個），
/// 下次直接用，不用每次重試。'' = 不訂姿態。
const poseServiceCandidates = ['livePose', 'deviceMotion', ''];
final _poseServiceByHost = <String, String>{};

/// 這台 comma 目前用哪個姿態 service（null = 還沒連過；'' = 不支援）
String? poseServiceFor(String host) => _poseServiceByHost[host];

/// 測試用：清掉記住的姿態 service
@visibleForTesting
void resetPoseServiceCache() => _poseServiceByHost.clear();

/// exchange SDP with webrtcd, returns answer SDP
Future<Map<String, dynamic>> postStream(String host, String offerSdp, {String camera = 'road', http.Client? client}) async {
  final known = _poseServiceByHost[host];
  final order = known == null
      ? poseServiceCandidates
      : [known, ...poseServiceCandidates.where((s) => s != known)];
  WebrtcdHttpException? last;
  for (final pose in order) {
    final services = pose.isEmpty ? bridgeServicesOut : [...bridgeServicesOut, pose];
    try {
      final answer = await _postStream(host, offerSdp, camera, services, client);
      _poseServiceByHost[host] = pose;
      return answer;
    } on WebrtcdHttpException catch (e) {
      if (e.statusCode != 500) rethrow;
      last = e;
      debugPrint('[opview] webrtcd 500（姿態 service ${pose.isEmpty ? '不訂' : pose}），換下一個');
    }
  }
  // 連「不訂姿態」都 500：最常見是 comma 端 webrtcd 還是舊版（只認 "cameras"，不認 "initCamera"）
  throw WebrtcdHttpException(500, '${last!.body}（comma 端 webrtcd 可能未更新：請更新 comma 分支後重開）',
      outdatedServer: true);
}

Future<Map<String, dynamic>> _postStream(
    String host, String offerSdp, String camera, List<String> services, http.Client? client) async {
  final request = StreamRequest(
    sdp: offerSdp,
    cameras: [camera],
    bridgeServicesOut: services,
  );

  final body = request.toJson()..remove('cameras');
  body['initCamera'] = camera;
  final url = Uri(scheme: 'http', host: host, port: 5001, path: '/stream');
  final response = await (client?.post ?? http.post)(
    url,
    headers: {'Content-Type': 'application/json'},
    body: jsonEncode(body),
  ).timeout(const Duration(seconds: 10));

  if (response.statusCode != 200) {
    throw WebrtcdHttpException(response.statusCode, response.body);
  }

  return jsonDecode(response.body) as Map<String, dynamic>;
}
