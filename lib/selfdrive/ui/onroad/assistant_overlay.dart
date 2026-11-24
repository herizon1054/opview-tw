// Gemini 語音助理的畫面元件（2026-11-24）
//   直向：PortraitPanel 裡 Auto Hold 按鈕正下方的整列「語音助理」按鈕（[VoiceAssistantButton]），
//         按鈕本身顯示處理狀態（待命 / 聆聽中 / 思考中 / 說話中 / 錄影中），不另外疊在影像上
//   橫向全螢幕：道路畫面左側中間的圓形麥克風鈕（[AssistantOverlay]，同樣有狀態動畫），旁邊是狀態標籤
//   錄影中：橫向在影像左側顯示「● REC mm:ss」（點一下停止）；直向顯示在語音按鈕裡
//   側欄 / 直向操作列不放語音按鈕（2026-11-24 依使用者）
// 點按動畫：按下縮小 0.94 倍、放開回彈＋水波紋＋輕震動；處理中各狀態有各自的循環動畫
//   聆聽中 = 麥克風外圈擴散、思考中 = 圓圈轉動、說話中 = 三條聲波跳動、錄影中 = 紅點閃爍
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'package:opview/services/assistant/gemini_config.dart';
import 'package:opview/services/assistant/road_capture.dart';
import 'package:opview/services/assistant/voice_assistant.dart';
import 'package:opview/selfdrive/ui/ui_palette.dart';

const _listenColor = Color(0xFF29B6F6);
const _thinkColor = Color(0xFFFFB300);
const _speakColor = Color(0xFF43A047);
const _recColor = Color(0xFFE53935);

Color _phaseColor(AssistantPhase p) => switch (p) {
      AssistantPhase.listening => _listenColor,
      AssistantPhase.thinking => _thinkColor,
      AssistantPhase.speaking => _speakColor,
      AssistantPhase.idle => UiPalette.current.accent,
    };

String _mmss(int sec) =>
    '${(sec ~/ 60).toString().padLeft(2, '0')}:${(sec % 60).toString().padLeft(2, '0')}';

Listenable _assistantListenable() {
  final cap = RoadCapture.instance;
  final va = VoiceAssistant.instance;
  return Listenable.merge([GeminiConfig.instance, va.phase, va.label, cap.recording, cap.elapsed]);
}

/// 點按動畫（縮放回彈）＋輕震動
class _PressScale extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final ShapeBorder shape;
  final Color color;
  const _PressScale({required this.child, required this.onTap, required this.shape, required this.color});
  @override
  State<_PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<_PressScale> {
  bool _down = false;
  @override
  Widget build(BuildContext context) => AnimatedScale(
        scale: _down ? .94 : 1,
        duration: Duration(milliseconds: _down ? 70 : 220),
        curve: _down ? Curves.easeOut : Curves.elasticOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          decoration: ShapeDecoration(shape: widget.shape, color: widget.color),
          child: Material(
            type: MaterialType.transparency,
            shape: widget.shape,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              customBorder: widget.shape,
              splashColor: Colors.white24,
              onTapDown: (_) => setState(() => _down = true),
              onTapCancel: () => setState(() => _down = false),
              onTap: () {
                setState(() => _down = false);
                HapticFeedback.lightImpact();
                widget.onTap();
              },
              child: widget.child,
            ),
          ),
        ),
      );
}

/// 圓形麥克風圖示＋依狀態的循環動畫（直向按鈕左側、橫向全螢幕圓鈕共用）
class _MicAnim extends StatefulWidget {
  final AssistantPhase phase;
  final double size;
  /// 實心白底（直向按鈕）或透明底（橫向圓鈕）
  final bool filled;
  const _MicAnim({required this.phase, required this.size, this.filled = true});
  @override
  State<_MicAnim> createState() => _MicAnimState();
}

class _MicAnimState extends State<_MicAnim> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _MicAnim old) {
    super.didUpdateWidget(old);
    if (old.phase != widget.phase) _sync();
  }

  void _sync() {
    if (widget.phase == AssistantPhase.idle) {
      _c.stop();
      _c.value = 0;
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    final color = _phaseColor(widget.phase);
    final iconColor = widget.filled ? color : Colors.white;
    final icon = switch (widget.phase) {
      AssistantPhase.listening => Icons.mic,
      AssistantPhase.thinking => Icons.auto_awesome,
      AssistantPhase.speaking => Icons.volume_up_rounded,
      AssistantPhase.idle => Icons.mic_none_rounded,
    };
    return SizedBox(
      width: s, height: s,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final t = _c.value;
          return Stack(alignment: Alignment.center, clipBehavior: Clip.none, children: [
            // 聆聽中：兩圈往外擴散、淡出
            if (widget.phase == AssistantPhase.listening)
              for (final off in const [0.0, .5])
                Builder(builder: (_) {
                  final k = (t + off) % 1.0;
                  return Container(
                    width: s * (1 + .55 * k), height: s * (1 + .55 * k),
                    decoration: BoxDecoration(shape: BoxShape.circle,
                        border: Border.all(color: Colors.white.withAlpha((200 * (1 - k)).round()), width: 2)),
                  );
                }),
            // 思考中：外圈轉動
            if (widget.phase == AssistantPhase.thinking)
              Transform.rotate(angle: t * 2 * math.pi,
                child: SizedBox(width: s + 6, height: s + 6,
                  child: const CircularProgressIndicator(strokeWidth: 3, value: .3, color: Colors.white))),
            // 底圓：聆聽中跟著脈動放大
            Transform.scale(
              scale: widget.phase == AssistantPhase.listening ? 1 + .06 * math.sin(t * 2 * math.pi) : 1,
              child: Container(
                width: s, height: s,
                decoration: BoxDecoration(shape: BoxShape.circle,
                    color: widget.filled ? Colors.white : Colors.white.withAlpha(0x22)),
                child: widget.phase == AssistantPhase.speaking
                    ? _Bars(t: t, color: iconColor, size: s)
                    : Icon(icon, color: iconColor, size: s * .62),
              ),
            ),
          ]);
        },
      ),
    );
  }
}

