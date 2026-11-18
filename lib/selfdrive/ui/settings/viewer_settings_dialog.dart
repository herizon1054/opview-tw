// 手機顯示設定（2026-11-14 重新整理）
//
// 每個選項一行：圖示｜名稱（＋必要的一行狀態）｜ⓘ 說明按鈕｜開關或下拉選單。
// 原本寫在副標題的長說明都移到 ⓘ（點了跳出說明視窗），清單本身只留名稱與即時狀態。
// 說明（ⓘ）的寫法與排版統一由 help_text.dart 規範；每個項目都有 ⓘ。
// 分組順序（常用到少用）：
//   畫面 → 行車提醒 → 停等與起步 → 交通部 TDX → 通知 → 啟動 → 工具（OP 設定網頁、連線紀錄）

import 'package:flutter/material.dart';
import 'package:opview/services/viewer_settings.dart';
import 'package:opview/services/viewer_system.dart' as system;
import 'package:opview/services/app_log.dart';
import 'op_settings_link.dart';
import 'parking_settings_dialog.dart';
import 'package:opview/services/stop_go_alerts.dart';
import 'package:opview/services/alert_sound.dart';
import 'package:opview/services/app_update.dart';
import '../onroad/stop_go_overlay.dart' show stopGoSettingIcon;
import 'package:opview/services/tdx/tdx_traffic_service.dart';
import 'package:opview/services/parking/parking_config.dart';
import 'package:opview/services/line_notifications.dart';
import 'package:opview/selfdrive/ui/settings/help_text.dart';

// 分享 / 清除 log 的結果文字（顯示在對話框底部）
final _logResult = ValueNotifier<String?>(null);

const _muted = TextStyle(fontSize: 12, color: Colors.white54);
const _warnColor = Colors.orangeAccent;

// ---- 說明文字（ⓘ）----
// 格式見 help_text.dart（第一段一句話；其餘【小標】＋・條列；【注意】放最後）
const _helpLayout = '選擇行車畫面的版面。\n\n'
    '【選項】\n'
    '・儀表介面：opview 的版面，路況卡、儀表卡片、提示都整理在畫面上\n'
    '・原版介面：與 comma 螢幕相同的 openpilot 畫面\n'
    '・儀表＋車輛資訊：儀表介面再加上右上角的車輛資訊框\n\n'
    '【注意】\n'
    '・直向、橫向都套用\n'
    '・橫向另外選了「橫向 HUD」時，橫向改用 HUD 畫面';
const _helpLandscapeHud = '橫向時改用車用儀表風格的畫面，中央顯示相機影像，不畫 3D 視圖。\n\n'
    '【樣式】\n'
    '・吉米：左 SPEED、右 GEAR 兩塊斜切面板；上方巡航、前車距離、方向盤角度、跟車個性、GPU\n'
    '・BMW 經典：六角錶框；左車速刻度與 G 力，右加速 / 回收力道與 OP 裝置狀態卡；下角溫度與 CPU 小錶\n'
    '・賓士經典：雙圓錶；左車速與加速度小錶，右力道錶、溫度小錶與擋位；上方巡航 / 前車 / 跟車時距，下方狀態列\n\n'
    '【顯示位置】\n'
    '・車輛用投影方式標記在相機畫面上（地面足跡＋車身框＋距離）\n'
    '・前車 L1 一律標記；第二前車 L2 與純視覺目標，視覺信心度 40% 以上才標記\n'
    '・碰撞注意、巡航解除、comma 警示、起步提醒顯示在相機畫面上\n\n'
    '【注意】\n'
    '・只在橫向套用，直向不受影響\n'
    '・橫向側欄「HUD」按鈕或雙擊 HUD 畫面可直接切換樣式\n'
    '・長條螢幕會自動拉開，左右錶框維持比例\n'
    '・沒有引擎轉速，轉速錶位置改顯示加速 / 減速力道\n'
    '・橫向 G 由模型預測路徑推算，不是實測值\n'
    '・不顯示路況卡、車輛資訊框與近距離警示箭頭\n'
    '・MEM / CPU / 溫度、跟車個性、eGPU 需要 comma 端 webrtcd 更新，舊版顯示「--」';
