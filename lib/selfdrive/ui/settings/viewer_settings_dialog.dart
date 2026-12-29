// 手機顯示設定（2026-11-14 重新整理；2026-12-10 依使用者改版：主頁＋8 個子頁）
//
// 全螢幕。主頁：8 個分類（名稱 19、副標題 14，副標題只寫目前狀態；2026-12-11 拿掉快速開關）。
// 分類（照用途，不照程式模組）：
//   畫面 → 行車提醒（含停等與起步、說話速度）→ 駕駛輔助（會控制車：OSM 判定、相機辨識、自動煞車維持按鈕）
//   → 路況與停車 → 當啟動或離開APP時（自動進入、懸浮窗、背景執行）→ 語音助理 → Line通知顯示 → 帳號與工具（金鑰、更新、紀錄、關於）
//   （2026-12-25 依使用者：「通知與啟動」改名「Line通知顯示」，「打開 App 時」兩項移到「當離開 App 時」並改名「當啟動或離開APP時」）
// 子頁在同一個畫面切換；系統返回鍵在子頁回主頁。
//
// 排版規則：
//   ・每個選項一行：圖示｜名稱（＋一行即時狀態）｜開關或「目前的值 ›」（點了跳出清單；取代下拉選單）
//   ・沒有 ⓘ：長按該列看說明；子頁右上角「？」列出本頁每一項的說明（help_text.dart 格式不變）
//   ・附屬選項（只在上一項開啟時有意義）縮排＋左側主色細線，緊接在上一項後面
//   ・較寬的控制（多個按鈕、輸入框、滑桿）放名稱下一行（_Opt.below）
//   ・顏色跟隨「介面配色」；駕駛輔助固定警示色（assistWarnColor：琥珀，香檳金配色改橘紅）
//   ・試聽結果、最近一次播報用 _resultLine，對齊上一列的名稱

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:opview/services/offline_map.dart';
import 'package:opview/services/viewer_settings.dart';
import 'package:opview/services/object_detection.dart' show ObjectDetectionService;
import 'package:opview/services/viewer_system.dart' as system;
import 'package:opview/services/app_log.dart';
import 'package:opview/services/app_platform.dart';
import 'op_settings_link.dart';
import 'parking_settings_dialog.dart';
import 'gemini_settings_dialog.dart';
import 'map_regions.dart';
import 'package:opview/services/assistant/gemini_config.dart';
import 'package:opview/services/assistant/voice_assistant.dart';
import 'package:opview/services/stop_go_alerts.dart';
import 'package:opview/services/float_window.dart';
import 'package:opview/services/alert_sound.dart';
import 'package:opview/services/app_update.dart';
import '../onroad/stop_go_overlay.dart' show stopGoSettingIcon;
import 'package:opview/services/tdx/tdx_traffic_service.dart';
import 'package:opview/services/osm/osm_cameras.dart' show camTolOff;
import 'package:opview/services/osm/osm_update.dart';
import 'package:opview/services/osm/osm_exp_service.dart';
import 'package:opview/services/osm/osm_signal_mode.dart';
import 'package:opview/services/osm/osm_exp_log.dart';
import 'package:opview/services/parking/parking_config.dart';
import 'package:opview/services/line_notifications.dart';
import 'package:opview/selfdrive/ui/settings/help_text.dart';
import 'package:opview/selfdrive/ui/ui_palette.dart';
import 'package:opview/selfdrive/ui/op_look.dart';
import 'package:opview/selfdrive/ui/home/captures_page.dart' show CapturesPage, CaptureKind, askCaptureNotifyPermission;
import 'about.dart';
import 'privacy_note.dart';
import 'offline_perf_test_page.dart';
import 'replay_test_page.dart';

// 分享 / 清除 log 的結果文字（顯示在對話框底部）
final _logResult = ValueNotifier<String?>(null);
/// 「OSM 判定記錄」分享結果（2026-12-10）
final _osmLogResult = ValueNotifier<String?>(null);

const _muted = TextStyle(fontSize: 12, color: Colors.white54);
/// 「試聽」按鈕粗體，讓按鈕更明顯（2026-12-11 依使用者；結果列與說明不加粗）
const _bold = TextStyle(fontWeight: FontWeight.bold);
const _warnColor = Colors.orangeAccent;

// ---- 說明文字（ⓘ）----
// 格式見 help_text.dart（第一段一句話；其餘【小標】＋・條列；【注意】放最後）
const _helpLayout = '選擇行車畫面的版面。\n\n'
    '【選項】\n'
    '・儀表介面：opview 的版面，路況卡、儀表卡片、提示都整理在畫面上\n'
    '・原版介面：與 comma 螢幕相同的 openpilot 畫面\n'
    '・儀表介面＋資訊框：儀表介面再加上右上角的資訊框（方向盤角度、加速度）\n\n'
    '【注意】\n'
    '・直向、橫向都套用\n'
    '・橫向另外選了「橫向 HUD」時，橫向改用 HUD 畫面';
const _helpLandscapeHud = '橫向時改用車用儀表風格的畫面，中央為相機影像（「3D 道路畫面」開啟時改為 3D 模型；藍寶堅尼裁成寶石形）。\n\n'
    '【樣式】\n'
    '・吉米：左 SPEED、右 GEAR 兩塊斜切面板；上方巡航、前車距離、方向盤角度、跟車個性、GPU\n'
    '・BMW 經典：六角錶框；左車速刻度與 G 力，右加速 / 回收力道與 OP 裝置狀態卡；下角溫度與 CPU 小錶\n'
    '・賓士經典：雙圓錶；左車速與加速度小錶，右力道錶、溫度小錶與擋位；上方巡航 / 前車 / 跟車時距，下方狀態列\n'
    '・藍寶堅尼：中央寶石形道路畫面（兩側尖角，長條螢幕拉長），外圈 0–10 刻度顯示力道；左車速與擋位；右 G 力錶，中間是雷達點（前方目標相對位置，含 leadsV3）\n'
    '・混合：左邊行車畫面（原版介面，車速在畫面裡），右邊離線地圖；用地圖上的 ⇄ 或下方「地圖位置」可以左右交換\n\n'
    '【顯示位置】\n'
    '・相機畫面：車輛用投影方式標記（地面足跡＋車身框＋距離）\n'
    '・前車 L1 一律標記；第二前車 L2 與純視覺目標，視覺信心度 40% 以上才標記\n'
    '・碰撞注意、巡航解除、comma 警示、起步提醒顯示在中央畫面上\n\n'
    '【TDX 路況】\n'
    '・路況卡拆成「路況資訊」（前方車速＋壅塞、回堵或車速驟降、車道車速）與「事件列」（施工、事故等，過長捲動）\n'
    '・吉米：路況資訊在左側 SPEED 面板下方，事件列在中央畫面下緣\n'
    '・BMW 經典、賓士經典：路況資訊在中央畫面左上角，事件列在下緣\n'
    '・藍寶堅尼：路況資訊在左側車速錶下方，路況事件卡（最多兩則，各有類型圖示與距離）在右側 G 力錶下方，不遮中央畫面\n'
    '・上方警示列出現時，畫面內的路況資訊往下讓位；comma 警示出現時，畫面內的事件列暫時隱藏\n\n'
    '【雷達點（藍寶堅尼右錶）】\n'
    '・本車在下方三角形，前方 80 公尺到頂；橫向放大 4 倍，虛線是車道\n'
    '・實心圓：雷達前車 L1（主色，20 公尺內紅）、L2（琥珀）\n'
    '・藍色空心圈：leadsV3 三個時間點，越淡信心度越低\n'
    '・白點：雷達點雲（comma 端 webrtcd 更新後才有）；彩色小方塊：3D 道路畫面的相機目標\n\n'
    '【注意】\n'
    '・只在橫向套用，直向不受影響\n'
    '・橫向側欄「HUD」按鈕或雙擊 HUD 畫面可直接切換樣式\n'
    '・中央改成 3D 模型：畫面 →「3D 道路畫面」\n'
    '・長條螢幕會自動拉開，左右錶框維持比例\n'
    '・沒有引擎轉速，轉速錶位置改顯示加速 / 減速力道\n'
    '・橫向 G 由模型預測路徑推算，不是實測值\n'
    '・不顯示車輛資訊框與近距離警示箭頭\n'
    '・MEM / CPU / 溫度、跟車個性、eGPU 需要 comma 端 webrtcd 更新，舊版顯示「--」';
const _helpDetectorMode = '選擇 3D 道路畫面的辨識範圍與更新速度。\n\n'
    '【選項】\n'
    '・最高：左右兩塊涵蓋整個畫面，每張推論 2 次，最快每 0.45 秒更新一次，適合高階手機\n'
    '・高：左右兩塊涵蓋整個畫面，每張推論 2 次，最慢每 0.9 秒更新一次\n'
    '・中（預設）：只辨識畫面正中央一塊，中心自動對準道路正前方，每張推論 1 次，最慢每 0.9 秒更新一次\n'
    '・低：同中的範圍，最慢每 1.5 秒更新一次，給較慢的車機使用\n\n'
    '【差別】\n'
    '・車型準確度：四種一樣，都保持影像比例，車子不會被壓扁\n'
    '・本車道和遠處的車：四種一樣\n'
    '・相鄰車道的近車：最高、高約 10 公尺以外就看得到；中、低約 16 公尺以外才看得到，並排、正在超車的車看不到\n'
    '・畫面延遲：車輛位置大約落後最高 0.5 秒、高與中 1 秒、低 1.5 秒\n'
    '・耗時：最高、高約為中、低的兩倍\n\n'
    '【注意】\n'
    '・每張辨識超過門檻（最近 5 張的中位數；最高 0.45 秒、高與中 0.9 秒、低 1.5 秒）時自動降一級並提示：最高 → 高 → 中 → 低\n'
    '・低仍超過 1.5 秒才關閉 3D 道路畫面\n'
    '・中、低：車子被方塊左右邊緣切到一半時不顯示，整台進到方塊內才出現\n'
    '・車輛漏抓一次不會馬上消失，保留時間約為更新間隔的 2.5 倍\n'
    '・車機較慢（例如 UIS7862、全志 A537）建議用中或低\n'
    '・「3D 道路畫面」狀態的每張毫秒數是這張影像全部推論的總和\n'
    '・切換後下一張辨識生效';
const _helpReplay = '把行車紀錄（rlog / qlog）和道路鏡頭影像轉成重播檔，在手機上照原本的時間重播：'
    '車道、轉彎動畫、路口、前車、雷達點、手機影像辨識都和實車連線時走同一條路，不必每次開車出去測。\n\n'
    '【產生重播檔】\n'
    '・在電腦（Windows，要裝 Python）或 comma 上執行 opview 原始碼的 scripts/export_opview_replay.py（說明在重播測試畫面）\n'
    '・給路線名稱就會把整條路線（一分鐘一段）接成一個檔\n'
    '・預設取 fcamera（1928×1208）縮成 1280×720，每秒 10 張；只有 qlog 時加 --camera q 用 qcamera\n\n'
    '【操作】\n'
    '・播放 / 暫停、前後 5 秒、拖曳時間軸；右上角小畫面是同一時間的鏡頭影像\n'
    '・手機影像辨識用目前的辨識硬體與性能設定\n\n'
    '【注意】\n'
    '・轉彎動畫的本車位置用手機的實際時間推算，請在播放中看（暫停時仍會依當下車速前進）\n'
    '・重播期間道路畫面的辨識暫停，離開重播畫面就恢復';
const _helpDetectorModel = '選擇 3D 道路畫面用的辨識模型：越大越準、看得越遠，但每張越慢。\n\n'
    '【選項】\n'
    '・Lite0（預設）：輸入 320×320，最快；原本的模型\n'
    '・Lite1：輸入 384×384，約慢 2 倍；遠處小車比較認得出來\n\n'
    '【準確度（官方 COCO 資料集，越高越準）】\n'
    '・Lite0 25.7%、Lite1 30.6%\n'
    '・慢的倍數是入門手機（Snapdragon 6s 4G Gen 2）的實測；官方 Pixel 4 只慢 1.3 倍，各手機不同，實際請用「效能測試」量\n\n'
    '【怎麼選】\n'
    '・換模型後先跑一次「效能測試」，看哪個辨識性能還能用\n'
    '・模型越大，同一個辨識性能每秒更新次數越少；太慢時會自動降低辨識性能\n'
    '・入門手機：Lite0＋「最高」（左右兩塊、每秒約 2 次）或 Lite1＋「中」（正中央一塊、看得較遠、每秒約 1.5 次）二選一\n'
    '・Lite1＋「高」每秒不到 1 次，車子移動快時框會跟不上，不建議\n\n'
    '【注意】\n'
    '・換模型後第一張會重新載入模型並重新比較辨識硬體速度（幾秒）；比速結果依模型分開記住\n'
    '・三個模型都辨識同樣的車種，只差準確度與速度\n'
    '・Lite1 來自 Google Coral 公開的 EfficientDet-Lite 模型（Apache-2.0），已改成與 Lite0 相同的輸出格式';
const _helpDetectorAccel = '選擇 3D 道路畫面的辨識模型用手機的 NPU、GPU 還是 CPU 執行。\n\n'
    '【選項】\n'
    '・自動（預設）：第一次辨識時用當下的畫面把可用的硬體都試跑一遍，選最佳配置並記住\n'
    '・NPU：一律用 NPU（經 Android NNAPI 交給晶片廠的 AI 加速器）；不支援或建立失敗時改用 CPU\n'
    '・GPU：一律用 GPU；裝置不支援或建立失敗時改用 CPU\n'
    '・CPU：一律用 CPU（2 個執行緒）\n\n'
    '【顯示位置】\n'
    '・「3D 道路畫面」狀態顯示目前使用的硬體與每張毫秒數\n'
    '・這裡顯示比速結果；NPU 或 GPU 沒用上時顯示原因\n\n'
    '【自動怎麼選】\n'
    '・試跑：CPU 2 執行緒、CPU 4 執行緒（6 核以上）、GPU、NPU，各暖機 2 次再跑 7 次，取中位數比速度\n'
    '・NPU、GPU 只要不比最快的慢 10% 就優先用（依序 NPU → GPU），把 CPU 留給影像解碼\n'
    '・NPU 還要比 CPU 快 10% 以上才算有加速；沒有時改用其他硬體\n'
    '・NPU、GPU 的結果先和 CPU 比對（同一張畫面裡會被認成車的框），算錯（驅動問題）就不用\n'
    '・結果會記住，App 或系統更新後才重測；切到其他選項再切回自動可以馬上重測\n\n'
    '【執行中出錯】\n'
    '・NPU 或 GPU 辨識到一半出錯時，自動改用下一個硬體（自動：NPU → GPU → CPU；指定 NPU / GPU：改用 CPU），辨識不中斷\n'
    '・出錯的硬體會記住，之後自動比速不再試；切到其他選項再切回自動會清除紀錄\n'
    '・驅動直接讓 App 閃退的情況無法自動處理，請改選其他硬體\n\n'
    '【注意】\n'
    '・NPU 需要 Android 8.1 以上，而且晶片廠有提供驅動；很多車機沒有 NPU，自動會略過\n'
    '・GPU 不一定比較快：入門車機（例如 UIS7862 的 Mali-G52）可能比 CPU 慢，用自動最保險\n'
    '・GPU 用半精度運算，框的位置差異可忽略；NPU 直接用 8 位元整數運算\n'
    '・GPU 會分擔 CPU 負擔，但和導航、影像解碼共用 GPU，畫面不順時改用 NPU 或 CPU\n'
    '・第一次自動比速時第一張辨識會多等約 3–10 秒（車機較久）；切換後下一張辨識生效（會重新載入模型）';
