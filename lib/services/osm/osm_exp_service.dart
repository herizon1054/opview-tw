// 動態E2E模式-OSM判定（2026-12-08 第三版：運算與資料都在手機，comma 只照指令切換）
//
//   1. 手機 GPS（bestForNavigation、1 秒一次、精度 25 m 內）＋航向＋TDX 目前路段（有開 TDX 時，當路名提示），
//      比對 OSM 道路資料（tw_roads.bin.gz，osm_roads.dart）→ 在哪一條路、往哪個方向
//   2. 沿這條路往前找路口或號誌（路口號誌、行人穿越號誌、沒有號誌標記的路口；國道 motorway 上不算無號誌路口）
//      → 到號誌 / 到路口中心距離。沒有道路資料時退回直線投影法（tw_signals.bin，前方 250 m、左右 20 m）
//   3. 每 0.1 秒用車速（comma 的 vEgo；沒連上用 GPS 車速）累計里程，推算現在的距離（兩次定位之間也會更新）
//      通過路口時：新目標若是同一個路口中心就延續；否則舊目標保留到通過 10 m
//   4. 判斷（ExpDecider，osm_roads.dart）：距離 <= 進入距離（車速直線插值：40 km/h 30 m ～
//      90 km/h 150 m）→ 要 E2E，一直維持到通過 10 m（2026-12-09，原本 50 m）；
//      車速 >= 80 km/h 不要求（省道上的號誌 / 平交道 90 km/h）；都要連續 0.5 s
//   5. 指令：
//        "blended"：路口 / 號誌前 → comma 用 E2E（sunnypilot：不經 long_blend.py 混合，直接用模型 E2E 加速度）
//        null     ：其他時候（遠離路口、通過 10 m 後、手機不確定在哪一條路）→ 不介入，comma 照自己的判斷（long_blend.py / AEM）
//      每 0.5 秒（改變時立即）POST 給 comma :5088 /api/opview/exp_command：
//        {"seq", "mode", "ttl_ms": 1500, "reason", "sig_m", "center_m", "kind", "road", "src"}
//      comma 1.5 秒沒收到新指令 → 回到自己的判斷
//   上下重疊（高架 / 國道在上、一般道路在下）分不出哪一層，或旁邊有相鄰平行道路（2026-12-09 版）：
//      一律照 OSM 距離（取最近的候選路口 / 號誌）切換；車速 >= 70 km/h 時要相機確認過前方路口才切，
//      相機沒看到、車速 < 70 km/h 一樣視為前方有路口。相機不單獨決定（OSM 沒有路口就不切）；>= 80 km/h 不介入
//   2026-12-09：E2E 只對有號誌的目標（路口號誌、行人穿越號誌、平交道）；沒標號誌的路口不直接切 E2E，
//      而是開號誌偵測：相機兩次看到號誌 → 這個路口當成有號誌，照 OSM 距離切換（過路口 10 m 解除）
//   相機：(a)「上下重疊」或「相鄰平行道路」、而且任一條候選道路前方 [cameraAheadM] m 內有路口或號誌；
//      或 (b) 一般道路前方 [cameraAheadM] m 內有沒標號誌的路口（比有號誌的近）。國道上沒標號誌的路口不算；
//      不需要開啟「3D 道路畫面」——背景只偵測號誌框：中央地平線以上兩塊（Lite1 太慢退 Lite0）；
//      兩次看到（框下緣在地平線以上）→ 確認前方路口、暫停掃描，過路口 10 m 或 90 秒後恢復；離開後 30 秒停止
// 2026-12-23：路口號誌 E2E 切換三選一（設定「路口號誌 E2E 切換」，osm_signal_mode.dart）：
//   關閉（號誌 / 平交道 / 路口都不切、不為路口開相機）/ 號誌、平交道、路口偵測（上面這套，預設）/
//   全部路口（沒標號誌的路口也直接照距離切 E2E，完全不開背景相機；上下重疊分不出哪一層時不加沒標號誌的路口；
//   重疊 / 相鄰道路 >= 70 km/h 沒相機確認 → 不切）。測速照相、彎道不受影響
// comma 分支沒有這個端點（404）：狀態顯示「分支不支援」，30 秒後再試。
// 記錄：一律記錄到 osm_logs/<時間>/<時間>.jsonl（舊版叫 exp.jsonl；只保留 3 天；osm_exp_log.dart）：exp（每 0.5 秒）、exp_cmd（指令改變）、cam（每張相機辨識）
// GPS 融合 EKF（2026-12-12 第一步：影子模式，vehicle_ekf.dart）：每 0.1 秒用 vEgo＋egoYawRate 推算、每筆 GPS 更新（含延遲補償）；
//   只寫記錄比對（exp.ekf：EKF 位置 / 比對道路 / 到號誌距離；ekf_upd：每筆 GPS 的沿航向 / 橫向差；ekf_stats：每 30 秒），
//   **不影響 E2E 判斷**。確認比較穩之後第二步才讓比對與距離改用 EKF
// 2026-12-13：EKF 多估車速比例 s（vEgo 比 GPS 車速低 1～3%，修正前 EKF 位置固定落後 GPS 3～8 m）；
//   記錄多了 ekf_stats.scale / scale_std / spd_n、exp.ekf.scale、ekf_upd.spd_used
// 2026-12-13 轉彎修正：ekf_upd 多了 turn（轉彎中、GPS 航向權重已降低）、hd_sig（這筆 GPS 航向用的標準差，度）、
//   yaw（rad/s）；exp.ekf.yaw 改記到小數 3 位（原本 1 位，0.1 rad/s 以下全變 0，重播無法評估轉向）
// 2026-12-13 第二步（v2.1.0）：道路比對與到號誌的距離**改用 EKF 位置與航向**，不再只是影子。
//   EKF 不可靠時自動退回手機 GPS（原本的做法），恢復後自動切回；沒有手動開關（EkfSourceSelector，vehicle_ekf.dart）：
//     用 EKF：初始化 / 重設後滿 3 秒、航向已用 GPS 校正、位置標準差 <= 5 m、航向標準差 <= 8°
//     已經在用 EKF：位置標準差 > 8 m 或航向標準差 > 12°（或重設、航向失效）才退回 GPS
//   比對時機不變（每筆精度合格的 GPS 定位）；EKF 位置是「現在」的位置（已補延遲），所以里程基準用現在的里程，
//   GPS 位置則照舊扣掉定位到現在走的距離。
//   記錄：exp.pos_src = ekf / gps、exp.pos_why = 選這個來源的原因（ok / init / hd / pos_std / hd_std / none）；
// 2026-12-14（v2.1.1，外部審查後）：選來源的邏輯抽到 exp_position.dart（ExpPositionPicker，有單元測試）：
//   也看這筆 GPS 和 EKF 預測差多遠（切到 EKF ≤ max(15 m, 3σ)、在用 EKF 時 > max(25 m, 3σ) 或 GPS 被當異常值算不可靠）、
//   連續 2 筆才切；定位超過 3 秒沒更新 → 來源標成 gps、原因 stale；時間戳沒有比上一筆新的定位整筆跳過；
//   EKF 另加馬氏距離把關、太舊（> 2 秒）的定位不套用（vehicle_ekf.dart）。pos_why 多 gps_diff / gps_rej / stale
//   ekf_stats 多 src_ekf / src_gps（這 30 秒內各用幾次）；exp.ekf.way / sig_d 仍是每 0.5 秒用 EKF 另外比對的結果
// 2026-12-14（v2.1.2）隧道推算（tunnel_dr.dart）：定位超過 3 秒沒更新、最後一次可信比對在 10 秒內，
//   而且 OSM（往前「已走距離 + 200 m」內有 tunnel=*）或 TDX（最近 60 秒路段名稱有「隧道」）確認是隧道 →
//   位置吸附在那條道路上，照 comma 車速 × EKF 車速比例沿道路往前推（每 0.5 秒），照常往前找號誌、切 E2E；
//   收到精度合格的定位、走到盡頭、出隧道 300 m（只靠 TDX：2 km）還沒定位、推算 20 km 就停，回到原本的「定位太舊」。
//   記錄：exp.tunnel {src, d, way, in, lat, lon}、tunnel（on / off、原因）
//   岔路看轉向：EKF 航向和吸附道路方向差 > 25° 連續 50 m → 用 EKF 位置重新比對改接，比對不到就停（heading）
// 2026-12-14（v2.1.2，依使用者「失去 GPS 就失去 EKF 有點本末倒置」）：定位超過 3 秒沒更新、不是隧道（或隧道推算結束）時，
//   改用 EKF 推算（comma 角速度＋車速，GPS 斷了 EKF 照樣推）的位置與航向每 0.5 秒比對道路、往前找號誌，
//   直到 EKF 位置標準差 > [ekfDrMaxStd] 或斷訊超過 [ekfDrMaxAge]（用紀錄模擬斷訊：20 秒誤差約多 15 m、40 秒約多 25 m）。
//   推算中（隧道或 EKF）收到定位：離推算位置 > 30 m 先不採用，等下一筆一致才採用（DrExitGate，tunnel_dr.dart）。
//   記錄：exp.dr {mode: tunnel / ekf, ...}、exp.pos_src = tunnel / ekf_dr、ekf_dr（on / off）、dr_wait（先不採用的定位）
// 2026-12-16（依使用者）：
//   測速照相提前 E2E（osm_cameras.dart）：比對到的道路往前 700 m 內有測速照相、車速 > 測速點速限、距離 <= 提前距離
//     （同日第二版：車速 × 延遲 2 s ＋ 減到速限的距離（0.8 m/s²）＋ 速限車速 × 1 s；上限國道 / 快速道路 600 m、一般道路 300 m）
//     → 要 E2E，維持到通過測速點「車速 × 3 s」（至少 10 m；區間測速：切了就維持到終點後同樣車速 × 3 s 才解除）。
//     第四版依使用者「交回是過測速點才交回」：切了之後通過測速點之前一律不交回——減速到速限以下、
//     比對暫時找不到測速點、定位逾時（照 comma 里程推算）都維持。
//     第五版依使用者「區間測試改回降速交回」：區間內降到「速限 ＋ 容許值 − 3」以下交回（定點照第四版）；
//     追加語音提示：為某支測速點切 E2E 時播「前方測速照相，限速 X 公里，您已超速，請調整巡航車速」（同一支只播一次）
//       切的那一刻車速比速限高超過 40 km/h → 這支不播（E2E 照切）；記錄檔的 spdcam_voice {id, limit, v, over_kph, skip, muted}
//     第六版：設定「測速照相超速語音」可關（靜音，預設開）：E2E 照切，只是不播
//     和號誌共存：號誌或測速照相任一個要 E2E 就送 'blended'（reason 只有測速照相時是 'spdcam'；payload 多 cam_m、cam_limit）。
//     設定「測速照相提前 E2E」：off / fast（只在國道、快速道路，預設）/ all
//     設定「測速照相超速容許值」（同日第三版）：−10 / −5 / 0（預設）/ +5 / +10 km/h；觸發速度 = 速限 ＋ 容許值，
//       提前距離減到觸發速度（payload / 記錄多 cam_tol）
//     記錄：exp.spdcam {id, d, limit, type, sec, fw, cam_fast, brg, off, enter_m, exit_m, active, active_id, why}、exp_cmd.src（signal / spdcam）
//   地面高程（osm_ground.dart）：上下重疊分不出哪一層時，GPS 高度 −（地面高 + 偏差）> 5 m 連續 3 筆 → 高架那層、
//     < 2.5 m 連續 3 筆 → 平面那層（偏差 = 可信平面路段上 GPS 高度 − 地面高的中位數，最近 10 分鐘至少 10 筆）。
//     選出來的這層照一般道路處理（不算上下重疊），但不當成「可信比對」（下一筆照樣重新判斷）。
//     沒有地面高程檔、或和道路資料版本不合（roads_sha32）→ 完全照舊。記錄：exp.height、exp.match.h_pick
//   2026-12-16 第二輪（依使用者「評估實際台灣環境使用狀況去修 全部都改」，DTM × 測速照相審查的 8 項）：
//     上下重疊分不出哪一層：每一層都要找得到測速點才當目標，取速限最高的（OsmCameras.aheadStacked）；
//       只有一層有 → 不切（記錄 spdcam.stk_skip {layers, miss, near_id, near_d}）
//     高度選層：各層各算地面高、選定後保持 30 秒、偏差保留 1 小時（超過 10 分鐘沒新樣本 → 門檻放寬）、地下層（osm_ground.dart）
//     區間測速：進了區間之後連續 3 次確定比對已經離開區間道路（名稱 / ref 不同、不是匝道、40 m 內沒有區間道路）→ 不再保留，
//       照一般規則交回（記錄 spdcam_left、spdcam.sec_left）
//     記錄 spdcam 多 layer_src（road / height / stacked / tunnel）、brg_loose（方向不可信；2026-12-25 起差 > 110° 的對向不算）；height 多 stale、held
//     每筆記錄多 gps.alt / gps.vacc（手機 GPS 高度、垂直精度）與 elev {gnd, lv, bt, bias, bias_n, bias_stale, h}，
//       用來量手機高度雜訊、訂「15 秒高度變化」門檻；只記錄，不影響任何判斷
//   2026-12-16 第三輪（依使用者「先確認讀不讀的到資料 讀的到就拿來用在高度跟導航判定 也一併紀錄」、
//     「可以加入gps自動學習補償嗎?」選 2）：
//     氣壓計（baro.dart、OpviewBarometer.kt）：開始時先確認手機有沒有氣壓計（記錄 baro_info {has, name, vendor, res}），
//       有就用在上下重疊選層（osm_ground.dart：氣壓絕對高度優先、GPS 高度其次、氣壓 15 秒變化補灰色地帶），
//       選出來的層照樣決定往哪一層找號誌 / 測速照相；氣壓偏差在可信平面路段用 DTM 自動校正（含漂移速度）。
//       沒有氣壓計 → 完全照原本。記錄：exp.baro {has, p, h, d15, n, jumps}、exp.elev.b_h、exp.height 的 src / baro / b_* / d15
//     學習補償（osm_learn.dart，跨行程保存）：高度偏差（0.1° 格子）、車速比例、GPS 延遲（連續 3 次可信估計才套用，上限 1 秒）。
//       記錄：session 開始的 learn {scale, lag, cells}、ekf_stats 的 lag_applied / lag_why / lag_extra、learn_upd
// 2026-12-17（依使用者「移植 osm_mapd 四項」，Candy0707/osm_mapd main 304bfe4）：
//   ① 定位跳動時不投票選層：GPS 和 EKF 預測差 > 25 m（連上 comma 時才算）→ 這筆不投票（osm_ground.dart maxPosErrM）
//   ② 路段交接遲滯：已經在路尾端點上不再加連續分（osm_roads.dart match pastEnd）
//   ③ 彎道建議車速與急彎前切 E2E（osm_curve.dart）：設定「彎道提前 E2E」（預設開）。號誌 > 測速照相 > 彎道，
//      任一個要 E2E 就送 'blended'（reason 只有彎道時是 'curve'；payload 多 curve_m、curve_kph）。
//      記錄：exp.curve {cur_k, max_k, max_d, r, tsl_kph, crit_d, crit_r, crit_kph, enter_m, active, why, ...}（設定關也照記）、
//      exp_cmd.src = curve
//      第二版（依使用者「改成距離開關分成關閉 短 中 長 預設是關閉 目前的設定值設為中」）：設定改成「彎道提前 E2E 距離」
//      off / short / mid / long（預設 off；第一版算法 = mid），參數見 osm_curve.dart curveDistParams；exp.curve.on 改記選項
//      第三版（依使用者「彎道很急我的車速又太快就應該提前切」「先換側向 g」）：拿掉「連續 15 m」改成整個彎至少轉 6°；
//      進入條件改成預估側向加速度 v² × |k| > 0.35 g ≈ 3.43 m/s²（CurveDecider.latAccelMaxG / latAccelMax；先 2.5、2.0 m/s²、0.3 g、0.25 g、0.3 g，使用者 2026-12-17「用1和0.35g推ci」改 0.35 g）；記錄 exp.curve.lat、lat_max（m/s²）、lat_max_g
//      第四版（依使用者「用1和0.35g推ci」）：量曲率的弦長隨車速加長（OsmCurve.chordFor：70 km/h 以下 ±10 m，90 km/h 以上 ±50 m），
//      高速公路主線 OSM 畫線的小折點不再量成急彎；記錄 exp.curve.chord_m
//   測速照相容許值（依使用者「車速改為 -5~+15 以5為單位」「追加測試選項不管車速多少就警示 但是不切換e2e」「測速不切換e2e就叫測試模式」）：
//      −5 / 0 / +5 / +10 / +15，另加 camTolOff（不管車速到提前距離就語音提示一次、不受 40 km/h 限制、不送 E2E）；
//      記錄 exp.spdcam.test、spdcam_voice.test
//      2026-12-26：選項改成 關閉（僅語音通知，原測試模式）/ 0 / +5 / +10 / +15；沒超速時語音不說「您已超速」
//   ④ 道路接續支援接在另一條路的中間點（osm_roads.dart _nextWay、touches）
// 2026-12-17（依使用者「pitch 能用嗎」→「先確認這兩個分支livePose的狀況 可行的話追加訂閱」）：
//     comma 姿態（pose.dart）：webrtcd 依序試訂 livePose → deviceMotion（新版改名）→ 不訂；收到後把俯仰角、
//     往上速度積分成相對高度。記錄 exp.pose {src, ok, p, r, pc, rp, vup, h, d15, n, n_ok, ep}。只記錄，不參與選層。
//     排序：logMonoTime 重複 / 亂序丟掉、中斷與 comma 重開機重來，次數記在 exp.pose.ord（pose.dart MonoGate）。
//     慣導（ins_fuser.dart，移植 Candy0707/openpilot Candy-OSM 分支 gps_ins_fuser.py）：comma 姿態角速度 + vEgo 推算、
//     手機 GPS 修正（延遲 = 定位時間戳延遲 + 學到的額外延遲，和 EKF 同一個值；歷史重播），GPS 斷訊 / 高度凍住時自己推算。
//     記錄 exp.ins，狀態列在補位 / 補高度時加「慣導補位 N 秒」。只記錄，不參與選層（要不要用由使用者決定）。
// 2026-12-17（依使用者「Gps高度就不要拿來用了」）：上下重疊選層不再用手機 GPS 高度投票（osm_ground.dart useGpsAlt = false，
//   照樣算出來記在 exp.height.gps_vote），慣導也不用 GPS 高度（ins_service.dart useGpsAlt = false）。
//   剩下的選層依據：道路連續性、氣壓計（有的手機）、保持 30 秒、都沒有就每層都找。
// 2026-12-17（依使用者「用 comma 俯仰算出的「15 秒內升降超過 3.5 m」來補這一票 照做並推送跑 ci」）：
//   慣導 15 秒高度變化（comma 俯仰 × 車速，InsService.heightD15）投上下重疊選層的票（osm_ground.dart ④，預設開），
//   記錄 exp.height 的 p_d15、p_why，投出來時 src = pose。exp.ins 其他輸出照舊只記錄。
// 2026-12-18（依使用者「依照你建議的去修改程式並推ci」，見 opview慣導記錄分析_20261218.md）：
//   ④ 的 15 秒高度變化先扣掉 comma 俯仰偏差和地面高變化再投票（osm_learn.dart PitchBiasLearner，跨行程保存）：
//   每筆定位記 (時間, 里程, 地面高, 是不是可信平面路)，平面路收偏差樣本；修正值 = d15 − 15 秒行駛距離 × tan(偏差) − 地面高 15 秒變化
//   （地面高不知道就只扣偏差），偏差還沒學到 → p_why = no_bias（不投）。④ 預設改關（osm_ground.dart usePoseD15 = false），
//   修正值照樣算、照樣記（exp.pb、exp.height 的 p_d15 / p_why = off），實車確認後再打開。
//   GPS 延遲學習加「估到上限 / 額外延遲 ≥ 0.8 秒不可信」與每次最多改 0.1 秒（osm_learn.dart LagLearner），ekf_stats 多記 lag_sharp。
// 2026-12-24（依使用者「先修改opview」，見 opview_OSM動態E2E延遲分析_20261224.md）：連續路口與比對失敗不再讓 E2E 斷掉
//   ① 預先找下一個目標（OsmRoads.aheadList、pickNextE2eTarget）：每次比對除了前方第一個，也找好下一個不同路口的號誌
//      （和下一個沒標號誌的路口，給 jn_m）。目前目標過了 10 m、新的定位還沒來換目標時，同一個 tick 直接接上（下一個在 300 m 內才接）。
//      原本要等下一筆定位，中間沒有目標 → 0.5 秒後送 null、再 0.5 秒才送 blended，而且這段時間送給 comma 的 kind / sig_m 是 null，
//      dp1.0_crazy 的 traffic stop 會當成「前方沒有路口」擋掉停止線。記錄：exp.next {id, d, kind}、exp.tgt_next、tgt_next 事件
//   ② 舊目標（_hold）放開的距離改成和 ExpDecider 一樣過 10 m（原本 12 m，中間 2 m 沒有候選，低速時超過 0.5 秒就送 null）
//   ③ 比對失敗（no_road）不清目標：最近 [targetKeep] 8 秒內比對過 → 目標、下一個、jn 都保留，照 comma 里程推算（和精度差的定位一樣）。
//      記錄：exp.tgt_keep（這段時間保留了幾次）
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import 'package:opview/services/app_platform.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/comma_models_api.dart' show commaSettingsPort;
import 'package:opview/services/detector_perf.dart' show detectorModelLabel;
import 'package:opview/services/object_detection.dart';
import 'package:opview/services/tdx/tdx_traffic_service.dart';
import 'package:opview/services/osm/baro.dart';
import 'package:opview/services/osm/ins_service.dart';
import 'package:opview/services/osm/pose.dart';
import 'package:opview/services/osm/osm_cameras.dart';
import 'package:opview/services/osm/osm_curve.dart';
import 'package:opview/services/osm/osm_learn.dart';
import 'package:opview/services/osm/osm_ground.dart';
import 'package:opview/services/osm/osm_roads.dart';
import 'package:opview/services/osm/tunnel_dr.dart';
import 'package:opview/services/osm/osm_signals.dart';
import 'package:opview/services/osm/osm_signal_mode.dart';
import 'package:opview/services/osm/osm_update.dart';
import 'package:opview/services/osm/osm_exp_log.dart';
import 'package:opview/services/osm/vehicle_ekf.dart';
import 'package:opview/services/osm/exp_position.dart';