const _helpHudCard = '顯示儀表卡片（MAX｜車速｜前車）。\n\n'
    '【注意】\n'
    '・直向關閉後，下方空間讓給路況卡、LINE 與停車\n'
    '・橫向只隱藏卡片，方向燈箭頭與路況卡保留\n'
    '・原版介面與橫向 HUD 不使用儀表卡片';
const _helpRainbow = 'openpilot 啟用時，行駛預測線改為流動彩虹色。\n\n'
    '【原版顏色】\n'
    '・綠色：模型允許加速\n'
    '・白灰：模型要求收油門（約 0.25 秒漸變）\n'
    '・實驗模式：依模型加減速，綠 → 黃 → 紅\n\n'
    '【注意】\n'
    '・駕駛介入（踩油門、轉方向盤）或未啟用時，回到原版顏色\n'
    '・只在儀表介面有效，原版介面與橫向 HUD 看不到';
const _helpMetric = '速度單位：開啟顯示 km/h，關閉顯示 mph。\n\n'
    '【注意】\n'
    '・側欄沒有單位按鈕，只在這裡切換\n'
    '・儀表卡片、橫向 HUD、前車標籤一起切換';
const _helpBrightness = 'opview 畫面的螢幕亮度。\n\n'
    '【選項】\n'
    '・開啟：跟隨系統亮度\n'
    '・關閉：用下方滑桿設定 opview 專用亮度（5–100%）\n\n'
    '【注意】\n'
    '・只影響 opview 視窗，離開 App 回到系統亮度\n'
    '・手機不支援時不會出現這個選項';
const _helpHudEvery = '儀表文字約每秒更新 5 次，省電、減少發熱。\n\n'
    '【注意】\n'
    '・行駛路徑、前車標記與警示不降頻\n'
    '・關閉後儀表跟著每筆資料更新（約每秒 20 次）';
const _helpProximity = '前方有 openpilot 不會當成前車的低信心目標太靠近時提醒。\n\n'
    '【觸發條件】\n'
    '・車速 20–60 km/h\n'
    '・模型信心度 0.2 以上、未達 0.5\n'
    '・在行駛路徑左右 0.9 公尺內\n'
    '・距車頭 2 公尺（20 km/h）～3 公尺（60 km/h）內\n'
    '・連續 5 幀（約 0.25 秒）\n\n'
    '【提醒方式】\n'
    '・道路畫面顯示紅色箭頭\n'
    '・上方警示列顯示「碰撞注意」\n'
    '・嗶一聲（1.6 kHz；30 秒內只嗶一次）\n\n'
    '【需要】\n'
    '・comma 端 webrtcd 已更新（送出 leadsV3）\n\n'
    '【注意】\n'
    '・直向、橫向都有；橫向 HUD 只顯示「碰撞注意」，不畫箭頭\n'
    '・不受起步提醒聲音設定影響\n'
    '・僅供參考，不會控制車輛';
const _helpDisengage = '行駛中 openpilot 解除時提醒（踩煞車、按取消、系統解除）。\n\n'
    '【提醒方式】\n'
    '・滴滴兩聲（2.0 kHz，類似豐田解除定速）\n'
    '・道路畫面上方顯示藍色「巡航解除」2 秒\n\n'
    '【注意】\n'
    '・踩油門介入不算解除\n'
    '・停車中（低於 3.6 km/h）解除不提示\n'
    '・直向、橫向都有\n'
    '・不受起步提醒聲音設定影響';
const _helpAutoHold = '直向時在儀表卡片正下方顯示按鈕，暫停或恢復 comma 端的自動煞車維持。\n\n'
    '【出現條件】\n'
    '・豐田 TSS2 舊款油電車（沒有原廠 Auto Hold），comma 回報支援後才有這個選項\n'
    '・車速 60 km/h 以下\n'
    '・巡航未啟用\n\n'
    '【需要】\n'
    '・comma 端開啟自動煞車維持（dp：自動煞車維持；sunnypilot：AUTO HOLD BRAKE）\n'
    '・comma 端分支已更新\n\n'
    '【注意】\n'
    '・綠色「正在運作」：作用中，點一下暫停\n'
    '・綠色白框「煞車保持中」：正在煞住車\n'
    '・紅色「暫停」：已暫停，點一下恢復\n'
    '・暫停時若正在煞住車，會立即放開\n'
    '・恢復後停車滿 2 秒才會再保持\n'
    '・暫停中車速超過 30 km/h 自動恢復；每次發動也會恢復';
