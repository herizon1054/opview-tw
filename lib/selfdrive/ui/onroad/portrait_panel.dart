// 直向 opview 的下方資訊區（方案 B）：影像在上方完整顯示，這裡放在影像與操作列之間。
//
//   ┌ ◀ 儀表卡片：MAX ｜ 車速 ｜ 前車距離 / 車頭時距 ▶  ┐  ← 兩側為方向燈箭頭；v21 卡片變矮、字級不變
//   │ Auto Hold 按鈕（綠 = 恢復 / 紅 = 暫停）            │  ← 儀表卡片正下方；空間分配優先級最高：顯示設定開啟、
//   │                                                  │     60 km/h 以下、巡航未啟用、comma 回報可用時才出現
//   │ AI 語音助理按鈕（2026-11-24）                     │  ← Auto Hold 正下方（沒有 Auto Hold 時在卡片下方）；
//   │                                                  │     顯示設定開啟 Gemini 語音助理時才出現，按鈕本身顯示處理狀態
//   │   （v21 移除上方徽章列：ENGAGED / 資料中斷 / EXPERIMENTAL / opview）│
//   │ 路況卡：前方車速＋國道回堵＋車道車速（TdxRouteCard）│  ← 有 TDX 資料才顯示（橫向同一張卡，在左上角）
//   │ 停車查詢按鈕（2026-12-26）                        │  ← 平常只有按鈕，點了才展開結果；在 LINE 上方，訊息出現時按鈕不會移動
//   │ LINE 通知（每則 30 秒）                          │  ← 有訊息才出現
//   │ 離線地圖（2026-12-26，顯示設定可關）              │  ← 剩下的空間；停車展開後放不下時暫時不顯示
//   └ （comma 事件 / alert 改顯示在道路畫面底部，見 AugmentedRoadView）┘
//
// 2026-11-12 版面統一：警示列（碰撞注意 / 車速驟降 / TDX 事件）改疊在道路畫面上方，與橫向相同，
// 不再佔這裡的版面（出現 / 消失不會推動卡片）。
// 原版介面（modernOverlay = false）：原版 HUD 仍疊在影像上，本區只有 LINE / 停車。

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ui_state.dart';
import 'package:opview/selfdrive/ui/ui_palette.dart';
import 'dashboard_hud.dart';
import 'freeway_info.dart';
import 'parking_panel.dart';
import 'debug_overlay.dart' show DebugPanel, DeviceStatusBars;
import 'package:opview/services/debug_link.dart';
import 'assistant_overlay.dart' show VoiceAssistantButton;
import 'package:opview/services/line_notifications.dart';
import 'package:opview/services/parking/parking_config.dart';
import 'package:opview/services/viewer_settings.dart';
import 'offline_map_view.dart';

class PortraitPanel extends StatelessWidget {
  final UIState state;
  final bool stale;
  /// 顯示設定「顯示 LINE 通知」
  final bool lineEnabled;
  /// 顯示設定「Auto Hold 按鈕（直向）」
  final bool autoHoldEnabled;
  /// Auto Hold 暫停 / 恢復請求送出中
  final bool autoHoldBusy;
  /// 點擊 Auto Hold 按鈕（null = 不顯示按鈕）
  final VoidCallback? onAutoHold;
  /// 顯示 AI 語音助理按鈕（顯示設定 → Gemini 語音助理開啟）
  final bool voiceEnabled;
  /// 專業除錯模式（2026-11-27）：不顯示儀表卡片、LINE、停車查詢，下方剩餘空間全部給除錯區塊；
  /// Auto Hold、語音按鈕、TDX 路況 / 事件卡照舊（呼叫端同時把 lineEnabled 設為 false）
  final bool debugMode;
  /// 專業模式：裝置狀態、除錯區塊各自開關（顯示設定「專業模式」）
  final bool showDevice, showDebugBlock;
  /// 不是 null = 下方剩餘空間顯示離線地圖（專業除錯模式時不顯示）
  final ViewerSettings? mapSettings;
  /// 顯示設定「直向顯示查詢按鈕」；停車功能關閉時一律不顯示
  final bool parkingButton;
  const PortraitPanel({
    super.key,
    required this.state,
    this.stale = false,
    this.lineEnabled = false,
    this.autoHoldEnabled = false,
    this.autoHoldBusy = false,
    this.onAutoHold,
    this.voiceEnabled = false,
    this.debugMode = false,
    this.showDevice = true,
    this.showDebugBlock = true,
    this.mapSettings,
    this.parkingButton = true,
  });