/// 說話中：三條聲波
class _Bars extends StatelessWidget {
  final double t, size;
  final Color color;
  const _Bars({required this.t, required this.color, required this.size});
  @override
  Widget build(BuildContext context) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < 3; i++)
            Container(
              margin: EdgeInsets.symmetric(horizontal: size * .04),
              width: size * .1,
              height: size * (.2 + .32 * (.5 + .5 * math.sin((t + i * .22) * 2 * math.pi)).abs()),
              decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(size)),
            ),
        ],
      );
}

/// 閃爍紅點（錄影中）
class _RecDot extends StatelessWidget {
  final int seconds;
  final double size;
  const _RecDot({required this.seconds, this.size = 12});
  @override
  Widget build(BuildContext context) => AnimatedOpacity(
        opacity: seconds.isEven ? 1 : .25,
        duration: const Duration(milliseconds: 400),
        child: Container(width: size, height: size,
            decoration: const BoxDecoration(color: _recColor, shape: BoxShape.circle)),
      );
}

/// 直向：Auto Hold 按鈕下方、停車查詢上方的整列語音按鈕。
///   左：麥克風動畫圓　中：小字 AI 語音助理＋狀態大字（＋錄影中 REC 計時）　右：白框動作鈕
class VoiceAssistantButton extends StatelessWidget {
  const VoiceAssistantButton({super.key});

  static const double height = 56;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _assistantListenable(),
        builder: (context, _) {
          final va = VoiceAssistant.instance;
          final cap = RoadCapture.instance;
          final phase = va.phase.value;
          final rec = cap.recording.value != null;
          final sec = cap.elapsed.value;
          final label = va.label.value;
          final (stateText, action) = switch (phase) {
            AssistantPhase.listening => ('聆聽中…請說話', '點擊取消'),
            AssistantPhase.thinking => ('處理中…', '點擊取消'),
            AssistantPhase.speaking => (label ?? '回答中', '點擊再說'),
            AssistantPhase.idle => (rec ? '錄影中 ${_mmss(sec)}' : '點一下說話', '點擊說話'),
          };
          final bg = phase == AssistantPhase.idle
              ? (rec ? const Color(0xFF7A1F1F) : UiPalette.current.raised)
              : _phaseColor(phase);
          final shape = RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: rec ? const BorderSide(color: _recColor, width: 2.5) : BorderSide.none,
          );
          return _PressScale(
            onTap: va.trigger,
            shape: shape,
            color: bg,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(children: [
                _MicAnim(phase: phase, size: 36),
                const SizedBox(width: 10),
                Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      const Text('AI 語音助理', style: TextStyle(color: Colors.white70, fontSize: 11,
                          fontWeight: FontWeight.w700, letterSpacing: 1, height: 1.1)),
                      // 處理中但也在錄影：小字補上 REC 計時
                      if (rec && phase != AssistantPhase.idle) ...[
                        const SizedBox(width: 8),
                        _RecDot(seconds: sec, size: 8),
                        const SizedBox(width: 3),
                        Text('REC ${_mmss(sec)}', style: const TextStyle(color: Colors.white, fontSize: 11,
                            fontWeight: FontWeight.w700, height: 1.1, fontFeatures: [FontFeature.tabularFigures()])),
                      ],
                    ]),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      transitionBuilder: (c, a) => FadeTransition(opacity: a,
                          child: SlideTransition(position: Tween(begin: const Offset(0, .3), end: Offset.zero).animate(a),
                              child: c)),
                      child: Row(key: ValueKey(stateText), mainAxisSize: MainAxisSize.min, children: [
                        if (rec && phase == AssistantPhase.idle) ...[
                          _RecDot(seconds: sec, size: 14),
                          const SizedBox(width: 6),
                        ],
                        Text(stateText, style: const TextStyle(color: Colors.white, fontSize: 22,
                            fontWeight: FontWeight.w900, height: 1.1, fontFeatures: [FontFeature.tabularFigures()])),
                      ]),
                    ),
                  ]))),
                const SizedBox(width: 8),
                // 錄影中（待命時）多一顆「停止錄影」：不用講話也能停
                if (rec && phase == AssistantPhase.idle) ...[
                  _ActionChip(text: '停止錄影', icon: Icons.stop_rounded, onTap: () => cap.stopRecording()),
                  const SizedBox(width: 6),
                ],
                _ActionChip(text: action),
              ]),
            ),
          );
        },
      );
}