const _helpStopGoNote = '【注意】\n'
    '・畫面提示（道路畫面右側圓形）與聲音，直向、橫向都有\n'
    '・只在停車中且 openpilot 未啟用時運作\n'
    '・提醒僅供參考，起步前請自行確認路況';
const _helpLeadDepart = '停在前車後方 8 公尺內時，前車開走即提醒。\n\n$_helpStopGoNote';
const _helpGreenLight = '停車且前方 8 公尺內沒有車時，模型判斷前方可通行（綠燈）即提醒。\n\n$_helpStopGoNote';
const _helpStandstill = '車輛靜止時在畫面上顯示停等時間（分:秒）。\n\n'
    '【注意】\n'
    '・顯示在道路畫面右側圓形，直向、橫向都有\n'
    '・只在停車中且 openpilot 未啟用時顯示\n'
    '・沒有聲音';
const _helpAlertSound = '前車起步、綠燈起步提醒要播的聲音，按喇叭圖示可試聽。\n\n'
    '【選項】\n'
    '・靜音（預設）\n'
    '・Google 語音：手機 Google 文字轉語音的台灣中文預設聲音\n'
    '・嗶嗶聲\n\n'
    '【注意】\n'
    '・男聲或女聲由系統決定，要換請到系統「文字轉語音」設定\n'
    '・近距離警示、巡航解除、車速驟降的提示音不受這個設定影響';
const _helpBackground = '切到其他 App 或關閉螢幕時，繼續連線並播放前車起步、綠燈起步提醒。\n\n'
    '【需要】\n'
    '・開啟前車起步或綠燈起步其中一項\n'
    '・起步提醒聲音不是靜音\n\n'
    '【注意】\n'
    '・通知列顯示「opview 背景執行中」，按「停止」可結束\n'
    '・耗電與流量和開著畫面相同\n'
    '・小米、OPPO 等手機請把 opview 的省電策略設為「無限制」';
const _helpTdx = '用手機定位向交通部 TDX 抓前方車速、壅塞分級與路況事件。\n\n'
    '【顯示位置】\n'
    '・儀表介面：路況卡\n'
    '・原版介面：上方警示列\n'
    '・橫向 HUD：不顯示\n'
    '・國道另顯示回堵長度與前方偵測器的各車道車速\n\n'
    '【需要】\n'
    '・TDX 金鑰\n\n'
    '【注意】\n'
    '・每 60 秒更新一次，最多 3 次 API（國道多一次前方偵測器）\n'
    '・只供顯示，不會送回 comma';
const _helpTdxDrop = '國道前方開始回堵、而且比本車慢很多時提醒。\n\n'
    '【觸發條件】\n'
    '・前方 2 公里內開始回堵（低於 40 km/h）\n'
    '・比本車慢 40 km/h 以上\n\n'
    '【提醒方式】\n'
    '・黃色「車速驟降」（儀表介面在路況卡，原版介面在上方警示列）\n'
    '・嗶一聲（1.0 kHz；3 分鐘內不重複）\n\n'
    '【注意】\n'
    '・關閉只取消聲音，畫面照常顯示';
const _helpParking = '查詢附近停車場與剩餘空位，顯示在直向資訊區。\n\n'
    '【需要】\n'
    '・TDX 金鑰\n\n'
    '【注意】\n'
    '・開關、縣市與搜尋半徑在停車設定（點這一行開啟）';
const _helpLine = '直向資訊區顯示 LINE 訊息。\n\n'
    '【需要】\n'
    '・授權「通知存取權」\n\n'
    '【注意】\n'
    '・每則顯示 30 秒\n'
    '・與停車查詢同時開啟時，LINE 在上、停車在下\n'
    '・訊息內容只放在記憶體，不寫入 log';
const _helpAutoEnter = '打開 App 時跳過主畫面，直接進入 opview 畫面。';
const _helpAutoFullscreen = '連線且畫面開始更新 3 秒後，自動進入全螢幕並轉為橫向。\n\n'
    '【注意】\n'
    '・點畫面角落的退出鈕回到一般畫面，下次連線再自動進入';
