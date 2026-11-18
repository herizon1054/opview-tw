// App 自動更新（2026-11-19）
//
// 原始碼 repo（herizon1054/opview）是私人的，Release 附件下載需要登入；
// 所以 CI 另外把 APK 發佈到「公開」的 herizon1054/opview-releases（只放 APK，不放原始碼），
// App 不需要任何 GitHub token。
//
// 流程：
//   1. 下載 opview-releases 最新 Release 的 opview-update.json（版本、versionCode、APK 網址、SHA256、更新說明）
//      網址用 releases/latest/download/...，不經 GitHub API，沒有每小時 60 次的限制
//   2. versionCode 比目前大 → 顯示「有新版」
//   3. 下載 APK 到 App 快取（cache/updates/），核對 SHA256，不符就刪除、不安裝
//   4. 呼叫 Android 系統安裝畫面（FileProvider），使用者按「安裝」完成；設定與資料保留
//
// 限制：Android 不允許 App 靜默安裝，一定要使用者確認；第一次需允許「安裝未知應用程式」。
// 新舊版必須用同一把金鑰簽章（CI 的 ANDROID_KEYSTORE_* secrets），否則系統拒絕覆蓋安裝。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// 公開的 APK 發佈 repo（只放 Release，不放原始碼）
const updateReleasesRepo = 'herizon1054/opview-releases';
const updateManifestUrl = 'https://github.com/$updateReleasesRepo/releases/latest/download/opview-update.json';

const _logChannel = MethodChannel('org.dragonpilot.opview/log');
const _systemChannel = MethodChannel('org.dragonpilot.opview/system');

class UpdateInfo {
  final String versionName;
  final int versionCode;
  final String url;
  final String sha256;
  final int size;
  final String notes;
  const UpdateInfo({required this.versionName, required this.versionCode, required this.url,
      required this.sha256, this.size = 0, this.notes = ''});

  /// 解析 opview-update.json；欄位不齊、網址不是 https 的 github.com、SHA256 格式不對 → null（不信任）
  static UpdateInfo? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = j['versionName'], code = j['versionCode'], url = j['url'], sha = j['sha256'];
    if (name is! String || code is! int || url is! String || sha is! String) return null;
    final u = Uri.tryParse(url);
    if (u == null || u.scheme != 'https' || u.host != 'github.com' ||
        !u.path.startsWith('/$updateReleasesRepo/releases/download/') || !u.path.endsWith('.apk')) {
      return null;
    }
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha)) return null;
    return UpdateInfo(versionName: name, versionCode: code, url: url, sha256: sha.toLowerCase(),
        size: (j['size'] as num?)?.toInt() ?? 0, notes: (j['notes'] as String?) ?? '');
  }
}

enum UpdatePhase { idle, checking, upToDate, available, downloading, installing, error }

class UpdateState {
  final UpdatePhase phase;
  final UpdateInfo? info;
  final double? progress; // 0–1；未知總大小時 null
  final String? message;
  const UpdateState(this.phase, {this.info, this.progress, this.message});
}

class AppUpdater {
  AppUpdater._();
  static final instance = AppUpdater._();

  /// 測試用可替換
  @visibleForTesting
  http.Client Function() clientFactory = http.Client.new;
  @visibleForTesting
  Future<int?> Function() currentBuild = _currentBuild;

  final state = ValueNotifier(const UpdateState(UpdatePhase.idle));
  String currentVersion = '';
  bool _cancel = false;