class OsmExpState {
  const OsmExpState({this.running = false, this.sigM, this.centerM, this.kind, this.road = '', this.mode,
      this.status = '', this.commaOk, this.cmdSrc, this.curveM, this.curveKph, this.curveR, this.curveHold = false,
      this.camM, this.camLimit, this.camTest = false});
  final bool running;
  /// 前方號誌距離（m，推算到現在）；null = 沒有
  final double? sigM;
  /// 到路口中心距離；null = 沒有對應的路口中心
  final double? centerM;
  /// 'signal' / 'crossing' / 'junction'
  final String? kind;
  /// 目前比對到的道路
  final String road;
  /// 送給 comma 的指令：'blended'（E2E）/ null（不介入）
  final String? mode;
  final String status;
  /// comma 最近一次有沒有收下（null = 還沒送過）
  final bool? commaOk;
  /// 2026-12-19：這次要 E2E 是誰要的：signal / spdcam / curve / null（左側標籤哪一個加橘框）
  final String? cmdSrc;
  /// 2026-12-19：前方急彎（左側「彎道」標籤）：距離（m，推算到現在）、建議過彎車速（km/h）、半徑（m）；
  /// [curveHold] = 已經在彎道 E2E 維持中、前面沒有新的急彎點（距離是維持到哪裡）
  final double? curveM, curveKph, curveR;
  final bool curveHold;
  /// 2026-12-19：前方測速照相（左側「測速」標籤）：距離（m）、速限（km/h）、僅語音通知
  final double? camM;
  final int? camLimit;
  final bool camTest;
  /// 目前要 comma 切實驗模式（E2E）：送 'blended' 且 comma 沒有拒收（右上角實驗模式符號用，2026-12-18）
  bool get wantsE2E => running && mode == 'blended' && commaOk != false;
}

/// 前方目標（號誌 / 路口）
class _Target {
  _Target(this.id, this.d, this.centerD, this.kind, this.road, this.src, this.odo);
  /// 同一個路口的識別：有路口中心用中心，否則用號誌點
  final String id;
  /// 定位當下的距離；推算現在 = d − (里程 − odo)
  final double d;
  final double? centerD;
  final int kind;
  final String road, src;
  final double odo;
}

/// 測速照相目標：[odo] = 算 [d] 時的里程（之後照車速推算）
class _SpdTarget {
  const _SpdTarget(this.cam, this.d, this.off, this.odo,
      {this.fast = false, required this.limitKph, this.way = -1, this.src = 'road', this.looseBearing = false});
  final SpeedCamera cam;
  final double d, off, odo;
  /// 測速點所在的道路（區間測速離開道路判斷用）
  final int way;
  /// 選到這支時比對結果從哪來：road（一般比對）/ height（高度投票選層）/ stacked（上下重疊、每層都有）/ tunnel
  final String src;
  /// 測速點方向不可信、用放寬的角度判斷（OsmCameras.looseTolDeg）
  final bool looseBearing;
  /// 測速點在國道 / 快速道路（提前距離上限 600 m，否則 300 m）
  final bool fast;
  /// 判斷用的速限：測速點的 limit_kph，沒有時用道路 maxspeed（osm_cameras.dart CameraAhead.limitKph）
  final int limitKph;
  bool get limitFromRoad => cam.limitKph <= 0;
}

class OsmExpService {
  OsmExpService._();
  static final instance = OsmExpService._();

  final state = ValueNotifier<OsmExpState>(const OsmExpState());

  static const tick = Duration(milliseconds: 100);
  static const sendEvery = Duration(milliseconds: 500);
  static const cmdTtlMs = 1500;
  static const gpsMaxAcc = 25.0;
  static const fixStale = Duration(seconds: 3);
  /// 2026-12-09：定位舊了（> fixStale）也先保留目前目標，用 comma 車速推算距離，超過這個才放掉。
  /// 實車記錄（12-09）：定位約 5 秒才來一次（TDX 先建立的定位串流是 5 秒），3 秒就丟目標 → 指令每 2.5 秒跳一次。
  static const targetKeep = Duration(seconds: 8);
  /// GPS 統計寫進文字 log 的間隔
  static const gpsStatsEvery = Duration(seconds: 30);
  static const headingMinSpeed = 2.0;
  static const retryAfter404 = Duration(seconds: 30);
  /// 換目標時，舊目標距離在這之內就保留到通過
  static const holdWithinM = 25.0;

  bool _want = false;
  bool _running = false;
  int _gen = 0;
  String? _host;
  /// 含沒有號誌標記的路口（收集資料：全部都要有）
  bool junctions = true;
  /// 一律記錄（收集資料）
  bool log = true;
  String _osmRepo = tlOsmRepoDefault;
  UIState? _ui;

  OsmRoads? _roads;
  OsmSignals? _signals;
  bool _dataTried = false;
  // 2026-12-16：測速照相 / 地面高程
  OsmCameras? _spdCams;
  bool _camsTried = false;
  String _spdMode = camModeDefault;
  /// 測速照相超速容許值（km/h）：觸發速度 = 速限 ＋ 這個值
  int _spdTol = camTolDefault;
  /// 容許值選「關閉（僅語音通知）」（原名測試模式）：不管車速都語音提示、不送 E2E（2026-12-17）
  bool get _spdTest => _spdTol == camTolOff;
  _SpdTarget? _spd;
  double? _spdD;
  final _spdDecider = CameraDecider();
  OsmGround? _ground;
  String _groundWhy = 'no_file';
  final _height = StackHeightResolver();
  /// 這次比對的道路是靠高度從上下重疊選出來的
  bool _heightPicked = false;
  double? _alt, _vAcc;
  /// 最近一筆定位 GPS 和 EKF 預測的距離（m；沒連 comma / 沒資料 = null）
  double? _posErr;
  // 2026-12-16 第三輪：氣壓計、學習補償
  BaroService get _baro => BaroService.instance;
  OsmLearned _learned = OsmLearned();
  final _lagLearn = LagLearner();
  // 2026-12-18：comma 俯仰偏差學習（osm_learn.dart PitchBiasLearner）
  final _pitch = PitchBiasLearner();
  /// 俯仰偏差用的定位歷史：(時間 ms, 里程 m, 地面高 m, 這筆是不是可信平面路)，留 [pitchHistMs]
  final _pbHist = <(int, double, double?, bool)>[];
  Map<String, Object?>? _pbLog;
  static const pitchHistMs = 20000;
  /// 收偏差樣本的最低車速（m/s）
  static const pitchMinSpeed = 8.0;
  /// 歷史兩筆之間斷超過這麼久（ms）就不收樣本
  static const pitchMaxGapMs = 3000;
  DateTime? _learnPitchAt;
  DateTime? _learnElevAt, _learnSaveAt;
  static const learnElevEvery = Duration(seconds: 60);
  static const learnSaveEvery = Duration(seconds: 60);
  /// 學習到的車速比例當 EKF 起始值時的標準差（原本 0.03）
  static const learnedScaleStd = 0.015;
  /// 送出的指令是誰要的：signal / spdcam / null
  String? _cmdSrc;
  StreamSubscription<Position>? _gpsSub;
  Position? _fix;
  DateTime? _fixAt;
  double? _heading;
  RoadMatch? _match;
  /// 最近一次可信（非 ambiguous）的比對，與時間：GPS 短暫中斷 / 漂掉時，連續性還能用
  RoadMatch? _trusted;
  DateTime? _trustedAt;
  /// [_trusted] 對應的里程（隧道推算從這裡開始算走了多遠）
  double _trustOdo = 0;
  /// 隧道推算（2026-12-14）
  final _tun = TunnelDeadReckoner();
  DateTime? _tunAt;
  /// 這次斷訊已經推算過、結束了：等下一筆定位前不再開始
  bool _tunDone = false;
  /// 最後一次可信比對多久內才能開始隧道推算
  static const tunnelTrustMax = Duration(seconds: 10);
  /// 斷訊時 EKF 推算（2026-12-14）：位置標準差上限（m）與最長時間
  static const ekfDrMaxStd = 15.0;
  static const ekfDrMaxAge = Duration(seconds: 40);
  bool _ekfDr = false, _ekfDrDone = false;
  DateTime? _ekfDrAt;
  /// 推算位置（lat, lon, 里程）：收到定位時和它比
  (double, double, double)? _drPos;
  final _exitGate = DrExitGate();
  /// 目前推算模式：tunnel / ekf / null
  String? get _dr => _tun.active ? 'tunnel' : _ekfDr ? 'ekf' : null;
  static const trustKeep = Duration(seconds: 6);
  /// 手機確定在哪一條路
  bool _known = false;
  String _unknownWhy = '';
  /// 上下重疊分不出哪一層：改用「任一層有號誌＋車速 < 80，或相機看到號誌」
  bool _stacked = false;
  bool _camera = false;
  /// 相機判定前方路口（不論是否上下重疊；收集資料記錄用）
  bool _camSeen = false;
  /// 背景相機辨識：上下重疊時要，離開後保留 [cameraLinger]（避免路段進出反覆載入模型）
  DateTime? _camWantUntil;
  static const cameraLinger = Duration(seconds: 30);
  /// 前方號誌在這個距離內就開相機（2026-12-08 收集資料）
  static const cameraAheadM = 200.0;
  /// 2026-12-09：相機確認時，目標路口最遠要在這個距離內（號誌框在 720p 約 80–130 m 才認得到；
  /// 實車 17:23:59 在 200 m 外就「確認」，看到的其實是別的號誌）
  static const camConfirmMaxM = 130.0;
  /// 2026-12-22（依使用者「路口偵測號誌提早開啟偵測 加入網路與模型辨識延遲時間」、
  /// 「還是維持路口相機偵測距離拉長 不直接放行」）：沒標號誌的路口照舊要相機確認，偵測距離依車速和辨識延遲拉長。
  /// 開始掃描 = 進入距離 ＋ 車速 ×（確認延遲 ＋ [camStartS]），至少 [cameraAheadM]、最多 300 m
  /// [camStartS]：相機從開始到第一張結果（載入模型、第一張比較慢；估計值）
  static const camStartS = 2.0;
  /// 相機確認距離上限 = 進入距離 ＋ 車速 × 確認延遲，至少 [camConfirmMaxM]、最多這個（再遠容易認錯別的號誌，見上）
  static const camConfirmMaxLongM = 160.0;
  /// 確認延遲（秒）= 2 ×（最近 10 張每張的處理時間中位數）：連續兩張才算看到，第一張擷取到第二張出結果
  final _camCycleRecent = <double>[];
  double get _camLatS {
    if (_camCycleRecent.length < 3) return 1.2;
    final m = _median(_camCycleRecent) / 1000;
    return (2 * m).clamp(.6, 3.0).toDouble();
  }
  double _camScanM(double v) => camScanM(v, latS: _camLatS, profile: _decider.profile, rttS: _rttS);
  double _camConfM(double v) => camConfM(v, latS: _camLatS, profile: _decider.profile, rttS: _rttS);
  @visibleForTesting
  static double camScanM(double v, {required double latS, String profile = ExpDecider.defaultProfile, double? rttS}) =>
      (ExpDecider.enterM(v, profile: profile, rttS: rttS) + v * (latS + camStartS)).clamp(cameraAheadM, 300.0).toDouble();
  @visibleForTesting
  static double camConfM(double v, {required double latS, String profile = ExpDecider.defaultProfile, double? rttS}) =>
      (ExpDecider.enterM(v, profile: profile, rttS: rttS) + v * latS).clamp(camConfirmMaxM, camConfirmMaxLongM).toDouble();
  /// 觸發相機的號誌（上下重疊 / 相鄰平行道路時，各候選道路前方最近的號誌；沒有 = null）
  _Target? _camTarget;
  // 2026-12-22：前方最近「沒標號誌」的路口（不論相機設定），只送給 comma 的 jn_m（dp1.0_crazy 紅綠燈停等的路口先驗），不影響 E2E 切換
  _Target? _jn;
  /// 2026-12-09：相機確認過的前方路口（重疊 / 相鄰道路兩次看到號誌）。確認後暫停掃描，過路口 10 m 或逾時才解除、恢復掃描
  _Target? _camConf;
  DateTime? _camConfAt;
  static const camConfMax = Duration(seconds: 90);
  int _adjacent = 0;
  /// 里程記錄（最近 5 秒，每 0.1 秒）：相機結果換算「擷取當下」的距離
  final _odoHist = <(int, double)>[];
  /// 道路畫面讀：要不要在背景跑辨識（3D 道路畫面沒開時）
  bool get wantsCamera => _running && _camWantUntil != null && DateTime.now().isBefore(_camWantUntil!);
  _Target? _cur, _hold;
  /// 2026-12-24：預先找好的下一個目標 / 下一個沒標號誌的路口（同一筆比對、同一個里程基準）。
  /// 目前的過了 [ExpDecider.passM]、新的定位還沒來換目標時直接接上，不讓 E2E 在連續路口之間斷掉、
  /// 也不送出沒有路口距離的指令（comma 端 traffic stop 會把它當成「前方沒有路口」擋掉停止線）
  _Target? _next, _jnNext;
  /// 2026-12-24：最近一次比對到道路（有結果）的時間。比對失敗時，在 [targetKeep] 內保留目前目標，不清掉
  DateTime? _matchOkAt;
  /// 比對失敗保留目標的次數（記錄用，每筆 exp 送出後歸零）
  int _keepN = 0;
  /// 接上預先找好的下一個目標的次數（記錄用，每筆 exp 送出後歸零）
  int _nextN = 0;
  /// 2026-12-25：目前目標的停止線距離（ExpDecider.stopMFor；記錄 exp.stop_m）
  double _stopM = ExpDecider.stopLineM;
  double _odo = 0;
  DateTime? _lastTick;
  // GPS 融合 EKF（影子模式）
  final _ekf = VehicleEkf();
  final _ekfClock = Stopwatch()..start();
  double _mono() => _ekfClock.elapsedMicroseconds / 1e6;
  /// EKF 位置比對到的道路（每 0.5 秒記錄用；判斷用的是 [_match]）
  RoadMatch? _ekfMatch;
  /// 道路比對用 EKF 還是 GPS（自動切換）
  final _pos = ExpPositionPicker(fixStaleSec: fixStale.inMilliseconds / 1000);
  EkfSourceSelector get _src => _pos.selector;
  int _srcEkfN = 0, _srcGpsN = 0, _ekfStale = 0, _ekfGated = 0;
  // EKF 統計（每 gpsStatsEvery 一行）
  int _ekfUpd = 0, _ekfRej = 0, _ekfReset = 0, _ekfSpd = 0;
  /// 最近一次推算用的角速度（rad/s；記到 ekf_upd 看轉彎）
  double? _lastYawForLog;
  final _ekfAlong = <double>[];   // 車速 > 8 m/s：GPS − 推算（沿航向，m；負 = GPS 落後）
  final _ekfLag = <double>[];     // 同上 ÷ 車速（秒）= 還沒補到的延遲
  final _ekfCross = <double>[];   // 橫向差絕對值（m）
  // 延遲估計（estimateGpsLag）：最近 90 秒 comma vEgo（每 0.1 秒）和 GPS 車速（收到時間），都用 _mono() 時間
  final _lagEgo = <(double, double)>[];
  final _lagGps = <(double, double)>[];
  static const _lagWindowSec = 90.0;
  // GPS 統計（每 gpsStatsEvery 寫一行到文字 log）
  DateTime? _gpsStatsAt;
  DateTime? _gpsLastArrive;
  int _gpsN = 0;
  int _gpsBadAcc = 0;
  final _gpsGaps = <double>[];
  final _gpsAges = <double>[];
  // 背景號誌偵測延遲統計（每 camStatsEvery 寫一行到文字 log；只算背景偵測，3D 道路畫面的不算）
  static const camStatsEvery = Duration(seconds: 30);
  DateTime? _camStatsAt;
  DateTime? _camLastAt;
  final _camCycle = <double>[];
  final _camInfer = <double>[];
  final _camNative = <double>[];
  final _camCapture = <double>[];
  final _camGap = <double>[];
  String _camModel = '';
  final _decider = ExpDecider();
  String? _lastCmd;
  DateTime? _lastSend;
  Timer? _timer;
  int _seq = 0;
  bool _sending = false;
  /// 2026-12-19：上一個指令還在送（_sending）時被略過的那次；送完馬上補送（原本要等下一次 0.5 秒定時送，指令改變最多晚 0.5 秒）
  Future<void> Function()? _resend;
  /// 送指令到 comma 的來回時間（秒，最近 [rttKeep] 筆成功的），彎道提前距離的延遲用
  final _rtts = <double>[];
  static const rttKeep = 20;
  double? _lastRttMs;
  double? get _rttS => _rtts.isEmpty ? null : _median(_rtts);
  DateTime? _skipUntil;
  String? _problem;
  String _commaStatus = '';
  bool? _commaOk;
  int _logN = 0;
  bool _logOpen = false;
  http.Client? _client;

