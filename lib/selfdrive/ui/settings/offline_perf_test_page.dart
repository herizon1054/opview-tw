// 3D 道路畫面效能測試：離線測試畫面（v2.0.11）
//
// 不連 comma、不必開車：內建 rlog 抽出的 30 秒畫面資料（assets/perf_test/replay.json.gz，20 Hz：車道線、前車、
// 雷達點、車速、方向盤；不含 GPS）重播驅動 3D 畫面，辨識用 12 張合成的 1280×720 道路畫面（assets/perf_test/frames/）。
// 流程：載入資料 → 開始重播與辨識（第一張載入模型、比速）→ 有 2 張結果後開始 ABBA 輪測（約 2 分鐘）→ 報告。
// 重播用獨立的 UIState（replay = true，不觸發停等提醒、近距離警示）；離開畫面就停止並交還道路畫面的辨識。

import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:opview/selfdrive/ui/onroad/lane_model_view.dart' show LaneModelView;
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/object_detection.dart';
import 'package:opview/services/viewer_settings.dart';

import 'perf_report_dialog.dart';

const _replayAsset = 'assets/perf_test/replay.json.gz';
const _frameCount = 12;
String _frameAsset(int k) => 'assets/perf_test/frames/f${k.toString().padLeft(2, '0')}.jpg';

class OfflinePerfTestPage extends StatefulWidget {
  final ViewerSettings? settings;
  /// 示範（2026-12-29，iOS 版）：只重播內建資料、一直循環，不做效能測試。沒有 comma 也能看畫面（Apple 審核用）
  final bool demo;
  const OfflinePerfTestPage({super.key, this.settings, this.demo = false});

  @override
  State<OfflinePerfTestPage> createState() => _OfflinePerfTestPageState();
}

class _OfflinePerfTestPageState extends State<OfflinePerfTestPage> {
  final _svc = ObjectDetectionService.instance;
  final _st = UIState()
    ..replay = true
    ..isConnected = true;
  List<Map<String, dynamic>> _frames = const [];
  final _jpegs = <Uint8List>[];
  Timer? _feed, _wait;
  int _i = 0, _j = 0;
  String _status = '載入測試資料…';
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _svc.perf.addListener(_onPerf);
    _load();
  }

  @override
  void dispose() {
    _feed?.cancel();
    _wait?.cancel();
    _svc.perf.removeListener(_onPerf);
    _svc.endOffline();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final gz = await rootBundle.load(_replayAsset);
      final j = jsonDecode(utf8.decode(gzip.decode(gz.buffer.asUint8List()))) as Map<String, dynamic>;
      _frames = (j['frames'] as List).cast<Map<String, dynamic>>();
      final calib = j['calib'];
      if (calib is Map<String, dynamic>) _st.applyLiveCalibration(calib);
      _st.applyRoadCameraState({'sensor': j['sensor']});
      for (var k = 0; k < _frameCount; k++) {
        final b = await rootBundle.load(_frameAsset(k));
        _jpegs.add(b.buffer.asUint8List(b.offsetInBytes, b.lengthInBytes));
      }
    } catch (e) {
      if (mounted) setState(() => _status = '測試資料載入失敗：$e');
      return;
    }
    if (!mounted || _frames.isEmpty) return;
    _feedOne();
    _feed = Timer.periodic(const Duration(milliseconds: 50), (_) => _feedOne()); // 20 Hz，同 comma 的 modelV2
    _svc.beginOffline(_st, () async => _jpegs[_j++ % _jpegs.length],
        accel: widget.settings?.detectorAccel, model: widget.settings?.detectorModel);
    if (widget.demo) {
      setState(() => _status = '示範畫面：內建的行駛資料，循環播放');
      return;
    }
    setState(() => _status = '載入模型、比較辨識硬體速度中…');
    // 第一張含載入模型與比速；有 2 張結果後才開始輪測
    _wait = Timer.periodic(const Duration(milliseconds: 300), (t) {
      if (!_svc.offlineReady) return;
      t.cancel();
      _svc.startPerfTest();
    });
  }

  /// 餵一幀重播資料（順序同 comma：carState / selfdriveState / radarState 先，modelV2 最後觸發重繪）
  void _feedOne() {
    final f = _frames[_i++ % _frames.length];
    Map<String, dynamic>? m(Object? v) => v is Map<String, dynamic> ? v : null;
    final c = m(f['c']), s = m(f['s']), r = m(f['r']), md = m(f['m']);
    if (c != null) _st.applyCarState(c);
    if (s != null) _st.applySelfdriveState(s);
    if (r != null) _st.applyRadarState(r);
    if (md != null) _st.applyModelV2(md);
  }

  void _onPerf() {
    final p = _svc.perf.value;
    if (!mounted || p == null) return;
    if (p.running) {
      setState(() => _status = '辨識性能「${p.modeLabel}」（第 ${p.step} / ${p.steps} 段${p.warmup ? '，暖機' : ''}），'
          '剩約 ${p.remaining.inSeconds} 秒');
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (p.error != null) setState(() => _status = '已停止：${p.error}');
      final r = p.report;
      if (r != null) {
        setState(() {
          _done = true;
          _status = '完成：${r.summary}';
        });
        _feed?.cancel();
        _svc.endOffline();
        showPerfReportDialog(context, r, widget.settings);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(widget.demo ? '示範畫面' : '離線效能測試'),
        actions: [
          if (_done && _svc.lastPerfReport != null)
            TextButton(onPressed: () => showPerfReportDialog(context, _svc.lastPerfReport!, widget.settings),
              child: const Text('看報告')),
        ],
      ),
      body: Stack(fit: StackFit.expand, children: [
        ListenableBuilder(listenable: _st, builder: (_, __) => LaneModelView(
          state: _st, stale: false, cameraObjects: () => _svc.objects())),
        Positioned(left: 12, right: 12, top: 12, child: IgnorePointer(child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: const Color(0xCC101722), borderRadius: BorderRadius.circular(8)),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_status, style: const TextStyle(fontSize: 15, color: Colors.white)),
            const SizedBox(height: 2),
            Text(widget.demo ? '實際使用時，這裡是車上 comma 傳來的即時資料。車種辨識用內建的合成圖片，和行駛資料無關'
                : '內建畫面資料重播，不連 comma、不必開車；約 2 分鐘，測試中請停留在這個畫面',
              style: const TextStyle(fontSize: 12, color: Color(0xFFB8C4D4))),
          ])))),
      ]),
    );
  }
}