String _helpOpSettings(String host) => '以瀏覽器開啟 comma 的 OP 設定頁面。\n\n'
    '【選項】\n'
    '・dragonpilot：comma 的設定頁（http://$host:$opSettingsPort）\n'
    '・sunnypilot：sunnylink（$sunnylinkUrl）\n\n'
    '【注意】\n'
    '・限 offroad 或 P 檔\n'
    '・自動找不到 comma 時，按「輸入 IP」手動輸入';
const _helpUpdate = '從 GitHub 下載新版 opview 並安裝。\n\n'
    '【流程】\n'
    '・按「檢查更新」比對版本\n'
    '・有新版時按「下載並安裝」，下載完會核對檔案檢查碼\n'
    '・系統跳出安裝畫面後按「安裝」；設定與資料會保留\n\n'
    '【注意】\n'
    '・第一次更新時 Android 會要求允許 opview「安裝未知應用程式」，允許後返回再按一次\n'
    '・Android 不允許 App 自己靜默安裝，一定要手動按「安裝」\n'
    '・更新來源：github.com/$updateReleasesRepo（公開，只放安裝檔）';
const _helpTestMode = '開發測試用：設定畫面顯示全部選項。\n\n'
    '【選項】\n'
    '・自動煞車維持按鈕／提示音（平常只有 comma 回報支援的車款才顯示）\n'
    '・亮度跟隨系統（平常只有支援的手機才顯示）\n'
    '・國道車速驟降嗶聲（平常要先開 TDX 路況）\n'
    '・OP 設定網頁（平常要先找到 comma）\n\n'
    '【注意】\n'
    '・只影響設定畫面的顯示，不會讓不支援的功能在車上生效\n'
    '・測試完請關閉';
const _helpAutoHoldSound = 'comma 的自動煞車維持開始煞住車（進入「煞車保持中」）時，手機播一次提示音，按喇叭圖示可試聽。\n\n'
    '【選項】\n'
    '・靜音（預設）\n'
    '・Google 語音：「自動煞車維持中」\n'
    '・貓叫聲 1、貓叫聲 2：兩段不同的貓叫聲，長度、音量相同\n'
    '・水滴聲：短促的「滴」一聲\n\n'
    '【出現條件】\n'
    '・豐田 TSS2 舊款油電車，comma 回報支援後才有這個選項\n\n'
    '【注意】\n'
    '・不需要開啟「自動煞車維持按鈕」也會播\n'
    '・暫停中不會保持，所以不會播\n'
    '・每次進入煞車保持中都會播；剛連上 comma 時不播\n'
    '・不受起步提醒聲音設定影響';
const _helpLog = '記錄連線、探索、WebRTC、影像與各資料收到的筆數，可分享給開發者排查問題。\n\n'
    '【注意】\n'
    '・只保留最近 3 天\n'
    '・不含 LINE 訊息內容與 TDX 金鑰';

/// 分組標題
class _Section extends StatelessWidget {
  final String title;
  const _Section(this.title);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 2),
    child: Row(children: [
      Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.primary, letterSpacing: .5)),
      const SizedBox(width: 8),
      const Expanded(child: Divider(height: 1)),
    ]),
  );
}

/// 一個選項：圖示｜名稱（＋狀態）｜ⓘ｜控制項。點整行 = 切換開關或開啟子頁。
class _Opt extends StatelessWidget {
  final Widget? icon;
  final String title;
  /// 一行即時狀態（例如 TDX 連線狀態、尚未設定）；說明文字請放 [help]
  final String? status;
  final Color? statusColor;
  final String? help;
  final Widget? control;
  /// 較寬的控制項（下拉選單、多個按鈕）放在名稱下面一行，避免窄螢幕把名稱擠扁
  final Widget? below;
  final VoidCallback? onTap;
  final bool indent;
  const _Opt({this.icon, required this.title, this.status, this.statusColor, this.help, this.control,
      this.below, this.onTap, this.indent = false});

  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: EdgeInsets.only(left: indent ? 28 : 0),
      child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 48), child: Row(children: [
        SizedBox(width: 36, child: icon == null ? null : IconTheme.merge(
            data: const IconThemeData(size: 22), child: icon!)),
        Expanded(child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(
          mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 15)),
            if (status != null && status!.isNotEmpty)
              Text(status!, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: _muted.copyWith(color: statusColor)),
          ]))),
        if (help != null) helpButton(context, title, help!),
        if (control != null) control!,
      ])),
    );
    final body = below == null ? row : Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      row,
      Padding(padding: EdgeInsets.only(left: (indent ? 28 : 0) + 36, bottom: 4),
        child: Align(alignment: Alignment.centerLeft, child: below)),
    ]);
    return onTap == null ? body : InkWell(onTap: onTap, borderRadius: BorderRadius.circular(8), child: body);
  }
}