const _helpDetectorPerf = '在這台手機 / 車機上測四種辨識性能，給每種的耗時數據和建議的模式。\n\n'
    '【怎麼測】\n'
    '・離線測試：不連 comma、不必開車，隨時都能測（請勿在行駛中操作）\n'
    '・用內建的實車畫面資料（高速公路 30 秒，不含定位）重播 3D 畫面，辨識合成的道路影像\n'
    '・辨識、追蹤、3D 畫面都照平常的流程跑\n'
    '・用目前的辨識硬體；自動時就是比速選出來的 NPU / GPU / CPU\n'
    '・依序測：最高 → 高 → 中 → 低 → 低 → 中 → 高 → 最高，每段 15 秒、共約 2 分鐘\n'
    '・來回各測一次：手機越測越熱會變慢，來回測可以抵銷，對每個模式比較公平\n'
    '・每段前 3 秒不算（剛切換模式還不穩定）\n'
    '・離開測試畫面就停止\n\n'
    '【數據】\n'
    '・原生每張：解碼影像＋推論＋解框的毫秒數（中位數、P90），自動降級看的就是這個\n'
    '・推論、一輪：模型推論、從取畫面到拿到結果的毫秒數\n'
    '・更新間隔、每秒更新：實際兩次辨識結果相隔多久\n'
    '・目標存活：沒再看到時車子還顯示多久\n'
    '・3D 畫面每格：繪製一格畫面的毫秒數\n'
    '・溫度：測試前後的手機熱狀態與電池溫度\n\n'
    '【建議怎麼選】\n'
    '・每張中位數不超過該模式門檻的 70%，P90 不超過門檻（最高 0.45 秒、高與中 0.9 秒、低 1.5 秒）\n'
    '・3D 畫面每格不超過 40 毫秒，至少 4 張、沒有錯誤\n'
    '・符合的模式裡選最高的；結果可以一鍵套用，也可以複製報告\n\n'
    '【注意】\n'
    '・離線測試沒有影像串流的解碼與網路負載，實際開車會慢一些，所以用 70% 預留差距\n'
    '・框數是合成畫面的結果，不代表實際辨識率；看耗時就好\n'
    '・手機接上充電、放在平常的位置測比較準；測試中變熱時報告會提示，冷卻後重測結果會比較好';

/// 辨識硬體狀態：比速結果＋NPU / GPU 沒用上的原因（都沒有回傳 null）
String? _accelStatus() {
  final d = ObjectDetectionService.instance;
  final t = [d.bench, d.gpuNote].where((s) => s.isNotEmpty).join('；');
  return t.isEmpty ? null : t;
}

const _helpObjectDetection = '道路畫面改成三線道 3D 模型。周圍車輛的種類（小車、貨車、機車…）由這支手機用相機影像自己判斷，'
    'comma 端不會辨識車型；判斷結果用對應的車型模型顯示。\n\n'
    '【樣式】\n'
    '・追車視角：本車在下方中央，三條車道照模型偵測到的車道線位置畫，車道線依車速捲動\n'
    '・本車車頭隨方向盤角度轉向（方向盤 90° 約轉 6°）\n'
    '・旁邊沒有車道（路緣離本車道線不到 2.6 公尺）：那一側不畫相鄰車道，外側改畫紅色路緣\n'
    '・車道數與路緣不會跳來跳去：行駛中要持續 1.5 秒才切換、顏色漸變；停車時不切換（停車時模型最不穩）\n'
    '・車型：小車（白）、貨車（橘）、大客車（黃）、機車（藍）、單車（綠）、行人（粉紅）\n'
    '・車型沒認出來、但 openpilot 視覺信心度 50% 以上的車：灰白色「未分類」小客車\n\n'
    '【顯示位置】\n'
    '・所有道路畫面：一般畫面（直向 / 橫向）與四種橫向 HUD 的中央\n'
    '・前車 L1：狙擊鏡標示（圓框、十字線、外圈旋轉）＋車尾地面鎖定條＋距離，20 公尺內紅色\n'
    '・打方向燈：目標車道出現黃色箭頭\n'
    '・盲點有車：相鄰車道本車旁染紅\n\n'
    '【出現條件】\n'
    '・手機影像辨識分數：白天 30% 以上、晚上 20% 以上，清晨與黃昏依太陽高度漸變；連續看到 2 次、相機前方 1–75 公尺\n'
    '・行人的分數打五折再比（機車常被認成行人）：同一個框機車和行人分數接近時算機車，行人要更明確才顯示\n'
    '・前車 L1 / L2、模型目標：位置和辨識到的車型相符時，改用那個車型\n'
    '・車型沒認出來時：openpilot 視覺信心度 50% 以上畫成灰白色「未分類」小客車，未達 50% 不畫\n'
    '・未分類小客車和辨識性能無關：「中 / 低」只辨識正中央時，兩側的目標也照樣顯示\n\n'
    '【需要】\n'
    '・手機影像辨識：Android 手機（模型 EfficientDet-Lite0 / Lite1，見「辨識模型」；在手機上執行，不上傳影像）\n'
    '・雷達點雲：comma 端 webrtcd 更新（openpilot-test、openpilot-dp0111pre），舊版只用前車資料\n\n'
    '【辨識方式】\n'
    '・影像保持比例辨識，車子不會被壓扁；範圍與耗時見「辨識性能」\n'
    '・車型取多次辨識累積的結果，同一台車偶爾認錯不會跟著跳\n'
    '・依估計的實際高度修正車型：休旅車、皮卡不會顯示成貨車\n'
    '・機車、單車上的騎士不另外顯示成行人\n'
    '・40 公尺內的車輛對到雷達點時，改用雷達量到的距離與橫向位置\n\n'
    '【自動關閉】\n'
    '・模型無法載入（記憶體不足或不支援）\n'
    '・辨識連續 2 次逾時（每次 8 秒；第一張載入模型 30 秒）\n'
    '・辨識性能已是低，每張仍超過 1.5 秒（最近 5 張的中位數；較高的辨識性能會先自動降級）\n'
    '・3D 畫面每格超過 50 毫秒，持續約 15 秒\n'
    '・非 Android 裝置\n\n'
    '【注意】\n'
    '・開啟後不顯示相機影像與行駛預測線；關閉恢復原畫面\n'
    '・移植自 carrot 的網頁車種辨識\n'
    '・每 0.25–1.5 秒辨識一張（依手機速度與辨識性能）\n'
    '・日出日落依手機定位計算（已允許定位才用，不會另外要求權限），沒有定位時以台灣中部計算\n'
    '・車道畫到 50 公尺；前車 L1 顯示到 150 公尺，其他周圍車輛 50 公尺；約 15 公尺以外距離平滑壓縮顯示\n'
    '・車道線用模型車道線擬合成平滑曲線，不會出現折角\n'
    '・看不清楚的車道線用相鄰車道線加車道寬補上（車道寬取自左右車道線，看不清楚時用 3.6 公尺）\n'
    '・沒對到雷達點的車輛，距離是平地投影估算，坡道與遠方誤差較大\n'
    '・夜間、逆光、被遮住的車輛可能認不出來\n'
    '・會增加手機耗電與發熱，可在「駕駛輔助 → 辨識硬體」改用 NPU 或 GPU 分擔\n'
    '・裝置性能不足時自動關閉並切回道路畫面，狀態列顯示原因（條件見【自動關閉】）';
const _helpOsmSignalMode = '號誌、平交道、路口要不要切 E2E。測速照相、彎道照各自的設定。\n\n'
    '【三種模式】\n'
    '・關閉：號誌、平交道、路口都不切，也不為路口開相機\n'
    '・號誌、平交道、路口偵測（預設）：有號誌的路口和平交道照距離切；沒標號誌的路口要相機看到號誌才切\n'
    '・全部路口（不用相機）：所有路口都照距離切，不開相機；市區巷口也算，E2E 會開得比較久\n\n'
    '【全部路口的例外】\n'
    '・國道交流道匯入點不算路口\n'
    '・高架 / 平面分不出哪一層時，不算沒標號誌的路口\n'
    '・高架 / 平行道路 70 km/h 以上沒有相機確認，不切';

const _helpOsmNotice = '用手機 GPS 和 OpenStreetMap 資料，提示前方的號誌、平交道、彎道與測速照相。\n\n'
    '【說明】\n'
    '・畫面顯示種類和距離；測速照相可以用語音提醒\n'
    '・只有提示，不會送任何指令給車子或 comma\n'
    '・資料可能過期或有誤，請以現場號誌與標誌為準';
const _helpOsmExp = '接近有號誌的路口時切到 E2E，過路口 10 m 交回 comma 自己判斷。\n\n'
    '【判斷】\n'
    '・GPS＋OSM 道路資料判斷所在道路，往前找 300 m\n'
    '・目標：路口號誌、行人穿越號誌、平交道\n'
    '・沒標號誌的路口：相機看到號誌兩次才算（背景偵測分數 0.3 以上就算看到）\n'
    '・可改成關閉或全部路口，見「路口E2E切換」\n'
    '・切換距離見「路口E2E切換距離」\n'
    '・80 km/h 以上不切（省道號誌 90 km/h）\n\n'
    '【高架 / 平行道路】\n'
    '・先沿用原本的道路判斷\n'
    '・分不出來：70 km/h 以下照距離切，以上要相機確認\n\n'
    '【相機】\n'
    '・只在需要時於背景偵測號誌，不用開 3D 畫面\n'
    '・只看畫面中央地平線以上；Lite1 太慢改用 Lite0\n'
    '・依車速提早開始偵測：切換距離＋車速×（辨識延遲＋啟動約 2 秒），200–300 m；確認時路口最遠 130–160 m\n\n'
    '【comma 端】\n'
    '・需要支援的分支；舊分支不會有任何改變\n'
    '・1.5 秒沒收到指令 → 回到 comma 自己判斷\n\n'
    '【畫面】\n'
    '・左上顯示「號誌 85 m」：藍點 = comma 已收到，橘框 = 正在要求 E2E\n\n'
    '【背景】\n'
    '・切到其他 App 或關閉螢幕時照常判斷、照常切換 E2E（保持連線，通知列顯示「opview 背景執行中」）\n'
    '・背景一律用小模型只偵測號誌（開了 3D 道路畫面也一樣），回到 opview 自動恢復\n\n'
    '【記錄】\n'
    '・存在 Android/data/org.dragonpilot.opview/files/osm_logs/（保留 3 天）\n'
    '・檔名就是開始時間，例 20261216-113000.jsonl\n'
    '・分享：帳號與工具 →「OSM 判定記錄」';

const _helpOsmEnterDist = '離有號誌的路口多遠開始切到 E2E。選項只列基本距離，短、中實際還會加上延遲距離和最小距離。\n\n'
    '【延遲距離】三段都有\n'
    '車速 × 約 1.35 秒：確認 0.5 秒、判斷 0.1 秒、送指令到 comma（實測）、comma 開始減速約 0.6 秒，和彎道同一套。'
    '進入確認實際只要連續 0.25 秒（2026-12-25 起），所以會比下面的距離再早一點送出\n\n'
    '【短、中：40 km/h ～ 90 km/h 依車速插值，再加延遲距離】\n'
    '・短：40 m ～ 160 m\n'
    '・中（預設）：50 m ～ 170 m\n'
    '・40 以下、90 以上用兩端的距離\n\n'
    '【短、中的最小距離】中低速不會太近\n'
    '車速 × 1 秒 ＋ 停下來的距離（短 1.5、中 1.2 m/s²）＋ 停止線 10 m，最多短 100 m、中 110 m，和上面的距離取大的再加延遲距離。'
    'OSM 號誌點多半畫在路口中心，停止線大約還在前面 10 m；號誌點明顯畫在路口中心前面時不加這 10 m\n'
    '・短：40 km/h 共約 77 m、50 km/h 約 107 m、60 km/h 約 123 m\n'
    '・中：40 km/h 共約 88 m、50 km/h 約 123 m、60 km/h 約 133 m\n'
    '・65 km/h 以上照上面的表\n\n'
    '【長：依車速計算】\n'
    '延遲距離 ＋ 車速 × 1 秒 ＋ 以 1.0 m/s² 停下來的距離\n'
    '・至少和中一樣，最多 300 m（前方只找 300 m 內的號誌）\n'
    '・30 km/h 約 61 m、50 km/h 約 129 m、60 km/h 約 178 m、70 km/h 約 235 m、80 km/h 約 299 m\n\n'
    '【注意】\n'
    '・已經過了的號誌、路口不會再切 E2E（切了的會維持到過 10 m，交回時仍要連續 0.5 秒）';

const _helpOsmCamera = '前方有測速照相、而且車速超過它的速限時，提前切到 E2E，通過測速點 3 秒後交回。\n\n'
    '【提前距離（依車速和速限動態計算）】\n'
    '車速 × 2 秒（opview 和 comma 的反應延遲）＋ 減到速限的距離（舒適減速 0.8 m/s²）＋ 速限車速 × 1 秒\n'
    '・國道速限 100：105 km/h 約 136 m、110 約 190 m、120 約 307 m、130 約 433 m\n'
    '・一般道路速限 60：70 km/h 約 118 m、80 約 196 m\n'
    '・上限：國道 / 快速道路 600 m、一般道路 300 m（測速告示牌的距離）\n\n'
    '【離開距離】\n'
    '・通過測速點後車速 × 3 秒（100 km/h 約 83 m，至少 10 m）\n\n'
    '【規則】\n'
    '・沒超速不切；切了之後一定要通過測速點才交回（減速到速限以下、停下來都維持）\n'
    '・切的時候語音提示「前方測速照相，限速 X 公里，您已超速，請調整巡航車速」，同一支只播一次；比速限高超過 40 km/h 時不播\n'
    '・區間測速：區間內超速就切，降到速限 −3 以下交回，區間終點後 3 秒交回\n'
    '・和路口號誌一起運作，任一個要 E2E 就切\n'
    '・測速資料每天更新（約數百 KB），關閉時不下載\n'
    '・資料沒寫速限的測速點（OSM 來源），用那條路的速限；路也沒標就不切\n'
    '・高架和底下平面道路重疊的地方，只算自己這一層的測速點\n\n'
    '【注意】\n'
    '・E2E 不會照測速速限減速，實際怎麼減速看模型\n'
    '・車速用 comma 的實際車速，儀表通常顯示高 2–5%\n'
    '・前方 700 m 內有測速照相時，道路畫面號誌標籤下方顯示「測速」和距離（兩行），要切 E2E 時加橘框';

const _helpOsmCameraTol = '車速超過「測速點速限 ＋ 容許值」才提前切到 E2E。\n\n'
    '【選項】\n'
    '・關閉（僅語音通知）：測速照相不切 E2E。不管車速多少，到提前距離就語音提示一次；有超速才會說「您已超速」\n'
    '  「測速照相超速語音」也關閉時，不會有任何提示\n'
    '・0：超過速限就切（預設）\n'
    '・+5 / +10 / +15：可以比速限高這麼多（速限 100 時，105 / 110 / 115 以上才切）\n\n'
    '【提前距離】\n'
    '・改成減到「速限 ＋ 容許值」所需的距離，容許值越大，切得越晚、越近\n\n'
    '【注意】\n'
    '・車速用 comma 的實際車速，儀表通常顯示高 2–5%';

const _helpOsmCameraVoice = '因為超速提前切到 E2E 的那一刻，語音提示一次：\n'
    '「前方測速照相，限速 X 公里，您已超速，請調整巡航車速」（X 是測速點的速限）。\n\n'
    '・同一支測速點只播一次\n'
    '・車速比速限高超過 40 km/h 時不播\n'
    '・容許值選「關閉（僅語音通知）」時，不管車速多少都播；沒超速只報測速照相和速限\n'
    '・關閉 = 靜音：E2E 照樣提前切，只是不播語音';