  /// 除錯區塊最小高度（不到就不顯示）
  static const double debugMinH = 60;

  // Auto Hold 按鈕高度（與下方卡片間距 gap）
  static const double autoHoldH = 56;
  // 綠 = 恢復（作用中 / 保持中）、紅 = 暫停
  static const autoHoldRed = Color(0xFFE53935), autoHoldGreen = Color(0xFF2EAD4B);

  /// Auto Hold 按鈕是否顯示：顯示設定開啟、已連線且資料未中斷、comma 回報可用、60 km/h 以下、巡航未啟用
  static bool showAutoHold(UIState state, {required bool enabled, required bool stale}) =>
      enabled && !stale && state.isConnected && state.autoHoldButtonEligible;

  // v20：TDX 與 LINE 字級 ×1.3
  static const double fontZoom = 1.3;
  static const double lineFont = 14 * fontZoom, lineHeight = 1.3, lineMsgGap = 6;
  // v21：LINE 區不再有標題列（「LINE · N 則」改為貼在上邊框的小標籤），上下內距 6
  static const double lineRowH = lineFont * lineHeight, linePadV = 6, lineChrome = 2 * linePadV + 2;
  // LINE 最小高度（兩行）：停車展開時 LINE 只留這麼多
  // 「LINE · N 則」標籤往上凸出 8 px：LINE 欄上方多留 lineTagSpace，標籤不會頂到上方的卡片 / TDX 列
  static const double lineTagSpace = 6;
  static const double lineMinH = lineTagSpace + lineChrome + 2 * lineRowH;
  static const lineGreen = Color(0xFF06C755);
  // 停車展開的最小高度；和地圖並存時至少 parkingListMinH（看得到兩筆以上），放不下就先不顯示地圖
  static const double parkingMinH = 100, parkingListMinH = 220;
  /// 地圖外框與操作列之間多留的間距（加上原本的 2 = 8，和上方間距一致）
  static const double mapBottom = 6;

  static const double pad = 16, gap = 12;
  static const double badgeH = 26;
  // 儀表卡片尺寸，以 390 寬螢幕為例：
  //   v8：寬 = 原本 90%（245）；高 = 原本 150 × 0.624 ≈ 94；上邊距 10、徽章與卡片間距 8
  //   （v13 曾放大 20%，v14 依需求改回）
  //   v20：高度 ×1.2（94 → 約 113），寬度不變（仍依 0.624 的高度計算方向燈欄位與卡片寬）
  // v21：影像與卡片間的留白 10 → 2（只留一條細縫，空間給下方 LINE / 停車）
  static const double topPad = 2, cardGap = 8;
  static const double cardWidthScale = .9, cardHeightScale = .624;
  static const double cardHeightZoom = 1.2;
  static const double cardMaxH = 150 * cardHeightScale, cardMinH = 72;
  // v21：卡片實際高度為內容高度的 80%（字級不變，只縮上下留白），約 113 → 90
  static const double cardBoxTrim = .8;