/// 開關選項（點整行也會切換）
_Opt _switch({Widget? icon, required String title, String? status, Color? statusColor, String? help,
    required bool value, required ValueChanged<bool> onChanged, bool indent = false}) =>
  _Opt(icon: icon, title: title, status: status, statusColor: statusColor, help: help, indent: indent,
    control: Switch(value: value, onChanged: onChanged), onTap: () => onChanged(!value));

class ViewerSettingsDialog extends StatelessWidget {
  final ViewerSettings settings;
  /// 取得 comma IP（OP 設定網頁用）；null = 不顯示
  final String? Function()? opHost;
  const ViewerSettingsDialog({super.key, required this.settings, this.opHost});

  /// App 更新（工具群組）：檢查 → 下載並安裝（進度）→ 系統安裝畫面
  Widget _updateOpt() {
    final up = AppUpdater.instance;
    final st = up.state.value;
    final info = st.info;
    final cur = up.currentVersion.isEmpty ? '' : '目前 v${up.currentVersion}';
    String? status;
    Color? statusColor;
    switch (st.phase) {
      case UpdatePhase.idle: status = cur.isEmpty ? null : cur;
      case UpdatePhase.checking: status = '檢查中…';
      case UpdatePhase.upToDate: status = '已是最新版（$cur）';
      case UpdatePhase.available:
        status = st.message ?? '有新版 v${info!.versionName}（$cur）';
        statusColor = const Color(0xFF2EAD4B);
      case UpdatePhase.downloading:
        final p = st.progress;
        status = p == null ? '下載中…' : '下載中 ${(p * 100).round()}%';
      case UpdatePhase.installing: status = '開啟安裝畫面…';
      case UpdatePhase.error:
        status = st.message;
        statusColor = _warnColor;
    }
    final busy = st.phase == UpdatePhase.checking || st.phase == UpdatePhase.installing;
    return _Opt(icon: Icon(Icons.system_update_outlined,
        color: st.phase == UpdatePhase.available ? const Color(0xFF2EAD4B) : null),
      title: 'App 更新', status: status, statusColor: statusColor, help: _helpUpdate,
      below: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (st.phase == UpdatePhase.downloading)
          Padding(padding: const EdgeInsets.symmetric(vertical: 4),
            child: LinearProgressIndicator(value: st.progress)),
        Wrap(spacing: 4, children: [
          if (st.phase == UpdatePhase.downloading)
            TextButton(onPressed: up.cancel, child: const Text('取消'))
          else ...[
            OutlinedButton.icon(icon: const Icon(Icons.refresh, size: 18), label: const Text('檢查更新'),
              onPressed: busy ? null : () => up.check()),
            if (info != null && (st.phase == UpdatePhase.available ||
                (st.phase == UpdatePhase.error && info.versionCode > 0)))
              FilledButton.icon(icon: const Icon(Icons.download, size: 18),
                label: Text('下載並安裝 v${info.versionName}'),
                onPressed: () => up.downloadAndInstall(info)),
          ],
        ]),
        if (info != null && info.notes.isNotEmpty && st.phase != UpdatePhase.upToDate)
          Padding(padding: const EdgeInsets.only(top: 4),
            child: Text(info.notes.length > 400 ? '${info.notes.substring(0, 400)}…' : info.notes, style: _muted)),
      ]));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([settings, system.pipSupported, system.brightnessSupported, _logResult,
      TdxTrafficService.instance.status, ParkingConfig.instance, AppUpdater.instance.state]),
    builder: (context, _) {
      final classic = settings.layout == ViewerLayout.classic;
      final test = settings.testMode; // 測試模式：顯示全部選項
      // Auto Hold 選項：comma 曾回報此車支援才顯示（不支援的車款隱藏）
      final showAutoHold = settings.autoHoldSupported || test;
      final hasKey = ParkingConfig.instance.hasCredentials;
      return AlertDialog(
        title: const Text('手機顯示設定'),
        contentPadding: const EdgeInsets.fromLTRB(20, 4, 12, 0),
        content: SizedBox(width: 440, child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── 畫面 ──
            const _Section('畫面'),
            _Opt(icon: const Icon(Icons.dashboard_outlined), title: '介面樣式', help: _helpLayout,
              below: DropdownButton<ViewerLayout>(value: settings.layout, underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(value: ViewerLayout.dashboard, child: Text('儀表介面')),
                  DropdownMenuItem(value: ViewerLayout.classic, child: Text('原版介面')),
                  DropdownMenuItem(value: ViewerLayout.detailed, child: Text('儀表＋車輛資訊')),
                ], onChanged: (v) { if (v != null) settings.setLayout(v); })),
            _Opt(icon: const Icon(Icons.screen_rotation), title: '橫向 HUD', help: _helpLandscapeHud,
              below: DropdownButton<LandscapeHud>(value: settings.landscapeHud, underline: const SizedBox.shrink(),
                items: [
                  for (final h in LandscapeHud.values)
                    DropdownMenuItem(value: h, child: Text(landscapeHudLabel(h))),
                ], onChanged: (v) { if (v != null) settings.setLandscapeHud(v); })),
            // 介面配色：2026-11-16 移到主畫面「介面配色」按鈕（palette_picker.dart）
            _switch(icon: const Icon(Icons.speed), title: '顯示儀表卡片', help: _helpHudCard,
              value: !settings.hideHudCard, onChanged: (v) => settings.setHideHudCard(!v)),
            _switch(icon: const Icon(Icons.gradient), title: '彩虹模式', help: _helpRainbow,
              status: classic ? '原版介面不適用' : null,
              value: settings.rainbowPath, onChanged: settings.setRainbowPath),
            // 側欄 / 操作列的 km/h 按鈕已移除，單位只在這裡切換
            _switch(icon: const Icon(Icons.straighten), title: '公制 km/h', help: _helpMetric,
              value: settings.metric, onChanged: settings.setMetric),
            if (system.brightnessSupported.value || test) ...[
              _switch(icon: const Icon(Icons.brightness_6_outlined), title: '亮度跟隨系統', help: _helpBrightness,
                value: settings.brightness == null, onChanged: (v) => settings.setBrightness(v ? null : .6)),
              if (settings.brightness != null)
                Padding(padding: const EdgeInsets.only(left: 36), child: Row(children: [
                  Text('${(settings.brightness! * 100).round()}%', style: _muted),
                  Expanded(child: Slider(min: .05, max: 1, value: settings.brightness!,
                    onChanged: settings.setBrightness)),
                ])),
            ],
            _switch(icon: const Icon(Icons.battery_saver_outlined), title: '降低儀表板\n更新頻率', help: _helpHudEvery,
              value: settings.hudEvery == 4, onChanged: (v) => settings.setHudEvery(v ? 4 : 1)),

            // ── 行車提醒（行駛中）──
            const _Section('行車提醒'),
            _switch(icon: const Icon(Icons.warning_amber_rounded, color: Color(0xFFFF3B30)),
              title: '近距離警示', help: _helpProximity,
              value: settings.proximityAlert, onChanged: settings.setProximityAlert),
            _switch(icon: const Icon(Icons.pause_circle_filled_rounded, color: Color(0xFF4A90D9)),
              title: '巡航解除提示', help: _helpDisengage,
              value: settings.disengageAlert, onChanged: settings.setDisengageAlert),
            if (showAutoHold) ...[
            _switch(icon: const Icon(Icons.front_hand_rounded, color: Color(0xFF2EAD4B)), // 與按鈕「正在運作」同圖示同色
              title: '自動煞車\n維持按鈕', status: '僅限 TSS2 舊款油電', help: _helpAutoHold,
              value: settings.autoHoldButton, onChanged: settings.setAutoHoldButton),
            _Opt(icon: const Icon(Icons.record_voice_over_outlined, color: Color(0xFF2EAD4B)),
              title: '自動煞車\n維持提示音', help: _helpAutoHoldSound,
              below: Row(mainAxisSize: MainAxisSize.min, children: [
                DropdownButton<AutoHoldSoundMode>(value: settings.autoHoldSound, underline: const SizedBox.shrink(),
                  items: [for (final m in AutoHoldSoundMode.values)
                    DropdownMenuItem(value: m, child: Text(autoHoldSoundLabel(m)))],
                  onChanged: (v) { if (v != null) settings.setAutoHoldSound(v); }),
                IconButton(tooltip: '試聽', icon: const Icon(Icons.volume_up_outlined),
                  onPressed: settings.autoHoldSound == AutoHoldSoundMode.mute ? null
                      : () => playAutoHoldSound(settings.autoHoldSound)),
              ])),
            ValueListenableBuilder<String?>(valueListenable: lastAutoHoldSoundStatus,
              builder: (context, s, _) => s == null || settings.autoHoldSound == AutoHoldSoundMode.mute
                  ? const SizedBox.shrink()
                  : Padding(padding: const EdgeInsets.only(left: 36, bottom: 4),
                      child: Text('試聽結果：$s', style: _muted))),
            ],

            // ── 停等與起步 ──
            const _Section('停等與起步'),
            _switch(icon: stopGoSettingIcon(StopGoKind.leadDepart), title: '前車起步偵測', help: _helpLeadDepart,
              value: settings.leadDepartAlert, onChanged: settings.setLeadDepartAlert),
            _switch(icon: stopGoSettingIcon(StopGoKind.greenLight), title: '綠燈起步偵測', help: _helpGreenLight,
              value: settings.greenLightAlert, onChanged: settings.setGreenLightAlert),
            _switch(icon: stopGoSettingIcon(null), title: '車輛停等計時', help: _helpStandstill,
              value: settings.standstillTimer, onChanged: settings.setStandstillTimer),
            _Opt(icon: const Icon(Icons.campaign_outlined), title: '起步提醒聲音', help: _helpAlertSound,
              below: Row(mainAxisSize: MainAxisSize.min, children: [
                DropdownButton<AlertSoundMode>(value: settings.alertSound, underline: const SizedBox.shrink(),
                  items: [for (final m in AlertSoundMode.values)
                    DropdownMenuItem(value: m, child: Text(alertSoundLabel(m)))],
                  onChanged: (v) { if (v != null) settings.setAlertSound(v); }),
                IconButton(tooltip: '試聽', icon: const Icon(Icons.volume_up_outlined),
                  onPressed: settings.alertSound == AlertSoundMode.mute ? null
                      : () => playStopGoSound(StopGoKind.leadDepart, settings.alertSound)),
              ])),
            // 試聽結果：例如「媒體音量 0/15（靜音…）」「手機沒有中文語音資料…」，方便現場判斷沒聲音的原因
            ValueListenableBuilder<String?>(valueListenable: lastAlertSoundStatus,
              builder: (context, s, _) => s == null || settings.alertSound == AlertSoundMode.mute
                  ? const SizedBox.shrink()
                  : Padding(padding: const EdgeInsets.only(left: 36, bottom: 4),
                      child: Text('試聽結果：$s', style: _muted))),
            _switch(icon: const Icon(Icons.play_circle_outline), title: '背景執行\n（保留起步提醒）', help: _helpBackground,
              value: settings.backgroundRun, onChanged: settings.setBackgroundRun),

            // ── 交通部 TDX ──
            const _Section('交通部 TDX'),
            _Opt(icon: Icon(Icons.vpn_key_outlined, color: hasKey ? null : _warnColor), title: 'TDX 金鑰',
              status: hasKey ? '已設定（路況、停車共用）' : '尚未設定：路況與停車都需要',
              statusColor: hasKey ? null : _warnColor, help: helpTdxKey,
              control: const Icon(Icons.chevron_right), onTap: () => showParkingSettings(context)),
            _switch(icon: const Icon(Icons.traffic_outlined), title: 'TDX 路況顯示', help: _helpTdx,
              status: settings.tdx ? TdxTrafficService.instance.status.value : null,
              value: settings.tdx, onChanged: settings.setTdx),
            if (settings.tdx || test)
              _switch(icon: const Icon(Icons.trending_down_rounded, color: Color(0xFFF2B731)), indent: true,
                title: '國道車速驟降嗶聲', help: _helpTdxDrop,
                value: settings.tdxDropBeep, onChanged: settings.setTdxDropBeep),
            _Opt(icon: const Icon(Icons.local_parking), title: '附近停車場與空位', help: _helpParking,
              status: ParkingConfig.instance.enabled ? '已開啟｜半徑 ${ParkingConfig.instance.radius} 公尺' : '已關閉',
              control: const Icon(Icons.chevron_right), onTap: () => showParkingSettings(context)),

            // ── 通知 ──
            const _Section('通知'),
            _switch(icon: const Icon(Icons.chat_bubble_outline, color: Color(0xFF06C755)),
              title: 'LINE 通知\n（直向）', help: _helpLine,
              value: settings.lineNotify, onChanged: (v) async {
                settings.setLineNotify(v);
                if (v && !await hasNotificationAccess() && context.mounted) {
                  await _askNotificationAccess(context);
                }
              }),

            // ── 啟動 ──
            const _Section('啟動'),
            _switch(icon: const Icon(Icons.login), title: '打開 App 自動進入 opview', help: _helpAutoEnter,
              value: settings.autoEnterOpview, onChanged: settings.setAutoEnterOpview),
            _switch(icon: const Icon(Icons.fullscreen), title: '自動進入全螢幕', help: _helpAutoFullscreen,
              value: settings.autoFullscreen, onChanged: settings.setAutoFullscreen),

            // ── 工具 ──
            const _Section('工具'),
            if (opHost != null || test)
              _Opt(icon: const Icon(Icons.open_in_browser), title: 'OP 設定網頁',
                help: _helpOpSettings(opHost?.call() ?? '<comma IP>'),
                below: Wrap(spacing: 4, children: [
                  OutlinedButton.icon(icon: const Icon(Icons.open_in_browser, size: 18), label: const Text('開啟 OP 設定'),
                    onPressed: () => openOpSettings(context, opHost?.call())),
                  TextButton(child: const Text('輸入 IP'),
                    onPressed: () => openOpSettings(context, opHost?.call(), forceAsk: true)),
                ])),
            _updateOpt(),
            _switch(icon: Icon(Icons.science_outlined, color: test ? const Color(0xFFFF9500) : null),
              title: '測試模式', status: test ? '顯示全部選項' : null, help: _helpTestMode,
              value: test, onChanged: settings.setTestMode),
            _Opt(icon: const Icon(Icons.receipt_long_outlined), title: '連線紀錄（log）', help: _helpLog,
              status: _logResult.value,
              below: Wrap(spacing: 4, children: [
                OutlinedButton.icon(icon: const Icon(Icons.share, size: 18), label: const Text('分享 log'),
                  onPressed: () async {
                    _logResult.value = '匯出中…';
                    // 開啟 LINE 通知時，分享前補一行目前的 LINE 診斷（只有數量與狀態，不含訊息內容）
                    if (LineNotifications.instance.enabled) {
                      await LineNotifications.instance.logDiagnostics(force: true);
                    }
                    _logResult.value = await AppLog.instance.share();
                  }),
                TextButton(child: const Text('清除 log'),
                  onPressed: () async {
                    await AppLog.instance.clear();
                    _logResult.value = 'log 已清除';
                  }),
              ])),
            const SizedBox(height: 8),
          ],
        ))),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('完成'))],
      );
    },
  );
}

/// 尚未授權通知存取權：說明後開啟系統設定頁
Future<void> _askNotificationAccess(BuildContext context) => showDialog<void>(context: context,
  builder: (ctx) => AlertDialog(
    title: const Text('需要通知存取權'),
    content: const Text('opview 需要「通知存取權」才能讀取 LINE 通知。\n\n'
      '請在接下來的系統設定中找到 opview 並開啟。\n'
      '若開關無法開啟（Android 13 以上的側載 App），請先到「應用程式資訊 → opview → 右上角選單 → 允許受限制的設定」。'),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('稍後')),
      FilledButton(onPressed: () { Navigator.pop(ctx); openNotificationAccessSettings(); },
        child: const Text('前往設定')),
    ],
  ));