const _helpOsmCurve = '只在前面的彎需要明顯減速時才切到 E2E，利用 E2E 開得比較慢、比較保守的特性，讓車子進彎前自己慢下來。'
    '不是每個彎都切，也不會因為前面有彎就提早降速。預設關閉。\n\n'
    '【什麼時候才切】下面三個條件都成立才切：\n'
    '・前方 700 m 內有急彎：半徑 200 m 以下，而且整個彎至少轉 6°（濾掉 OSM 畫線的小折點）\n'
    '・照目前車速過這個彎太快：用地圖半徑預估側向加速度（車速² ÷ 半徑），超過 0.35 g（約 3.43 m/s²）\n'
    '  （半徑 50 m 約 47 km/h、100 m 約 67 km/h、200 m 約 94 km/h 以上才切）\n'
    '・離彎的距離已經小於下面的提前距離\n'
    '一般彎道、車速本來就夠慢的彎、高速公路的緩彎都不會切。'
    '車速超過 70 km/h 時量彎的距離拉長（90 km/h 以上前後各 50 m），地圖畫線的小折點不會被當成急彎。\n\n'
    '【提前距離】急彎前多遠切，讓 E2E 有時間慢下來（2026-12-19 改版）。選項只列最遠距離，實際還會加上延遲距離\n'
    '延遲距離 ＋ 比例 × 預留距離\n'
    '・延遲距離 = 車速 × 延遲秒數，三段都一樣、另外加：確認 0.5 秒 ＋ 判斷週期 0.1 秒 ＋ 指令送到 comma 的來回時間（實測，約 0.15 秒）'
    '＋ comma 開始減速約 0.6 秒，合計約 1.35 秒\n'
    '・預留距離 = 車速 × 1 秒 ＋ 以 0.8 m/s² 減到建議過彎車速的距離'
    '（建議過彎車速 = √(2.0 ÷ 曲率)，半徑 200 m 約 72 km/h、100 m 約 51 km/h）\n'
    '・短：預留 0.6 倍，最多 240 m\n'
    '・中：預留 1 倍，最多 400 m\n'
    '・長：預留 1.5 倍，最多 600 m\n'
    '例：90 km/h 進半徑 100 m 的彎，短約 210 m、中約 325 m、長約 470 m 前切（其中約 34 m 是延遲）\n\n'
    '【注意】\n'
    '・切到 E2E 後怎麼減速、減多少由模型決定，不是照建議過彎車速控制\n'
    '・通過彎道最急處 10 m 就交回；上下重疊分不出哪一層時不切\n'
    '・號誌、測速照相照舊，任一個要 E2E 就切\n'
    '・道路畫面號誌標籤下方會顯示「彎道」和距離（兩行），要切 E2E 時加橘框';

const _helpOsmData = 'OSM 號誌與道路資料，打開 App 自動更新。\n\n'
    '【自動更新】\n'
    '・每月由 GitHub 產生（來源可按「更新來源」修改）\n'
    '・功能開著才下載，至少隔 6 小時檢查一次\n'
    '・號誌約 1–3 MB、道路約數十 MB\n'
    '・驗證正確才替換，失敗保留舊資料\n'
    '・下次啟動生效（行駛中不換）\n\n'
    '【手動放檔】\n'
    '・用 tools/osm_signals 產生，放到 Android/data/org.dragonpilot.opview/files/\n\n'
    '資料 © OpenStreetMap contributors，ODbL 1.0。';

const _helpHudCard = '顯示儀表卡片（MAX｜車速｜前車）。\n\n'
    '【注意】\n'
    '・直向關閉後，下方空間讓給路況卡、停車、LINE 與地圖\n'
    '・橫向只隱藏卡片，方向燈箭頭與路況卡保留\n'
    '・原版介面與橫向 HUD 不使用儀表卡片';
const _helpMap = '直向道路畫面下方的空間顯示地圖，跟著車子移動，白天與夜晚自動換色。\n\n'
    '【第一次使用】\n'
    '・依所在位置建議要下載的地區（台灣約 56 MB），下載後不需要網路\n'
    '・需要定位權限\n\n'
    '【縮放】\n'
    '・依車速自動縮放，停車時縮小到 16，開動後回到依車速縮放\n'
    '・地圖右側的 ＋／－ 可以再調整\n\n'
    '【注意】\n'
    '・停車查詢平常只有一顆按鈕，點了才展開；展開後空間不夠時，地圖暫時不顯示\n'
    '・走過的路線以淺灰色顯示在道路上，opview 重開後清除；停車場等沒有道路的地方不畫\n'
    '・地圖上沒有即時路況，也不能導航\n'
    '・只顯示在手機上，不會傳給 comma，也不影響車輛控制\n'
    '・會多用一些電；離開 opview 時自動停止\n'
    '・地圖資料 © OpenStreetMap contributors';
const _helpRainbow = 'openpilot 啟用時，行駛預測線改為流動彩虹色。\n\n'
    '【原版顏色】\n'
    '・綠色：模型允許加速\n'
    '・白灰：模型要求收油門（約 0.25 秒漸變）\n'
    '・E2E 模式：依模型加減速，綠 → 黃 → 紅\n\n'
    '【注意】\n'
    '・駕駛介入（踩油門、轉方向盤）或未啟用時，回到原版顏色\n'
    '・只在儀表介面有效，原版介面與橫向 HUD 看不到';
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
const _helpProximity = '前方目標太靠近時提醒。\n'
    '（含 openpilot 不會當前車的低信心度目標）\n\n'
    // 觸發條件分「中高速」「低速」兩組，組名獨立一行、兩組之間空一行（v2.0.17）
    '【觸發條件】\n'
    '中高速（20–70 km/h）\n'
    '・模型信心度 0.2 以上\n'
    '・在行駛路徑左右 0.9 公尺內\n'
    '・距車頭 2～3.25 公尺（20～70 km/h）內\n'
    '・連續 5 幀（約 0.25 秒）\n\n'
    '低速（1–19 km/h）\n'
    '・模型信心度 0.5 以上\n'
    '・在行駛路徑左右 0.9 公尺內\n'
    '・距車頭 2 公尺內\n'
    '・連續 5 幀（約 0.25 秒）\n\n'
    '【提醒方式】\n'
    '・道路畫面顯示紅色箭頭\n'
    '・上方警示列顯示「碰撞注意」\n'
    '・中高速：嗶一聲（30 秒內只嗶一次）\n'
    '・低速：語音「注意碰撞」（30 秒一次）\n\n'
    '【注意】\n'
    '・直向、橫向都有；橫向 HUD 只顯示「碰撞注意」，不畫箭頭\n'
    '・不受起步提醒聲音的開關影響\n'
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
    '【提醒方式】\n'
    '・煞車保持中：道路畫面上方橘色警示列，橫向（一般畫面與四種橫向 HUD）顯示「AUTO HOLD 維持中」，直向顯示「AUTO HOLD 自動煞車維持中」\n'
    '・comma 自己的警示已在講 Auto Hold 時不重複顯示\n'
    '・保持開始的提示音在「Auto Hold 提示音」設定\n\n'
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
const _helpAlertSound = '前車起步、綠燈起步提醒要播的聲音，按「試聽」可以先聽聽看。\n\n'
    '【選項】\n'
    '・靜音（預設）\n'
    '・Google 語音：手機 Google 文字轉語音的台灣中文預設聲音\n'
    '・嗶嗶聲\n\n'
    '【注意】\n'
    '・男聲或女聲由系統決定，要換請到系統「文字轉語音」設定\n'
    '・近距離警示（含低速的「注意碰撞」語音）、巡航解除、車速驟降的提示音不受這個設定影響';
const _helpBackground = '切到其他 App 或關閉螢幕時，繼續連線並播放所有語音與提示音。\n\n'
    '【包含】\n'
    '・前車起步、綠燈起步（起步提醒聲音不是靜音）\n'
    '・TDX 語音播報、國道車速驟降提醒（背景也用手機定位抓路況）\n'
    '・近距離警示、巡航解除、煞車保持提示音\n\n'
    '【需要】\n'
    '・上面至少開一項；全部關閉時離開 App 就暫停連線\n'
    '・TDX 在背景要抓路況：位置權限選「使用應用程式時允許」即可\n\n'
    '【注意】\n'
    '・通知列顯示「opview 背景執行中」，按「停止」可結束\n'
    '・耗電與流量和開著畫面相同\n'
    '・小米、OPPO 等手機請把 opview 的省電策略設為「無限制」\n'
    '・開啟「懸浮窗」或「動態E2E模式-OSM判定」時，不論這裡開不開，離開 App 都會保持連線';
const _helpBackgroundIos = '切到其他 App 或關閉螢幕時，繼續連線並播放所有語音與提示音。\n\n'
    '【包含】\n'
    '・前車起步、綠燈起步（起步提醒聲音不是靜音）\n'
    '・TDX 語音播報、國道車速驟降提醒（背景也用手機定位抓路況）\n'
    '・近距離警示、巡航解除、煞車保持提示音\n\n'
    '【需要】\n'
    '・上面至少開一項；全部關閉時離開 App 就暫停連線\n'
    '・位置權限選「使用 App 期間」即可，不需要「永遠」\n\n'
    '【注意】\n'
    '・背景中持續使用定位（路況提醒、打 P 檔時記錄停車位置），iPhone 會顯示定位指示\n'
    '・沒有允許位置權限時，離開 App 就會中斷連線\n'
    '・從 App 切換器往上滑掉 opview 就會結束\n'
    '・耗電與流量和開著畫面相同\n'
    '・開啟「動態E2E模式-OSM判定」時，不論這裡開不開，離開 App 都會保持連線';
const _helpUpdateIos = 'iPhone 不允許 App 自己安裝新版。\n\n'
    '【更新方式】\n'
    '・在 GitHub Actions 重新編譯，下載新的 IPA，用電腦重新安裝到 iPhone\n'
    '・同一個 Apple ID 直接覆蓋安裝，設定與金鑰會保留';
const _helpFloat = '切到導航等其他 App 時，在畫面上層顯示一顆狙擊鏡，不用切回 opview 也看得到前車狀況。\n\n'
    '【狙擊鏡】\n'
    '・白色、沒有小車：沒有鎖定前車\n'
    '・介面主色＋白色小車：已鎖定前車（顏色跟著介面配色）\n'
    '・紅色：車距小於 20 公尺\n'
    '・狙擊鏡正下方：車距\n'
    '・車距下方：前方最近一則 TDX 事件（掉落物、天氣異常、施工、道路管制…）\n\n'
    '【旁邊的圓】\n'
    '・停車時顯示停等時間，前車起步 / 綠燈起步時換成起步圖示（3 秒）\n'
    '・樣式和道路畫面右上角的起步提醒相同\n\n'
    '【操作】\n'
    '・拖曳移動，放開自動貼左右邊（位置會記住）\n'
    '・點一下回到 opview\n\n'
    '【需要】\n'
    '・允許「顯示在其他應用程式上層」\n'
    '・只在 opview 畫面切出去時顯示，主畫面不顯示\n\n'
    '【注意】\n'
    '・開啟後離開 App 也保持連線，通知列顯示「opview 背景執行中」\n'
    '・耗電與流量和開著畫面相同';
const _helpFloatPermission = 'Android 規定 App 要在其他 App 上層顯示，必須由使用者在系統設定允許。\n\n'
    '【步驟】\n'
    '・按這一列開啟系統設定\n'
    '・找到 opview，開啟「允許顯示在其他應用程式上層」\n'
    '・返回 opview，這一列會自動消失';
const _helpFloatSize = '狙擊鏡的大小；旁邊的停等 / 起步圓與狙擊鏡一樣大。\n\n'
    '【選項】\n'
    '・小、中（預設）、大';
const _helpFloatIcon = '鎖定前車時，狙擊鏡中間顯示的圖示。\n\n'
    '【選項】\n'
    '・原本小車（預設）：白色車尾\n'
    '・小豬佩奇\n'
    '・小小兵\n'
    '・奶龍\n\n'
    '【注意】\n'
    '・角色圖疊在狙擊鏡上，會超出內圈\n'
    '・沒有鎖定前車時不顯示圖示，只有中心一點\n'
    '・20 公尺內狙擊鏡一樣變紅色，圖示不變';
const _helpFloatOpacity = '整個懸浮窗的不透明度，數字越小越透明，可以看到下面導航畫面。\n\n'
    '【範圍】\n'
    '・30% ～ 100%（預設 90%）';
const _helpFloatStopGo = '在狙擊鏡旁邊顯示停等計時與起步提醒圖示。\n\n'
    '【顯示】\n'
    '・停車時：停等中＋分:秒（不受「車輛停等計時」開關影響）\n'
    '・前車起步、綠燈起步：取代計時顯示 3 秒，外框白綠閃爍\n\n'
    '【需要】\n'
    '・起步圖示要先開「前車起步偵測」或「綠燈起步偵測」';
const _helpFloatTdx = '在車距下方顯示前方最近一則 TDX 路況事件的標題。\n\n'
    '【標題】\n'
    '・掉落物、落石、天氣異常、道路積水、事故、道路封閉、故障車、施工、道路管制、壅塞、災變\n\n'
    '【需要】\n'
    '・「TDX 路況顯示」開啟';
const _helpTdx ='用手機定位向交通部 TDX 抓前方車速、壅塞分級與路況事件。\n\n'
    '【顯示位置】\n'
    '・儀表介面：路況卡\n'
    '・原版介面：上方警示列\n'
    '・橫向 HUD：拆成「路況資訊」（前方車速、回堵、車道）與「事件列」，依樣式擺放（見「橫向 HUD」說明）\n'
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
    '・黃色「車速驟降」（儀表介面在路況卡、橫向 HUD 在路況資訊，原版介面在上方警示列）\n'
    '・嗶一聲（1.0 kHz；3 分鐘內不重複）\n'
    '・「TDX 語音播報」開啟時改用語音：「前方 1 公里車速驟降至 30 公里，請提早減速」\n\n'
    '【注意】\n'
    '・關閉只取消聲音，畫面照常顯示';
const _helpTdxVoice = '用 Google 語音播報前方的 TDX 路況事件與國道回堵，按「試聽」可以先聽聽看。\n\n'
    '【觸發條件】\n'
    '・國道：前方 2 公里、1 公里、500 公尺各播一次\n'
    '・省道：前方 1 公里、500 公尺各播一次\n'
    '・市區與其他道路：前方 300 公尺播一次\n'
    '・剩不到 100 公尺不播；距離照實際報（不到 1 公里以 50 公尺為單位）\n'
    '・國道回堵：起點在前方 3 公里內、長度 1 公里以上播一次；同一段回堵不重複，至少隔 3 分鐘\n\n'
    '【提醒方式】\n'
    '・事故：「前方 1 公里有事故，請減速注意」\n'
    '・施工：「前方 500 公尺道路施工，注意車道縮減」\n'
    '・壅塞：「前方 1.5 公里壅塞，請注意前車」\n'
    '・管制：「前方 1 公里交通管制，請依指示行駛」\n'
    '・災變：「前方 2 公里有災變，請小心駕駛」\n'
    '・特殊事件：「前方 1 公里有特殊狀況，請注意」\n'
    '・標題有更明確的說法時改用：散落物、落石、積水、濃霧、事故、道路封閉、故障車、強風、出口匝道壅塞\n'
    '・國道回堵：「前方 1.5 公里回堵約 3 公里，車速約 25 公里」\n'
    '・國道車速驟降：開啟時改用語音（見「國道車速驟降提醒」）\n'
    '・語音片段（約 100 段）只在第一次開啟、或 App 更新改了播報內容、換了手機語音引擎 / 聲音時合成一次，約 3–5 分鐘，畫面上方顯示進度；合成完存在手機，之後打開 App 不再合成；還沒好的句子先用即時語音\n'
    '・有片段合成失敗（改用即時語音）或想重做時，按下方「重新合成」\n'
    '・起步提醒、近距離警示等其他提醒聲音播放時，會先停掉正在播的路況語音\n\n'
    '【需要】\n'
    '・開啟「TDX 路況顯示」，並連上 comma\n'
    '・手機的 Google 文字轉語音有中文（台灣）語音；聲音跟著媒體音量\n\n'
    '【不打擾】\n'
    '・兩則至少間隔 8 秒；同時有好幾則時先播事故、災變、散落物，再來管制、施工、特殊事件、壅塞\n'
    '・openpilot 警示顯示中，或起步提醒、近距離警示、巡航解除、自動煞車維持提示剛播過時先不播，之後再補\n'
    '・不會打斷正在播的提醒語音\n\n'
    '【注意】\n'
    '・TDX 事件由各管理單位通報，可能比實際晚幾分鐘，也可能已經排除\n'
    '・壅塞事件不報車速：TDX 事件沒有車速資料，車速改由回堵播報\n'
    '・預設關閉';