  /// 道路畫面每次 build 呼叫；啟停延到下一個 microtask（不在 build 中改 ValueNotifier）
  void ensure(bool want, {String? host, UIState? ui, bool? junctions, bool? log, String? osmRepo, String? enterProfile,
      String? cameraMode, int? cameraTolKph, bool? cameraVoice, String? curveDist, OsmSignalMode? signalMode}) {
    _host = host;
    if (signalMode != null && signalMode != _sigMode) _setSignalMode(signalMode); // 路口號誌 E2E 切換（2026-12-23）
    if (curveDist != null && curveDistOptions.contains(curveDist)) _curveDist = curveDist; // 彎道提前 E2E 距離（2026-12-17）
    if (cameraVoice != null) _spdVoice = cameraVoice; // 超速語音：false = 靜音
    if (cameraTolKph != null && camTolOptions.contains(cameraTolKph)) _spdTol = cameraTolKph; // 超速容許值
    if (cameraMode != null && camModes.contains(cameraMode)) {
      _spdMode = cameraMode; // 測速照相提前 E2E：off / fast / all
      OsmUpdater.instance.camerasWanted = cameraMode != 'off';
    }
    if (enterProfile != null) _decider.profile = enterProfile; // 路口號誌 E2E 切換距離（短 / 中 / 長）
    if (ui != null) _ui = ui;
    if (junctions != null) this.junctions = junctions;
    if (log != null) this.log = log;
    if (osmRepo != null) _osmRepo = osmRepo;
    if (want == _want) return;
    _want = want;
    scheduleMicrotask(() {
      if (_want && !_running) {
        unawaited(_start());
      } else if (!_want && _running) {
        _stop();
      }
    });
  }

  /// 2026-12-23：路口號誌 E2E 切換模式（關閉 / 號誌、平交道、路口偵測 / 全部路口）
  OsmSignalMode _sigMode = OsmSignalMode.defaultMode;
  OsmSignalMode get signalMode => _sigMode;

  /// 執行中換模式：清掉相機狀態；關閉時目前目標也放掉。E2E 目標下一筆定位重算
  void _setSignalMode(OsmSignalMode m) {
    final prev = _sigMode;
    _sigMode = m;
    if (!_running) return;
    if (!m.usesCamera) {
      _camTarget = null;
      _camWantUntil = null;
      if (_camConf != null && _logOpen) OsmExpLog.instance.write('cam_conf', {'on': false, 'target': _camConf!.id, 'why': 'mode'});
      _camConf = _camConfAt = null;
      ObjectDetectionService.instance.signalPaused = false;
    }
    if (!m.enabled) _cur = _hold = null;
    if (_logOpen) OsmExpLog.instance.write('signal_mode', {'mode': m.name, 'prev': prev.name});
    debugPrint('[opview] 動態E2E-OSM：路口號誌 E2E 切換改成「${m.label}」');
  }

  /// 2026-12-20：_start 停在「沒有 OSM 資料」（沒開計時器）；資料下載完由 [_retryNoData] 重新開始
  bool _noData = false;

  void _retryNoData() {
    scheduleMicrotask(() {
      if (_noData && _want && _running && _timer == null) {
        _noData = false;
        debugPrint('[opview] 動態E2E-OSM：OSM 資料已更新，重新開始');
        unawaited(_start());
      }
    });
  }