class _ActionChip extends StatelessWidget {
  final String text;
  final IconData? icon;
  final VoidCallback? onTap;
  const _ActionChip({required this.text, this.icon, this.onTap});
  @override
  Widget build(BuildContext context) {
    final body = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(10),
          color: onTap != null ? Colors.black26 : null,
          border: Border.all(color: Colors.white, width: 1.5)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) Icon(icon, color: Colors.white, size: 16),
        Text(text, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
      ]),
    );
    if (onTap == null) return body;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.lightImpact();
        onTap!();
      },
      child: body,
    );
  }
}

/// 疊在道路畫面上（橫向）：REC 計時、狀態標籤、全螢幕時的圓形麥克風鈕
class AssistantOverlay extends StatelessWidget {
  /// 顯示圓形麥克風鈕（橫向全螢幕、側欄收起時）
  final bool showMic;
  /// 直向：語音按鈕與 REC 都在下方 PortraitPanel 的語音按鈕裡，這裡不顯示
  final bool portrait;
  const AssistantOverlay({super.key, required this.showMic, required this.portrait});

  @override
  Widget build(BuildContext context) {
    if (portrait) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: _assistantListenable(),
      builder: (context, _) {
        final va = VoiceAssistant.instance;
        final cap = RoadCapture.instance;
        final enabled = GeminiConfig.instance.enabled;
        final rec = cap.recording.value != null;
        final phase = va.phase.value;
        final mic = showMic && enabled;
        final children = <Widget>[
          if (rec) _RecChip(seconds: cap.elapsed.value, onTap: () => cap.stopRecording()),
          // 沒有圓鈕時（側欄顯示中）處理狀態只能看這個標籤
          if (phase != AssistantPhase.idle || mic)
            Row(mainAxisSize: MainAxisSize.min, children: [
              if (mic) _RoundMic(phase: phase, onTap: va.trigger),
              if (mic && phase != AssistantPhase.idle) const SizedBox(width: 8),
              if (phase != AssistantPhase.idle) _PhaseChip(phase: phase, label: va.label.value),
            ]),
        ];
        if (children.isEmpty) return const SizedBox.shrink();
        return Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                children[i],
              ],
            ]),
          ),
        );
      },
    );
  }
}

/// 橫向全螢幕的圓形麥克風鈕：底色隨狀態變化，內含狀態動畫
class _RoundMic extends StatelessWidget {
  final AssistantPhase phase;
  final VoidCallback onTap;
  const _RoundMic({required this.phase, required this.onTap});
  @override
  Widget build(BuildContext context) {
    final idle = phase == AssistantPhase.idle;
    return _PressScale(
      onTap: onTap,
      shape: const CircleBorder(side: BorderSide(color: Colors.white54, width: 1.5)),
      color: idle ? UiPalette.current.raised.withAlpha(0xC8) : _phaseColor(phase),
      child: Padding(
        padding: const EdgeInsets.all(9),
        child: _MicAnim(phase: phase, size: 44, filled: idle),
      ),
    );
  }
}

class _RecChip extends StatelessWidget {
  final int seconds;
  final VoidCallback onTap;
  const _RecChip({required this.seconds, required this.onTap});

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.black.withAlpha(0xA0),
        shape: const StadiumBorder(side: BorderSide(color: _recColor, width: 1.5)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () {
            HapticFeedback.lightImpact();
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              _RecDot(seconds: seconds),
              const SizedBox(width: 6),
              Text('REC ${_mmss(seconds)}', style: const TextStyle(color: Colors.white, fontSize: 14,
                  fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(width: 6),
              const Icon(Icons.stop_rounded, size: 18, color: Colors.white70),
            ]),
          ),
        ),
      );
}

class _PhaseChip extends StatelessWidget {
  final AssistantPhase phase;
  final String? label;
  const _PhaseChip({required this.phase, this.label});

  @override
  Widget build(BuildContext context) {
    final text = switch (phase) {
      AssistantPhase.listening => '聆聽中…請說話',
      AssistantPhase.thinking => '處理中…',
      AssistantPhase.speaking => label ?? '回答中',
      AssistantPhase.idle => '',
    };
    final color = _phaseColor(phase);
    return IgnorePointer(child: DecoratedBox(
      decoration: BoxDecoration(color: Colors.black.withAlpha(0xB0), borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color, width: 1.5)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(text, style: TextStyle(color: color, fontSize: 16, fontWeight: FontWeight.w700)),
      ),
    ));
  }
}