const _helpParking = '查詢附近停車場與剩餘空位，顯示在直向資訊區。平常只有查詢按鈕，點了才展開結果。\n\n'
    '【需要】\n'
    '・TDX 金鑰\n\n'
    '【注意】\n'
    '・開關、縣市與搜尋半徑在停車設定（點這一行開啟）';
const _helpParkingButton = '直向畫面是否顯示「查詢周遭車位」按鈕。\n\n'
    '【關閉後】\n'
    '・按鈕消失，空間讓給 LINE 與地圖\n'
    '・仍可用語音助理查詢附近停車場\n\n'
    '【注意】\n'
    '・要連語音查詢與場地資料下載一起停用，請在「附近停車場」關閉停車查詢';
const _helpLine = '直向資訊區顯示 LINE 訊息。\n\n'
    '【需要】\n'
    '・授權「通知存取權」\n\n'
    '【注意】\n'
    '・每則顯示 30 秒\n'
    '・顯示在停車查詢按鈕下方、地圖上方；停車展開時只留兩行\n'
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
    '・有新版時按「下載並安裝」，由 Android 系統下載（通知列顯示進度），下載完會核對檔案檢查碼\n'
    '・系統跳出安裝畫面後按「安裝」；設定與資料會保留\n\n'
    '【自動檢查（預設開啟）】\n'
    '・打開 App、回到 App 時自動檢查，最多每 6 小時一次\n'
    '・有新版時畫面上方出現提醒，可直接按「更新」；按 × 這次不再提醒，按「略過此版」這一版都不再提醒\n'
    '・開車中（車速超過 2 km/h）不顯示提醒，停下來才出現\n'
    '・自動檢查失敗不會跳錯誤，下次再試\n\n'
    '【注意】\n'
    '・第一次更新時 Android 會要求允許 opview「安裝未知應用程式」，允許後返回再按一次\n'
    '・Android 不允許 App 自己靜默安裝，一定要手動按「安裝」\n'
    '・下載中可以切到其他 App，系統在背景繼續下載；網路中斷會等恢復後自動續傳，回到 opview 時接著顯示進度、下載完跳出安裝畫面\n'
    '・更新來源：github.com/$updateReleasesRepo（公開，只放安裝檔）';
const _helpDebugMode = '另外開一條除錯通道，在道路畫面疊加連線與車輛資訊；下方各項可以分別開關，雷達點可選只顯示動態或靜態。\n\n'
    '【畫面】\n'
    '・直向：道路畫面下方是加速度趨勢圖（aEgo / 控制命令 / 實際送出，10 秒）；不顯示儀表卡片、LINE、停車查詢，'
    '下方空間給除錯區塊（Auto Hold、語音按鈕、TDX 路況卡照舊）\n'
    '・直向道路畫面：雷達點、前車目標（信心度）、方向燈 / 盲點、轉向角 / 橫向加速度（sunnypilot 樣式）；'
    '畫面中央用 comma 警示框樣式顯示目前最嚴重的 onroadEvent\n'
    '・直向下方：裝置狀態橫條圖（CPU 溫度 / 110°C、RAM、風扇、磁碟剩餘）在除錯區塊上方\n'
    '・橫向：不顯示\n'
    '・直向、橫向都不使用 3D 道路畫面（關掉專業模式後恢復原本設定）\n'
    '・除錯區塊右上角「分享」：把完整報告（含錯誤 traceback）用系統分享送出\n\n'
    '【錯誤】\n'
    '・comma 端任何程序的錯誤（含程序崩潰的 traceback）、程序異常停止（例如 segfault），dp / sp 都收得到\n'
    '・只收得到連線中發生的；App 關閉才清空，重新連線不清\n\n'
    '【顯示】\n'
    '・對時 RTT、各項資料的端到端延遲（comma 發出 → 手機收到，p50 / p95 / 最大）\n'
    '・comma 端每項資料實際送出的頻寬、壅塞與略過次數\n'
    '・手機端各通道、影像的接收頻寬與丟幀\n'
    '・雷達點雲俯視圖 0–120 m（虛線 = 相機融合用的 45 m 範圍）\n\n'
    '【說明】\n'
    '・除錯通道不排序、不重傳，掉了就丟，不會拖慢原本的畫面；相機融合仍只用主通道的 45 m 點雲。\n'
    '・需要 comma 端 webrtcd 支援（dplcc、dp0111pre、Candy test 已更新）；未更新時面板會顯示「comma 未回應」，其他功能不受影響。\n'
    '・開關立即生效，不需重新連線。\n'
    '・每 10 秒在 log 記一筆「debug 10s」摘要。';

const _helpTestMode = '開發測試用：設定畫面顯示全部選項。\n\n'
    '【選項】\n'
    '・自動煞車維持按鈕／提示音（平常只有 comma 回報支援的車款才顯示）\n'
    '・亮度跟隨系統（平常只有支援的手機才顯示）\n'
    '・國道車速驟降提醒（平常要先開 TDX 路況）\n'
    '・OP 設定網頁（平常要先找到 comma）\n'
    '・TDX 測試模式、重播測試（顯示在測試模式下方）\n'
    '・3D 道路畫面的效能測試\n\n'
    '【注意】\n'
    '・只影響設定畫面的顯示，不會讓不支援的功能在車上生效\n'
    '・測試完請關閉';
const _helpAbout = 'opview 是 openpilot 的手機顯示 App，原始碼公開，依原作者的授權條款散布。\n\n'
    '【版權】\n'
    '・opview：Copyright (c) 2026, Rick Lan（github.com/efinilan/opview）\n'
    '・本分支的修改同樣依原授權散布，保留原有版權聲明\n\n'
    '【開源授權】\n'
    '・opview：非商業用途授權；可使用、複製、修改、散布，但必須保留版權聲明與授權條款，未經書面同意不得商業使用\n'
    '・openpilot（設計參考）：MIT License，Copyright (c) 2018 comma.ai\n'
    '・flutter_webrtc 1.3.0：MIT License\n'
    '・影像辨識模型 EfficientDet-Lite0（Google MediaPipe）、EfficientDet-Lite1（Google Coral test_data，移除後處理）、LiteRT（Google）：Apache License 2.0\n'
    '・追蹤器參考 sunnypilot-carrot-cockpit-tw v0.6.5：MIT License\n'
    '・停車資料：交通部 TDX；新北市、新竹市政府開放資料（政府資料開放授權條款第 1 版）\n\n'
    '【注意】\n'
    '・按「開源授權」查看全部套件的授權全文\n'
    '・opview 不是 comma.ai 官方產品；畫面資訊僅供參考，駕駛責任仍在駕駛人';
const _helpTdxTestMode = '開啟停車設定並進入測試模式，可選 10 公里搜尋半徑與執行各縣市端點測試。\n\n'
    '【注意】\n'
    '・會消耗 TDX API 額度\n'
    '・測試模式只在這次開啟的停車設定有效，關閉設定視窗後恢復一般模式';
const _helpAutoHoldSound = 'comma 的自動煞車維持開始煞住車（進入「煞車保持中」）時，手機播一次提示音，按「試聽」可以先聽聽看。\n\n'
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

const _helpOsmLog = '「動態E2E模式-OSM判定」每次執行都會記錄判斷過程，可分享給開發者分析切換時機。\n\n'
    '【內容】\n'
    '・每 0.5 秒：GPS、車速、比對到的道路、前方號誌距離、送出的指令\n'
    '・每張相機辨識的號誌框與路口判定\n\n'
    '【分享】\n'
    '・按「分享 OSM 記錄」勾選要分享的幾次（預設最新一次），打包成一個 zip\n'
    '・同時存一份到「下載/opview/」（只留 3 天內的）\n'
    '・正在記錄中的那一次也能分享（到按下為止的內容）\n\n'
    '【注意】\n'
    '・手機只保留最近 3 天（開 App 時自動清掉更舊的）\n'
    '・zip 裡每次一個檔，檔名就是開始時間（例 20261216-113000.jsonl），可直接貼給 AI\n'
    '・記錄含行車 GPS 位置，分享前請留意對象';

/// 分享 OSM 判定記錄：列出所有記錄（新的在前、預設勾最新一次）→ 打包 zip 分享
Future<void> _shareOsmLogs(BuildContext context) async {
  _osmLogResult.value = '讀取記錄中…';
  final list = await OsmExpLog.sessions();
  if (!context.mounted) return;
  if (list.isEmpty) {
    _osmLogResult.value = '還沒有記錄（開啟「動態E2E模式-OSM判定」連上 comma 後開始記錄）';
    return;
  }
  _osmLogResult.value = null;
  final picked = await showDialog<List<OsmLogSession>>(context: context, builder: (ctx) {
    final sel = <String>{list.first.name};
    return StatefulBuilder(builder: (ctx, setState) => AlertDialog(
      title: const Text('分享 OSM 記錄'),
      contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      content: SizedBox(width: 360, child: ListView(shrinkWrap: true, children: [
        for (final x in list)
          CheckboxListTile(
            dense: true,
            value: sel.contains(x.name),
            title: Text(x.label),
            subtitle: Text(x.active ? '${x.sizeText}・記錄中' : x.sizeText),
            onChanged: (v) => setState(() => v == true ? sel.add(x.name) : sel.remove(x.name)),
          ),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
        FilledButton(
          onPressed: sel.isEmpty ? null
              : () => Navigator.of(ctx).pop([for (final x in list) if (sel.contains(x.name)) x]),
          child: Text(sel.length <= 1 ? '分享' : '分享 ${sel.length} 次'),
        ),
      ],
    ));
  });
  if (picked == null || picked.isEmpty) return;
  _osmLogResult.value = '打包中…';
  _osmLogResult.value = await OsmExpLog.instance.share(picked);
}

/// 「關於 opview」連點三下計數
final _aboutTaps = TripleTap();

/// 分組標題（子頁裡的小標題）；[warn] = 駕駛輔助頁的警示色
class _Section extends StatelessWidget {
  final String title;
  final bool warn;
  const _Section(this.title, {this.warn = false});
  @override
  Widget build(BuildContext context) {
    // 簡約樣式：原本的小標題＋右側橫線
    if (OpStyle.isSimple) {
      final c = warn ? assistWarnColor() : Theme.of(context).colorScheme.primary;
      return Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
        child: Row(children: [
          Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c, letterSpacing: .5)),
          const SizedBox(width: 8),
          const Expanded(child: Divider(height: 1)),
        ]),
      );
    }
    final c = warn ? assistWarnColor() : OpLook.of(UiPalette.current).statusDot;
    // 質感樣式（2026-12-13 跟主畫面一致）：小標題放在面板上方，字距拉開，不再畫橫線
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 18, 0, 8),
      child: Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c, letterSpacing: 2.5)),
    );
  }
}

/// 同一子頁分上下兩層時的層標題（2026-12-25 依使用者：「當啟動或離開APP時」分「啟動 App 時」「離開 App 時」兩層）。
/// 比小標題大一級（名稱 17、粗體、主色、左側圖示），左緣對齊小標題；下層上方一條和面板同寬的分隔線把兩層隔開。
/// 繼承 [_Section]：分組時一樣把前後切成不同面板，層裡面照常用小標題分組。
class _Layer extends _Section {
  final IconData icon;
  final bool first;
  const _Layer(super.title, this.icon, {this.first = false});
  @override
  Widget build(BuildContext context) {
    final c = OpStyle.isSimple ? Theme.of(context).colorScheme.primary : OpLook.of(UiPalette.current).statusDot;
    // 層標題和小標題同一條左緣（簡約 4、質感 6），分隔線和面板同寬
    final left = OpStyle.isSimple ? 4.0 : 6.0;
    final head = Padding(
      padding: EdgeInsets.only(left: left),
      child: Row(children: [
        Icon(icon, size: 20, color: c),
        const SizedBox(width: 8),
        Text(title, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c, letterSpacing: 1)),
      ]));
    // 上層：標題下面直接是面板（下距 10）；下層：分隔線＋標題，下面接小標題（小標題自己有上距，這裡不再加）
    return Padding(
      padding: EdgeInsets.fromLTRB(0, first ? 10 : 26, 0, first ? 10 : 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!first) ...[
          Divider(height: 2, thickness: 2, color: c.withValues(alpha: .45)),
          const SizedBox(height: 20),
        ],
        head,
      ]),
    );
  }
}

/// 駕駛輔助（會控制車）的警示色（2026-12-10）：固定琥珀色，不跟介面配色；
/// 「香檳金」主色本身接近琥珀，改用橘紅，才和其他頁分得出來
Color assistWarnColor() =>
    UiPalette.current.id == 'gold' ? const Color(0xFFFF8A3D) : const Color(0xFFFFAF03);

/// 一個選項：圖示｜名稱（＋狀態）｜控制項（開關、目前的值 ›）。
/// 點整行 = 切換開關或開啟選擇；**長按 = 說明**（2026-12-10 拿掉每列的 ⓘ，子頁右上角「？」列出本頁說明）。
/// 列的幾何（v2.0.12 依實機截圖整理）：圖示欄 32、附屬選項縮排 20（2026-12-10 起左側加一條主色細線串起同一組）。
const double _iconW = 32, _indentW = 20;

class _Opt extends StatelessWidget {
  final Widget? icon;
  final String title;
  /// 一行即時狀態（例如 TDX 連線狀態、尚未設定）；說明文字請放 [help]
  final String? status;
  final Color? statusColor;
  final String? help;
  final Widget? control;
  /// 較寬的控制項（多個按鈕、輸入框、滑桿）放在名稱下面一行，避免窄螢幕把名稱擠扁
  final Widget? below;
  final VoidCallback? onTap;
  final bool indent;
  /// 字級（簡約樣式主頁分類列放大用：大項 19、說明 14）
  final double titleSize;
  final double statusSize;
  const _Opt({this.icon, required this.title, this.status, this.statusColor, this.help, this.control,
      this.below, this.onTap, this.indent = false, this.titleSize = 15, this.statusSize = 12});

  @override
  Widget build(BuildContext context) {
    final row = ConstrainedBox(constraints: const BoxConstraints(minHeight: 48), child: Row(children: [
      SizedBox(width: _iconW, child: icon == null ? null : IconTheme.merge(
          data: const IconThemeData(size: 22), child: icon!)),
      Expanded(child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontSize: titleSize)),
          if (status != null && status!.isNotEmpty)
            Text(status!, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: _muted.copyWith(fontSize: statusSize, color: statusColor)),
        ]))),
      if (control != null) control!,
    ]));
    final body = below == null ? row : Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      row,
      Padding(padding: const EdgeInsets.only(left: _iconW, bottom: 4),
        child: Align(alignment: Alignment.centerLeft, child: below)),
    ]);
    final tappable = onTap == null && help == null ? body : InkWell(
      onTap: onTap,
      onLongPress: help == null ? null : () => showHelpDialog(context, title, help!),
      borderRadius: BorderRadius.circular(8), child: body);
    if (!indent) return tappable;
    // 附屬選項：縮排＋左側主色細線（上下相鄰的附屬選項連成一條）
    return Container(
      margin: const EdgeInsets.only(left: _indentW - 10),
      padding: const EdgeInsets.only(left: 8),
      decoration: BoxDecoration(border: Border(left: BorderSide(
          color: Theme.of(context).colorScheme.primary.withValues(alpha: .55), width: 2))),
      child: tappable);
  }
}

/// 目前的值＋ ›（主色），放在選項右邊（2026-12-10：取代下拉選單）
class _Value extends StatelessWidget {
  final String text;
  const _Value(this.text);
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme.primary;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      ConstrainedBox(constraints: const BoxConstraints(maxWidth: 150),
        child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: c))),
      Icon(Icons.chevron_right, size: 20, color: c),
    ]);
  }
}

