// TDX 語音片段預先合成的進度（v2.0.12，依使用者需求）
//
// 第一次打開 App（或 App 更新改了播報片段、換了語音引擎 / 聲音）時，Android 端把約 100 段語音合成成檔案，
// 每段約 2–3 秒，全部約 3–5 分鐘。合成中在畫面上方顯示進度（不擋操作，可以按 × 隱藏、合成在背景繼續）；
// 合成完顯示「完成」4 秒後消失。之後打開 App 不再合成，也不會再出現。
// 放在 MaterialApp 的 builder（主畫面、opview 畫面、設定都看得到）；子母畫面不顯示。
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:opview/services/alert_sound.dart' show TdxVoiceSynth, tdxVoiceSynth;

class TdxVoiceSynthBanner extends StatefulWidget {
  const TdxVoiceSynthBanner({super.key});
  @override
  State<TdxVoiceSynthBanner> createState() => _TdxVoiceSynthBannerState();
}

class _TdxVoiceSynthBannerState extends State<TdxVoiceSynthBanner> {
  bool _sawRunning = false; // 這次打開 App 有看到合成中（只有這樣，完成時才顯示「完成」）
  bool _dismissed = false;
  bool _showDone = false;
  Timer? _doneTimer;
  DateTime? _start;
  int _startDone = 0;

  @override
  void initState() {
    super.initState();
    tdxVoiceSynth.addListener(_changed);
    _track(); // 已經在合成中（例如從子母畫面回來）
  }

  @override
  void dispose() {
    tdxVoiceSynth.removeListener(_changed);
    _doneTimer?.cancel();
    super.dispose();
  }

  void _changed() {
    _track();
    if (mounted) setState(() {});
  }

  void _track() {
    final s = tdxVoiceSynth.value;
    if (s == null) return;
    if (s.running) {
      if (!_sawRunning) {
        _sawRunning = true;
        _dismissed = false;
        _start = DateTime.now();
        _startDone = s.ready + s.failed;
      }
      _showDone = false;
      _doneTimer?.cancel();
    } else if (_sawRunning) {
      _sawRunning = false;
      _showDone = true;
      _doneTimer?.cancel();
      _doneTimer = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _showDone = false);
      });
    }
  }

  /// 剩餘時間：用這次實際的速度估；剛開始還沒有速度時用每段 3 秒
  String _eta(TdxVoiceSynth s) {
    final done = s.ready + s.failed - _startDone;
    final elapsed = _start == null ? 0.0 : DateTime.now().difference(_start!).inMilliseconds / 1000;
    final per = done >= 3 && elapsed > 0 ? elapsed / done : 3.0;
    final sec = (s.remaining * per).round();
    if (sec < 60) return '約剩 $sec 秒';
    return '約剩 ${(sec / 60).ceil()} 分鐘';
  }

  @override
  Widget build(BuildContext context) {
    final s = tdxVoiceSynth.value;
    final running = s != null && s.running && !_dismissed;
    final done = s != null && !s.running && _showDone;
    if (!running && !done) return const SizedBox.shrink();
    final accent = Theme.of(context).colorScheme.primary;
    final title = running
        ? 'TDX 語音合成中 ${s.ready + s.failed} / ${s.total}'
        : s.failed > 0
            ? 'TDX 語音合成完成（${s.failed} 段失敗，改用即時語音）'
            : 'TDX 語音合成完成';
    final sub = running
        ? '${_eta(s)}｜可照常使用，只需合成這一次'
        : '之後打開 App 不再合成';
    return Positioned(
      top: 0, left: 0, right: 0,
      child: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Material(
                key: const ValueKey('tdx-voice-synth-banner'),
                color: const Color(0xEE1E1E1E),
                elevation: 6,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 4, 10),
                  child: Row(children: [
                    Icon(running ? Icons.record_voice_over_outlined : Icons.check_circle_outline,
                        color: running ? accent : Colors.greenAccent, size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14, color: Colors.white, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(value: s.fraction, minHeight: 4,
                            color: running ? accent : Colors.greenAccent, backgroundColor: Colors.white12),
                        const SizedBox(height: 4),
                        Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11, color: Colors.white60)),
                      ]),
                    ),
                    IconButton(
                      // 不用 tooltip：這裡在 Navigator 上面，沒有 Overlay（Tooltip 會出錯）
                      icon: const Icon(Icons.close, size: 18, color: Colors.white54),
                      onPressed: () => setState(() {
                        if (running) _dismissed = true;
                        _showDone = false;
                        _doneTimer?.cancel();
                      }),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
