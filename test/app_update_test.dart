// App 更新：更新資訊驗證與版本比對（不實際下載、不開安裝畫面）
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opview/services/app_update.dart';

const _sha = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

Map<String, Object?> _manifest({int code = 207, String? url, String sha = _sha}) => {
      'versionName': '2.0.7',
      'versionCode': code,
      'url': url ?? 'https://github.com/$updateReleasesRepo/releases/download/v2.0.7/opview-2.0.7.apk',
      'sha256': sha,
      'size': 1234,
      'notes': '- 修正',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('manifest: only https github.com download links of the releases repo are trusted', () {
    expect(UpdateInfo.fromJson(_manifest())?.versionCode, 207);
    expect(UpdateInfo.fromJson(_manifest(url: 'http://github.com/$updateReleasesRepo/releases/download/v1/a.apk')), isNull);
    expect(UpdateInfo.fromJson(_manifest(url: 'https://evil.example/opview.apk')), isNull);
    expect(UpdateInfo.fromJson(_manifest(url: 'https://github.com/someone/else/releases/download/v1/a.apk')), isNull);
    expect(UpdateInfo.fromJson(_manifest(sha: 'abc')), isNull);
    expect(UpdateInfo.fromJson({'versionName': '2.0.7'}), isNull);
    expect(UpdateInfo.fromJson('not a map'), isNull);
  });

  group('check', () {
    final up = AppUpdater.instance;
    void serve(int status, Object? body) {
      up.clientFactory = () => MockClient((req) async {
            expect(req.url.toString(), updateManifestUrl);
            return http.Response.bytes(utf8.encode(body is String ? body : jsonEncode(body)), status);
          });
    }

    test('newer versionCode → available; same or older → up to date', () async {
      up.currentBuild = () async => 206;
      serve(200, _manifest(code: 207));
      expect((await up.check()).phase, UpdatePhase.available);
      serve(200, _manifest(code: 206));
      expect((await up.check()).phase, UpdatePhase.upToDate);
      serve(200, _manifest(code: 100));
      expect((await up.check()).phase, UpdatePhase.upToDate);
    });

    test('404 / bad json / untrusted url → error, never available', () async {
      up.currentBuild = () async => 206;
      serve(404, 'Not Found');
      expect((await up.check()).phase, UpdatePhase.error);
      serve(200, '{oops');
      expect((await up.check()).phase, UpdatePhase.error);
      serve(200, _manifest(url: 'https://evil.example/x.apk'));
      expect((await up.check()).phase, UpdatePhase.error);
    });
  });
}