/// 從清單選一個（點選項右邊的值時跳出）；回傳 null = 取消
Future<T?> _pickOne<T>(BuildContext context, String title, T current, List<(T, String)> options) =>
    showDialog<T>(context: context, builder: (ctx) => SimpleDialog(
      title: Text(title),
      children: [
        for (final (v, label) in options)
          ListTile(
            dense: true,
            leading: Icon(v == current ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                color: v == current ? Theme.of(ctx).colorScheme.primary : null),
            title: Text(label),
            onTap: () => Navigator.pop(ctx, v),
          ),
      ],
    ));

/// 選擇型選項：右邊顯示目前的值（[short] 可給較短的文字），點了跳出清單
_Opt _choice<T>(BuildContext context, {Widget? icon, required String title, String? status, Color? statusColor,
    String? help, required T value, required List<(T, String)> options, String Function(T)? short,
    required ValueChanged<T> onChanged, bool indent = false, Widget? below}) {
  final label = short?.call(value) ??
      options.firstWhere((o) => o.$1 == value, orElse: () => (value, '$value')).$2;
  return _Opt(icon: icon, title: title, status: status, statusColor: statusColor, help: help, indent: indent,
    below: below, control: _Value(label),
    onTap: () async {
      final v = await _pickOne<T>(context, title, value, options);
      if (v != null && v != value) onChanged(v);
    });
}

/// 語音助理頁（2026-11-24；2026-12-10 改版：金鑰移到「帳號與工具」、說話速度移到「行車提醒」、拿掉「試說一句」）
class _GeminiPage extends StatefulWidget {
  final VoidCallback onOpenKeys;
  const _GeminiPage({required this.onOpenKeys});
  @override
  State<_GeminiPage> createState() => _GeminiPageState();
}

class _GeminiPageState extends State<_GeminiPage> {
  final _modelCtl = TextEditingController();
  GeminiConfig get cfg => GeminiConfig.instance;

  @override
  void initState() {
    super.initState();
    _modelCtl.text = cfg.model;
    cfg.load().then((_) { if (mounted) _modelCtl.text = cfg.model; });
  }

  @override
  void dispose() {
    _modelCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: cfg, builder: (context, _) {
    final on = cfg.enabled;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      // 底下的說明 2026-12-11 依使用者拿掉（長按或右上角「？」看說明）
      _Opt(icon: const Icon(Icons.mic_none, color: Color(0xFF4FC3F7)), title: 'Gemini 語音助理',
        help: helpGeminiAssistant,
        control: _compactSwitch(on, (v) => setGeminiAssistant(context, v)), onTap: () => setGeminiAssistant(context, !on)),
      if (on && !cfg.hasKey)
        _Opt(icon: const Icon(Icons.vpn_key_outlined, color: _warnColor), indent: true, title: '設定 Gemini 金鑰',
          status: '未設定：只能用手機內建的指令', statusColor: _warnColor, help: helpGeminiKey,
          control: const Icon(Icons.chevron_right), onTap: widget.onOpenKeys),
      if (on) ...[
        const _Section('模型'),
        // 模型：下拉選常用的，也可以自己輸入
        _Opt(icon: const Icon(Icons.psychology_outlined), title: 'Gemini 模型', help: helpGeminiModel,
          below: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 340), child: Row(children: [
            Expanded(child: TextField(controller: _modelCtl, autocorrect: false,
              decoration: const InputDecoration(isDense: true),
              // 邊打邊存（空白不存，避免打字途中被改回預設）
              onChanged: (v) { if (v.trim().isNotEmpty) cfg.setModel(v); },
              onSubmitted: cfg.setModel)),
            PopupMenuButton<String>(icon: const Icon(Icons.arrow_drop_down), tooltip: '選擇模型',
              onSelected: (m) { _modelCtl.text = m; cfg.setModel(m); },
              itemBuilder: (_) => [for (final m in geminiModelChoices) PopupMenuItem(value: m, child: Text(m))]),
          ]))),
        _switch(icon: const Icon(Icons.alt_route), title: '失敗時自動換模型',
          status: '額度用完或伺服器忙碌時改用其他模型',
          help: helpGeminiQuota, value: cfg.autoFallback, onChanged: cfg.setAutoFallback),
        const _Section('錄影'),
        _choice<int>(context, icon: const Icon(Icons.videocam_outlined), title: '錄影上限',
          status: '沒說秒數時自動停止', value: cfg.recordLimitSec,
          options: [for (final s in recordLimitChoices) (s, '${s ~/ 60} 分鐘')],
          onChanged: cfg.setRecordLimit),
        // 錄影查詢（v2.0.16）：語音錄影存的檔案，部分手機相簿不好找
        _Opt(icon: const Icon(Icons.video_library_outlined), title: '錄影查詢',
          status: '語音錄影存的檔案：點一下播放、長按刪除',
          control: const Icon(Icons.chevron_right),
          onTap: () => CapturesPage.open(context, CaptureKind.video)),
      ],
    ]);
  });
}

/// 開關語音助理：開啟時順便要通知權限（Android 13+，錄影完成通知用；只問一次）
/// iOS 第一次開啟先說明會送出哪些資料、送給誰，同意才開（App Review Guidelines 5.1.2）
Future<void> setGeminiAssistant(BuildContext context, bool v) async {
  if (v && isIosApp && !await askAssistantConsent(context)) return;
  GeminiConfig.instance.setEnabled(v);
  if (v) askCaptureNotifyPermission();
}

/// Gemini 金鑰（「帳號與工具」頁）：已設定時只有「更換」；沒設定或按了更換才顯示輸入框
class _GeminiKeyOpt extends StatefulWidget {
  const _GeminiKeyOpt();
  @override
  State<_GeminiKeyOpt> createState() => _GeminiKeyOptState();
}

class _GeminiKeyOptState extends State<_GeminiKeyOpt> {
  final _keyCtl = TextEditingController();
  bool _showKey = false;
  bool _editKey = false;
  String? _result;
  GeminiConfig get cfg => GeminiConfig.instance;

  @override
  void dispose() {
    _keyCtl.dispose();
    super.dispose();
  }

  Future<void> _saveKey() async {
    final k = _keyCtl.text.trim();
    if (k.isEmpty) return;
    await cfg.setApiKey(k);
    _keyCtl.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    if (mounted) setState(() { _editKey = false; _result = '金鑰已儲存'; });
  }

  Future<void> _clearKey() async {
    await cfg.setApiKey('');
    if (mounted) setState(() { _editKey = false; _result = '金鑰已清除'; });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: cfg, builder: (context, _) {
    final editing = _editKey || !cfg.hasKey;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Opt(icon: Icon(Icons.vpn_key_outlined, color: cfg.hasKey ? null : _warnColor),
        title: 'Gemini 金鑰', help: helpGeminiKey,
        status: cfg.hasKey ? '已設定｜語音助理用' : '未設定：語音助理只能用手機內建的指令',
        statusColor: cfg.hasKey ? null : _warnColor,
        control: editing ? null : TextButton(onPressed: () => setState(() => _editKey = true), child: const Text('更換')),
        below: !editing ? null : ConstrainedBox(constraints: const BoxConstraints(maxWidth: 340),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              controller: _keyCtl, obscureText: !_showKey, autocorrect: false, enableSuggestions: false,
              decoration: InputDecoration(isDense: true, hintText: '貼上 AI Studio 的 API 金鑰',
                suffixIcon: IconButton(icon: Icon(_showKey ? Icons.visibility_off : Icons.visibility, size: 20),
                  onPressed: () => setState(() => _showKey = !_showKey))),
              onSubmitted: (_) => _saveKey()),
            Row(mainAxisSize: MainAxisSize.min, children: [
              TextButton(onPressed: _saveKey, child: const Text('儲存')),
              TextButton(onPressed: () => system.openUrl('https://aistudio.google.com/apikey'), child: const Text('申請金鑰')),
              if (cfg.hasKey) ...[
                TextButton(onPressed: _clearKey, child: const Text('清除')),
                TextButton(onPressed: () => setState(() { _editKey = false; _keyCtl.clear(); }), child: const Text('取消')),
              ],
            ]),
          ]))),
      if (_result != null) _resultLine(_result!),
    ]);
  });
}

/// 選項下方的一行結果（試聽結果、最近一次播報）：對齊上一列的名稱，最多兩行（v2.0.12 排版整理）
Widget _resultLine(String text, {bool indent = false}) => Padding(
  padding: EdgeInsets.only(left: (indent ? _indentW : 0) + _iconW, right: 8, bottom: 6),
  child: Text(text, style: _muted, maxLines: 2, overflow: TextOverflow.ellipsis));

/// 專業模式子項目的開關（縮排）
_Opt _proSwitch(ViewerSettings s, String key, IconData icon, String title, bool value, {String? status}) =>
    _switch(icon: Icon(icon), indent: true, title: title, status: status, value: value,
        onChanged: (v) => s.setPro(key, v));

/// 開關選項（點整行也會切換）
_Opt _switch({Widget? icon, required String title, String? status, Color? statusColor, String? help,
    required bool value, required ValueChanged<bool> onChanged, bool indent = false}) =>
  _Opt(icon: icon, title: title, status: status, statusColor: statusColor, help: help, indent: indent,
    control: _compactSwitch(value, onChanged), onTap: () => onChanged(!value));

/// 開關：不另外加觸控邊距（整列都可以點），省下寬度給名稱
Widget _compactSwitch(bool value, ValueChanged<bool> onChanged) =>
    Switch(value: value, onChanged: onChanged, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap);

/// 設定的子頁（2026-12-10 改版：主頁＋8 個子頁）
enum SettingsPage {
  display('行車畫面', Icons.dashboard_outlined),
  alerts('行車提醒', Icons.notifications_active_outlined),
  assist(osmControlAllowed ? '駕駛輔助（會控制車）' : '駕駛輔助', Icons.directions_car_filled_outlined),
  traffic('路況與停車', Icons.traffic_outlined),
  leaveApp('當啟動或離開APP時', Icons.open_in_new),
  assistant('AI 語音助理', Icons.mic_none),
  notify('Line通知顯示', Icons.chat_bubble_outline),
  tools('帳號與工具', Icons.build_outlined);

  final String title;
  final IconData icon;
  const SettingsPage(this.title, this.icon);
}

/// 子頁右上角「？」的開頭說明（點了列出本頁每一項的說明）
const _pageIntro = <SettingsPage, String>{
  SettingsPage.display: '行車畫面的版面、亮度與 3D 道路畫面。',
  SettingsPage.alerts: '行駛中與停等時的提醒，以及提醒用的聲音。',
  SettingsPage.assist: osmControlAllowed ? '這一頁的功能會改變 openpilot 的行為（送指令給 comma），開啟前請先看說明。'
      : '前方號誌與測速照相的提示，以及相機辨識設定。',
  SettingsPage.traffic: '交通部 TDX 路況、語音播報與附近停車場。TDX 金鑰在「帳號與工具」。',
  SettingsPage.leaveApp: '打開 App 時，以及切到導航等其他 App 時，opview 要怎麼運作。',
  SettingsPage.assistant: 'AI 語音助理（Gemini）。Gemini 金鑰在「帳號與工具」，說話速度在「行車提醒」。',
  SettingsPage.notify: '在直向資訊區顯示 LINE 訊息。',
  SettingsPage.tools: '金鑰、App 更新、OP 設定網頁、紀錄分享與關於。',
};

/// 手機顯示設定（2026-12-10 依使用者改版）
///
/// 全螢幕；主頁 = 8 個分類（副標題只寫目前狀態；2026-12-11 拿掉快速開關），
/// 點分類進子頁。子頁在同一個畫面切換（不另開 route）：系統返回鍵在子頁回主頁、在主頁關閉；
/// 道路畫面有 comma 警示時自動關閉（augmented_road_view.dart）會一起關掉子頁。
/// 每列沒有 ⓘ：長按看說明，子頁右上角「？」列出本頁說明。顏色跟隨「介面配色」，駕駛輔助固定警示色。
class ViewerSettingsDialog extends StatefulWidget {
  final ViewerSettings settings;
  /// 取得 comma IP（OP 設定網頁用）；null = 不顯示
  final String? Function()? opHost;
  /// 直接打開某一個子頁（測試、從其他地方跳過來用）
  final SettingsPage? initialPage;
  const ViewerSettingsDialog({super.key, required this.settings, this.opHost, this.initialPage});

  @override
  State<ViewerSettingsDialog> createState() => _ViewerSettingsDialogState();
}

class _ViewerSettingsDialogState extends State<ViewerSettingsDialog> {
  SettingsPage? _page;
  ViewerSettings get settings => widget.settings;
  String? Function()? get opHost => widget.opHost;

  @override
  void initState() {
    super.initState();
    _page = widget.initialPage;
    if (OfflineMap.supported) unawaited(OfflineMap.instance.load());
    // 系統導覽列維持隱藏（2026-12-11 依使用者改回）：設定頁開著時切成顯示會讓 Android 縮短整個 App 視窗，
    // 主畫面往上縮、行車畫面影像重建而卡頓。返回用左上角 ← / ✕；需要系統導覽列時從底部往上滑
  }

  void _go(SettingsPage? p) => setState(() => _page = p);

  /// TDX 語音播報的狀態列（一行）：關閉時說明內容；開啟時顯示語音片段合成狀態
  static String _tdxVoiceStatus(bool on, TdxVoiceSynth? s) {
    if (!on || s == null) return '路況事件、國道回堵';
    if (s.running) return '語音合成中 ${s.ready + s.failed} / ${s.total}';
    if (s.failed > 0) return '已合成 ${s.ready} / ${s.total}（${s.failed} 段改用即時語音）';
    return '語音已合成，之後不再合成';
  }

  /// OSM 資料狀態：build 裡不做任何非同步工作；狀態由功能啟動時或按「立即檢查更新」後填入
  static String _osmStatus() {
    final s = OsmUpdater.instance.status.value;
    return s.isEmpty ? '按「檢查更新」查看目前資料' : s;
  }