  /// 下方剩餘高度分給 停車 → LINE → 地圖（由上而下，區塊之間 8；第一塊的上方間距已算在 [rest] 外）；0 = 不顯示。
  ///   停車收合：只有按鈕（ParkingPanel.buttonHeight）；停車關閉：不顯示
  ///   停車展開：和地圖並存（停車約 55%、至少 parkingListMinH）；放不下時地圖先讓出；LINE 只留兩行，再放不下 LINE 也讓出
  ///   LINE：有地圖時依訊息長度 [lineWant]（至少兩行），其餘給地圖；沒有地圖時全拿；連兩行都放不下時停車按鈕讓出
  ///   地圖：拿最後剩下的空間，不到 OfflineMapView.minHeight 就不顯示
  static ({double parking, double line, double map}) splitRest(double rest, {required bool hasMessages,
      required bool parkingOn, required bool parkingActive, bool mapOn = false, double lineWant = lineMinH}) {
    const between = 8.0, mapNeed = OfflineMapView.minHeight + mapBottom;
    if (parkingOn && parkingActive && rest >= parkingMinH) {
      final line = hasMessages && rest - lineMinH - between >= parkingMinH ? lineMinH : 0.0;
      final room = line > 0 ? rest - line - between : rest;
      final most = room - between - mapNeed; // 地圖也放得下時，停車最多這麼高
      if (!mapOn || most < parkingListMinH) return (parking: room, line: line, map: 0);
      final parking = math.min(most, math.max(parkingListMinH, room * .55));
      return (parking: parking, line: line, map: room - between - parking - mapBottom);
    }
    var parking = parkingOn && rest >= ParkingPanel.buttonHeight ? ParkingPanel.buttonHeight : 0.0;
    var room = parking > 0 ? rest - parking - between : rest;
    var line = 0.0;
    if (hasMessages) {
      if (room < lineMinH && rest >= lineMinH) { parking = 0; room = rest; }
      if (room >= lineMinH) {
        final most = room - between - mapNeed; // 地圖也放得下時，LINE 最多這麼高
        line = mapOn && most >= lineMinH ? lineWant.clamp(lineMinH, most).toDouble() : room;
        room -= line + between;
      }
    }
    return (parking: parking, line: line, map: mapOn && room >= mapNeed - .01 ? room - mapBottom : 0); // .01：浮點誤差
  }