  Future<void> _start() async {
    _running = true;
    final gen = ++_gen;
    _publish(status: '載入道路資料…');
    unawaited(OsmUpdater.instance.refresh().then((_) => OsmUpdater.instance.maybeCheck(_osmRepo)));
    // 2026-12-20：一開始沒有 OSM 資料、停在「沒有 OSM 資料」時，按「檢查更新」下載完要自己重新開始
    // （原本 _running 還是 true、計時器沒開，要關掉功能或重連 comma 才會跑）
    OsmUpdater.instance.onRoadsUpdated = () {
      _dataTried = false;
      _retryNoData();
    };
    OsmUpdater.instance.onUpdated = () {
      _dataTried = false;
      _retryNoData();
    };
    OsmUpdater.instance.onCamerasUpdated = () => _camsTried = false;
    if (!_dataTried) {
      _dataTried = true;
      _roads = await OsmRoads.load();
      _signals = await OsmSignals.load();
      if (_roads != null) {
        final (g, why) = await OsmGround.load(_roads!);
        _ground = g;
        _groundWhy = why;
      } else {
        _ground = null;
        _groundWhy = 'no_roads';
      }
      debugPrint('[opview] 動態E2E-OSM：道路資料 ${_roads == null ? '沒有' : '${_roads!.nWays} 條（${_roads!.info.source}）'}，'
          '號誌資料 ${_signals == null ? '沒有' : '${_signals!.length} 筆'}，'
          '地面高程 ${_ground == null ? '不用（$_groundWhy）' : '${_ground!.known}/${_ground!.points} 點'}');
    }
    if (!_camsTried) {
      _camsTried = true;
      _spdCams = await OsmCameras.load();
      debugPrint('[opview] 動態E2E-OSM：測速照相 ${_spdCams == null ? '沒有' : '${_spdCams!.length} 筆（${_spdCams!.generatedAt}）'}');
    }
    if (gen != _gen) return;
    if (_roads == null && _signals == null) {
      _noData = true;
      _publish(status: '沒有 OSM 資料，請按「檢查更新」');
      return;
    }
    _noData = false;
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (gen != _gen) return;
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        _problem = '未允許位置權限';
      } else {
        _problem = null;
        // 2026-12-08 修正：Android 不指定 intervalDuration 時預設 5 秒一次（實車記錄：定位每 5 秒才更新，
        // 「定位太舊」占 43% 時間、指令一直在 ACC / 不介入之間跳）→ 指定 1 秒
        // 2026-12-09：設定與 TDX 共用（geolocator 只建立一次串流，先呼叫的決定間隔）
        _gpsSub = Geolocator.getPositionStream(locationSettings: phoneLocationSettings()).listen(_onFix, onError: (Object e) => debugPrint('[opview] 動態E2E-OSM：GPS 錯誤 $e'));
      }
    } catch (e) {
      _problem = '無法使用手機定位（$e）';
    }
    // 學習補償（跨行程）：每次開始都重讀，車速比例 / GPS 延遲在 EKF 重設前設定
    _learned = await OsmLearned.load();
    if (gen != _gen) return;
    _client = http.Client();
    _decider.reset();
    _spdDecider.reset();
    _curveDecider.reset();
    _curve = null;
    _curvePts = const [];
    _curveBlock = 'no_road';
    _height.reset();
    ObjectDetectionService.instance.resetSignalOnly(); // 背景號誌偵測從 Lite1 重試
    ObjectDetectionService.instance.onSignals = _onCamFrame;
    _odo = 0;
    _lastTick = DateTime.now();
    final today = learnDay(DateTime.now());
    final ls = _learned.scaleFor(today), ll = _learned.lagFor(today);
    _ekf.initScale = ls ?? 1.0;
    _ekf.initScaleStd = ls == null ? null : learnedScaleStd;
    _ekf.extraLagSec = ll ?? 0.0;
    _lagLearn.applied = ll ?? 0.0;
    _lagLearn.chain.clear();
    final lp = _learned.pitchFor(today);
    _pitch.reset();
    _pitch.saved = lp;
    _pbHist.clear();
    _pbLog = null;
    _learnElevAt = _learnSaveAt = _learnPitchAt = null;
    _ekf.reset();
    InsService.instance.reset();
    _ekfMatch = null;
    _pos.reset();
    _srcEkfN = _srcGpsN = _ekfStale = _ekfGated = 0;
    _lagEgo.clear();
    _lagGps.clear();
    if (log) {
      _logOpen = true;
      unawaited(OsmExpLog.instance.start({
        'feature': 'osm_exp', 'roads': _roads?.nWays, 'roads_osm': _roads?.info.osmAt.toIso8601String(),
        'signals': _signals?.length, 'junctions': junctions, 'signal_mode': _sigMode.name,
        'cameras': _spdCams?.length, 'cameras_at': _spdCams?.generatedAt, 'cam_mode': _spdMode, 'cam_tol': _spdTol,
        'ground': _ground == null ? _groundWhy : 'ok', 'ground_known': _ground?.known, 'ground_points': _ground?.points,
        'learn': {'scale': ls, 'lag': ll, 'pitch': lp, 'cells': _learned.elev.cells.length},
        'enter_cam': {'latency_s': CameraDecider.latencyS, 'decel': CameraDecider.decelMps2, 'buffer_s': CameraDecider.bufferS,
          'cap_fast_m': CameraDecider.capFastM, 'cap_m': CameraDecider.capM, 'exit_s': CameraDecider.exitS},
      }));
    }
    // 氣壓計：先確認讀不讀得到（第一筆是感測器資訊，記錄 baro_info）
    _baro.onInfo = (info) {
      if (_logOpen) OsmExpLog.instance.write('baro_info', info);
    };
    _baro.start();
    _timer = Timer.periodic(tick, (_) => _onTick(gen));
    debugPrint('[opview] 動態E2E模式-OSM判定 開始'
        '（學習補償：車速比例 ${ls?.toStringAsFixed(3) ?? '-'}、GPS 額外延遲 ${ll?.toStringAsFixed(2) ?? '-'} 秒、'
        '高度偏差 ${_learned.elev.cells.length} 格）');
  }

  void _stop() {
    _running = false;
    _noData = false;
    _gen++;
    // 2026-12-20：停止時還在送的那筆回來會直接 return，留下的補送是舊的（舊 gen、舊指令）；
    // 不清掉的話，下次開始送完第一筆會把舊指令（可能是 blended）補送出去
    _resend = null;
    _timer?.cancel();
    _timer = null;
    _gpsSub?.cancel();
    _gpsSub = null;
    _client?.close();
    _client = null;
    if (ObjectDetectionService.instance.onSignals == _onCamFrame) ObjectDetectionService.instance.onSignals = null;
    _flushCamStats(DateTime.now()); // 不滿 30 秒的也寫出來
    _camStatsAt = _camLastAt = null;
    _fix = null;
    _fixAt = null;
    _match = null;
    _trusted = null;
    _trustedAt = null;
    _tun.reset();
    _tunAt = null;
    _tunDone = false;
    _ekfDr = _ekfDrDone = false;
    _ekfDrAt = null;
    _drPos = null;
    _exitGate.reset();
    _known = false;
    _stacked = false;
    _camera = false;
    _camWantUntil = null;
    _camTarget = null;
    _jn = null;
    _camConf = _camConfAt = null;
    _spd = null;
    _spdD = null;
    _spdOffN = 0;
    _spdLeft = false;
    _spdStkSkip = null;
    _spdDecider.reset();
    _curveDecider.reset();
    _curve = null;
    _curvePts = const [];
    _curveBlock = 'no_road';
    _height.reset();
    _heightPicked = false;
    _alt = _vAcc = _posErr = null;
    _baro.stop();
    _baro.onInfo = null;
    _learnScale();
    _learnPitch(DateTime.now(), force: true);
    unawaited(_learned.save());
    _cmdSrc = null;
    ObjectDetectionService.instance.signalPaused = false;
    _adjacent = 0;
    _odoHist.clear();
    _gpsStatsAt = _gpsLastArrive = null;
    _gpsN = _gpsBadAcc = 0;
    _gpsGaps.clear();
    _gpsAges.clear();
    _cur = _hold = null;
    _next = _jnNext = null;
    _matchOkAt = null;
    _keepN = _nextN = 0;
    _lastCmd = null;
    _commaOk = null;
    if (_logOpen) {
      _logOpen = false;
      unawaited(OsmExpLog.instance.stop({'feature': 'osm_exp', 'sent': _seq}));
    }
    _publish(status: '');
    debugPrint('[opview] 動態E2E模式-OSM判定 停止');
  }

  /// 車速：連上 comma 用 vEgo，否則 GPS 車速
  double _speed() {
    final ui = _ui;
    if (ui != null && ui.isConnected && ui.vEgo.isFinite) return ui.vEgo;
    final f = _fix;
    return f != null && f.speed.isFinite && f.speed > 0 ? f.speed : 0.0;
  }

  void _onFix(Position p) {
    if (!p.latitude.isFinite || !p.longitude.isFinite || (p.latitude == 0 && p.longitude == 0)) return;
    final arrive = DateTime.now();
    if (_gpsLastArrive != null) _gpsGaps.add(arrive.difference(_gpsLastArrive!).inMilliseconds / 1000);
    _gpsLastArrive = arrive;
    _gpsN++;
    // 2026-12-14：時間戳沒有比上一筆新（同一筆重送、時間倒退）→ 整筆跳過，EKF 也不更新
    if (!_pos.acceptTimestamp(p.timestamp)) return;
    _gpsAges.add(arrive.difference(p.timestamp).inMilliseconds / 1000);
    final gr = _ekfGps(p, arrive);
    // 2026-12-17（移植 osm_mapd PositionError）：GPS 和 EKF 預測差多少；只在連上 comma（有 vEgo 與角速度推算）時算，
    // 只有手機 GPS 時 EKF 轉彎沒有角速度，預測本來就會差，不拿來擋選層
    final ui0 = _ui;
    _posErr = ui0 != null && ui0.isConnected && !gr.init && !gr.stale && gr.dist.isFinite ? gr.dist : null;
    if (!p.accuracy.isFinite || p.accuracy > gpsMaxAcc) {
      _gpsBadAcc++;
      return;
    }
    if (p.speed.isFinite && p.speed > headingMinSpeed && p.heading.isFinite && p.heading >= 0) _heading = p.heading % 360;
    final now = DateTime.now();
    // 2026-12-14：推算中（隧道 / EKF）收到定位：離推算位置太遠先不採用，等下一筆和它一致（出隧道頭一兩筆常跳）
    final dp = _drPos;
    if (_dr != null && dp != null) {
      final fixOdo = _odoAt(p.timestamp.millisecondsSinceEpoch);
      if (!_exitGate.check(p.latitude, p.longitude, fixOdo, p.timestamp.millisecondsSinceEpoch / 1000, dp.$1, dp.$2, dp.$3)) {
        debugPrint('[opview] 動態E2E-OSM：推算中收到定位，離推算位置 ${_exitGate.lastDistM.round()} m，先不採用');
        if (_logOpen) {
          OsmExpLog.instance.write('dr_wait', {'mode': _dr, 'dist': _r(_exitGate.lastDistM), 'acc': _r(p.accuracy)});
        }
        return;
      }
    }
    _fix = p;
    _fixAt = p.timestamp.isAfter(now) ? now : p.timestamp;
    // 2026-12-16：高度（地面高程判斷上下重疊用）；Android 是橢球高（和地面高差的大地起伏由偏差吸收）
    _alt = p.altitude.isFinite && p.altitude != 0 ? p.altitude : null;
    _vAcc = p.altitudeAccuracy.isFinite && p.altitudeAccuracy > 0 ? p.altitudeAccuracy : null;
    _tunDone = false;
    _ekfDrDone = false;
    if (_tun.active) {
      _tunnelEnd('gps');
    }
    if (_ekfDr) _ekfDrEnd('gps');
    _drPos = null;
    _exitGate.reset();
    // 位置來源（v2.1.0；v2.1.1 抽到 ExpPositionPicker）：EKF 可靠就用 EKF 的位置與航向（現在的位置，里程基準 = 現在），
    // 否則退回 GPS（里程扣掉定位到現在走的距離）
    final tm = _mono();
    final pos = _pos.pick(
        ekf: _ekf.current(tm), sinceInitSec: _ekf.secondsSinceInit(tm), gps: gr,
        gpsLat: p.latitude, gpsLon: p.longitude, gpsHeadingDeg: _heading,
        odo: _odo, speedMs: _speed(), fixAgeSec: now.difference(_fixAt!).inMicroseconds / 1e6);
    if (pos.fromEkf) {
      _srcEkfN++;
    } else {
      _srcGpsN++;
    }
    final lat = pos.lat, lon = pos.lon, odoAtFix = pos.odoAtFix;
    final h = pos.headingDeg;
    if (h == null) {
      _known = false;
      _unknownWhy = 'heading';
      return;
    }
    _matchAt(lat, lon, h, odoAtFix, now);
  }

  /// 比對道路、往前找號誌、設定目標。[fromFix] = 來自定位（false = 斷訊時 EKF 推算，不更新「最後一次可信比對」）
  void _matchAt(double lat, double lon, double h, double odoAtFix, DateTime now, {bool fromFix = true}) {
    _Target? t, tNext;
    var keep = false;
    final roads = _roads;
    RoadMatch? m;
    if (roads != null) {
      final hint = TdxTrafficService.instance.matchHint;
      final trusted = _trusted != null && _trustedAt != null && now.difference(_trustedAt!) < trustKeep;
      m = roads.match(lat, lon, h, _speed(), prev: trusted ? _trusted : _match, prevTrusted: trusted,
          tdxAuth: hint?.$1, tdxRoad: hint?.$2);
      // 2026-12-16：地面高程——可信的平面路段累積「GPS 高度 − 地面高」偏差；上下重疊分不出來時用高度投票選層
      _heightPicked = false;
      final g = _ground;
      if (m != null && g != null && fromFix) {
        final ts = now.millisecondsSinceEpoch / 1000;
        // 2026-12-16 第三輪：氣壓高度 / 15 秒變化（沒有氣壓計 = null）、跨行程學習的 GPS 偏差（這趟樣本不夠時用）
        final bh = _baro.track.h(ts), bd = _baro.track.d15(ts);
        // 2026-12-18：俯仰偏差學習 + 修正後的 15 秒高度變化（每筆定位都算，平面路收樣本）
        final (pd, pw) = _pitchStep(roads, g, m, now);
        if (m.ambiguous) {
          // 2026-12-17：comma 俯仰 15 秒變化（慣導）也投票（osm_ground.dart ④）；2026-12-18 起用扣掉偏差與地面變化的值
          final r = _height.resolve(roads, g, m, _alt, _vAcc, ts, baroH: bh, baroD15: bd,
              learnedBias: _learned.elev.get(lat, lon, learnDay(now)), posErr: _posErr, poseD15: pd, poseWhy: pw);
          if (r != null) {
            m = r;
            _heightPicked = true;
          }
        } else {
          _height.observe(roads, g, m, _alt, _vAcc, ts, baroH: bh);
        }
      }
      _stacked = false;
      _camTarget = null;
      final prevJn = _jn, prevJnNext = _jnNext;
      _jn = null;
      _jnNext = null;
      _adjacent = m?.adjacent.length ?? 0;
      // 2026-12-23：只有「號誌、平交道、路口偵測」模式找相機目標（關閉 / 全部路口不開相機）
      if (_sigMode.usesCamera && m != null && (m.ambiguous || m.adjacent.isNotEmpty)) {
        // 上下重疊 / 相鄰平行道路：各候選道路往前找路口或號誌（2026-12-09：含沒標號誌的路口；國道上的不算），
        // 最近的那個在 [cameraAheadM] 內才開相機
        RoadAhead? near;
        for (final c in [m, ...m.alts, ...m.adjacent]) {
          final a = roads.ahead(c, junctions: junctions && !_motorway(roads, c));
          if (a != null && a.kind != roadKindRail && (near == null || a.d < near.d)) near = a; // 平交道不開相機
        }
        if (near != null) {
          final c = roads.centerOf(near.point);
          _camTarget = _Target(c != null ? 'c$c' : 'p${near.point}', near.d, near.centerD, near.kind, near.road,
              m.ambiguous ? 'stacked' : 'adjacent', odoAtFix);
        }
      }
      if (m == null) {
        _known = false;
        _unknownWhy = 'no_road';
        // 2026-12-24：比對失敗（一筆定位跳掉、路口中央）不清掉目標：最近 [targetKeep] 內比對過，
        // 目標、下一個目標、jn 都保留，照 comma 里程推算距離（和精度差、沒航向的定位一樣處理）；
        // 原本直接清掉，E2E 斷 1～1.5 秒，而且送給 comma 的 kind / sig_m / jn_m 變 null
        final ok = _matchOkAt;
        if (ok != null && now.difference(ok) <= targetKeep && (_cur != null || _hold != null || prevJn != null)) {
          _jn = prevJn;
          _jnNext = prevJnNext;
          _keepN++;
          keep = true;
        }
      } else {
        _matchOkAt = now;
        // 2026-12-09：E2E 目標只算有號誌的（路口號誌 / 行人穿越號誌 / 平交道）；
        // 沒標號誌的路口不直接切 E2E，改成開號誌偵測（相機兩次看到號誌 → 當成有號誌的路口，照距離切換）
        _known = true;
        final layers = m.ambiguous ? [m, ...m.alts] : [m];
        final src = m.ambiguous ? 'stacked' : _heightPicked ? 'height' : 'road';
        if (m.ambiguous) {
          _stacked = true; // 上下重疊分不出哪一層：每一層都往前找，取最近的
        } else {
          // 高度選出來的層不當成可信比對（連續性不會把可能選錯的層鎖住）
          if (fromFix && !_heightPicked) {
            _trusted = m;
            _trustedAt = now;
            _trustOdo = odoAtFix;
          }
        }
        RoadAhead? sig, jn, jnAny;
        for (final c in layers) {
          final a = roads.ahead(c);
          if (a != null && (sig == null || a.d < sig.d)) sig = a;
          // 2026-12-22：給 comma 的 jn_m（不看 junctions 設定；國道交流道匯入點不算）
          if (!_motorway(roads, c)) {
            final b = roads.ahead(c, junctions: true);
            if (b != null && b.kind == roadKindJunction && (jnAny == null || b.d < jnAny.d)) jnAny = b;
          }
          // 國道（motorway / motorway_link）沒有平面路口：交流道匯入點不算無號誌路口
          if (junctions && !_motorway(roads, c)) {
            final b = roads.ahead(c, junctions: true);
            if (b != null && b.kind == roadKindJunction && (jn == null || b.d < jn.d)) jn = b;
          }
        }
        // 2026-12-23：依模式選 E2E 目標——關閉沒有；全部路口：沒標號誌的路口比號誌近就用它（上下重疊時不算）
        final e2e = pickE2eTarget(sig, jn, mode: _sigMode, stacked: m.ambiguous);
        if (e2e != null) {
          final c = roads.centerOf(e2e.point);
          t = _Target(c != null ? 'c$c' : 'p${e2e.point}', e2e.d, e2e.centerD, e2e.kind, e2e.road, src, odoAtFix);
        }
        if (jnAny != null) {
          final c = roads.centerOf(jnAny.point);
          _jn = _Target(c != null ? 'c$c' : 'p${jnAny.point}', jnAny.d, jnAny.centerD, jnAny.kind, jnAny.road, 'junction', odoAtFix);
        }
        // 2026-12-24：預先找好下一個目標與下一個沒標號誌的路口（往前到 [OsmRoads.nextMaxM]）
        String idOf(RoadAhead a) {
          final c = roads.centerOf(a.point);
          return c != null ? 'c$c' : 'p${a.point}';
        }
        final allJn = _sigMode.allJunctions && junctions && !m.ambiguous;
        final cands = <RoadAhead>[], jnCands = <RoadAhead>[];
        for (final c in layers) {
          final noMw = !_motorway(roads, c);
          cands.addAll(roads.aheadList(c, junctions: allJn && noMw, maxM: OsmRoads.nextMaxM));
          if (noMw) {
            jnCands.addAll(roads.aheadList(c, junctions: true, maxM: OsmRoads.nextMaxM)
                .where((a) => a.kind == roadKindJunction));
          }
        }
        final nx = pickNextE2eTarget(cands, e2e, idOf, mode: _sigMode, stacked: m.ambiguous);
        if (nx != null) tNext = _Target(idOf(nx), nx.d, nx.centerD, nx.kind, nx.road, src, odoAtFix);
        final jx = jnAny == null ? null : pickNextE2eTarget(jnCands, jnAny, idOf, mode: OsmSignalMode.all);
        if (jx != null) _jnNext = _Target(idOf(jx), jx.d, jx.centerD, jx.kind, jx.road, 'junction', odoAtFix);
        // 一般道路：前方沒標號誌的路口比有號誌的近 → 這個路口開相機（重疊 / 相鄰道路上面已經選好相機目標）；
        // 只有「號誌、平交道、路口偵測」模式
        if (_camTarget == null && jn != null && junctionNeedsCamera(sig, jn, mode: _sigMode)) {
          final c = roads.centerOf(jn.point);
          _camTarget = _Target(c != null ? 'c$c' : 'p${jn.point}', jn.d, jn.centerD, jn.kind, jn.road, 'junction', odoAtFix);
        }
      }
      _spdFind(roads, m, odoAtFix, src: _heightPicked ? 'height' : 'road');
      _curveFind(roads, m, odoAtFix);
    }
    _match = m;
    final sigs = _signals;
    if (roads == null && sigs != null) {
      // 沒有道路資料：直線投影法（分不出上下重疊與平行道路；只有這時才用）
      _known = true;
      var a = _sigMode.enabled ? sigs.ahead(lat, lon, h) : null; // 2026-12-09：只有號誌才切 E2E（沒標號誌的路口不算）
      if (_sigMode.allJunctions) {
        // 2026-12-23：全部路口模式——沒標號誌的路口比號誌近就用它
        final j = sigs.ahead(lat, lon, h, junctions: true);
        if (j != null && (a == null || j.along < a.along)) a = j;
      }
      if (a != null) {
        t = _Target('s${a.index}', a.along, null, switch (a.kind) { 0 => roadKindSignal, 1 => roadKindCrossing, _ => roadKindJunction },
            '', 'geo', odoAtFix);
      }
    }
    if (keep) return;
    _next = tNext;
    _setTarget(t);
  }

  /// EKF 更新（影子）：每筆 GPS 都給（精度差的由 R 決定採信程度，不在這裡丟掉）
  EkfGpsResult _ekfGps(Position p, DateTime arrive) {
    final age = arrive.difference(p.timestamp).inMicroseconds / 1e6;
    final hasBearing = p.speed.isFinite && p.speed > headingMinSpeed && p.heading.isFinite && p.heading >= 0;
    final r = _ekf.onGps(p.latitude, p.longitude, p.accuracy, hasBearing ? p.heading : null, _mono(),
        headingAccuracy: p.headingAccuracy, speedMs: p.speed.isFinite ? p.speed : null, ageSec: age);
    // 2026-12-17：慣導（ins_service.dart，只記錄）用同一筆定位、同一個延遲（定位時間戳延遲 + 學到的額外延遲）
    InsService.instance.onGps(lat: p.latitude, lon: p.longitude, alt: p.altitude, acc: p.accuracy, altAcc: p.altitudeAccuracy,
        heading: hasBearing ? p.heading : null, headingAcc: p.headingAccuracy, speed: p.speed, speedAcc: p.speedAccuracy,
        ageS: age, extraLagS: _ekf.extraLagSec);
    if (p.speed.isFinite && p.speed >= 0) {
      final t = _mono();
      _lagGps.add((t, p.speed));
      while (_lagGps.isNotEmpty && t - _lagGps.first.$1 > _lagWindowSec) {
        _lagGps.removeAt(0);
      }
    }
    if (r.init) return r;
    if (r.stale) {
      _ekfStale++;
      return r;
    }
    _ekfUpd++;
    if (r.reset) _ekfReset++;
    if (!r.accepted) _ekfRej++;
    if (r.gated) _ekfGated++;
    if (r.speedUsed) _ekfSpd++;
    final v = _speed();
    if (r.accepted && !r.reset && v > 8 && r.along.isFinite) {
      _ekfAlong.add(r.along);
      _ekfLag.add(-r.along / v);
      _ekfCross.add(r.cross.abs());
    }
    if (_logOpen) {
      OsmExpLog.instance.write('ekf_upd', {
        'acc': _r(p.accuracy), 'age': _r(age), 'lag': _r(r.lagSec), 'v': _r(v), 'gps_spd': _r(p.speed),
        'hd': hasBearing ? _r(p.heading) : null, 'hd_acc': _r(p.headingAccuracy),
        'along': _r(r.along), 'cross': _r(r.cross), 'dist': _r(r.dist),
        'ok': r.accepted, if (r.reset) 'reset': true, if (r.gated) 'gated': true, 'hd_used': r.headingUsed, 'spd_used': r.speedUsed,
        'turn': r.turning, 'hd_sig': _r(r.headingSigmaDeg.isFinite ? r.headingSigmaDeg : null),
        'yaw': _r3(_lastYawForLog),
      });
    }
    return r;
  }

  /// 每 30 秒一行 EKF 統計（和 GPS 統計同一時間）
  void _ekfStats(int secs, {double ageMed = double.nan}) {
    String f(double v) => v.isFinite ? v.toStringAsFixed(1) : '-';
    final along = _median(_ekfAlong), lag = _median(_ekfLag), cross = _median(_ekfCross);
    final loc = _ekf.current(_mono());
    // GPS 延遲（車速曲線比對）：只在這段時間有加減速時估得出來
    final est = estimateGpsLag(_lagEgo, _lagGps);
    // 2026-12-16 學習補償：連續 3 次可信估計才套用額外延遲（osm_learn.dart LagLearner）
    final newLag = _lagLearn.onEstimate(est, ageMed);
    if (newLag != null) {
      _ekf.extraLagSec = newLag;
      _learned.putLag(newLag, learnDay(DateTime.now()));
      debugPrint('[opview] 動態E2E-OSM 學習補償：GPS 額外延遲改為 ${newLag.toStringAsFixed(2)} 秒');
      if (_logOpen) OsmExpLog.instance.write('learn_upd', {'kind': 'lag', 'v': _r(newLag)});
    }
    final estTxt = est == null
        ? '車速變化不夠，估不出 GPS 延遲'
        : 'GPS 延遲估計 ${est.lagSec.toStringAsFixed(2)} 秒（相關 ${est.corr.toStringAsFixed(2)}、${est.n} 筆'
            '${est.corr < 0.8 ? '，不可信' : ''}）';
    debugPrint('[opview] 動態E2E-OSM EKF（$secs 秒）：更新 $_ekfUpd 筆、略過 $_ekfRej 筆、重設 $_ekfReset 次；'
        '車速 > 8 m/s 時 GPS 比推算位置 ${along.isFinite && along < 0 ? '落後' : '超前'} ${f(along.abs())} m'
        '（約 ${f(lag)} 秒，${_ekfAlong.length} 筆），橫向差中位數 ${f(cross)} m；'
        '位置標準差 ${loc == null ? '-' : f(loc.posStdM)} m、航向標準差 ${loc == null ? '-' : f(loc.headingStdDeg)}°'
        '${loc != null && !loc.headingValid ? '（航向未校正）' : ''}；'
        '車速比例 ${loc == null ? '-' : loc.speedScale.toStringAsFixed(3)}（GPS 車速採用 $_ekfSpd 筆）；'
        '道路比對用 EKF $_srcEkfN 次、GPS $_srcGpsN 次（目前 ${_src.useEkf ? 'EKF' : 'GPS，${_src.why}'}）；'
        '馬氏距離擋下 $_ekfGated 筆、太舊沒套用 $_ekfStale 筆、時間戳沒更新跳過 ${_pos.oldFixes} 筆；$estTxt');
    if (_logOpen) {
      OsmExpLog.instance.write('ekf_stats', {'s': secs, 'n': _ekfUpd, 'rej': _ekfRej, 'reset': _ekfReset,
        'along_med': _r(along), 'lag_med': _r(lag), 'cross_med': _r(cross), 'samples': _ekfAlong.length,
        'pos_std': _r(loc?.posStdM), 'hd_std': _r(loc?.headingStdDeg), 'hd_ok': loc?.headingValid,
        'lag_est': _r(est?.lagSec), 'lag_corr': _r(est?.corr), 'lag_n': est?.n, 'lag_ego_std': _r(est?.egoStd),
        'scale': _r3(loc?.speedScale), 'scale_std': _r3(_ekf.initialized ? _ekf.speedScaleSigma : null), 'spd_n': _ekfSpd,
        'src_ekf': _srcEkfN, 'src_gps': _srcGpsN, 'gated': _ekfGated, 'stale_fix': _ekfStale,
        'old_fix': _pos.oldFixes,
        'lag_applied': _r(_ekf.extraLagSec), 'lag_why': _lagLearn.lastWhy, 'lag_extra': _r(_lagLearn.lastExtra), 'lag_sharp': _r3(_lagLearn.lastSharp),
        'lag_chain': _lagLearn.chain.length, 'age_med': _r(ageMed.isFinite ? ageMed : null)});
    }
    _ekfUpd = _ekfRej = _ekfReset = _ekfSpd = 0;
    _srcEkfN = _srcGpsN = _ekfStale = _ekfGated = 0;
    _pos.oldFixes = 0;
    _ekfAlong.clear();
    _ekfLag.clear();
    _ekfCross.clear();
  }

  /// 學習補償（每 30 秒，和 GPS 統計同時）：車速比例、目前所在格子的高度偏差（每 60 秒）、保存（每 60 秒）
  void _learnTick(DateTime now) {
    final today = learnDay(now);
    _learnScale();
    final f = _fix;
    if (f != null && (_learnElevAt == null || now.difference(_learnElevAt!) >= learnElevEvery)) {
      final (b, bn, stale) = _height.biasInfo(now.millisecondsSinceEpoch / 1000);
      if (b != null && !stale) {
        _learnElevAt = now;
        final v = _learned.putElev(f.latitude, f.longitude, b, today);
        if (_logOpen) {
          final (ca, cb) = ElevBiasCells.cellOf(f.latitude, f.longitude);
          OsmExpLog.instance.write('learn_upd', {'kind': 'elev', 'cell': ElevBiasCells.keyOf(ca, cb), 'bias': _r(b), 'n': bn, 'v': _r(v)});
        }
      }
    }
    _learnPitch(now);
    if (_learned.dirty && (_learnSaveAt == null || now.difference(_learnSaveAt!) >= learnSaveEvery)) {
      _learnSaveAt = now;
      unawaited(_learned.save());
    }
  }

  /// 俯仰偏差：這趟樣本夠了就每 [learnElevEvery] 保存一次（[force] = 結束時不管間隔）
  void _learnPitch(DateTime now, {bool force = false}) {
    if (!_pitch.tripReady) return;
    if (!force && _learnPitchAt != null && now.difference(_learnPitchAt!) < learnElevEvery) return;
    final b = _pitch.bias;
    if (b == null) return;
    _learnPitchAt = now;
    if (_learned.putPitch(b, learnDay(now)) && _logOpen) {
      OsmExpLog.instance.write('learn_upd', {'kind': 'pitch', 'v': _r3(b), 'n': _pitch.samples.length});
    }
  }

  /// 俯仰偏差（2026-12-18）：記這筆定位的歷史，可信平面路收一個偏差樣本，
  /// 回傳給 ④ 投票的「修正後 15 秒高度變化」與原因（ok / no_bias / no_dist / InsService.heightD15 的原因）
  (double?, String) _pitchStep(OsmRoads roads, OsmGround g, RoadMatch m, DateTime now) {
    final ms = now.millisecondsSinceEpoch;
    final gnd = g.on(m);
    final flat = !m.ambiguous && roads.level(m.way) == 0 && !roads.isBridgeOrTunnel(m.way) && _speed() > pitchMinSpeed;
    _pbHist.add((ms, _odo, gnd, flat));
    while (_pbHist.isNotEmpty && ms - _pbHist.first.$1 > pitchHistMs) {
      _pbHist.removeAt(0);
    }
    final ins = InsService.instance;
    final (pd, pw) = ins.heightD15();
    final span = ins.heightD15SpanS();
    double? dist, dGnd;
    var allFlat = false;
    if (pd != null && span != null && span.isFinite && span >= 10) {
      final t0 = ms - (span * 1000).round();
      var i0 = -1;
      for (var i = 0; i < _pbHist.length; i++) {
        if (i0 < 0 || (_pbHist[i].$1 - t0).abs() < (_pbHist[i0].$1 - t0).abs()) i0 = i;
      }
      if (i0 >= 0 && (_pbHist[i0].$1 - t0).abs() <= 2000) {
        final h0 = _pbHist[i0];
        dist = _odo - h0.$2;
        if (gnd != null && h0.$3 != null) dGnd = gnd - h0.$3!;
        allFlat = true;
        for (var i = i0; i < _pbHist.length; i++) {
          final h = _pbHist[i];
          if (!h.$4 || h.$3 == null || (i > i0 && h.$1 - _pbHist[i - 1].$1 > pitchMaxGapMs)) {
            allFlat = false;
            break;
          }
        }
      }
    }
    String sWhy;
    if (pd == null || pw != 'ok') {
      sWhy = pw;
    } else if (dist == null) {
      sWhy = 'no_hist';
    } else if (!allFlat || dGnd == null) {
      sWhy = 'not_flat';
    } else {
      _pitch.add(pd, dGnd, dist);
      sWhy = _pitch.lastWhy;
    }
    final pdc = pd == null || dist == null ? null : _pitch.correct(pd, dist, dGnd);
    final why = pd == null ? pw : dist == null ? 'no_dist' : pdc == null ? 'no_bias' : pw;
    _pbLog = {
      'b': _r3(_pitch.bias), 'src': _pitch.src, 'n': _pitch.samples.length, 'saved': _r3(_pitch.saved),
      'd15': _r(pd), 'd15c': _r(pdc), 'dist': _r(dist), 'dgnd': _r(dGnd), 'span': _r(span),
      's': _r3(_pitch.lastSample), 's_why': sWhy, 'why': why,
    };
    return (pdc, why);
  }

  /// EKF 車速比例收斂（標準差 < 0.01）就記下來
  void _learnScale() {
    if (!_ekf.initialized) return;
    _learned.putScale(_ekf.speedScale, _ekf.speedScaleSigma, learnDay(DateTime.now()));
  }

  static bool _motorway(OsmRoads roads, RoadMatch m) {
    final c = roads.wayClass(m.way);
    return c == 0 || c == 8;
  }

  /// 測速照相（2026-12-16）：比對結果往前找測速點。
  /// 第二輪：上下重疊分不出來時，每一層都要找得到測速點才當目標（有一層沒有 → 不切，記 stk_skip）；
  /// 每層都有 → 取速限最高的（同速限取最近的）。理由：台灣的上下層測速點多半只裝在其中一層
  /// （五楊高架 / 國1、台61 高架 / 平面、市區高架 / 底下平面路），只有一層有時切換錯層的機率很高；
  /// 每層都有時，不論在哪一層前方都真的有測速點，取最寬鬆的速限只會少切、不會多切
  void _spdFind(OsmRoads roads, RoadMatch? m, double odo, {String src = 'road'}) {
    final cams = _spdCams;
    _SpdTarget? t;
    _spdStkSkip = null;
    if (cams != null && _spdMode != 'off' && m != null) {
      final fastOnly = _spdMode == 'fast';
      CameraAhead? best;
      if (m.ambiguous) {
        final st = cams.aheadStacked(roads, [m, ...m.alts], fastOnly: fastOnly);
        best = st.best;
        final seen = st.seen;
        if (st.miss > 0 && seen != null) {
          _spdStkSkip = {'layers': 1 + m.alts.length, 'miss': st.miss, 'near_id': seen.cam.id, 'near_d': _r(seen.d)};
        }
        src = 'stacked';
      } else {
        best = cams.ahead(roads, m, fastOnly: fastOnly);
      }
      if (best != null) {
        t = _SpdTarget(best.cam, best.d, best.off, odo,
            fast: best.fast, limitKph: best.limitKph, way: best.way, src: src, looseBearing: best.looseBearing);
      }
    }
    _spdSet(t);
    _spdLeftCheck(roads, m);
  }

  /// 上下重疊時有層沒有測速點、這次不切（log 用；null = 沒發生）
  Map<String, Object?>? _spdStkSkip;
  /// 區間測速：連續幾次比對到已經離開區間道路（[OsmCameras.leftSection]）
  int _spdOffN = 0;
  /// 區間測速離開道路的判斷：連續 [spdLeaveFixes] 次確定比對（不是重疊分不出、不是高度選的）都已經不在區間道路上
  static const spdLeaveFixes = 3;
  bool _spdLeft = false;

  void _spdLeftCheck(OsmRoads roads, RoadMatch? m) {
    final cur = _spd;
    if (cur == null || !cur.cam.isSection || cur.way < 0 || m == null || m.ambiguous || _heightPicked) {
      if (cur == null || !cur.cam.isSection) {
        _spdOffN = 0;
        _spdLeft = false;
      }
      return;
    }
    if (_spdNow(cur) > 0) {
      _spdOffN = 0; // 還沒進區間
      return;
    }
    if (OsmCameras.leftSection(roads, m, cur.way)) {
      _spdOffN++;
      if (_spdOffN >= spdLeaveFixes && !_spdLeft) {
        _spdLeft = true;
        if (_logOpen) {
          OsmExpLog.instance.write('spdcam_left', {'id': cur.cam.id, 'd': _r(_spdNow(cur)), 'sec': _r(cur.cam.sectionLenM),
            'way': m.way, 'name': roads.wayName(m.way), 'ref': roads.wayRef(m.way)});
        }
      }
    } else {
      _spdOffN = 0;
    }
  }

  /// 換測速目標：舊的還沒通過離開距離（車速 × 3 s；區間：區間終點之後）而且（正在為它切 E2E，或就在眼前 25 m 內）
  /// → 保留舊的。第四版依使用者「交回是過測速點才交回」：切了之後比對暫時找不到、找到別的，都不換掉
  void _spdSet(_SpdTarget? t) {
    final cur = _spd;
    if (cur != null && t?.cam.id != cur.cam.id && _spdHolding(cur)) return;
    if (t?.cam.id != cur?.cam.id) {
      _spdOffN = 0;
      _spdLeft = false;
    }
    _spd = t;
  }

  /// [t] 還沒通過離開距離，而且正在為它切 E2E、就在眼前 25 m 內、或在它的測速區間內（區間內降速交回後再超速要能再切）
  bool _spdHolding(_SpdTarget t) {
    final dc = _spdNow(t);
    // 第二輪：區間測速中已經確定離開區間道路（下交流道、轉進別條路）→ 不再保留
    if (t.cam.isSection && dc < 0 && _spdLeft && identical(t, _spd)) return false;
    final end = -(t.cam.isSection ? t.cam.sectionLenM : 0) - CameraDecider.exitM(_speed());
    return dc >= end && (dc < 25 || (t.cam.isSection && dc < 0) || (_spdDecider.active && _spdDecider.activeId == t.cam.id));
  }

  /// 超速語音提示（第五版）：為某支測速點切到 E2E 的那一刻送一次（值 = 測速點速限 km/h）；app.dart 播語音
  /// over：當下車速比測速點速限高（只有「關閉（僅語音通知）」會有沒超速也播的情況）
  final _spdcamAlerts = StreamController<({int limit, bool over})>.broadcast();
  Stream<({int limit, bool over})> get spdcamAlerts => _spdcamAlerts.stream;
  /// 車速比測速點速限高超過這個值（km/h）就不播語音（第五版，依使用者「超速超過 40 km 不播報語音」）
  static const spdVoiceMaxOverKph = 40.0;
  /// 已經播過的測速點 id（同一支只播一次；區間內降速交回後再切不重播）
  String? _spdSpokenId;
  /// 超速語音開關（第六版；false = 靜音，E2E 照切）
  bool _spdVoice = true;
  // 2026-12-17：彎道（osm_curve.dart）
  final _curveDecider = CurveDecider();
  String _curveDist = curveDistDefault;
  CurveInfo? _curve;
  double _curveOdo = 0;
  List<CurvePt> _curvePts = const [];
  /// 不判斷彎道的原因（null = 照常）：no_road / stacked / gps
  String? _curveBlock = 'no_road';

  /// 前方曲率與急彎點（每次比對道路後）
  void _curveFind(OsmRoads roads, RoadMatch? m, double odo) {
    if (m == null || m.ambiguous) {
      _curve = null;
      _curvePts = const [];
      _curveBlock = m == null ? 'no_road' : 'stacked';
      return;
    }
    final c = OsmCurve.analyze(roads, m, chord: OsmCurve.chordFor(_speed()));
    _curve = c;
    _curveOdo = odo;
    _curvePts = c == null ? const [] : CurveDecider.sharpPoints(c, odo);
    _curveBlock = null;
  }

  double _spdNow(_SpdTarget t) => t.d - (_odo - t.odo);

  void _setTarget(_Target? t) {
    final cur = _cur;
    if (cur != null && t?.id != cur.id && _dNow(cur) < holdWithinM) {
      // 換目標了，但舊目標就在眼前（通過中）：保留到通過 15 m
      if (_hold == null || _hold!.id != cur.id) _hold = cur;
    }
    if (t != null && _hold != null && t.id == _hold!.id) _hold = null; // 同一個路口：延續
    _cur = t;
  }

  double _dNow(_Target t) => t.d - (_odo - t.odo);

  static double _median(List<double> x) {
    if (x.isEmpty) return double.nan;
    final s = [...x]..sort();
    return s[s.length ~/ 2];
  }

  /// 每 30 秒一行：GPS 收到幾筆、精度太差捨棄幾筆、到達間隔、定位時間到收到的延遲
  void _gpsStats(DateTime now) {
    _gpsStatsAt ??= now;
    if (now.difference(_gpsStatsAt!) < gpsStatsEvery) return;
    final secs = now.difference(_gpsStatsAt!).inSeconds;
    String f(double v) => v.isFinite ? v.toStringAsFixed(1) : '-';
    final maxGap = _gpsGaps.isEmpty ? double.nan : _gpsGaps.reduce(math.max);
    final noFix = _gpsLastArrive == null ? '從未收到' : '${f(now.difference(_gpsLastArrive!).inMilliseconds / 1000)} 秒前';
    debugPrint('[opview] 動態E2E-OSM GPS（$secs 秒）：收到 $_gpsN 筆、精度超過 ${gpsMaxAcc.round()} m 捨棄 $_gpsBadAcc 筆，'
        '間隔中位數 ${f(_median(_gpsGaps))} 秒 / 最長 ${f(maxGap)} 秒，定位延遲中位數 ${f(_median(_gpsAges))} 秒，最後一筆 $noFix');
    if (_logOpen) {
      OsmExpLog.instance.write('gps_stats', {'s': secs, 'n': _gpsN, 'bad_acc': _gpsBadAcc,
        'gap_med': _r(_median(_gpsGaps)), 'gap_max': _r(maxGap), 'age_med': _r(_median(_gpsAges))});
    }
    _ekfStats(secs, ageMed: _median(_gpsAges));
    _learnTick(now);
    _gpsStatsAt = now;
    _gpsN = _gpsBadAcc = 0;
    _gpsGaps.clear();
    _gpsAges.clear();
  }

  void _onTick(int gen) {
    if (gen != _gen) return;
    final now = DateTime.now();
    final dt = (now.difference(_lastTick ?? now).inMicroseconds / 1e6).clamp(0.0, 1.0);
    _lastTick = now;
    final v = _speed();
    _odo += v * dt;
    // EKF 推算（影子）：comma 角速度（模型 orientationRate，沒有時方向盤推算；右轉為正 = 順時針）
    final ui = _ui;
    final tm = _mono();
    // 2026-12-25：comma 的 vEgo 倒車時也是正值 → R 檔時給 EKF 負車速（原本往車頭方向推，停車場倒車會差到約 20 m）。
    // 模型角速度是車身實際轉動，倒車不用變號；方向盤推算的（v·tanδ／L）要跟著車速變號
    final rev = ui != null && ui.isConnected && ui.gearShifter == 'reverse';
    var yawNow = ui != null && ui.isConnected ? ui.egoYawRate : null;
    if (rev && yawNow != null && ui.egoYawRateSource == 'steering') yawNow = -yawNow;
    _lastYawForLog = yawNow;
    _ekf.predict(rev ? -v.abs() : v, yawNow, tm);
    if (ui != null && ui.isConnected && ui.vEgo.isFinite) { // 只收 comma vEgo（GPS 車速自己比自己沒意義）
      _lagEgo.add((tm, v));
      while (_lagEgo.isNotEmpty && tm - _lagEgo.first.$1 > _lagWindowSec + 3) {
        _lagEgo.removeAt(0);
      }
    }
    _odoHist.add((now.millisecondsSinceEpoch, _odo));
    while (_odoHist.length > 60) {
      _odoHist.removeAt(0);
    }
    // 2026-12-14：定位逾時 → 來源退回 GPS、原因 stale（斷訊時本來就不比對；這是讓狀態與紀錄不停在最後的值）
    _pos.tick(_fixAt == null ? double.infinity : now.difference(_fixAt!).inMicroseconds / 1e6);
    final stale = _fixAt == null || now.difference(_fixAt!) > fixStale;
    if (stale && !_tunnelTick(now) && !_ekfDrTick(now)) {
      // 定位太舊：狀態顯示「定位太舊」；目前目標先照 comma 車速推算，超過 targetKeep 才放掉
      if (_fixAt == null || now.difference(_fixAt!) > targetKeep) {
        _cur = null;
        _next = null;
        // 測速照相：正在為它切 E2E 而且還沒通過 → 照 comma 里程繼續推算，通過後才交回（第四版）
        final sp = _spd;
        if (sp == null || !_spdHolding(sp)) _spd = null;
        // 彎道：切了就照 comma 里程推算到通過；還沒切 → 不再判斷新的
        if (!_curveDecider.active) {
          _curve = null;
          _curvePts = const [];
          _curveBlock = 'gps';
        }
      }
      _known = false;
      _unknownWhy = 'gps';
    }
    _gpsStats(now);
    // 2026-12-24：舊目標保留到和 ExpDecider 同一個距離（過 passM）就放，同一個 tick 換到新目標。
    // 原本 −12 m 才放、ExpDecider 在 −10 m 就不算，中間 2 m 沒有候選，低速時超過 0.5 秒防彈跳就送出 null
    final hold = _hold;
    if (hold != null && _dNow(hold) < -ExpDecider.passM) _hold = null;
    // 2026-12-24：目前目標過了 passM、新的定位還沒來換目標 → 直接接上預先找好的下一個（距離照里程推算）；
    // 下一個還在 [OsmRoads.maxAheadM] 外就先不接（下一筆定位照樣找不到它，接了反而跳一下）
    final cur0 = _cur, nx = _next;
    if (_hold == null && cur0 != null && _dNow(cur0) < -ExpDecider.passM && nx != null && nx.id != cur0.id &&
        _dNow(nx) >= -ExpDecider.passM && _dNow(nx) <= OsmRoads.maxAheadM) {
      _cur = nx;
      _next = null;
      _nextN++;
      if (_logOpen) OsmExpLog.instance.write('tgt_next', {'from': cur0.id, 'to': nx.id, 'd': _r(_dNow(nx)), 'v': _r(v)});
    }
    final jn0 = _jn, jx = _jnNext;
    if (jn0 != null && _dNow(jn0) < -ExpDecider.passM && jx != null && jx.id != jn0.id) {
      _jn = jx;
      _jnNext = null;
    }
    // 2026-12-09：相機確認過的路口（沒標號誌、但看到號誌）也是 E2E 目標；比目前目標近就用它
    var t = _hold ?? _cur;
    final cf = _camConf;
    if (cf != null && _dNow(cf) >= -ExpDecider.passM && (t == null || _dNow(cf) < _dNow(t))) t = cf;
    final d = t == null ? null : _dNow(t);
    _lastT = t;
    // 相機：上下重疊 / 相鄰平行道路，而且任一條候選道路前方 200 m 內有號誌 → 開（離開後保留 30 秒）
    final ct = _camTarget;
    final cd = ct == null ? null : _dNow(ct);
    // 2026-12-09：車速上限（一般 80；省道上的號誌 / 平交道 90）以上不偵測（也不切換）：不延長相機需求（30 秒後停止）
    // 2026-12-09：相機用「相機目標」的上限——沒標號誌的路口 80 km/h（實車 17:08 台76：E2E 目標是省道號誌、上限 90，
    // 相機在 80–87 km/h 還在掃、還確認了交流道匯入點）。先算相機的，再算 E2E 目標的（_limitKph 會記 limit_by 給 log）
    final camLimit = ct == null ? null : _limitKph(ct);
    final limit = _limitKph(t);
    final fast = v * 3.6 >= limit;
    final camFast = fast || (camLimit != null && v * 3.6 >= camLimit);
    // 2026-12-22：相機依車速和辨識延遲提早開始掃描、確認距離也加上延遲（所有相機目標：沒標號誌的路口、上下層、相鄰道路）
    final scanM = _camScanM(v);
    if (!camFast && _fixAt != null && now.difference(_fixAt!) <= fixStale && cd != null && cd <= scanM && cd >= -ExpDecider.passM) {
      _camWantUntil = now.add(cameraLinger);
    }
    // signalAhead 每 tick 都要呼叫（累計看到號誌後開過的距離；背景偵測時沒有別人呼叫）
    final od = ObjectDetectionService.instance;
    _camSeen = od.signalAhead(v);
    // 2026-12-09：重疊 / 相鄰道路——相機兩次看到號誌（前方 200 m 內有候選號誌時）→ 確認前方路口、暫停掃描；
    // 過路口 10 m 或逾時 → 解除、恢復掃描。確認只讓 >= 70 km/h 也能照 OSM 距離切換（相機不單獨決定）
    final conf = _camConf;
    if (conf != null && (_dNow(conf) < -ExpDecider.passM || now.difference(_camConfAt!) > camConfMax)) {
      debugPrint('[opview] 背景號誌偵測：路口確認解除（${_dNow(conf) < -ExpDecider.passM ? '已過路口' : '逾時'}），恢復掃描');
      if (_logOpen) OsmExpLog.instance.write('cam_conf', {'on': false, 'target': conf.id, 'd': _r(_dNow(conf))});
      _camConf = _camConfAt = null;
    } else if (conf == null && !camFast && _camSeen && ct != null && cd != null && cd <= _camConfM(v) &&
        cd > 0) { // 2026-12-21：已經過的路口不確認（原本 >= −10 m，路口中央 / 剛過才確認也會切 E2E）
      _camConf = ct;
      _camConfAt = now;
      od.intersection.clear();
      _camLastAt = null; // 暫停期間不算進「兩張間隔」
      debugPrint('[opview] 背景號誌偵測：兩次看到號誌，確認前方路口（${cd.round()} m，${ct.src}，${(v * 3.6).round()} km/h），暫停掃描');
      if (_logOpen) OsmExpLog.instance.write('cam_conf', {'on': true, 'target': ct.id, 'd': _r(cd), 'src': ct.src, 'v': _r(v)});
    }
    _camera = _camConf != null;
    // 暫停掃描：已確認路口，或車速 >= 相機目標的上限（模型不釋放）
    od.signalPaused = _camConf != null || camFast;
    // 重疊 / 相鄰道路：照 OSM 距離，>= 70 km/h 要相機確認過（ExpDecider.stackedOsmKph）
    // 2026-12-25：號誌點畫在路口中心 → 最小距離多算停止線 10 m（ExpDecider.stopMFor）
    _stopM = ExpDecider.stopMFor(t?.d, t?.centerD);
    _decider.update(dt, d, v, targetId: t?.id, stacked: (_stacked || _adjacent > 0) && _known, camera: _camera, limitKph: limit,
        rttS: _rttS, stopM: _stopM);
    // 2026-12-16：測速照相（和號誌各自判斷；沒有車速上限）
    final st = _spd;
    if (st != null && _spdNow(st) < -(st.cam.isSection ? st.cam.sectionLenM : 0) - CameraDecider.exitM(v) - 30) _spd = null;
    final sp = _spd;
    _spdD = sp == null ? null : _spdNow(sp);
    _spdDecider.update(dt, _spdD, v, id: sp?.cam.id, limitKph: sp?.limitKph ?? 0,
        sectionLenM: sp != null && sp.cam.isSection ? sp.cam.sectionLenM : 0, fast: sp?.fast ?? true,
        tolKph: _spdTest ? 0 : _spdTol, enabled: _spdMode != 'off', alertOnly: _spdTest);
    // 2026-12-08 第三版：只送 E2E（'blended'）或不介入（null）——遠離路口交回 comma 的 long_blend.py / AEM 判斷
    // 2026-12-16：號誌或測速照相任一個要 E2E 就送 'blended'
    // 第五版：為新的測速點切到 E2E → 語音提示一次
    final spokeFor = _spdDecider.active ? _spdDecider.activeId : null;
    if (spokeFor != null && spokeFor != _spdSpokenId && sp != null && sp.cam.id == spokeFor) {
      _spdSpokenId = spokeFor;
      // 依使用者「超速超過 40 km 不播報語音」：切的那一刻車速比速限高超過 40 km/h → 這支不播（E2E 照切）
      final over = v * 3.6 - sp.limitKph;
      // 僅語音通知（不切換e2e）：不管車速多少都播
      final skip = !_spdTest && over > spdVoiceMaxOverKph;
      if (!skip && _spdVoice) _spdcamAlerts.add((limit: sp.limitKph, over: over > 0));
      if (_logOpen) {
        OsmExpLog.instance.write('spdcam_voice', {'id': spokeFor, 'limit': sp.limitKph, 'd': _r(_spdD), 'v': _r(v),
          'over_kph': _r(over), 'skip': skip, 'muted': !_spdVoice, if (_spdTest) 'test': true});
      }
    }
    if (sp == null) _spdSpokenId = null;
    // 2026-12-17：彎道（急彎前、車速比建議過彎車速高 → E2E；osm_curve.dart CurveDecider）
    _curveDecider.update(dt, _odo, v, _curvePts, dist: _curveDist, block: _curveBlock, rttS: _rttS);
    final cc = _curveDecider.crit;
    final cmd = _decider.command ?? _spdDecider.command ?? _curveDecider.command;
    _cmdSrc = _decider.command != null ? 'signal' : _spdDecider.command != null ? 'spdcam'
        : _curveDecider.command != null ? 'curve' : null;
    final changed = cmd != _lastCmd;
    if (changed) {
      if (_logOpen) {
        OsmExpLog.instance.write('exp_cmd', {'mode': cmd, 'prev': _lastCmd, 'd': _r(d), 'v': _r(v), 'why': _decider.why,
          'src': _cmdSrc, 'cam_d': _r(_spdD), 'cam_limit': sp?.limitKph, 'cam_tol': _spdTol,
          'cam_why': _spdDecider.why,
          'curve_d': cc == null ? null : _r(cc.odo - _odo), 'curve_kph': cc == null ? null : _r(cc.vt * 3.6),
          'curve_why': _curveDecider.why});
      }
      debugPrint('[opview] 動態E2E-OSM指令：${cmd ?? '不要求'}（${_cmdSrc == 'spdcam' ? '測速照相 ${sp?.limitKph} km/h '
          '${_spdD?.round()} m' : _cmdSrc == 'curve' && cc != null ? '彎道 建議 ${(cc.vt * 3.6).round()} km/h '
          '${(cc.odo - _odo).round()} m' : d == null ? '-' : '${d.round()} m'}，${(v * 3.6).round()} km/h）');
      _lastCmd = cmd;
    }
    if (changed || _lastSend == null || now.difference(_lastSend!) >= sendEvery) {
      _lastSend = now;
      unawaited(_send(gen, cmd, t, d, v));
    }
    _publish(target: t, d: d);
  }

  /// 隧道推算（2026-12-14）：定位太舊時每 tick 呼叫；回傳 true = 正在推算（位置吸附在道路上，目標照常更新）
  bool _tunnelTick(DateTime now) {
    final roads = _roads;
    if (roads == null) return false;
    if (!_tun.active) {
      final tr = _trusted, at = _trustedAt;
      if (_tunDone || tr == null || at == null || now.difference(at) > tunnelTrustMax) return false;
      if (_tunAt != null && now.difference(_tunAt!) < sendEvery) return false;
      _tunAt = now;
      final tdx = TdxTrafficService.instance.tunnelHint();
      if (!_tun.tryStart(roads, tr, _trustOdo, _odo, scale: _ekf.current(_mono())?.speedScale ?? 1, tdxHint: tdx)) return false;
      final m = _tun.current!;
      debugPrint('[opview] 動態E2E-OSM：定位中斷、判斷是隧道（${_tun.source == 'osm' ? 'OSM' : 'TDX「${_tun.tdxName}」'}），'
          '吸附 ${roads.wayName(m.way)}，從最後定位處沿路推算 ${_tun.distance.round()} m');
      if (_logOpen) {
        OsmExpLog.instance.write('tunnel', {'on': true, 'src': _tun.source, 'tdx': _tun.tdxName, 'd': _r(_tun.distance),
          'way': m.way, 'name': roads.wayName(m.way), 'in': roads.isTunnel(m.way)});
      }
      if (_ekfDr) _ekfDrEnd('tunnel');
      _tunApply(roads, m);
      return true;
    }
    if (_tunAt != null && now.difference(_tunAt!) < sendEvery) return true; // 兩次推算之間：目標照里程推算
    _tunAt = now;
    final e = _ekf.current(_mono());
    final m = _tun.step(roads, _odo, speed: _speed(),
        ekf: e != null && e.headingValid ? (lat: e.lat, lon: e.lon, hd: e.bearingDeg) : null);
    if (m == null) {
      _tunnelEnd(_tun.exitWhy ?? 'end');
      return false;
    }
    _tunApply(roads, m);
    return true;
  }

  void _tunApply(OsmRoads roads, RoadMatch m) {
    final (la, lo, _) = roads.positionOf(m);
    _drPos = (la, lo, _odo);
    _match = m;
    _known = true;
    _stacked = false;
    _adjacent = 0;
    _camTarget = null;
    _jn = null;
    _heightPicked = false;
    _spdFind(roads, m, _odo, src: 'tunnel');
    // 2026-12-23：關閉 → 沒有目標；全部路口 → 含沒標號誌的路口（國道除外）
    final aj = _sigMode.allJunctions && junctions && !_motorway(roads, m);
    final a = !_sigMode.enabled ? null : roads.ahead(m, junctions: aj);
    _Target? t;
    if (a != null) {
      final c = roads.centerOf(a.point);
      t = _Target(c != null ? 'c$c' : 'p${a.point}', a.d, a.centerD, a.kind, a.road, 'tunnel', _odo);
    }
    // 2026-12-24：隧道推算每 0.5 秒才重找，一樣預先找好下一個
    String idOf(RoadAhead x) {
      final c = roads.centerOf(x.point);
      return c != null ? 'c$c' : 'p${x.point}';
    }
    final nx = pickNextE2eTarget(roads.aheadList(m, junctions: aj, maxM: OsmRoads.nextMaxM), a, idOf, mode: _sigMode);
    _next = nx == null ? null : _Target(idOf(nx), nx.d, nx.centerD, nx.kind, nx.road, 'tunnel', _odo);
    _jnNext = null;
    _setTarget(t);
  }

  void _tunnelEnd(String why) {
    final d = _tun.distance, src = _tun.source;
    _tun.stop(why);
    _tunDone = why != 'gps';
    final why2 = switch (why) {
      'gps' => '收到定位', 'road_end' => '道路走到盡頭', 'left_tunnel' => '出隧道還沒有定位', 'max' => '推算超過上限',
      'heading' => '轉向和道路不合、重新比對不到', _ => why };
    debugPrint('[opview] 動態E2E-OSM：隧道推算結束（$why2，推算 ${d.round()} m，改接岔路 ${_tun.reanchors} 次）');
    if (_logOpen) {
      OsmExpLog.instance.write('tunnel', {'on': false, 'why': why, 'src': src, 'd': _r(d), 'reanchors': _tun.reanchors,
        if (why == 'gps') 'gate': _exitGate.why});
    }
  }

  /// 斷訊時 EKF 推算（2026-12-14）：不是隧道（或隧道推算結束）時，用 EKF（角速度＋車速）的位置與航向每 0.5 秒比對道路。
  /// 回傳 true = 正在推算
  bool _ekfDrTick(DateTime now) {
    final roads = _roads;
    if (roads == null || _ekfDrDone) return false;
    final e = _ekf.current(_mono());
    final String? stop;
    if (_fixAt == null) {
      stop = 'no_fix';
    } else if (now.difference(_fixAt!) > ekfDrMaxAge) {
      stop = 'time';
    } else if (e == null || !e.headingValid) {
      stop = 'no_ekf';
    } else if (!(e.posStdM <= ekfDrMaxStd)) {
      stop = 'std';
    } else {
      stop = null;
    }
    if (stop != null) {
      if (_ekfDr) {
        _ekfDrEnd(stop);
      } else if (_fixAt != null) {
        _ekfDrDone = true; // 這次斷訊不能推算（EKF 不可靠）：等下一筆定位
      }
      return false;
    }
    if (_ekfDr && _ekfDrAt != null && now.difference(_ekfDrAt!) < sendEvery) return true;
    _ekfDrAt = now;
    if (!_ekfDr) {
      _ekfDr = true;
      debugPrint('[opview] 動態E2E-OSM：定位中斷，改用 EKF 推算（角速度＋車速）比對道路（位置標準差 ${e!.posStdM.toStringAsFixed(1)} m）');
      if (_logOpen) OsmExpLog.instance.write('ekf_dr', {'on': true, 'pos_std': _r(e.posStdM), 'hd_std': _r(e.headingStdDeg)});
    }
    _drPos = (e!.lat, e.lon, _odo);
    _matchAt(e.lat, e.lon, e.bearingDeg, _odo, now, fromFix: false);
    return true;
  }

  void _ekfDrEnd(String why) {
    if (!_ekfDr) return;
    _ekfDr = false;
    _ekfDrDone = why != 'gps';
    final e = _ekf.current(_mono());
    final why2 = switch (why) {
      'gps' => '收到定位', 'time' => '斷訊太久', 'std' => 'EKF 位置不確定度太大', 'no_ekf' => 'EKF 航向失效', 'tunnel' => '改用隧道推算',
      _ => why };
    debugPrint('[opview] 動態E2E-OSM：EKF 推算結束（$why2）');
    if (_logOpen) {
      OsmExpLog.instance.write('ekf_dr', {'on': false, 'why': why, 'pos_std': _r(e?.posStdM),
        if (why == 'gps') 'gate': _exitGate.why});
    }
  }

  static double? _r(double? x) => x == null || !x.isFinite ? null : (x * 10).roundToDouble() / 10;
  static double? _r3(double? x) => x == null || !x.isFinite ? null : (x * 1000).roundToDouble() / 1000;
  static String kindName(int k) =>
      switch (k) { roadKindSignal => 'signal', roadKindCrossing => 'crossing', roadKindRail => 'rail', _ => 'junction' };

  /// 車速上限（2026-12-09）：目標是號誌 / 行人穿越號誌 / 平交道，而且在省道上 → 90 km/h；其他 80 km/h。
  /// 省道：TDX 有在跑（開了 TDX、定位新鮮）就看 TDX（目前路段是 Highway；Freeway 國道沒有號誌、不放寬）；
  /// TDX 沒在跑才用 OSM 道路等級（trunk / primary，含 _link）
  double _limitKph(_Target? t) {
    _highLimitWhy = null;
    if (t == null || t.kind == roadKindJunction) return ExpDecider.maxKph;
    final tdx = TdxTrafficService.instance;
    if (tdx.hasFreshFix) {
      if (tdx.matchHint?.$1 == 'Highway') {
        _highLimitWhy = 'tdx';
        return ExpDecider.maxKphHigh;
      }
      return ExpDecider.maxKph;
    }
    final m = _match, roads = _roads;
    if (m != null && roads != null) {
      final c = roads.wayClass(m.way);
      if (c == 1 || c == 2 || c == 9 || c == 10) {
        _highLimitWhy = 'osm';
        return ExpDecider.maxKphHigh;
      }
    }
    return ExpDecider.maxKph;
  }
  String? _highLimitWhy;

  Future<void> _send(int gen, String? cmd, _Target? t, double? d, double v) async {
    if (gen != _gen) return; // 2026-12-20：已停止 / 重新開始的舊指令不送
    final host = _host;
    final now = DateTime.now();
    String? result;
    if (!osmControlAllowed) {
      // TestFlight 版：不送指令（commaOk = false → 不顯示 E2E 圖示）
      _commaStatus = '';
      _commaOk = false;
    } else if (host == null || host.isEmpty) {
      _commaStatus = '找不到 comma 的 IP';
      _commaOk = false;
    } else if (_skipUntil != null && now.isBefore(_skipUntil!)) {
      _commaStatus = 'comma 分支不支援（請更新 comma 分支）';
      _commaOk = false;
    } else if (_sending) {
      // 2026-12-19：上一筆還沒回來 → 記下最新這筆，送完補送（不寫 log，補送那次會寫）
      _resend = () => _send(gen, cmd, t, d, v);
      return;
    } else {
      _sending = true;
      final body = jsonEncode({
        'seq': ++_seq, 'mode': cmd, 'ttl_ms': cmdTtlMs,
        'reason': _cmdSrc == 'spdcam' ? 'spdcam' : _cmdSrc == 'curve' ? 'curve'
            : _decider.command == null && !_known ? _unknownWhy : _decider.why,
        'cam_m': _r(_spdD), 'cam_limit': _spd?.limitKph, 'cam_tol': _spdTol,
        'curve_m': _curveDecider.crit == null ? null : _r(_curveDecider.crit!.odo - _odo),
        'curve_kph': _curveDecider.crit == null ? null : _r(_curveDecider.crit!.vt * 3.6),
        'sig_m': _r(d), 'center_m': t?.centerD == null || d == null ? null : _r(d + (t!.centerD! - t.d)),
        'kind': t == null ? null : kindName(t.kind), 'road': t?.road ?? '', 'src': t?.src,
        'jn_m': _jn == null ? null : _r(_dNow(_jn!)),
      });
      final sw = Stopwatch()..start();
      try {
        final h = host.contains(':') && !host.startsWith('[') ? '[$host]' : host;
        final r = await (_client ?? http.Client())
            .post(Uri.parse('http://$h:$commaSettingsPort/api/opview/exp_command'),
                headers: {'Content-Type': 'application/json'}, body: body)
            .timeout(const Duration(seconds: 1));
        if (gen != _gen) return;
        result = '${r.statusCode}';
        if (r.statusCode == 404) {
          _skipUntil = DateTime.now().add(retryAfter404);
          _commaStatus = 'comma 分支不支援（請更新 comma 分支）';
          _commaOk = false;
        } else if (r.statusCode != 200) {
          _commaStatus = 'comma 回應 ${r.statusCode}';
          _commaOk = false;
        } else {
          _commaStatus = '';
          _commaOk = true;
          final rtt = sw.elapsedMicroseconds / 1e6;
          _lastRttMs = rtt * 1000;
          _rtts.add(rtt);
          while (_rtts.length > rttKeep) {
            _rtts.removeAt(0);
          }
        }
      } catch (e) {
        if (gen != _gen) return;
        result = 'err';
        _commaStatus = '連不到 comma :$commaSettingsPort';
        _commaOk = false;
      } finally {
        _sending = false;
      }
    }
    if (_logOpen && gen == _gen) _writeLog(cmd, t, d, v, result);
    final again = _resend;
    _resend = null;
    if (again != null && gen == _gen) unawaited(again());
  }

  /// 記錄用：目前比對到的那條路的地面高、所在層、橋 / 隧道、偏差，以及「GPS 高度 − 地面高 − 偏差」。只記錄，不影響判斷
  Map<String, Object?> _elevLog(OsmGround g, OsmRoads roads, RoadMatch m) {
    final gnd = g.on(m);
    final ts = DateTime.now().millisecondsSinceEpoch / 1000;
    final (b, bn, stale) = _height.biasInfo(ts);
    final a = _alt;
    final bh = _baro.track.h(ts);
    final (bb, bbn, _, _) = bh == null ? (null, 0, false, null) : _height.baroBiasInfo(ts);
    return {
      if (bh != null) 'b_h': bb == null || gnd == null ? null : _r(bh - gnd - bb),
      if (bh != null) 'b_bias_n': bbn,
      'gnd': _r(gnd), 'lv': roads.level(m.way),
      'bt': roads.isTunnel(m.way) ? 'tunnel' : roads.isBridgeOrTunnel(m.way) ? 'bridge' : null,
      'bias': _r(b), 'bias_n': bn, if (stale) 'bias_stale': true,
      'h': a == null || gnd == null || b == null ? null : _r(a - gnd - b),
    };
  }

  /// 記錄用：comma 姿態。src = 收到的 service（null = 沒收到：comma 分支沒有或沒訂到）；p / r = 裝置俯仰 / 滾轉（deg）；
  /// pc = 校準俯仰（liveCalibration rpyCalib[1]，deg）；rp = p + pc（車身俯仰 ≈ 道路坡度，deg；openpilot 的換算 ned_from_calib = ned_from_device · device_from_calib，小角度時俯仰相加）；vup = 往上速度（m/s）；
  /// h = 這一段積分出的相對高度、d15 = 15 秒高度變化（m）；ok = 最近一筆可用；n / n_ok = 收到 / 可用筆數；ep = 第幾段
  Map<String, Object?> _poseLog(UIState? ui) {
    final ps = PoseService.instance, tr = ps.track;
    if (ps.service == null) return {'src': null, 'data_lag': ui?.dataLagMs};
    final ts = DateTime.now().millisecondsSinceEpoch / 1000;
    final cal = ui != null && ui.rpyCalib.length == 3 && ui.rpyCalib[1].isFinite ? ui.rpyCalib[1] * 180 / math.pi : null;
    final p = tr.pitchDeg;
    final (lagMax, gapMax) = ps.takeMaxLag();
    return {
      'src': ps.service, 'ok': tr.lastOk, 'fresh': tr.fresh(ts),
      'p': _r3(p), 'r': _r3(tr.rollDeg), 'pc': _r3(cal), 'rp': p == null || cal == null ? null : _r3(p + cal),
      'vup': _r3(tr.vUp), 'h': _r(tr.h(ts)), 'd15': _r(tr.d15(ts)), 'n': tr.n, 'n_ok': tr.nOk, 'ep': tr.epoch,
      if (ps.inputsOK == false) 'in_bad': true, if (ps.sensorsOK == false) 'sens_bad': true,
      if (ps.posenetOK == false) 'posenet_bad': true,
      // 延遲：lag = 最新一筆姿態比這段連線最順時多晚到（ms）；lag_max / gap_max = 上一筆記錄之後最大的額外延遲 / 到達間隔；
      // data_lag = 全部 service 的同一種額外延遲（UIState.dataLagMs，用來比較加訂姿態前後）
      'lag': ps.lagMs, 'lag_max': lagMax, 'gap_max': gapMax, 'data_lag': ui?.dataLagMs,
      // 排序（MonoGate）：ok 接受、dup 重複、ooo 亂序（都丟掉）、drop 估算掉的筆數、gap 中斷 > 1 秒、jump comma 重開機
      'ord': ps.gate.log(),
    };
  }

  void _writeLog(String? cmd, _Target? t, double? d, double v, String? result) {
    final f = _fix, m = _match, roads = _roads, ui = _ui;
    final hint = TdxTrafficService.instance.matchHint;
    _logN++;
    // EKF：用融合位置與航向另外比對一次道路、往前找號誌，和目前的結果並排記錄（v2.1.0 起判斷用的 [_match] 平常也是 EKF；
    // 這裡是每 0.5 秒的即時結果，退回 GPS 時可以對照）
    final ekf = _ekf.current(_mono());
    RoadMatch? em;
    RoadAhead? ea;
    if (ekf != null && ekf.headingValid && roads != null) {
      final prev = _ekfMatch;
      em = roads.match(ekf.lat, ekf.lon, ekf.bearingDeg, v, prev: prev, prevTrusted: prev != null && !prev.ambiguous,
          tdxAuth: hint?.$1, tdxRoad: hint?.$2);
      _ekfMatch = em;
      if (em != null) ea = roads.ahead(em);
    }
    OsmExpLog.instance.write('exp', {
      'n': _logN,
      if (f != null) 'gps': {
        'lat': f.latitude, 'lon': f.longitude, 'acc': _r(f.accuracy), 'spd': _r(f.speed), 'hd': _r(f.heading),
        'age_ms': _fixAt == null ? null : DateTime.now().difference(_fixAt!).inMilliseconds,
        // 2026-12-16：每筆都記手機 GPS 高度（橢球高）與垂直精度，用來量雜訊、訂「15 秒高度變化」門檻；只記錄，不影響判斷
        'alt': _r(_alt), 'vacc': _r(_vAcc),
      },
      // 2026-12-16：氣壓計（has = null 還不知道 / false 沒有；h = 標準大氣高度 1 秒中位數，扣擾動後）
      'baro': () {
        final ts = DateTime.now().millisecondsSinceEpoch / 1000;
        return {'has': _baro.has, if (_baro.has == true) ...{
          'p': _baro.track.lastP == null ? null : (_baro.track.lastP! * 100).roundToDouble() / 100,
          'h': _r(_baro.track.h(ts)), 'd15': _r(_baro.track.d15(ts)), 'n': _baro.samples, 'jumps': _baro.track.jumps,
          'fresh': _baro.track.fresh(ts)}};
      }(),
      // 2026-12-17：comma 姿態（livePose / deviceMotion）：俯仰角、積分出的高度變化。只記錄，不參與選層（見 pose.dart）
      'pose': _poseLog(ui),
      // 2026-12-17：慣導（移植 Candy gps_ins_fuser，ins_fuser.dart）：GPS 斷訊 / 凍住時推算的位置與高度。只記錄，不參與選層
      'ins': InsService.instance.log(ekfLat: ekf?.lat, ekfLon: ekf?.lon, gpsAlt: _alt),
      // 2026-12-18：comma 俯仰偏差學習（b = 用的偏差度、src = trip / saved、n = 這趟樣本數、d15c = 修正後 15 秒高度變化、
      // s / s_why = 這筆樣本與沒收的原因、why = 給 ④ 的原因）
      if (_pbLog != null) 'pb': _pbLog,
      if (_ground != null && m != null && roads != null) 'elev': _elevLog(_ground!, roads, m),
      'pos_src': _tun.active ? 'tunnel' : _ekfDr ? 'ekf_dr' : _src.useEkf ? 'ekf' : 'gps', 'pos_why': _src.why,
      'heading': _r(_heading), 'v': _r(v), if (ui?.gearShifter == 'reverse') 'rev': true, 'v_src': ui != null && ui.isConnected ? 'vEgo' : 'gps',
      if (ekf != null) 'ekf': {
        'lat': ekf.lat, 'lon': ekf.lon, 'hd': _r(ekf.bearingDeg), 'hd_ok': ekf.headingValid,
        'pos_std': _r(ekf.posStdM), 'hd_std': _r(ekf.headingStdDeg), 'scale': _r3(ekf.speedScale),
        'yaw': _r3(ui?.egoYawRate), 'yaw_src': ui?.egoYawRateSource,
        if (em != null) 'way': em.way, if (em != null) 'same_way': em.way == m?.way,
        if (em != null) 'ambiguous': em.ambiguous,
        if (ea != null) 'sig_d': _r(ea.d), if (ea != null) 'sig_kind': kindName(ea.kind),
      },
      'steer': _r(ui?.steeringAngleDeg), 'odo': _r(_odo),
      if (m != null && roads != null) 'match': {
        'way': m.way, 'name': roads.wayName(m.way), 'cls': roads.wayClass(m.way), 'dir': m.dir,
        'd': _r(m.d), 'score': _r(m.score), 'margin': _r(m.margin), 'n': m.n,
        'level': roads.level(m.way), 'stacked': m.stacked, 'ambiguous': m.ambiguous, if (_heightPicked) 'h_pick': true,
      },
      'height': _ground == null ? {'ground': _groundWhy} : _height.last.toLog(),
      if (_spdMode != 'off') 'spdcam': {
        'mode': _spdMode, 'n': _spdCams?.length,
        if (_spd != null) ...{
          'id': _spd!.cam.id, 'd': _r(_spdD), 'limit': _spd!.limitKph, if (_spd!.limitFromRoad) 'limit_src': 'road', 'type': _spd!.cam.type,
          'sec': _spd!.cam.isSection ? _r(_spd!.cam.sectionLenM) : null, 'fw': _spd!.cam.freeway, 'cam_fast': _spd!.fast,
          'brg': _spd!.cam.bearingDeg, 'off': _r(_spd!.off), 'road': _spd!.cam.road,
          'layer_src': _spd!.src, if (_spd!.looseBearing) 'brg_loose': true,
          if (_spd!.cam.isSection && _spdLeft) 'sec_left': true,
        },
        if (_spdStkSkip != null) 'stk_skip': _spdStkSkip,
        'tol': _spdTol,
        'enter_m': _r(CameraDecider.enterM(v,
            limitKph: (_spd?.limitKph ?? 0) <= 0 ? 0 : _spdTest ? _spd!.limitKph : math.max(_spd!.limitKph + _spdTol, 1),
            fast: _spd?.fast ?? true)),
        if (_spdTest) 'test': true,
        'exit_m': _r(CameraDecider.exitM(v)), 'active': _spdDecider.active, 'active_id': _spdDecider.activeId,
        'why': _spdDecider.why,
      },
      'cmd_src': _cmdSrc,
      'curve': _curveLog(v),
      if (_tun.active && roads != null) 'tunnel': () {
        final (la, lo, _) = roads.positionOf(_tun.current!);
        return {'src': _tun.source, 'd': _r(_tun.distance), 'way': _tun.current!.way, 'in': roads.isTunnel(_tun.current!.way),
          'lat': (la * 1e6).roundToDouble() / 1e6, 'lon': (lo * 1e6).roundToDouble() / 1e6,
          if (_tun.headingDiff != null) 'hd_diff': _r(_tun.headingDiff), 'reanchors': _tun.reanchors};
      }(),
      'known': _known, if (!_known) 'unknown': _unknownWhy,
      'stacked': _stacked, 'adjacent': _adjacent, 'camera': _camera, if (_camConf != null) 'cam_conf': _camConf!.id,
      if (_camTarget != null) 'cam_target': {'id': _camTarget!.id, 'd': _r(_dNow(_camTarget!)), 'src': _camTarget!.src}, if (_stacked) 'cam_running': ObjectDetectionService.instance.running,
      'cam_want': wantsCamera, 'cam_seen': _camSeen, 'limit': _limitKph(_lastT), if (_highLimitWhy != null) 'limit_by': _highLimitWhy,
      if (_stacked) 'cam_bg': ObjectDetectionService.instance.signalOnly,
      // 2026-12-22：相機提早偵測——確認延遲（秒）、開始掃描 / 確認距離上限（m）
      if (_camTarget != null) 'cam_early': {'lat': _r(_camLatS), 'scan_m': _r(_camScanM(v)), 'conf_m': _r(_camConfM(v))},
      if (_stacked && ObjectDetectionService.instance.signalOnly) 'cam_model': ObjectDetectionService.instance.signalOnlyModel,
      if (_stacked) 'cam_ms': ObjectDetectionService.instance.lastTotalMs,
      if (hint != null) 'tdx': [hint.$1, hint.$2],
      if (t != null) 'target': {
        'id': t.id, 'd': _r(d), 'center': t.centerD == null || d == null ? null : _r(d + t.centerD! - t.d),
        'kind': kindName(t.kind), 'road': t.road, 'src': t.src, 'hold': identical(t, _hold),
      },
      // 2026-12-24：預先找好的下一個目標；keep = 這段時間比對失敗保留目標幾次、next = 接上下一個幾次
      if (_next != null) 'next': {'id': _next!.id, 'd': _r(_dNow(_next!)), 'kind': kindName(_next!.kind)},
      if (_keepN > 0) 'tgt_keep': _keepN,
      if (_nextN > 0) 'tgt_next': _nextN,
      'enter_m': _r(ExpDecider.enterM(v, profile: _decider.profile, rttS: _rttS, stopM: _stopM)), 'stop_m': _stopM,
      'enter_profile': _decider.profile, 'cmd': cmd, 'why': _decider.why,
      'signal_mode': _sigMode.name,
      'active': _decider.active, 'active_id': _decider.activeId, 'speed_ok': _decider.speedOk,
      'http': result, 'http_ms': _lastRttMs?.round(),
    });
    _keepN = _nextN = 0;
  }

  _Target? _lastT;

  /// 記錄：前方曲率、建議過彎車速（osm_mapd 同樣的算法）、急彎判斷（設定關也照記）
  Map<String, Object?> _curveLog(double v) {
    final c = _curve, cc = _curveDecider.crit;
    double? r1(double? x) => x == null || !x.isFinite ? null : (x * 10).roundToDouble() / 10;
    double? k6(double x) => (x * 1e6).roundToDouble() / 1e6;
    return {
      'on': _curveDist, 'why': _curveDecider.why, 'active': _curveDecider.active,
      if (_curveBlock != null) 'block': _curveBlock,
      if (c != null) ...{
        'cur_k': k6(c.curK), 'max_k': k6(c.maxK), 'max_d': r1(c.maxD - (_odo - _curveOdo)),
        'r': c.maxK == 0 ? null : r1(1 / c.maxK.abs()), 'sign': c.maxK > 0 ? 1 : c.maxK < 0 ? -1 : 0,
        'tsl_kph': c.tslMps == null ? null : r1(c.tslMps! * 3.6), 'lim': c.limitKph, 'path_m': r1(c.pathM),
        'sharp_n': _curvePts.length, 'chord_m': c.chordM,
      },
      if (cc != null) ...{
        'crit_d': r1(cc.odo - _odo), 'crit_r': r1(1 / cc.k.abs()), 'crit_kph': r1(cc.vt * 3.6),
        'enter_m': r1(CurveDecider.enterM(v, cc.vt, dist: _curveDist, rttS: _rttS)),
        'lead_m': r1(CurveDecider.leadM(v, cc.vt)), // 2026-12-19：預留距離（乘比例前）
        'lat': (CurveDecider.latAccel(v, cc.k) * 100).round() / 100, // 預估側向加速度 m/s²（第三版）
      },
      'lat_max': (CurveDecider.latAccelMax * 100).round() / 100, 'lat_max_g': CurveDecider.latAccelMaxG,
      if (_curveDecider.holdOdo != null) 'hold_d': r1(_curveDecider.holdOdo! - _odo),
      // 2026-12-19：提前距離裡的延遲（秒）與送指令來回時間中位數（ms，null = 還沒量到、用預設 150 ms）
      'delay_s': (CurveDecider.delayS(rttS: _rttS) * 100).round() / 100,
      'rtt_ms': _rttS == null ? null : (_rttS! * 1000).round(),
    };
  }

  /// 每張相機辨識結果（收集資料）
  /// 某個時間點（epoch ms）的里程（線性內插；超出記錄範圍用最近的）
  double _odoAt(int ms) {
    final h = _odoHist;
    if (h.isEmpty) return _odo;
    if (ms <= h.first.$1) return h.first.$2;
    for (var i = 1; i < h.length; i++) {
      if (h[i].$1 >= ms) {
        final (t0, o0) = h[i - 1];
        final (t1, o1) = h[i];
        return t1 == t0 ? o1 : o0 + (o1 - o0) * (ms - t0) / (t1 - t0);
      }
    }
    return h.last.$2;
  }

  void _onCamFrame(List<List<num>> boxes, int ahead, bool active, Map<String, Object?> info) {
    if (!_running) return;
    _camStats(info);
    if (!_logOpen) return;
    final t = _lastT, ct = _camTarget, f = _fix, m = _match, roads = _roads;
    // 距離換算到「擷取當下」（結果回來時車子已經多開了一段）
    final capAt = info['capture_at'] as int?;
    final back = capAt == null ? 0.0 : _odo - _odoAt(capAt);
    double? atCap(_Target? x) => x == null ? null : _dNow(x) + back;
    final d = atCap(t), cd = atCap(ct);
    OsmExpLog.instance.write('cam', {
      'boxes': boxes, 'ahead': ahead, 'active': active, ...info,
      'bg': ObjectDetectionService.instance.signalOnly,
      'd': _r(d), 'target': t?.id, 'kind': t == null ? null : kindName(t.kind), 'src': t?.src,
      'center': t?.centerD == null || d == null ? null : _r(d + t!.centerD! - t.d),
      'cam_d': _r(cd), 'cam_target': ct?.id, 'cam_src': ct?.src,
      'back_m': _r(back),
      'v': _r(_speed()), 'odo': _r(_odo), 'stacked': _stacked, 'adjacent': _adjacent,
      if (m != null && roads != null) 'road': roads.wayName(m.way),
      if (f != null) 'lat': f.latitude, if (f != null) 'lon': f.longitude,
    });
  }

  /// 背景號誌偵測延遲：每張累計，每 30 秒寫一行（擷取→結果、推論、原生整張、擷取畫面、兩張結果間隔）
  void _camStats(Map<String, Object?> info) {
    if (!ObjectDetectionService.instance.signalOnly) return;
    final now = DateTime.now();
    double? n(String k) => (info[k] as num?)?.toDouble();
    void add(List<double> l, String k) {
      final v = n(k);
      if (v != null && v.isFinite) l.add(v);
    }
    add(_camCycle, 'cycle_ms');
    final cyc = n('cycle_ms');
    if (cyc != null && cyc.isFinite) {
      _camCycleRecent.add(cyc);
      if (_camCycleRecent.length > 10) _camCycleRecent.removeAt(0);
    }
    add(_camInfer, 'infer_ms');
    add(_camNative, 'native_ms');
    add(_camCapture, 'capture_ms');
    if (_camLastAt != null) {
      final g = now.difference(_camLastAt!).inMilliseconds.toDouble();
      if (g < 10000) _camGap.add(g);
    }
    _camLastAt = now;
    _camModel = '${info['model'] ?? ''} ${info['backend'] ?? ''}'.trim();
    _camStatsAt ??= now;
    if (now.difference(_camStatsAt!) >= camStatsEvery) _flushCamStats(now);
  }

  void _flushCamStats(DateTime now) {
    final at = _camStatsAt;
    if (at != null && _camCycle.isNotEmpty) {
      String q(List<double> l) {
        if (l.isEmpty) return '-';
        final s = [...l]..sort();
        return '${s[s.length ~/ 2].round()} / ${s.last.round()}';
      }
      final secs = now.difference(at).inSeconds;
      debugPrint('[opview] 背景號誌偵測延遲（$secs 秒，${_camCycle.length} 張，$_camModel）中位數 / 最長 ms：'
          '擷取→結果 ${q(_camCycle)}，推論 ${q(_camInfer)}，原生整張 ${q(_camNative)}，擷取畫面 ${q(_camCapture)}，'
          '兩張間隔 ${q(_camGap)}');
      if (_logOpen) {
        double? med(List<double> l) => l.isEmpty ? null : _median(l);
        OsmExpLog.instance.write('cam_stats', {'s': secs, 'n': _camCycle.length, 'model': _camModel,
          'cycle_med': med(_camCycle), 'infer_med': med(_camInfer), 'native_med': med(_camNative),
          'capture_med': med(_camCapture), 'gap_med': med(_camGap)});
      }
    }
    _camStatsAt = now;
    _camCycle.clear();
    _camInfer.clear();
    _camNative.clear();
    _camCapture.clear();
    _camGap.clear();
  }

  String _cameraNote() {
    final od = ObjectDetectionService.instance;
    if (od.signalOnlyFailReason != null && !od.running) return '（手機效能不足，${od.signalOnlyFailReason}）';
    if (!od.running) return '（啟動中）';
    final m = od.signalOnly ? ' ${detectorModelLabel(od.signalOnlyModel)}' : '';
    return '$m${_camSeen ? '（看到號誌）' : ''}';
  }

  void _publish({_Target? target, double? d, String status = ''}) {
    final roadName = _match != null && _roads != null ? _roads!.wayName(_match!.way) : '';
    final s = status.isNotEmpty ? status
        : _problem ?? (_commaStatus.isNotEmpty ? _commaStatus
            : _heading == null ? '等待 GPS 航向（開始行駛後）'
            : !_known && _unknownWhy == 'no_road' ? '比對不到道路（不介入）'
            : !_known ? 'GPS 定位太舊（不介入）'
            : d == null ? (!_sigMode.enabled ? '路口號誌切換關閉${roadName.isEmpty ? '' : '（$roadName）'}'
                : '前方 ${OsmRoads.maxAheadM.round()} m 內沒有${_sigMode.allJunctions ? '號誌或路口' : '號誌'}${roadName.isEmpty ? '' : '（$roadName）'}')
            : '前方${target?.kind == roadKindJunction ? '路口' : target?.kind == roadKindRail ? '平交道' : '號誌'} ${d.round()} m'
              '${osmControlAllowed && _lastCmd == 'blended' ? '｜E2E' : ''}'
              '${_commaOk == true ? '｜comma 已收到' : ''}')
        + (_spd != null && _spdD != null && _spdD! <= OsmCameras.searchM
            ? '｜測速 ${_spd!.limitKph} 前方 ${_spdD!.round()} m${_spdDecider.active ? _spdTest || !osmControlAllowed ? '（僅語音）' : '（E2E）' : ''}' : '')
        + (_stacked ? '｜上下重疊' : _heightPicked ? '｜高度判斷${_roads != null && _match != null && _roads!.level(_match!.way) > 0 ? '高架' : '平面'}'
            : _adjacent > 0 ? '｜相鄰平行道路' : '')
        + (wantsCamera ? '｜相機${_cameraNote()}' : '')
        + InsService.instance.statusNote();
    // 2026-12-19：彎道、測速照相也給左側標籤
    final cc = _curveDecider.crit;
    double? curveM;
    var curveHold = false;
    if (cc != null) {
      curveM = cc.odo - _odo;
    } else if (_curveDecider.active && _curveDecider.holdOdo != null) {
      curveM = _curveDecider.holdOdo! - _odo;
      curveHold = true;
    }
    final camOk = _spd != null && _spdD != null && _spdD! <= OsmCameras.searchM && _spdD! >= -20;
    state.value = OsmExpState(running: _running, sigM: d, centerM: target?.centerD == null || d == null ? null : d + target!.centerD! - target.d,
        kind: target == null ? null : kindName(target.kind), road: roadName, mode: _lastCmd, status: s,
        commaOk: _commaOk, cmdSrc: _lastCmd == null ? null : _cmdSrc,
        curveM: curveM, curveKph: cc == null ? null : cc.vt * 3.6, curveR: cc == null ? null : 1 / cc.k.abs(), curveHold: curveHold,
        camM: camOk ? _spdD : null, camLimit: camOk ? _spd!.limitKph : null, camTest: _spdTest);
  }
}
