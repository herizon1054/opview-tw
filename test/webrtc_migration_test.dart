import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opview/system/webrtc/lifecycle_queue.dart';
import 'package:opview/system/webrtc/webrtcd_api.dart';

void main() {
  test('native cleanup completes before the next connection starts', () async {
    final queue = LifecycleQueue();
    final released = Completer<void>();
    final events = <String>[];
    final old = queue.run(() async {
      events.add('detach');
      await released.future;
      events.add('disposed');
    });
    final next = queue.run(() async { events.add('new renderer'); });
    await Future<void>.delayed(Duration.zero);
    expect(events, ['detach']);
    released.complete();
    await Future.wait([old, next]);
    expect(events, ['detach', 'disposed', 'new renderer']);
  });

  test('failed operation reaches caller and does not poison lifecycle queue', () async {
    final queue = LifecycleQueue();
    final failed = queue.run(() async { throw StateError('native failure'); });
    await expectLater(failed, throwsStateError);
    var ran = false;
    await queue.run(() async { ran = true; });
    expect(ran, isTrue);
  });

  test('migrated servers receive initCamera and unchanged telemetry services', () async {
    for (final host in ['dplcc.test', 'dp0111pre.test']) {
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(request.url.path, '/stream');
        expect(body['initCamera'], 'wideRoad');
        expect(body.containsKey('cameras'), isFalse);
        expect(body['sdp'], 'offer');
        expect(body['bridge_services_in'], isEmpty);
        expect(body['bridge_services_out'], containsAll(bridgeServicesOut));
        return http.Response('{"sdp":"answer","type":"answer"}', 200);
      });
      final answer = await postStream(host, 'offer', camera: 'wideRoad', client: client);
      expect(answer['sdp'], 'answer');
      client.close();
    }
  });

  test('tdx is no longer requested from the comma (built into opview)', () async {
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['initCamera'], 'road');
      expect(body['bridge_services_out'], isNot(contains('tdx')));
      return http.Response('{"sdp":"answer","type":"answer"}', 200);
    });
    await postStream('notdx.test', 'offer', client: client);
    expect(requests, 1);
    client.close();
  });

  test('outdated comma webrtcd (500) is reported clearly', () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('500 Internal Server Error', 500);
    });
    await expectLater(postStream('outdated.test', 'offer', client: client),
        throwsA(isA<WebrtcdHttpException>()
            .having((e) => e.outdatedServer, 'outdatedServer', isTrue)
            .having((e) => e.toString(), 'message', contains('未更新'))));
    // 只送新格式；姿態 service 依序試 livePose → deviceMotion → 不訂，全部 500 才回報（不會改送舊格式、沒有 tdx 重試）
    expect(requests, 3);
    client.close();
  });

  group('pose service (livePose / deviceMotion)', () {
    setUp(resetPoseServiceCache);

    test('dplcc-style comma: livePose accepted on first try', () async {
      final sent = <List<dynamic>>[];
      final client = MockClient((request) async {
        final out = (jsonDecode(request.body) as Map<String, dynamic>)['bridge_services_out'] as List<dynamic>;
        sent.add(out);
        return http.Response('{"sdp":"answer","type":"answer"}', 200);
      });
      await postStream('dplcc.pose', 'offer', client: client);
      expect(sent, hasLength(1));
      expect(sent.single, contains('livePose'));
      expect(sent.single, containsAll(bridgeServicesOut));
      expect(poseServiceFor('dplcc.pose'), 'livePose');
      client.close();
    });

    test('renamed branch: livePose 500 → deviceMotion, remembered next time', () async {
      final sent = <List<dynamic>>[];
      final client = MockClient((request) async {
        final out = (jsonDecode(request.body) as Map<String, dynamic>)['bridge_services_out'] as List<dynamic>;
        sent.add(out);
        if (out.contains('livePose')) {
          return http.Response('{"error":"unknown_service","message":"unknown services [\'livePose\']"}', 500);
        }
        return http.Response('{"sdp":"answer","type":"answer"}', 200);
      });
      await postStream('candy.pose', 'offer', client: client);
      expect(sent, hasLength(2));
      expect(sent.last, contains('deviceMotion'));
      expect(poseServiceFor('candy.pose'), 'deviceMotion');
      await postStream('candy.pose', 'offer', client: client);
      expect(sent, hasLength(3)); // 第二次直接用 deviceMotion
      expect(sent.last, contains('deviceMotion'));
      client.close();
    });

    test('branch without either: falls back to the original request', () async {
      final sent = <List<dynamic>>[];
      final client = MockClient((request) async {
        final out = (jsonDecode(request.body) as Map<String, dynamic>)['bridge_services_out'] as List<dynamic>;
        sent.add(out);
        if (out.contains('livePose') || out.contains('deviceMotion')) return http.Response('500 Internal Server Error', 500);
        return http.Response('{"sdp":"answer","type":"answer"}', 200);
      });
      final answer = await postStream('old.pose', 'offer', client: client);
      expect(answer['sdp'], 'answer');
      expect(sent, hasLength(3));
      expect(sent.last, equals(bridgeServicesOut));
      expect(poseServiceFor('old.pose'), '');
      client.close();
    });

    test('400 is not retried with another pose service', () async {
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('invalid request', 400);
      });
      await expectLater(postStream('bad.pose', 'offer', client: client), throwsA(isA<WebrtcdHttpException>()));
      expect(requests, 1);
      client.close();
    });
  });

  test('400 is surfaced without retrying a new session', () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('invalid request', 400);
    });
    await expectLater(postStream('invalid.test', 'offer', client: client),
        throwsA(isA<WebrtcdHttpException>()));
    expect(requests, 1);
    client.close();
  });
}