  static String congestionLabel(String c) => tdxCongestionLabel(c);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // 停車展開 / 收合、LINE 訊息出現 / 消失、停車查詢開關：重新分配下方空間（不等儀表節流）
    listenable: Listenable.merge([if (lineEnabled) LineNotifications.instance, ParkingConfig.instance, ParkingPanel.active]),
    builder: (context, _) => _layout(),
  );

  Widget _layout() => LayoutBuilder(
    builder: (context, box) {
      final w = box.maxWidth;
      final modern = state.modernOverlay;
      // Auto Hold 按鈕優先級最高：先扣掉它的高度，卡片 / 路況 / LINE / 停車用剩下的空間
      final holdH = onAutoHold != null && showAutoHold(state, enabled: autoHoldEnabled, stale: stale)
          ? math.min(autoHoldH, math.max(0.0, box.maxHeight - topPad)) : 0.0;
      // 語音助理按鈕：優先級次於 Auto Hold（同樣先扣高度）
      final voiceH = voiceEnabled
          ? math.min(VoiceAssistantButton.height,
              math.max(0.0, box.maxHeight - topPad - (holdH > 0 ? holdH + gap : 0))) : 0.0;
      // 路況卡（前方車速＋國道資訊），高度依內容行數
      final routeH = modern && !stale && TdxRouteCard.visible(state, withAlerts: true)
          ? TdxRouteCard.heightFor(state, fontZoom, withAlerts: true) : 0.0;

      // 卡片：內容高度（字級依此）＝ 寬度的 0.42 × 0.624 × 1.2（上限約 113），卡片實際高度 × cardBoxTrim；
      // 剩餘高度不夠時再一起縮（短螢幕不溢出）
      final fixed =
          topPad +
          (holdH > 0 ? holdH + gap : 0) +
          (voiceH > 0 ? voiceH + gap : 0) +
          (routeH > 0 ? routeH + gap : 0) +
          8 +
          // 開啟 LINE 時，卡片大小以「LINE 至少兩行」計算（不論當下有沒有訊息），卡片不會因訊息跳動
          (lineEnabled ? lineMinH + gap : 0);
      final cardH = math.max(
        0.0,
        math.min(
          math.min(cardMaxH, (w - 2 * pad) * .42 * cardHeightScale) * cardHeightZoom,
          (box.maxHeight - fixed) / cardBoxTrim,
        ),
      );
      // 「無卡片」：卡片與兩側方向燈不顯示，空間全部讓給下方 停車 / LINE / 地圖
      final showCard = !debugMode && modern && !state.hideHudCard && cardH >= cardMinH;
      final cardBoxH = cardH * cardBoxTrim;

      final used =
          topPad +
          (holdH > 0 ? holdH + gap : 0) +
          (voiceH > 0 ? voiceH + gap : 0) +
          (showCard ? cardBoxH : 0) +
          (routeH > 0 ? gap + routeH : 0);
      // 下方剩餘高度：停車、LINE、地圖共用（各自上方間距 8，底部留 2），分配規則見 splitRest
      // 2026-12-13 使用者要求：車位查詢區塊下緣貼近操作列的 LIVE / OFFLINE（底部 8 → 2）
      final rest = math.max(0.0, box.maxHeight - used - 10);
      // 專業除錯模式：停車、LINE、地圖都不顯示，剩餘空間給除錯區塊
      final msgs = lineEnabled ? LineNotifications.instance.messages : const <LineMessage>[];
      final (:parking, :line, :map) = debugMode ? (parking: 0.0, line: 0.0, map: 0.0) : splitRest(rest,
          hasMessages: msgs.isNotEmpty,
          parkingOn: parkingButton && ParkingConfig.instance.enabled,
          parkingActive: ParkingPanel.active.value,
          mapOn: mapSettings != null,
          lineWant: mapSettings == null || msgs.isEmpty ? lineMinH
              : _lineWant(msgs, w - 2 * pad, MediaQuery.textScalerOf(context)));
      // 專業除錯模式：裝置狀態區塊（固定高度）在上、除錯區塊拿其餘；空間不夠時只留除錯區塊
      final needForDebug = showDebugBlock ? 8 + debugMinH : 0.0;
      final devH = debugMode && showDevice && rest >= DeviceStatusBars.height + needForDebug
          ? DeviceStatusBars.height : 0.0;
      final debugRest = rest - (devH > 0 ? devH + 8 : 0.0);
      final debugH = debugMode && showDebugBlock && debugRest >= debugMinH ? debugRest : 0.0;
      final column = Padding(
        padding: const EdgeInsets.fromLTRB(pad, topPad, pad, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // 上方徽章列（ENGAGED / 資料中斷 / EXPERIMENTAL / opview）已移除，空間給下方；
            // 連線狀態仍由卡片顏色與卡片內 LIVE TELEMETRY / TELEMETRY STALE 表示
            if (showCard)
              SizedBox(
                key: const ValueKey('card'),
                height: cardBoxH,
                child: _cardWithBlinkers(cardH, cardBoxH, w - 2 * pad),
              ),
            // Auto Hold 按鈕：儀表卡片正下方（沒有卡片時在最上方）
            if (holdH > 0) ...[
              if (showCard) const SizedBox(height: gap),
              SizedBox(key: const ValueKey('autoHold'), height: holdH, child: _autoHoldButton()),
            ],
            // AI 語音助理按鈕：Auto Hold 正下方、停車查詢上方（自己監聽狀態，不受儀表節流影響）
            if (voiceH > 0) ...[
              if (showCard || holdH > 0) const SizedBox(height: gap),
              SizedBox(key: const ValueKey('voice'), height: voiceH, child: const VoiceAssistantButton()),
            ],
            if (routeH > 0) ...[
              const SizedBox(height: gap),
              SizedBox(key: const ValueKey('route'), height: routeH,
                  child: TdxRouteCard(state: state, scale: fontZoom, withAlerts: true)),
            ],
            // 停車：收合時只有查詢按鈕；加 key：LINE、地圖出現 / 消失時保留查詢結果與倒數狀態
            if (parking > 0) ...[
              const SizedBox(height: 8),
              SizedBox(
                key: const ValueKey('parking'),
                height: parking,
                child: ParkingPanel(state: state, stale: stale),
              ),
            ],
            if (line > 0) ...[
              const SizedBox(height: 8),
              // LINE：純顯示，不攔截觸控
              SizedBox(
                key: const ValueKey('line'),
                height: line,
                child: Padding(padding: const EdgeInsets.only(top: lineTagSpace),
                  child: IgnorePointer(child: _lineBox(msgs))),
              ),
            ],
            if (map > 0) ...[
              const SizedBox(height: 8),
              SizedBox(key: const ValueKey('map'), height: map,
                  child: OfflineMapView(settings: mapSettings!, uiState: state, classic: !modern)),
            ],
            // 專業除錯模式：裝置狀態（CPU 溫度 / RAM / 風扇 / 磁碟剩餘）
            if (devH > 0) ...[
              const SizedBox(height: 8),
              SizedBox(key: const ValueKey('device'), height: devH, child: DeviceStatusBars(link: DebugLink.instance)),
            ],
            // 專業除錯模式：除錯區塊（自己監聽 DebugLink，不受儀表節流影響）
            if (debugH > 0) ...[
              const SizedBox(height: 8),
              SizedBox(key: const ValueKey('debug'), height: debugH, child: DebugPanel(link: DebugLink.instance)),
            ],
          ],
        ),
      );

      return ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 內容高度已依可用空間計算；萬一系統字型過大，裁掉而不是丟 overflow
            SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              child: column,
            ),
          ],
        ),
      );
    },
  );

  /// Auto Hold 按鈕：顏色依 comma 回報的實際狀態（綠 = 正在運作 / 煞車保持中、紅 = 暫停），點擊切換。
  /// 不只靠顏色辨識：
  ///   左：白底圓形圖示（運作中 = 手掌「保持」、暫停 = 暫停符號）
  ///   中：小字 AUTO HOLD ＋ 狀態：大字「正在運作」/「暫停」；
  ///       正在煞住車時改為白底「煞車保持中」，且按鈕加粗白框
  ///   右：白框動作鈕「點擊暫停」/「點擊恢復」（送出中顯示「切換中…」）
  Widget _autoHoldButton() {
    final paused = state.autoHoldPaused;
    final holding = state.autoHoldHolding && !paused;
    final color = paused ? autoHoldRed : autoHoldGreen;
    final stateText = paused ? '暫停' : '正在運作';
    final action = autoHoldBusy ? '切換中…' : paused ? '點擊恢復' : '點擊暫停';
    return Material(
      color: autoHoldBusy ? color.withAlpha(150) : color,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: holding ? const BorderSide(color: Colors.white, width: 3) : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: autoHoldBusy ? null : onAutoHold,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(children: [
            // 白底圓形圖示：形狀與狀態對應，色弱也能分辨
            Container(
              width: 36, height: 36,
              decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
              child: Icon(paused ? Icons.pause_rounded : Icons.front_hand_rounded, color: color, size: 24),
            ),
            const SizedBox(width: 10),
            Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('AUTO HOLD', style: TextStyle(color: Colors.white70, fontSize: 11,
                      fontWeight: FontWeight.w700, letterSpacing: 1, height: 1.1)),
                  if (holding)
                    // 正在煞住車：狀態字改為白底「煞車保持中」（取代「正在運作」）
                    Container(
                      margin: const EdgeInsets.only(top: 1),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(8)),
                      // 白底上用深綠字，比按鈕綠更清楚
                      child: const Text('煞車保持中', style: TextStyle(color: Color(0xFF1F7A35), fontSize: 20,
                          fontWeight: FontWeight.w900, height: 1.1)),
                    )
                  else
                    Text(stateText, style: const TextStyle(color: Colors.white, fontSize: 24,
                        fontWeight: FontWeight.w900, height: 1.1)),
                ]),
              ]))),
            const SizedBox(width: 8),
            // 動作鈕：明確寫出點下去會做什麼
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white, width: 1.5)),
              child: Text(action, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      ),
    );
  }

  /// 儀表卡片置中、寬度為原本的 90%；兩側固定留方向燈欄位（不亮時空白，卡片不會跳動），
  /// 與橫向 DashboardHud 相同位置邏輯。卡片縮窄後多出的寬度給方向燈箭頭（上限 卡片高 × 0.42）。
  Widget _cardWithBlinkers(double cardH, double boxH, double rowW) {
    // 卡片寬度用放大前的高度計算（v20：高度提高、寬度不變）
    final baseSlot = math.min(cardH / cardHeightZoom * .42, rowW * .12);
    final cardW = math.min(rowW, (rowW - 2 * baseSlot) * cardWidthScale);
    // 方向燈箭頭大小維持原本（依內容高度），卡片變矮後仍放得下（0.42 × 113 ≈ 47 < 90）
    final slot = math.min(math.min(cardH * .42, boxH), (rowW - cardW) / 2);
    Widget side(bool left) => SizedBox(
      width: slot,
      child: Center(
        child: !stale && (left ? state.leftBlinker : state.rightBlinker)
            ? BlinkerArrow(left: left, size: slot)
            : null,
      ),
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        side(true),
        SizedBox(
          width: cardW,
          child: DashboardCard(
            state: state,
            stale: stale,
            contentHeight: cardH, // 字級依原本高度，卡片本身較矮
          ),
        ),
        side(false),
      ],
    );
  }

  // 每行高度鎖定（含 emoji 的行不會被撐高），算出的行數與實際畫出來一致
  static const _lineStrut = StrutStyle(fontSize: lineFont, height: lineHeight, forceStrutHeight: true);

  /// 一則訊息完整顯示需要的行數
  static int _linesOf(TextSpan span, double width, TextScaler scaler) {
    final tp = TextPainter(text: TextSpan(style: const TextStyle(fontSize: lineFont, height: lineHeight), children: [span]),
        strutStyle: _lineStrut, textDirection: TextDirection.ltr, textScaler: scaler)..layout(maxWidth: width);
    final n = tp.computeLineMetrics().length;
    tp.dispose();
    return n;
  }

  /// 全部訊息都完整顯示需要的 LINE 區高度（和地圖共用空間時用）；[width] = 資訊區內寬，扣左右內距 14 與邊框 1
  double _lineWant(List<LineMessage> msgs, double width, TextScaler scaler) {
    final rowH = scaler.scale(lineFont) * lineHeight;
    var h = lineTagSpace + lineChrome + (msgs.length - 1) * lineMsgGap;
    for (final m in msgs) { h += _linesOf(_lineSpan(m), width - 30, scaler) * rowH; }
    return h;
  }

  /// LINE 通知：新的在上，每則 30 秒後自動消失。
  /// 行數依剩餘高度自動決定：最新一則優先，能完整顯示就完整顯示，放不下才截斷（至少兩行）；
  /// 較舊的訊息用剩下的行數，連一行都放不下就不顯示。
  Widget _lineBox(List<LineMessage> msgs) {
    if (msgs.isEmpty) return const SizedBox.shrink();
    return Stack(clipBehavior: Clip.none, children: [
      Positioned.fill(child: Container(
        padding: const EdgeInsets.fromLTRB(14, linePadV, 14, linePadV),
        decoration: opviewPanel(border: lineGreen.withAlpha(90)), // 共用面板外觀，LINE 用綠色邊框
        child: LayoutBuilder(builder: (context, box) {
          final scaler = MediaQuery.textScalerOf(context);
          final lineH = scaler.scale(lineFont) * lineHeight;
          // 以像素計算剩餘空間：訊息間距只扣 lineMsgGap（原本每個間距算成一整行，
          // 3 則訊息會浪費 2 行、最後一則被提早截斷）；+0.5 px 容差避免浮點誤差少算一行
          var leftPx = box.maxHeight + .5;
          final children = <Widget>[];
          for (var i = 0; i < msgs.length; i++) {
            final gapPx = i == 0 ? 0.0 : lineMsgGap;
            final avail = ((leftPx - gapPx) / lineH).floor();
            if (avail <= 0) break;
            final span = _lineSpan(msgs[i]);
            final style = TextStyle(fontSize: lineFont, height: lineHeight,
                color: i == 0 ? Colors.white : Colors.white60);
            final need = _linesOf(span, box.maxWidth, scaler);
            // 最新一則優先，能完整顯示就完整顯示；其餘用剩下的行數
            final lines = math.min(need, avail);
            children.add(Padding(padding: EdgeInsets.only(top: gapPx),
              child: Text.rich(span, maxLines: lines, overflow: TextOverflow.ellipsis, style: style,
                  strutStyle: _lineStrut)));
            leftPx -= gapPx + lines * lineH;
          }
          return ClipRect(child: SingleChildScrollView(physics: const NeverScrollableScrollPhysics(),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children)));
        }),
      )),
      // 「LINE · N 則」小標籤貼在上邊框（落在上方 8 px 間距裡，不佔訊息行數）
      Positioned(right: 14, top: -8, child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(color: UiPalette.current.card, borderRadius: BorderRadius.circular(6), // 不透明：蓋住邊框線
            border: Border.all(color: lineGreen.withAlpha(140))),
        child: Text(msgs.length > 1 ? 'LINE · ${msgs.length} 則' : 'LINE',
          style: const TextStyle(fontSize: 9 * fontZoom, color: lineGreen, fontWeight: FontWeight.w800,
              letterSpacing: .5, height: 1.25)),
      )),
    ]);
  }

  TextSpan _lineSpan(LineMessage m) => TextSpan(children: [
    if (m.sender.isNotEmpty)
      TextSpan(text: '${m.sender}：', style: const TextStyle(color: lineGreen, fontWeight: FontWeight.w700)),
    TextSpan(text: m.text),
  ]);
}