  /// 更新來源（GitHub 帳號/repo）
  static Future<void> _editOsmRepo(BuildContext context, ViewerSettings settings) async {
    final ctl = TextEditingController(text: settings.osmRepo);
    final v = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('OSM 資料更新來源'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('GitHub 公開 repo（帳號/repo）。空白 = 不自動更新。',
          style: TextStyle(fontSize: 13)),
        TextField(controller: ctl, autocorrect: false, enableSuggestions: false,
          decoration: const InputDecoration(isDense: true, hintText: tlOsmRepoDefault),
          onSubmitted: (t) => Navigator.pop(ctx, t)),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, tlOsmRepoDefault), child: const Text('還原預設')),
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
        TextButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('儲存')),
      ],
    ));
    ctl.dispose();
    if (v == null) return;
    final t = v.trim();
    if (t.isNotEmpty && !tlOsmRepoValid(t)) {
      OsmUpdater.instance.status.value = '更新來源格式不對：「$t」（要像 帳號/repo），沒有儲存';
      return;
    }
    settings.setOsmRepo(t);
  }

  /// App 更新（帳號與工具）：檢查 → 下載並安裝（進度）→ 系統安裝畫面
  Widget _updateOpt() {
    if (isIosApp) {
      final v = AppUpdater.instance.currentVersion;
      return _Opt(icon: const Icon(Icons.system_update_outlined), title: 'App 更新', help: _helpUpdateIos,
        status: '${v.isEmpty ? '' : '目前 v$v｜'}iPhone 要用電腦重新安裝新版 IPA');
    }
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
        status = (p == null ? '下載中…' : '下載中 ${(p * 100).round()}%') +
            (st.message != null ? '｜${st.message}' : '｜可切到其他 App');
      case UpdatePhase.installing: status = st.message ?? '開啟安裝畫面…';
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
        // 自動檢查更新（v2.0.16）：有新版時畫面上方提醒（行車中不顯示）
        Row(children: [
          const Expanded(child: Text('自動檢查更新，有新版就提醒', style: TextStyle(fontSize: 13))),
          Switch(value: up.autoCheckEnabled.value, onChanged: (v) => up.setAutoCheck(v)),
        ]),
        if (info != null && info.notes.isNotEmpty && st.phase != UpdatePhase.upToDate)
          Padding(padding: const EdgeInsets.only(top: 4),
            child: Text(info.notes.length > 400 ? '${info.notes.substring(0, 400)}…' : info.notes, style: _muted)),
      ]));
  }

  /// 離線地圖的地區（點了開地區清單：下載 / 更新 / 刪除，map_regions.dart）
  Widget _mapDataOpt() {
    final st = OfflineMap.instance.state.value;
    final status = st.busy ? '下載中 ${st.percent}%，請留在 opview'
        : !st.ready ? '尚未下載，點這裡選擇地區'
        : st.installed.map((r) => r.fullZh).join('、');
    return _Opt(indent: true, title: '地圖地區', status: status,
      statusColor: st.ready || st.busy ? null : _warnColor,
      control: const Icon(Icons.chevron_right), onTap: () => unawaited(showMapRegions(context)));
  }

  static String _layoutLabel(ViewerLayout l) => switch (l) {
    ViewerLayout.dashboard => '儀表介面',
    ViewerLayout.classic => '原版介面',
    ViewerLayout.detailed => '儀表介面＋資訊框',
  };

  // iOS 版只有 CPU（OpviewDetector.swift）
  static List<(String, String)> get _accelOptions => isIosApp ? const <(String, String)>[('auto', '自動（CPU）')] : const <(String, String)>[
    ('auto', '自動（最佳配置）'), ('npu', 'NPU'), ('gpu', 'GPU'), ('cpu', 'CPU')];
  static const _osmDistOptions = <(String, String)>[
    // 2026-12-24 依使用者：只列距離，延遲距離與長的上限放在問號說明
    ('short', '短（40～160 m）'), ('mid', '中（50～170 m，預設）'), ('long', '長（依車速計算）')];
  static const _osmCameraOptions = <(String, String)>[
    ('off', '關'), ('fast', '國道 / 快速道路（預設）'), ('all', '所有道路')];
  static const _osmCameraTolOptions = <(int, String)>[
    (camTolOff, '關閉（僅語音通知）'), (0, '0 km/h（超過速限就切，預設）'), (5, '+5 km/h（超過速限 5 才切）'),
    (10, '+10 km/h（超過速限 10 才切）'), (15, '+15 km/h（超過速限 15 才切）')];
  static const _osmCurveDistOptions = <(String, String)>[
    // 2026-12-24 依使用者：只列距離，預留比例與延遲距離放在問號說明
    ('off', '關閉（預設）'), ('short', '短（最多 240 m）'), ('mid', '中（最多 400 m）'), ('long', '長（最多 600 m）')];

  // ───────────── 主頁 ─────────────

  /// 各分類的一行狀態摘要（只寫目前狀態）；回傳 (文字, 是否警示)
  (String, bool) _summary(SettingsPage p, bool showAutoHold) {
    final cfg = GeminiConfig.instance;
    String onOff(bool v) => v ? '開' : '關';
    switch (p) {
      case SettingsPage.display:
        return ('${_layoutLabel(settings.layout)}・彩虹${onOff(settings.rainbowPath)}・3D ${onOff(settings.objectDetection)}', false);
      case SettingsPage.alerts:
        final n = [
          settings.proximityAlert, settings.disengageAlert, settings.leadDepartAlert,
          settings.greenLightAlert, settings.standstillTimer,
          if (showAutoHold) settings.autoHoldSound != AutoHoldSoundMode.mute,
        ].where((x) => x).length;
        return ('$n 項開啟・${alertSoundLabel(settings.alertSound)}', false);
      case SettingsPage.assist:
        final accel = settings.detectorAccel == 'auto' ? '自動' : settings.detectorAccel.toUpperCase();
        return (settings.osmExp
            ? !settings.osmSignalMode.enabled ? 'OSM 判定開・路口號誌關・辨識 $accel'
                : 'OSM 判定開・${settings.osmSignalMode.short}・距離 ${_osmDistShort(settings.osmEnterDist)}・辨識 $accel'
            : 'OSM 判定關・辨識 $accel', false);
      case SettingsPage.traffic:
        if (!ParkingConfig.instance.hasCredentials) return ('尚未設定 TDX 金鑰', true);
        return ('TDX ${onOff(settings.tdx)}・停車場 '
            '${ParkingConfig.instance.enabled ? '${ParkingConfig.instance.radius} m' : '關'}', false);
      case SettingsPage.leaveApp:
        if (settings.floatWindow && FloatWindow.instance.permitted.value == false) {
          return ('懸浮窗尚未允許顯示在其他應用程式上層', true);
        }
        final on = [
          if (settings.autoEnterOpview) '自動進入 opview',
          if (settings.autoFullscreen) '自動全螢幕',
          if (settings.floatWindow) '懸浮窗',
          if (settings.backgroundRun) '背景執行',
        ];
        return (on.isNotEmpty ? on.join('・') : isIosApp ? '自動進入、背景執行都關閉' : '自動進入、懸浮窗、背景執行都關閉', false);
      case SettingsPage.assistant:
        if (cfg.enabled && !cfg.hasKey) return ('開・尚未設定 Gemini 金鑰', true);
        return (cfg.enabled ? '開・${cfg.model}' : '關', false);
      case SettingsPage.notify:
        return ('LINE ${onOff(settings.lineNotify)}', false);
      case SettingsPage.tools:
        final keys = (ParkingConfig.instance.hasCredentials ? 1 : 0) + (cfg.hasKey ? 1 : 0);
        final up = AppUpdater.instance.state.value.phase == UpdatePhase.available;
        return ('金鑰 $keys/2${up ? '・有新版' : ''}', false);
    }
  }

  static String _osmDistShort(String v) => switch (v) { 'short' => '短', 'long' => '長', _ => '中' };

  Widget _mainPage(BuildContext context, bool showAutoHold) {
    final warn = assistWarnColor();
    // iOS 不能讀 LINE 通知：不列這一頁
    final pages = [for (final p in SettingsPage.values) if (!isIosApp || p != SettingsPage.notify) p];
    // 主頁只有 8 個分類（2026-12-11 依使用者拿掉「常用」快速開關與標籤）
    // 簡約樣式：原本的清單列（名稱 19、狀態 14）
    if (OpStyle.isSimple) {
      // 簡約樣式（2026-12-13 跟簡約主畫面一致）：分類放在主畫面同款圓角卡片裡，圖示用主畫面按鈕的顏色
      final pal = UiPalette.current;
      return ListView(key: const PageStorageKey('settings-main'), padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: [
        _simpleCard(Column(children: [
          for (var i = 0; i < pages.length; i++)
            Builder(builder: (context) {
              final p = pages[i];
              final (text, isWarn) = _summary(p, showAutoHold);
              final assist = p == SettingsPage.assist;
              return KeyedSubtree(key: ValueKey('settings-cat-${p.name}'), child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: _Opt(
                  icon: Icon(p.icon, color: assist ? warn : (pal.multi(i) ?? pal.home)),
                  title: p.title, status: text, statusColor: isWarn ? _warnColor : null,
                  titleSize: 19, statusSize: 14,
                  control: const Icon(Icons.chevron_right), onTap: () => _go(p))));
            }),
        ])),
      ]);
    }
    // 2026-12-13 跟主畫面一致：分類放在毛玻璃面板裡，左邊圓角方塊圖示
    return ListView(key: const PageStorageKey('settings-main'), padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      OpPanel(child: Column(children: [
        for (var i = 0; i < pages.length; i++) ...[
          if (i > 0) const OpDivider(),
          Builder(builder: (context) {
            final p = pages[i];
            final (text, isWarn) = _summary(p, showAutoHold);
            final assist = p == SettingsPage.assist;
            // key：測試與日後跳轉用
            return KeyedSubtree(key: ValueKey('settings-cat-${p.name}'), child: InkWell(
              onTap: () => _go(p),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 13, 18, 13),
                child: Row(children: [
                  OpTile(icon: p.icon, index: i, accent: assist ? warn : null),
                  const SizedBox(width: 14),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(p.title, style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w500, letterSpacing: 1.5,
                        color: assist ? warn : const Color(0xF2FFFFFF))),
                    if (text.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(text, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: OpType.mixed(size: 13, spacing: .8,
                              color: isWarn ? _warnColor : const Color(0x85FFFFFF))),
                    ],
                  ])),
                  const Icon(Icons.arrow_forward_ios_rounded, size: 15, color: Color(0x73FFFFFF)),
                ]),
              ),
            ));
          }),
        ],
      ])),
    ]);
  }

  /// 簡約樣式的卡片：簡約主畫面「車型選擇」同款（圓角 16、主畫面卡片底色）
  Widget _simpleCard(Widget child) => Container(
    padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
    decoration: BoxDecoration(color: UiPalette.current.homeTile(2), borderRadius: BorderRadius.circular(16)),
    child: child);

  /// 簡約樣式子頁：依小標題分組，每組一張卡片（小標題在卡片上方）
  List<Widget> _simpleGrouped(List<Widget> rows) {
    final out = <Widget>[];
    var group = <Widget>[];
    void flush() {
      if (group.isEmpty) return;
      out.add(_simpleCard(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: group)));
      group = <Widget>[];
    }
    for (final r in rows) {
      if (r is _Section) { flush(); out.add(r); } else { group.add(r); }
    }
    flush();
    return out;
  }

  /// 子頁：依小標題分組，每組放一個面板（小標題在面板上方）
  List<Widget> _grouped(List<Widget> rows) {
    final out = <Widget>[];
    var group = <Widget>[];
    void flush() {
      if (group.isEmpty) return;
      out.add(OpPanel(glow: false, child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: group))));
      group = <Widget>[];
    }
    for (final r in rows) {
      if (r is _Section) { flush(); out.add(r); } else { group.add(r); }
    }
    flush();
    return out;
  }

  // ───────────── 子頁 ─────────────

  List<Widget> _pageRows(BuildContext context, SettingsPage p, {required bool test, required bool showAutoHold}) {
    final classic = settings.layout == ViewerLayout.classic;
    final hasKey = ParkingConfig.instance.hasCredentials;
    switch (p) {
      // ── ① 畫面 ──
      case SettingsPage.display:
        return [
          const _Section('版面'),
          _choice<ViewerLayout>(context, icon: const Icon(Icons.dashboard_outlined), title: '介面樣式',
            help: _helpLayout, value: settings.layout,
            options: [for (final l in ViewerLayout.values) (l, _layoutLabel(l))],
            onChanged: settings.setLayout),
          _choice<LandscapeHud>(context, icon: const Icon(Icons.screen_rotation), title: '橫向 HUD',
            help: _helpLandscapeHud, value: settings.landscapeHud,
            options: [for (final h in LandscapeHud.values) if (h != LandscapeHud.split || OfflineMap.supported) (h, landscapeHudLabel(h))],
            onChanged: settings.setLandscapeHud),
          if (settings.landscapeHud == LandscapeHud.split && OfflineMap.supported)
            _choice<bool>(context, indent: true, title: '地圖位置', value: settings.splitSwapped,
              options: const [(true, '左邊'), (false, '右邊')], onChanged: settings.setSplitSwapped),
          // 介面配色：2026-11-16 移到主畫面「介面配色」按鈕（palette_picker.dart）
          _switch(icon: const Icon(Icons.speed), title: '顯示儀表卡片', help: _helpHudCard,
            value: !settings.hideHudCard, onChanged: (v) => settings.setHideHudCard(!v)),
          _switch(icon: const Icon(Icons.gradient), title: '彩虹模式', help: _helpRainbow,
            status: classic ? '原版介面不適用' : null,
            value: settings.rainbowPath, onChanged: settings.setRainbowPath),
          // 速度單位固定 km/h（2026-12-01 依使用者取消「公制 km/h」開關）
          if (system.brightnessSupported.value || test) ...[
            const _Section('亮度'),
            _switch(icon: const Icon(Icons.brightness_6_outlined), title: '亮度跟隨系統', help: _helpBrightness,
              value: settings.brightness == null, onChanged: (v) => settings.setBrightness(v ? null : .6)),
            if (settings.brightness != null)
              _Opt(indent: true, title: '亮度', control: Text('${(settings.brightness! * 100).round()}%', style: _muted),
                below: SizedBox(width: 260, child: Slider(min: .05, max: 1, value: settings.brightness!,
                  onChanged: settings.setBrightness))),
          ],
          if (OfflineMap.supported) ...[
            const _Section('離線地圖'),
            _switch(icon: const Icon(Icons.map_outlined), title: '下方顯示地圖', help: _helpMap,
              status: settings.mapEnabled && settings.debugMode ? '專業除錯模式中不顯示' : '只有直向；橫向請把「橫向 HUD」選成混合',
              value: settings.mapEnabled, onChanged: settings.setMapEnabled),
            if (settings.mapEnabled || settings.landscapeHud == LandscapeHud.split) ...[
              _choice<bool>(context, indent: true, title: '地圖方向', value: settings.mapHeadingUp,
                options: const [(true, '車頭朝上'), (false, '北方朝上')], onChanged: settings.setMapHeadingUp),
              _mapDataOpt(),
            ],
          ],
          const _Section('3D 與效能'),
          // 3D 道路畫面：辨識設定（模型、硬體、性能）和 OSM 號誌偵測共用，2026-12-10 移到「駕駛輔助」
          _switch(icon: const Icon(Icons.view_in_ar_outlined), title: '3D 道路畫面', help: _helpObjectDetection,
            status: settings.objectDetection && settings.debugMode ? '專業除錯模式中不使用'
                : !settings.objectDetection
                ? (ObjectDetectionService.instance.fallbackReason != null
                    ? '已自動關閉：${ObjectDetectionService.instance.fallbackReason}' : '辨識設定在「駕駛輔助」')
                : !ObjectDetectionService.supported ? '這個平台不支援'
                : ObjectDetectionService.instance.lastError != null ? '辨識失敗：請看記錄'
                : ObjectDetectionService.instance.running && ObjectDetectionService.instance.frames > 0
                    ? '辨識中｜${ObjectDetectionService.instance.backend}｜每張 ${ObjectDetectionService.instance.lastTotalMs} 毫秒'
                    : '辨識設定在「駕駛輔助」',
            value: settings.objectDetection, onChanged: settings.setObjectDetection),
          _switch(icon: const Icon(Icons.battery_saver_outlined), title: '降低儀表板更新頻率', help: _helpHudEvery,
            status: settings.hudEvery == 4 ? '儀表文字約每秒 5 次' : '儀表文字約每秒 20 次',
            value: settings.hudEvery == 4, onChanged: (v) => settings.setHudEvery(v ? 4 : 1)),
        ];

      // ── ② 行車提醒（原「行車提醒」＋「停等與起步」＋說話速度）──
      case SettingsPage.alerts:
        return [
          const _Section('行駛中'),
          _switch(icon: const Icon(Icons.warning_amber_rounded, color: Color(0xFFFF3B30)),
            title: '近距離警示', help: _helpProximity,
            value: settings.proximityAlert, onChanged: settings.setProximityAlert),
          _switch(icon: const Icon(Icons.pause_circle_filled_rounded, color: Color(0xFF4A90D9)),
            title: '巡航解除提示', help: _helpDisengage,
            value: settings.disengageAlert, onChanged: settings.setDisengageAlert),
          if (showAutoHold) ...[
            _choice<AutoHoldSoundMode>(context, icon: const Icon(Icons.record_voice_over_outlined, color: Color(0xFF2EAD4B)),
              title: '自動煞車維持提示音', help: _helpAutoHoldSound, value: settings.autoHoldSound,
              options: [for (final m in AutoHoldSoundMode.values) (m, autoHoldSoundLabel(m))],
              onChanged: settings.setAutoHoldSound,
              below: settings.autoHoldSound == AutoHoldSoundMode.mute ? null
                  : TextButton.icon(icon: const Icon(Icons.volume_up_outlined, size: 18), label: const Text('試聽', style: _bold),
                      onPressed: () => playAutoHoldSound(settings.autoHoldSound))),
            ValueListenableBuilder<String?>(valueListenable: lastAutoHoldSoundStatus,
              builder: (context, s, _) => s == null || settings.autoHoldSound == AutoHoldSoundMode.mute
                  ? const SizedBox.shrink()
                  : _resultLine('試聽結果：$s')),
          ],
          const _Section('停等與起步'),
          _switch(icon: stopGoSettingIcon(StopGoKind.leadDepart), title: '前車起步偵測', help: _helpLeadDepart,
            value: settings.leadDepartAlert, onChanged: settings.setLeadDepartAlert),
          _switch(icon: stopGoSettingIcon(StopGoKind.greenLight), title: '綠燈起步偵測', help: _helpGreenLight,
            value: settings.greenLightAlert, onChanged: settings.setGreenLightAlert),
          _switch(icon: stopGoSettingIcon(null), title: '車輛停等計時', help: _helpStandstill,
            value: settings.standstillTimer, onChanged: settings.setStandstillTimer),
          const _Section('聲音'),
          _choice<AlertSoundMode>(context, icon: const Icon(Icons.campaign_outlined), title: '起步提醒聲音',
            help: _helpAlertSound, value: settings.alertSound,
            options: [for (final m in AlertSoundMode.values) (m, alertSoundLabel(m))],
            onChanged: settings.setAlertSound,
            below: settings.alertSound == AlertSoundMode.mute ? null
                : TextButton.icon(icon: const Icon(Icons.volume_up_outlined, size: 18), label: const Text('試聽', style: _bold),
                    onPressed: () => playStopGoSound(StopGoKind.leadDepart, settings.alertSound))),
          // 試聽結果：例如「媒體音量 0/15（靜音…）」「手機沒有中文語音資料…」，方便現場判斷沒聲音的原因
          ValueListenableBuilder<String?>(valueListenable: lastAlertSoundStatus,
            builder: (context, s, _) => s == null || settings.alertSound == AlertSoundMode.mute
                ? const SizedBox.shrink()
                : _resultLine('試聽結果：$s')),
          // 說話速度：語音助理、起步提醒、TDX 播報共用（2026-12-10 從語音助理移來）
          ListenableBuilder(listenable: GeminiConfig.instance, builder: (context, _) =>
            _choice<double>(context, icon: const Icon(Icons.record_voice_over_outlined), title: '說話速度',
              status: 'AI 語音助理、起步提醒、TDX 播報共用', value: GeminiConfig.instance.speechRate,
              options: [for (final r in speechRateChoices) (r, speechRateLabel(r))],
              onChanged: (v) {
                GeminiConfig.instance.setSpeechRate(v);
                // 新語速要等引擎套用：稍等一下再試念
                Future<void>.delayed(const Duration(milliseconds: 300),
                    () => VoiceAssistant.instance.speak('前方一公里有事故，請減速注意', label: '試聽語速'));
              })),
        ];

      // ── ③ 駕駛輔助（會控制車，警示色）──
      case SettingsPage.assist:
        return [
          Container(
            margin: const EdgeInsets.only(top: 8, bottom: 4),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: assistWarnColor().withValues(alpha: .14),
                borderRadius: BorderRadius.circular(10)),
            child: Row(children: [
              Icon(Icons.warning_amber_rounded, size: 20, color: assistWarnColor()),
              const SizedBox(width: 8),
              Expanded(child: Text(osmControlAllowed ? '這頁的功能會改變 openpilot 的行為' : '提示僅供參考，請以現場路況為準', style: TextStyle(fontSize: 13, color: assistWarnColor()))),
            ])),
          _Section(osmControlAllowed ? '動態 E2E' : '前方提示', warn: osmControlAllowed),
          // 動態E2E模式-OSM判定（2026-12-08，預設關閉）
          _switch(icon: const Icon(Icons.alt_route), title: osmControlAllowed ? '動態E2E模式-OSM判定' : '前方號誌與測速提示',
            help: osmControlAllowed ? _helpOsmExp : _helpOsmNotice,
            status: !settings.osmExp ? null
                : OsmExpService.instance.state.value.status.isNotEmpty
                    ? OsmExpService.instance.state.value.status : '連上 comma 後運作',
            value: settings.osmExp, onChanged: settings.setOsmExp),
          if (settings.osmExp || test) ...[
            // 路口號誌 E2E 切換三選一（2026-12-23）：關閉 / 號誌、平交道、路口偵測（預設）/ 全部路口（不用相機）
            if (osmControlAllowed) _choice<OsmSignalMode>(context, indent: true, title: '路口E2E切換', help: _helpOsmSignalMode,
              value: settings.osmSignalMode, options: [for (final m in OsmSignalMode.values) (m, m.label)],
              short: (v) => v.short,
              onChanged: settings.setOsmSignalMode),
            if (osmControlAllowed && (settings.osmSignalMode.enabled || test))
            _choice<String>(context, indent: true, title: '路口E2E\n切換距離', help: _helpOsmEnterDist,
              value: settings.osmEnterDist, options: _osmDistOptions,
              short: (v) => switch (v) { 'short' => '短 40～160 m', 'long' => '長 依車速計算', _ => '中 50～170 m' },
              onChanged: settings.setOsmEnterDist),
            _choice<String>(context, indent: true, title: osmControlAllowed ? '測速照相提前 E2E' : '測速照相提示', help: osmControlAllowed ? _helpOsmCamera : _helpOsmNotice,
              value: settings.osmCamera, options: _osmCameraOptions,
              short: (v) => switch (v) { 'off' => '關', 'all' => '所有道路', _ => '國道 / 快速道路' },
              onChanged: settings.setOsmCamera),
            if (settings.osmCamera != 'off')
              _choice<int>(context, indent: true, title: '測速照相超速容許值', help: osmControlAllowed ? _helpOsmCameraTol : _helpOsmNotice,
                value: settings.osmCameraTol, options: _osmCameraTolOptions,
                short: (v) => v == camTolOff ? '關閉（僅語音）' : v == 0 ? '0 km/h' : '+$v km/h',
                onChanged: settings.setOsmCameraTol),
            if (settings.osmCamera != 'off')
              _switch(indent: true, title: '測速照相超速語音', help: osmControlAllowed ? _helpOsmCameraVoice : _helpOsmNotice,
                status: settings.osmCameraVoice ? null : osmControlAllowed && settings.osmCameraTol == camTolOff ? '靜音，且不切 E2E：不會有任何提示' : '靜音',
                value: settings.osmCameraVoice, onChanged: settings.setOsmCameraVoice),
            if (osmControlAllowed) _choice<String>(context, indent: true, title: '彎道提前 E2E 距離', help: _helpOsmCurve,
              value: settings.osmCurveDist, options: _osmCurveDistOptions,
              short: (v) => switch (v) { 'short' => '短', 'mid' => '中', 'long' => '長', _ => '關閉' },
              onChanged: settings.setOsmCurveDist),
            _Opt(indent: true, title: 'OSM 資料', help: _helpOsmData,
              status: _osmStatus(),
              below: Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                OutlinedButton.icon(icon: const Icon(Icons.sync, size: 18), label: const Text('檢查更新'),
                  onPressed: OsmUpdater.instance.busy ? null : () => OsmUpdater.instance.check(settings.osmRepo)),
                TextButton(child: const Text('更新來源'), onPressed: () => _editOsmRepo(context, settings)),
              ])),
          ],
          const _Section('相機辨識（3D 畫面與 OSM 號誌共用）', warn: true),
          _choice<String>(context, icon: const Icon(Icons.model_training), title: '辨識模型', help: _helpDetectorModel,
            value: settings.detectorModel,
            options: const [('lite0', 'Lite0（預設，最快）'), ('lite1', 'Lite1（較準、較慢）')],
            short: (v) => v == 'lite1' ? 'Lite1' : 'Lite0',
            onChanged: settings.setDetectorModel),
          _choice<String>(context, icon: const Icon(Icons.memory), title: '辨識硬體', help: _helpDetectorAccel,
            // 比速結果＋沒用上 NPU / GPU 的原因
            status: _accelStatus(), value: settings.detectorAccel, options: _accelOptions,
            short: (v) => v == 'auto' ? '自動' : v.toUpperCase(),
            onChanged: settings.setDetectorAccel),
          _choice<String>(context, icon: const Icon(Icons.speed), title: '辨識性能', help: _helpDetectorMode,
            value: settings.detectorMode,
            options: const [('ultra', '最高（推論 2 次）'), ('high', '高（推論 2 次）'),
                ('mid', '中（推論 1 次）'), ('low', '低（推論 1 次）')],
            short: (v) => switch (v) { 'ultra' => '最高', 'high' => '高', 'low' => '低', _ => '中' },
            onChanged: settings.setDetectorMode),
          // 效能測試：只在測試模式顯示（2026-12-01 依使用者）
          if (test)
            _Opt(icon: const Icon(Icons.timer_outlined), title: '效能測試', help: _helpDetectorPerf,
              status: ObjectDetectionService.instance.perfRunning ? '測試中'
                  : ObjectDetectionService.instance.lastPerfReport?.summary ?? '約 2 分鐘，不連 comma、不必開車',
              // 離線測試：不連 comma、不必開車（開新畫面；關掉設定再開）
              below: TextButton.icon(
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('開始離線測試'),
                onPressed: !ObjectDetectionService.supported || ObjectDetectionService.instance.perfRunning ? null : () {
                  final nav = Navigator.of(context);
                  nav.pop();
                  nav.push(MaterialPageRoute<void>(builder: (_) => OfflinePerfTestPage(settings: settings)));
                })),
          if (showAutoHold) ...[
            const _Section('車輛功能', warn: true),
            _switch(icon: const Icon(Icons.front_hand_rounded, color: Color(0xFF2EAD4B)), // 與按鈕「正在運作」同圖示同色
              title: '自動煞車維持按鈕', status: '僅限 TSS2 舊款油電', help: _helpAutoHold,
              value: settings.autoHoldButton, onChanged: settings.setAutoHoldButton),
          ],
        ];

      // ── ④ 路況與停車（TDX 金鑰移到「帳號與工具」）──
      case SettingsPage.traffic:
        return [
          if (!hasKey)
            _Opt(icon: const Icon(Icons.vpn_key_outlined, color: _warnColor), title: '設定 TDX 金鑰',
              status: '尚未設定：路況與停車都需要', statusColor: _warnColor, help: helpTdxKey,
              control: const Icon(Icons.chevron_right), onTap: () => showParkingSettings(context)),
          const _Section('交通部 TDX'),
          _switch(icon: const Icon(Icons.traffic_outlined), title: 'TDX 路況顯示', help: _helpTdx,
            status: settings.tdx ? TdxTrafficService.instance.status.value : null,
            value: settings.tdx, onChanged: settings.setTdx),
          // TDX 語音播報：名稱＋一行狀態、開關在右邊，按鈕（試聽、重新合成）放在下一行
          if (settings.tdx || test)
            ValueListenableBuilder<TdxVoiceSynth?>(valueListenable: tdxVoiceSynth,
              builder: (context, syn, _) => _Opt(
                icon: const Icon(Icons.record_voice_over_outlined, color: Color(0xFFF2B731)), indent: true,
                title: 'TDX 語音播報', help: _helpTdxVoice,
                status: _tdxVoiceStatus(settings.tdxVoice, syn),
                statusColor: settings.tdxVoice && syn != null && !syn.running && syn.failed > 0 ? _warnColor : null,
                control: _compactSwitch(settings.tdxVoice, settings.setTdxVoice),
                onTap: () => settings.setTdxVoice(!settings.tdxVoice),
                below: Row(mainAxisSize: MainAxisSize.min, children: [
                  TextButton.icon(icon: const Icon(Icons.volume_up_outlined, size: 18), label: const Text('試聽', style: _bold),
                    onPressed: () => playTdxVoice(tdxVoiceSampleSegments)),
                  if (settings.tdxVoice && syn != null && !syn.running)
                    TextButton.icon(icon: const Icon(Icons.refresh, size: 18), label: const Text('重新合成'),
                      onPressed: resynthTdxVoice),
                ]))),
          // 試聽 / 實際播報的最近一次結果
          if (settings.tdx || test)
            ValueListenableBuilder<String?>(valueListenable: lastTdxVoiceStatus,
              builder: (context, s, _) => s == null
                  ? const SizedBox.shrink()
                  : _resultLine('最近一次：$s', indent: true)),
          if (settings.tdx || test)
            _switch(icon: const Icon(Icons.trending_down_rounded, color: Color(0xFFF2B731)), indent: true,
              title: '國道車速驟降提醒', status: !settings.tdxDropBeep ? null : settings.tdxVoice ? '用語音播報' : '嗶一聲',
              help: _helpTdxDrop,
              value: settings.tdxDropBeep, onChanged: settings.setTdxDropBeep),
          const _Section('停車'),
          _Opt(icon: const Icon(Icons.local_parking), title: '附近停車場', help: _helpParking,
            status: ParkingConfig.instance.enabled ? '已開啟｜半徑 ${ParkingConfig.instance.radius} 公尺' : '已關閉',
            control: const Icon(Icons.chevron_right), onTap: () => showParkingSettings(context)),
          _switch(indent: true, title: '直向顯示查詢按鈕', help: _helpParkingButton,
            status: ParkingConfig.instance.enabled ? null : '附近停車場已關閉，按鈕不會出現',
            value: settings.parkingButton, onChanged: settings.setParkingButton),
        ];

      // ── ⑤ 當啟動或離開APP時（打開 App 時＋懸浮窗＋背景執行）──
      // 2026-12-25 依使用者：「打開 App 時」兩項從原「通知與啟動」移來，放最前面；
      // 再依使用者分上下兩層（層標題＋分隔線）：上層「啟動 App 時」、下層「離開 App 時」
      case SettingsPage.leaveApp:
        return [
          const _Layer('啟動 App 時', Icons.login, first: true),
          _switch(icon: const Icon(Icons.login), title: '自動進入 opview', status: '打開 App 時跳過主畫面', help: _helpAutoEnter,
            value: settings.autoEnterOpview, onChanged: settings.setAutoEnterOpview),
          _switch(icon: const Icon(Icons.fullscreen), title: '自動進入全螢幕', help: _helpAutoFullscreen,
            value: settings.autoFullscreen, onChanged: settings.setAutoFullscreen),
          const _Layer('離開 App 時', Icons.open_in_new),
          if (!isIosApp) const _Section('懸浮窗'), // iOS 不能畫在其他 App 上層
          if (!isIosApp) _switch(icon: const Icon(Icons.gps_fixed), title: '啟用懸浮窗', help: _helpFloat,
            // 只有確定未允許（查詢結果 false）才警告；還沒查到（null）照一般顯示
            status: settings.floatWindow && FloatWindow.instance.permitted.value == false
                ? '尚未允許「顯示在其他應用程式上層」' : '離開 opview 時顯示狙擊鏡',
            statusColor: settings.floatWindow && FloatWindow.instance.permitted.value == false ? _warnColor : null,
            value: settings.floatWindow, onChanged: (v) {
              settings.setFloatWindow(v);
              // 打開時：沒有權限才跳到系統設定頁，已允許就不跳
              if (v) FloatWindow.instance.requestIfNeeded();
            }),
          if (!isIosApp && settings.floatWindow) ...[
            if (FloatWindow.instance.permitted.value == false)
              _Opt(icon: const Icon(Icons.layers_outlined), indent: true, title: '顯示在其他應用程式上層',
                status: '按一下開啟系統設定，允許 opview', statusColor: _warnColor, help: _helpFloatPermission,
                onTap: FloatWindow.instance.openPermission),
            _choice<int>(context, indent: true, title: '大小', help: _helpFloatSize, value: settings.floatSize,
              options: [for (var i = 0; i < floatSizeLabels.length; i++) (i, floatSizeLabels[i])],
              onChanged: settings.setFloatSize),
            _choice<String>(context, indent: true, title: '瞄準鏡圖示', help: _helpFloatIcon, value: settings.floatIcon,
              options: floatIcons, onChanged: settings.setFloatIcon),
            _choice<int>(context, indent: true, title: '不透明度', help: _helpFloatOpacity,
              value: (settings.floatOpacity * 10).round(),
              options: [for (var i = 10; i >= 3; i--) (i, '${i * 10}%')],
              onChanged: (v) => settings.setFloatOpacity(v / 10)),
            _switch(indent: true, title: '停等計時與起步圖示',
              help: _helpFloatStopGo, value: settings.floatStopGo, onChanged: settings.setFloatStopGo),
            _switch(indent: true, title: '顯示 TDX 事件標題',
              status: settings.tdx ? null : 'TDX 路況顯示關閉中', help: _helpFloatTdx,
              value: settings.floatTdx, onChanged: settings.setFloatTdx),
          ],
          const _Section('連線'),
          // 背景執行（2026-12-10 從「啟動」移來）：懸浮窗或 OSM 判定開啟時一定保持連線，狀態列寫原因
          _switch(icon: const Icon(Icons.play_circle_outline), title: '背景執行',
            status: settings.floatWindow || settings.osmExp
                ? '${isIosApp ? '' : '懸浮窗或 '}OSM 判定開啟中：離開 App 一定保持連線'
                : '離開 App 時保留連線與語音',
            help: isIosApp ? _helpBackgroundIos : _helpBackground, value: settings.backgroundRun, onChanged: settings.setBackgroundRun),
        ];

      // ── ⑥ 語音助理 ──
      case SettingsPage.assistant:
        return [_GeminiPage(onOpenKeys: () => _go(SettingsPage.tools))];

      // ── ⑦ Line通知顯示（2026-12-25 原「通知與啟動」，只剩 LINE 通知）──
      case SettingsPage.notify:
        return [
          const _Section('通知'),
          _switch(icon: const Icon(Icons.chat_bubble_outline, color: Color(0xFF06C755)),
            title: 'LINE 通知', status: '直向畫面顯示', help: _helpLine,
            value: settings.lineNotify, onChanged: (v) async {
              settings.setLineNotify(v);
              if (v && !await hasNotificationAccess() && context.mounted) {
                await _askNotificationAccess(context);
              }
            }),
        ];

      // ── ⑧ 帳號與工具 ──
      case SettingsPage.tools:
        return [
          const _Section('金鑰'),
          _Opt(icon: Icon(Icons.vpn_key_outlined, color: hasKey ? null : _warnColor), title: 'TDX 金鑰',
            status: hasKey ? '已設定｜路況、停車共用' : '尚未設定：路況與停車都需要',
            statusColor: hasKey ? null : _warnColor, help: helpTdxKey,
            control: const Icon(Icons.chevron_right), onTap: () => showParkingSettings(context)),
          const _GeminiKeyOpt(),
          const _Section('更新與 comma'),
          _updateOpt(),
          if (opHost != null || test)
            _Opt(icon: const Icon(Icons.open_in_browser), title: 'OP 設定網頁',
              help: _helpOpSettings(opHost?.call() ?? '<comma IP>'),
              below: Wrap(spacing: 4, children: [
                OutlinedButton.icon(icon: const Icon(Icons.open_in_browser, size: 18), label: const Text('開啟 OP 設定'),
                  onPressed: () => openOpSettings(context, opHost?.call())),
                TextButton(child: const Text('輸入 IP'),
                  onPressed: () => openOpSettings(context, opHost?.call(), forceAsk: true)),
              ])),
          const _Section('紀錄（給開發者排查）'),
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
          // OSM 判定記錄（2026-12-10 依使用者）：選幾次打包成 zip 分享
          _Opt(icon: const Icon(Icons.route_outlined), title: 'OSM 判定記錄', help: _helpOsmLog,
            status: _osmLogResult.value ?? '動態E2E模式-OSM判定每次執行的判斷記錄',
            below: Wrap(spacing: 4, children: [
              OutlinedButton.icon(icon: const Icon(Icons.share, size: 18), label: const Text('分享 OSM 記錄'),
                onPressed: () => _shareOsmLogs(context)),
            ])),
          // ── 關於（v2.0.9；連點三下顯示 / 隱藏開發者選項）──
          const _Section('關於'),
          _Opt(icon: const Icon(Icons.info_outline), title: '關於 opview', help: _helpAbout,
            status: [
              if (AppUpdater.instance.currentVersion.isNotEmpty) 'v${AppUpdater.instance.currentVersion}',
              '© 2026 Rick Lan',
              if (devOptionsUnlocked.value) '開發者選項已顯示',
            ].join('｜'),
            onTap: () {
              if (_aboutTaps.tap()) devOptionsUnlocked.value = !devOptionsUnlocked.value;
            },
            below: OutlinedButton.icon(icon: const Icon(Icons.description_outlined, size: 18),
              label: const Text('開源授權'),
              onPressed: () => showOpviewLicenses(context, AppUpdater.instance.currentVersion))),
          // iOS（2026-12-29）：Apple 要求 App 裡看得到隱私說明；示範畫面讓沒有 comma 的人（含審核人員）也能看
          if (isIosApp) ...[
            _Opt(icon: const Icon(Icons.privacy_tip_outlined), title: '隱私說明', status: '用到哪些資料、送到哪裡',
              control: const Icon(Icons.chevron_right), onTap: () => showPrivacyNote(context)),
            _Opt(icon: const Icon(Icons.play_circle_outline), title: '示範畫面', status: '沒有 comma 也能看行車畫面',
              control: const Icon(Icons.chevron_right), onTap: () {
                final nav = Navigator.of(context);
                nav.pop();
                nav.push(MaterialPageRoute<void>(builder: (_) => OfflinePerfTestPage(settings: settings, demo: true)));
              }),
          ],
          // 開發者選項（2026-11-30 依使用者整理）：
          //   測試模式（開啟後多出「TDX 測試模式」「重播測試」）→ 專業模式（開啟後多出各區塊開關）
          //   專業模式開著時開發者選項一律顯示，方便關閉
          if (devOptionsUnlocked.value || test || settings.debugMode) ...[
            const _Section('開發者選項'),
            _switch(icon: Icon(Icons.science_outlined, color: test ? const Color(0xFFFF9500) : null), indent: true,
              title: '測試模式', status: test ? '顯示全部選項' : null, help: _helpTestMode,
              value: test, onChanged: settings.setTestMode),
            if (test) ...[
              _Opt(icon: const Icon(Icons.local_parking_outlined), indent: true, title: 'TDX 測試模式',
                help: _helpTdxTestMode, control: const Icon(Icons.chevron_right),
                onTap: () => showParkingSettings(context, testMode: true)),
              // 重播測試：只在測試模式顯示（2026-12-01 依使用者）
              _Opt(icon: const Icon(Icons.movie_outlined), indent: true, title: '重播測試', help: _helpReplay,
                status: '載入 openpilot 紀錄與影像重播，不必開車',
                below: TextButton.icon(
                  icon: const Icon(Icons.folder_open_rounded),
                  label: const Text('選擇重播檔'),
                  onPressed: ObjectDetectionService.instance.perfRunning ? null : () {
                    final nav = Navigator.of(context);
                    nav.pop();
                    nav.push(MaterialPageRoute<void>(builder: (_) => ReplayTestPage(settings: settings)));
                  })),
            ],
            _switch(icon: Icon(Icons.bug_report_outlined, color: settings.debugMode ? const Color(0xFFFF9500) : null), indent: true,
              title: '專業模式', status: settings.debugMode ? '只在直向顯示' : '頻寬、延遲、雷達點雲、錯誤、裝置狀態（直向）',
              help: _helpDebugMode, value: settings.debugMode, onChanged: settings.setDebugMode),
            if (settings.debugMode) ...[
              _proSwitch(settings, 'radar', Icons.radar, '雷達點', settings.proRadar, status: '道路畫面上的雷達點雲（0–120 m）'),
              if (settings.proRadar)
                _choice<String>(context, icon: const Icon(Icons.filter_alt_outlined), indent: true, title: '雷達點顯示',
                  status: '動態：絕對速度 ≥ 3.6 km/h；靜態：其餘（含停住的車）', value: settings.proRadarFilter,
                  options: const [('all', '全部'), ('moving', '只顯示動態'), ('static', '只顯示靜態')],
                  onChanged: settings.setProRadarFilter),
              _proSwitch(settings, 'leads', Icons.directions_car_outlined, '前車目標', settings.proLeads,
                  status: 'leadsV3 信心度（lead[i]NN%）'),
              _proSwitch(settings, 'signals', Icons.turn_left, '方向燈 / 盲點', settings.proSignals),
              _proSwitch(settings, 'lateral', Icons.rotate_right, '轉向角 / 橫向加速度', settings.proLateral),
              _proSwitch(settings, 'events', Icons.warning_amber_outlined, 'onroadEvents 警示', settings.proEvents,
                  status: '道路畫面中央，comma 警示框樣式'),
              _proSwitch(settings, 'accel', Icons.show_chart, '加速度趨勢圖', settings.proAccel, status: '道路畫面下方'),
              _proSwitch(settings, 'device', Icons.memory, '裝置狀態', settings.proDevice,
                  status: 'CPU 溫度、RAM、風扇、磁碟剩餘'),
              _proSwitch(settings, 'debug_block', Icons.terminal, '除錯區塊', settings.proDebugBlock,
                  status: '延遲、頻寬、錯誤、分享'),
            ],
          ],
        ];
    }
  }

  /// 子頁右上角「？」：本頁開頭說明＋每一項（有說明的）列表，點了看說明
  Future<void> _showPageHelp(BuildContext context, SettingsPage p, List<Widget> rows) {
    final items = <(String, String)>[
      for (final r in rows)
        if (r is _Opt && r.help != null) (r.title, r.help!),
      if (p == SettingsPage.assistant) ...[
        ('Gemini 語音助理', helpGeminiAssistant), ('Gemini 模型', helpGeminiModel), ('失敗時自動換模型', helpGeminiQuota)],
      if (p == SettingsPage.tools) ('Gemini 金鑰', helpGeminiKey),
      if (p == SettingsPage.traffic && (settings.tdx || settings.testMode)) ('TDX 語音播報', _helpTdxVoice),
    ];
    return showDialog<void>(context: context, builder: (ctx) => AlertDialog(
      title: Text(p.title),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      content: SizedBox(width: 400, child: ListView(shrinkWrap: true, children: [
        Text(_pageIntro[p] ?? '', style: const TextStyle(fontSize: 14)),
        const SizedBox(height: 6),
        const Text('小技巧：長按任何一項也會跳出它的說明。', style: _muted),
        const Divider(height: 18),
        for (final (title, help) in items)
          ListTile(dense: true, contentPadding: EdgeInsets.zero,
            title: Text(title), trailing: const Icon(Icons.chevron_right),
            onTap: () => showHelpDialog(ctx, title, help)),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('知道了'))],
    ));
  }

  /// 圓形毛玻璃按鈕（主畫面「介面配色」膠囊同款外框）
  Widget _roundButton(IconData icon, String tooltip, VoidCallback onTap) {
    final l = OpLook.of(UiPalette.current);
    return Center(child: Tooltip(message: tooltip, child: Material(
      color: l.pillFill, shape: CircleBorder(side: BorderSide(color: l.pillBorder, width: 1.2)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: SizedBox(width: 42, height: 42,
          child: Icon(icon, size: 20, color: l.pillIcon))))));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([settings, FloatWindow.instance.permitted, _osmLogResult, system.pipSupported,
      system.brightnessSupported, _logResult, devOptionsUnlocked, GeminiConfig.instance,
      TdxTrafficService.instance.status, OsmUpdater.instance.status, OsmExpService.instance.state,
      ParkingConfig.instance, AppUpdater.instance.state, OfflineMap.instance.state,
      AppUpdater.instance.autoCheckEnabled]),
    builder: (context, _) {
      final test = settings.testMode; // 測試模式：顯示全部選項
      // Auto Hold 選項：comma 曾回報此車支援才顯示（不支援的車款隱藏）
      final showAutoHold = settings.autoHoldSupported || test;
      final p = _page;
      final rows = p == null ? const <Widget>[] : _pageRows(context, p, test: test, showAutoHold: showAutoHold);
      final assist = p == SettingsPage.assist;
      // 字體放大最多 1.2 倍（和道路畫面的文字上限相同），否則系統字體放大時名稱欄太窄（v2.0.12）
      final mq = MediaQuery.of(context);
      return MediaQuery(
        data: mq.copyWith(textScaler: mq.textScaler.clamp(minScaleFactor: 1.0, maxScaleFactor: 1.2)),
        child: PopScope(
          // 子頁按返回 = 回主頁；主頁按返回 = 關閉設定
          canPop: p == null,
          onPopInvokedWithResult: (didPop, _) { if (!didPop) _go(null); },
          child: OpStyle.isSimple
            // 簡約樣式：原本的全螢幕設定頁（一般標題列、清單不分面板）
            ? Dialog.fullscreen(backgroundColor: UiPalette.current.homeBg ?? Colors.black, child: Scaffold(
                // 簡約樣式（2026-12-13 跟簡約主畫面一致）：主畫面同款底色，標題列不另外畫灰底
                backgroundColor: UiPalette.current.homeBg ?? Colors.black,
                appBar: AppBar(
                  backgroundColor: UiPalette.current.homeBg ?? Colors.black,
                  surfaceTintColor: Colors.transparent, scrolledUnderElevation: 0,
                  titleSpacing: 0,
                  leading: p == null
                      ? IconButton(tooltip: '關閉', icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context))
                      : IconButton(tooltip: '返回', icon: const Icon(Icons.arrow_back), onPressed: () => _go(null)),
                  title: Row(children: [
                    if (assist) ...[Icon(Icons.directions_car_filled_outlined, color: assistWarnColor()), const SizedBox(width: 8)],
                    Flexible(child: Text(p?.title ?? '手機顯示設定', overflow: TextOverflow.ellipsis,
                        style: assist ? TextStyle(color: assistWarnColor()) : null)),
                  ]),
                  actions: [
                    if (p != null)
                      IconButton(tooltip: '本頁說明', icon: const Icon(Icons.help_outline),
                        onPressed: () => _showPageHelp(context, p, rows)),
                  ],
                ),
                body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560),
                  child: p == null
                      ? _mainPage(context, showAutoHold)
                      : ListView(key: PageStorageKey('settings-${p.name}'),
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: _simpleGrouped(rows)))),
              ))
            // 質感樣式（2026-12-13 跟主畫面一致）：同款漸層底、透明標題列、圓形毛玻璃返回鍵
            : Dialog.fullscreen(backgroundColor: OpLook.of(UiPalette.current).bgTop,
              child: OpBackground(child: Scaffold(
              backgroundColor: Colors.transparent,
              appBar: AppBar(
                backgroundColor: Colors.transparent, surfaceTintColor: Colors.transparent,
                scrolledUnderElevation: 0, elevation: 0,
                titleSpacing: 4, toolbarHeight: 64,
                leading: Padding(padding: const EdgeInsets.only(left: 10),
                  child: _roundButton(p == null ? Icons.close : Icons.arrow_back_ios_new_rounded,
                      p == null ? '關閉' : '返回', p == null ? () => Navigator.pop(context) : () => _go(null))),
                leadingWidth: 62,
                title: Row(children: [
                  if (assist) ...[Icon(Icons.directions_car_filled_outlined, color: assistWarnColor()), const SizedBox(width: 8)],
                  Flexible(child: Text(p?.title ?? '手機顯示設定', overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, letterSpacing: 3,
                          color: assist ? assistWarnColor() : Colors.white))),
                ]),
                actions: [
                  if (p != null)
                    IconButton(tooltip: '本頁說明', icon: const Icon(Icons.help_outline),
                      onPressed: () => _showPageHelp(context, p, rows)),
                ],
              ),
              body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560),
                child: p == null
                    ? _mainPage(context, showAutoHold)
                    : ListView(key: PageStorageKey('settings-${p.name}'),
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: _grouped(rows)))),
            ))),
        ),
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