  static Future<int?> _currentBuild() async {
    try {
      final m = await _logChannel.invokeMapMethod<String, Object?>('info');
      AppUpdater.instance.currentVersion = (m?['version'] as String?) ?? '';
      return (m?['build'] as num?)?.toInt();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<UpdateState> check() async {
    if (state.value.phase == UpdatePhase.downloading || state.value.phase == UpdatePhase.installing) {
      return state.value;
    }
    state.value = const UpdateState(UpdatePhase.checking);
    final client = clientFactory();
    try {
      final cur = await currentBuild();
      final r = await client.get(Uri.parse(updateManifestUrl)).timeout(const Duration(seconds: 15));
      if (r.statusCode == 404) {
        return state.value = const UpdateState(UpdatePhase.error, message: '更新來源還沒有任何版本（opview-releases 尚未發佈）');
      }
      if (r.statusCode != 200) {
        return state.value = UpdateState(UpdatePhase.error, message: '檢查失敗：HTTP ${r.statusCode}');
      }
      final info = UpdateInfo.fromJson(jsonDecode(utf8.decode(r.bodyBytes)));
      if (info == null) return state.value = const UpdateState(UpdatePhase.error, message: '更新資訊格式不正確，已略過');
      if (cur == null || info.versionCode > cur) {
        return state.value = UpdateState(UpdatePhase.available, info: info);
      }
      return state.value = UpdateState(UpdatePhase.upToDate, info: info);
    } on TimeoutException {
      return state.value = const UpdateState(UpdatePhase.error, message: '檢查逾時，請確認網路');
    } catch (e) {
      return state.value = UpdateState(UpdatePhase.error, message: '檢查失敗：$e');
    } finally {
      client.close();
    }
  }

  void cancel() => _cancel = true;

  /// 下載 → 核對 SHA256 → 開啟系統安裝畫面
  Future<void> downloadAndInstall(UpdateInfo info) async {
    _cancel = false;
    state.value = UpdateState(UpdatePhase.downloading, info: info, progress: 0);
    final client = clientFactory();
    File? file;
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
      if (dir.existsSync()) dir.deleteSync(recursive: true); // 清掉舊的下載
      dir.createSync(recursive: true);
      file = File('${dir.path}/opview-${info.versionName}.apk');
      final resp = await client.send(http.Request('GET', Uri.parse(info.url)));
      if (resp.statusCode != 200) throw HttpException('下載失敗：HTTP ${resp.statusCode}');
      final total = resp.contentLength ?? (info.size > 0 ? info.size : null);
      final sink = file.openWrite();
      final digestSink = _DigestSink();
      final hasher = sha256.startChunkedConversion(digestSink);
      var got = 0;
      try {
        await for (final chunk in resp.stream) {
          if (_cancel) throw const _Cancelled();
          sink.add(chunk);
          hasher.add(chunk);
          got += chunk.length;
          state.value = UpdateState(UpdatePhase.downloading, info: info,
              progress: total != null && total > 0 ? (got / total).clamp(0.0, 1.0).toDouble() : null);
        }
      } finally {
        await sink.close();
        hasher.close();
      }
      final digest = digestSink.value.toString();
      if (digest != info.sha256) {
        file.deleteSync();
        state.value = UpdateState(UpdatePhase.error, info: info, message: '檔案檢查碼不符，已刪除（可能下載不完整）');
        return;
      }
      state.value = UpdateState(UpdatePhase.installing, info: info);
      final r = await _systemChannel.invokeMethod<String>('installApk', {'path': file.path});
      state.value = switch (r) {
        'needPermission' => UpdateState(UpdatePhase.available, info: info,
            message: '請允許 opview「安裝未知應用程式」，返回後再按一次「下載並安裝」'),
        _ => UpdateState(UpdatePhase.available, info: info, message: '已開啟系統安裝畫面，請按「安裝」'),
      };
    } on _Cancelled {
      try { file?.deleteSync(); } catch (_) {}
      state.value = UpdateState(UpdatePhase.available, info: info, message: '已取消下載');
    } on PlatformException catch (e) {
      state.value = UpdateState(UpdatePhase.error, info: info, message: '無法開啟安裝畫面：${e.message}');
    } catch (e) {
      try { file?.deleteSync(); } catch (_) {}
      state.value = UpdateState(UpdatePhase.error, info: info, message: '$e');
    } finally {
      client.close();
    }
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
