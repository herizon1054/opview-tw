// 吉米 HUD 三線道模型畫面（2026-11-19，v2.0.9）
//
// 「車型 3D 辨識」開啟時取代所有道路畫面的相機影像：一般畫面（直向 / 橫向）與橫向 HUD 三種樣式的中央。
//   ・虛擬追車視角：攝影機在本車後方 24 m、高 7 m、俯角 0.27 rad；遠處距離平滑壓縮（約 15 m 起過渡到 0.6 倍），只畫到 50 m，
//     讓遠處的前車不會小到看不見（車道線與目標用同一個壓縮，位置關係不變）。
//     目標顯示距離：前車 L1 150 m、其他周圍目標 50 m（v2.0.11）
//   ・三條車道：照 modelV2 的 4 條車道線（laneLines[0]–[3]，機率 ≥ 0.3）實際位置畫，跟目標同一個座標（本車為原點、右正），
//     旁邊車輛在哪條車道就畫在哪條車道。看不到的線用相鄰線 ± 車道寬補（車道寬取 laneLines[1]、[2] 在 10 m 處的間距，
//     限制 2.8–4.2 m，否則 3.6 m，慢慢平滑）；4 條都看不到才退回「模型路徑 ± 車道寬」。
//     旁邊沒有車道（模型路緣 roadEdges 離本車道線不到 2.6 m）時，那一側不畫相鄰車道，外側改畫紅色路緣
//     （同 openpilot 相機畫面的路緣顏色；路緣標準差 ≥ 1 視為不可靠不用；進出門檻 2.6 / 3.0 m 防閃爍）。
//     （2026-11-20 修正：原本一律以規劃路徑為中心硬畫三條，變換車道、彎道內切或車子偏離車道中央時整組車道跟著位移，
//       旁邊的車看起來壓線或在錯的車道；只有前車因為也在路徑上才看起來對）
//   ・車道線：外側實線、內側虛線（4 m 線 6 m 空白），依本車車速捲動。
//     柔化（2026-11-22）：整條決定用量到或補的線、路緣平滑取小 / 取大、本車後方沿切線延伸，
//     最終 4 條線重新擬合成二次曲線並依時間平滑（[_settleLine]），沒有折角、不會一幀跳過去
//   ・目標：radarState.leadOne / leadTwo、leadsV3（信心度 ≥ 0.4），加上相機車種辨識的目標；
//     雷達 / 模型目標若和相機目標位置相符（融合），用相機辨識的車種畫。
//     沒配到相機車種的目標（v2.0.11 起）：openpilot 視覺信心度（leadOne / leadTwo 的 modelProb、leadsV3 的 prob）
//     ≥ 0.5 → 「未分類」，一律畫成灰白色小客車（標籤「未分類」）；< 0.5 → 當作沒有、不畫。
//     與車型辨識的辨識性能無關：「中 / 低」只辨識正中央一塊時，兩側（leadsV3 切入預測、leadTwo）也照樣顯示。
//     （v2.0.9 是「只有雷達看到就不畫」、leadsV3 未配到一律畫；carrot 會畫所有未分類的雷達目標）
//   ・雷達點雲（v2.0.9，comma 端 webrtcd 附在 radarState 的 opviewTracks，40 m 內）：相機車輛目標配到雷達點時
//     改用雷達的距離 / 橫向；只有雷達點、沒有相機目標的不畫
//   ・車種模型：小車、貨車、大客車、機車、單車、行人（低多邊形方塊，畫家演算法由遠到近）
//   ・方向燈：目標車道畫箭頭；盲點：相鄰車道本車旁邊染紅
//   ・（v2.0.13，2026-11-23 依使用者回報與錄影）
//     ① 前車 L1：50 m 內（使用者指定，原本 20 m）維持「視覺信心度 ≥ 0.5 或相機辨識出車種」才畫（雷達雜訊、路面物）；
//        50 m 外雷達確認（radar）的前車即使視覺信心度 < 0.5、相機沒辨識也畫（未分類）——遠處視覺信心度常偏低，
//        原本整台消失、狙擊鏡也不見
//     ② 車頭方向：雷達絕對速度、相機距離 / 橫向變化率、辨識框地面寬度判斷同向 / 對向 / 橫放（estimateHeading），
//        對向車畫車頭（頭燈）朝本車、橫放的車畫側面；判斷不出來維持同向
//     ③ 路口 / 轉彎：打方向燈、低速，而且本車道線看不到或模型路徑往該方向急轉 → 本車道線畫到停止線為止，
//        後面改畫橫向道路、沿模型路徑的轉彎車道與箭頭。T 字 / 十字用路緣判定（依使用者建議）：路口範圍內另一側的
//        模型路緣一直貼著本方向道路 → 那一側是連續路緣（T 字），路緣離開或不可靠 → 有路（十字），持續 0.8 秒才改；
//        沒打方向燈但模型路徑急轉（≥ 45°）→ 只畫沿路徑的轉彎車道。0.5 秒漸變，方向燈關掉後保留 1.5 秒。
//        原本車道線是 y = f(x) 的二次曲線，急轉時被擬合成一條橫躺的細帶（錄影 0:33）。
//        直行方向路口後有沒有路模型看不出來，一律畫（淡一點）；之後 OSM 路口資料可以取代

import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/selfdrive/ui/ui_palette.dart';
import 'package:opview/services/object_detection.dart';
import 'package:opview/services/proximity_alert.dart' show radarToCamera;
import 'cluster_hud.dart' show clusterTargets, ClusterTargetKind;
import 'model_renderer.dart' show leadBoxRed, leadBoxRedDistance;

// ───────────────────────── 場景（融合） ─────────────────────────

/// radar：保留給舊版（v2.0.9 起只有雷達看到的目標不畫，不再產生這種目標）
enum SceneKind { lead1, lead2, vision, camera, radar }

class SceneObject {
  final RoadClass cls;
  final SceneKind kind;
  /// 前方距離（m，同 radarState.dRel）、橫向（m，右正）
  final double d, y;
  final bool radar;
  /// 前車在煞車（radarState aLeadK < -1.5 m/s²）→ 尾燈亮
  final bool braking;
  /// 相機辨識有配到（車種來自相機）
  final bool classified;
  /// 車頭方向（v2.0.13）
  final VehicleHeading heading;
  const SceneObject({required this.cls, required this.kind, required this.d, required this.y,
    this.radar = false, this.braking = false, this.classified = false, this.heading = VehicleHeading.same});
}

/// 前車 L1 在這個距離外、雷達確認時，視覺信心度不足也畫（v2.0.13）
const leadFarRadarD = 50.0; // 使用者指定（同日原本 20 m）

/// 雷達 / 模型目標與相機目標的配對門檻（opview 放寬，見 object_detection.dart 檔頭）
bool sceneMatch(double d1, double y1, double d2, double y2) =>
    (d1 - d2).abs() <= math.max(2.5, .25 * d1) && (y1 - y2).abs() <= 1.2;

/// 相機目標對雷達點（opviewTracks）的配對門檻：|Δd| ≤ max(2, 0.12·d)、|Δy| ≤ 1.0。
/// carrot 是 min(2, 0.6+0.03x) / 0.65 m，但 opview 單相機平地投影 30 m 誤差可達 2–4 m，用 carrot 的門檻幾乎配不到
bool radarPointMatch(double camD, double camY, RadarPoint p) =>
    (camD - p.d).abs() <= math.max(2.0, .12 * camD) && (camY - p.y).abs() <= 1.0;

/// 沒配到相機車種時，openpilot 視覺信心度達這個值才畫成「未分類」小客車（v2.0.11）
const unclassifiedMinProb = 0.5;

/// 雷達點雲只用 40 m 內（comma 端送 45 m，多 5 m 給配對容錯）
const radarPointRange = 40.0;

class _CamView {
  final CameraObject obj;
  final double d, y;
  final bool radar;
  /// 配到的雷達點（有的話用它的相對速度判斷對向）
  final RadarPoint? point;
  const _CamView(this.obj, this.d, this.y, this.radar, [this.point]);
}

/// 本車在轉彎（方向盤 > 40° 或打方向燈且低速）：相機看到的橫向 / 前後移動混了本車轉向，不拿來判斷車頭方向
bool _egoTurning(UIState s) =>
    (s.steeringAngleDeg?.abs() ?? 0) > 40 || (s.leftBlinker || s.rightBlinker) && s.vEgo < 8;

List<SceneObject> buildLaneScene(UIState s, List<CameraObject> camera, {DateTime? now}) {
  final out = <SceneObject>[];
  double? aLead(Map<String, dynamic>? lead) {
    final v = lead?['aLeadK'];
    return v is num && v.isFinite ? v.toDouble() : null;
  }

  // 1) 相機車輛目標對雷達點：配到就改用雷達量到的位置（40 m 內準確）；分數高的先配，一對一
  final points = s.freshRadarPoints;
  final usedPoints = <RadarPoint>{};
  final views = <_CamView>[];
  for (final c in [...camera]..sort((a, b) => b.score.compareTo(a.score))) {
    RadarPoint? best;
    if (roadClassIsVehicle(c.cls) && c.d <= radarPointRange + 5) {
      var bestCost = double.infinity;
      for (final p in points) {
        if (usedPoints.contains(p) || !radarPointMatch(c.d, c.y, p)) continue;
        final cost = (c.d - p.d).abs() / math.max(2.0, .12 * c.d) + (c.y - p.y).abs();
        if (cost < bestCost) { bestCost = cost; best = p; }
      }
    }
    if (best != null) usedPoints.add(best);
    views.add(best != null ? _CamView(c, best.d, best.y, true, best) : _CamView(c, c.d, c.y, false));
  }

  // 車頭方向（v2.0.13）：雷達點的相對速度優先，其次相機的距離 / 橫向變化率（要量到 2 次以上、本車沒在轉彎）、框寬
  final turning = _egoTurning(s);
  final t0 = now ?? DateTime.now();
  VehicleHeading camHeading(_CamView v) {
    final o = v.obj;
    final moving = o.velN >= 2 && !turning;
    final vAbs = v.point != null ? s.vEgo + v.point!.v : moving ? s.vEgo + o.vd : null;
    final h = estimateHeading(cls: o.cls, d: v.d, y: v.y, widthM: o.widthM, vAbs: vAbs,
        vy: moving ? o.vy : null, turning: turning);
    if (h != null) o.settleHeading(h, t0);
    return o.heading;
  }

  // 2) 雷達前車 / 模型目標套用相機車種
  final used = <_CamView>{};
  for (final t in clusterTargets(s, now: now)) {
    _CamView? best;
    var bestCost = double.infinity;
    for (final c in views) {
      if (used.contains(c) || !roadClassIsVehicle(c.obj.cls)) continue;
      if (!sceneMatch(t.d, t.y, c.d, c.y)) continue;
      final cost = (t.d - c.d).abs() / math.max(2.5, .25 * t.d) + (t.y - c.y).abs() / 1.2;
      if (cost < bestCost) { bestCost = cost; best = c; }
    }
    // 相機沒辨識出車種：openpilot 視覺信心度 ≥ 0.5 → 未分類小客車；未達 → 當作沒有。
    // 例外（v2.0.13）：前車 L1 在 50 m 外、雷達確認 → 照樣畫（遠處視覺信心度常偏低）
    final farRadarLead = t.kind == ClusterTargetKind.lead1 && t.radar && t.d > leadFarRadarD;
    if (best == null && t.prob < unclassifiedMinProb && !farRadarLead) continue;
    if (best != null) used.add(best);
    // 車頭方向：相機目標的判斷，雷達前車的絕對速度可以改判對向 / 同向
    var heading = best != null ? camHeading(best) : VehicleHeading.same;
    final vl = t.vLead;
    if (t.radar && vl != null) {
      if (vl < -4) {
        heading = VehicleHeading.oncoming;
      } else if (heading == VehicleHeading.oncoming && vl > 1) {
        heading = VehicleHeading.same;
      }
    }
    final a = switch (t.kind) {
      ClusterTargetKind.lead1 => aLead(s.leadOne),
      ClusterTargetKind.lead2 => aLead(s.leadTwo),
      ClusterTargetKind.vision => null,
    };
    out.add(SceneObject(
      cls: best?.obj.cls ?? RoadClass.unknown,
      kind: switch (t.kind) {
        ClusterTargetKind.lead1 => SceneKind.lead1,
        ClusterTargetKind.lead2 => SceneKind.lead2,
        ClusterTargetKind.vision => SceneKind.vision,
      },
      d: t.d, y: t.y, radar: t.radar, braking: a != null && a < -1.5, classified: best != null, heading: heading));
  }

  // 3) 其他相機目標（配到雷達點的用雷達位置）
  for (final c in views) {
    if (used.contains(c)) continue;
    // 行人一律單獨畫；車輛若和已畫的雷達 / 模型目標同一位置（被別的相機目標配走了）就不重複畫
    if (!roadClassIsVehicle(c.obj.cls) || !out.any((o) => sceneMatch(o.d, o.y, c.d, c.y))) {
      out.add(SceneObject(cls: c.obj.cls, kind: SceneKind.camera, d: c.d, y: c.y, radar: c.radar, classified: true,
          heading: camHeading(c)));
    }
  }

  // 只有雷達點雲看到（沒有相機目標配到）的點不畫：相機沒辨識出來就當作沒有
  out.sort((a, b) => b.d.compareTo(a.d)); // 由遠到近
  return out;
}

// ───────────────────────── 元件 ─────────────────────────

/// 三線道模型畫面（每次 UIState 更新重建；車道虛線依車速捲動）
class LaneModelView extends StatefulWidget {
  final UIState state;
  final bool stale;
  final bool metric;
  final List<CameraObject> Function() cameraObjects;
  const LaneModelView({super.key, required this.state, required this.stale, required this.metric,
    required this.cameraObjects});
  @override
  State<LaneModelView> createState() => _LaneModelViewState();
}

class _LaneModelViewState extends State<LaneModelView> {
  double _odo = 0;
  DateTime? _last;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    if (_last != null && !widget.stale) {
      final dt = now.difference(_last!).inMicroseconds / 1e6;
      if (dt > 0 && dt < .5) _odo = (_odo + widget.state.vEgo * dt) % 1000;
    }
    _last = now;
    final scene = widget.stale ? const <SceneObject>[] : buildLaneScene(widget.state, widget.cameraObjects(), now: now);
    return RepaintBoundary(child: CustomPaint(painter: LaneModelPainter(
      state: widget.state, scene: scene, odo: _odo, stale: widget.stale, metric: widget.metric,
      blinkOn: now.millisecondsSinceEpoch % 800 < 450, phase: now.millisecondsSinceEpoch % 4000 / 4000)));
  }
}

// ───────────────────────── 投影 ─────────────────────────

/// 遠處距離壓縮（只影響畫面位置）：約 15 m 內不變，之後平滑過渡到 0.6 倍。
/// 2026-11-20：原本 18 m 處直接折成 0.6 倍，車道線在 18 m 處出現明顯折角；改用 softplus 平滑過渡
double laneCompress(double d) {
  const knee = 20.0, w = 4.0;
  final x = (d - knee) / w;
  final soft = x > 20 ? x * w : w * math.log(1 + math.exp(x)); // softplus
  return d - .4 * soft;
}

/// 車道線平滑：取模型車道線（相機座標 x ≤ 60 m 的點）做二次多項式最小平方擬合 y = a + b·u + c·u²（u = x / 60），
/// 遠處不會出現模型點之間的折角；[smoothKey] 不為 null 時再對係數做時間平滑（避免每一幀跳動）
final _polyState = <int, List<double>>{};

/// 二次最小平方擬合 → [a, b, c]（u = x / 60）；點不夠或退化回傳 null
List<double>? _fitCoeffs(List<double> xs, List<double> ys) {
  double s0 = 0, s1 = 0, s2 = 0, s3 = 0, s4 = 0, t0 = 0, t1 = 0, t2 = 0;
  var n = 0;
  for (var k = 0; k < xs.length && k < ys.length; k++) {
    final x = xs[k], y = ys[k];
    if (x < 0 || x > 60 || !y.isFinite) continue;
    final u = x / 60, u2 = u * u; // 正規化到 0–1，正規方程數值較穩
    s0 += 1; s1 += u; s2 += u2; s3 += u2 * u; s4 += u2 * u2;
    t0 += y; t1 += u * y; t2 += u2 * y;
    n++;
  }
  if (n < 3) return null;
  // 解 3×3 正規方程（Cramer）
  final det = s0 * (s2 * s4 - s3 * s3) - s1 * (s1 * s4 - s3 * s2) + s2 * (s1 * s3 - s2 * s2);
  if (det.abs() < 1e-9) return null;
  final a = (t0 * (s2 * s4 - s3 * s3) - s1 * (t1 * s4 - s3 * t2) + s2 * (t1 * s3 - s2 * t2)) / det;
  final b = (s0 * (t1 * s4 - t2 * s3) - t0 * (s1 * s4 - s3 * s2) + s2 * (s1 * t2 - t1 * s2)) / det;
  final c = (s0 * (s2 * t2 - s3 * t1) - s1 * (s1 * t2 - s2 * t1) + t0 * (s1 * s3 - s2 * s2)) / det;
  return [a, b, c];
}

/// 係數 → 車道線函式（d = 前方距離）。本車後方（u < 0）沿車頭處的切線直線延伸
/// （2026-11-22：原本後方固定成 u = 0 的值，彎道時本車後方水平、前方彎曲，在車尾處折一個角）
double Function(double) _polyFn(List<double> k) {
  final a = k[0], b = k[1], c = k[2];
  return (double d) {
    final u = (d + radarToCamera) / 60;
    return u < 0 ? a + b * u : a + b * u + c * u * u;
  };
}

double Function(double)? _fitLine(List<double> xs, List<double> ys, {int? smoothKey}) {
  final k = _fitCoeffs(xs, ys);
  if (k == null) return null;
  if (smoothKey != null) {
    final prev = _polyState[smoothKey];
    if (prev != null && (prev[0] - k[0]).abs() < 2.5) { // 換線（例如變換車道）時不平滑，直接跳過去
      const r = .35; // 輸入端輕微平滑；主要的柔化在 [_settleLine]（畫出來的最終車道線）
      for (var i = 0; i < 3; i++) { k[i] = prev[i] + (k[i] - prev[i]) * r; }
    }
    _polyState[smoothKey] = [...k];
  }
  return _polyFn(k);
}

/// 平滑取小 / 取大（k = 過渡寬度，m）：兩條曲線相差 k 以內時用二次曲線混合，交會處是圓弧、不會折角；
/// 相差超過 k 時和 min / max 完全相同（斜率連續的多項式 smooth min）
double _softMin(double a, double b, [double k = .3]) {
  final h = math.max(k - (a - b).abs(), 0.0) / k;
  return math.min(a, b) - h * h * k / 4;
}
double _softMax(double a, double b, [double k = .3]) {
  final h = math.max(k - (a - b).abs(), 0.0) / k;
  return math.max(a, b) + h * h * k / 4;
}

/// 兩條線在 0–45 m 的間距都合理（2.5–5 m）→ 整條用量到的線；否則整條用補的線
/// （2026-11-22：原本每個距離各自判斷，同一條線前段用模型、後段用補的，接縫處折角）
bool _widthOk(double Function(double) inner, double Function(double) outer, bool outerIsRight) {
  for (final d in const [0.0, 15.0, 30.0, 45.0]) {
    final w = outerIsRight ? outer(d) - inner(d) : inner(d) - outer(d);
    if (!(w > 2.5 && w < 5)) return false;
  }
  return true;
}

/// 畫面用的最終車道線（v2.0.11 柔化）：
///   ① 把組好的車道線（可能是模型線、補的線、路緣）在 0–50 m 取樣，重新擬合成一條二次曲線 → 整條沒有折角
///   ② 係數依時間平滑（時間常數 0.3 秒，和更新頻率無關）：車道線機率跨過門檻、路緣判定切換、
///      補線換成量到的線時，車道線在約 0.5 秒內滑過去，不會一幀跳過去
///   ③ 換到相鄰車道（差 2.5 m 以上，變換車道時模型的車道線編號換了）直接跳過去，不慢慢滑
final _settled = <int, List<double>>{};
DateTime? _settledAt;
double Function(double) _settleLine(int key, double Function(double) f, double dt) {
  final xs = <double>[], ys = <double>[];
  for (var d = 0.0; d <= 50; d += 5) { xs.add(d + radarToCamera); ys.add(f(d)); }
  final k = _fitCoeffs(xs, ys);
  if (k == null) return f;
  final prev = _settled[key];
  if (prev != null && (prev[0] - k[0]).abs() < 2.5) {
    final r = 1 - math.exp(-dt / .3);
    for (var i = 0; i < 3; i++) { k[i] = prev[i] + (k[i] - prev[i]) * r; }
  }
  _settled[key] = [...k];
  return _polyFn(k);
}

class LaneCamera {
  /// 橫向 / 一般比例：本車車頭後 24 m、高 7 m、俯角 0.27 rad；地平線 17%、本車車尾 90%
  static const landscape = (back: 24.0, height: 7.0, pitch: .27, horizon: .17, ego: .90);
  /// 直向（高 > 寬 × 1.2，v2.0.9）：畫面窄、焦距受寬度限制 → 攝影機拉近、拉高、俯角加大，
  /// 讓本車落在約 88% 高（橫向參數在直向時本車只到約 60% 高，下半部都是近處路面）
  static const portrait = (back: 18.0, height: 8.0, pitch: .36, horizon: .18, ego: .88);

  final double camBack, camHeight, pitch;
  final double f, cx, cy;
  LaneCamera._(this.camBack, this.camHeight, this.pitch, this.f, this.cx, this.cy);

  /// 畫面最近的路面（攝影機前 4 m）
  double get near => -(camBack - 4);

  factory LaneCamera(Size size) {
    final p = size.height > size.width * 1.2 ? portrait : landscape;
    final sp = math.sin(p.pitch), cp = math.cos(p.pitch);
    // 本車車尾（d = -4.4 m，地面）在畫面上的相對位置
    final rx = p.back - 4.4, rz = -p.height;
    final depth = rx * cp - rz * sp, up = rx * sp + rz * cp;
    final span = -up / depth + math.tan(p.pitch);
    var f = (p.ego - p.horizon) * size.height / span;
    f = math.min(f, size.width * 2.4); // 很窄的畫面避免車道太寬
    final horizon = p.horizon * size.height;
    return LaneCamera._(p.back, p.height, p.pitch, f, size.width / 2, horizon + f * math.tan(p.pitch));
  }

  /// (d 前方, y 右, z 上) → 畫面座標；在攝影機後面回傳 null
  Offset? project(double d, double y, double z) {
    final sp = math.sin(pitch), cp = math.cos(pitch);
    final rx = laneCompress(d) + camBack, rz = z - camHeight;
    final depth = rx * cp - rz * sp;
    if (depth < .5) return null;
    final up = rx * sp + rz * cp;
    return Offset(cx + f * y / depth, cy - f * up / depth);
  }

  double get horizonY => cy - f * math.tan(pitch);
}

double _interp(double x, List<double> xs, List<double> ys) {
  final n = math.min(xs.length, ys.length);
  if (n == 0) return 0;
  if (x <= xs[0]) return ys[0];
  for (var i = 1; i < n; i++) {
    if (x <= xs[i]) {
      final t = (x - xs[i - 1]) / math.max(1e-6, xs[i] - xs[i - 1]);
      return ys[i - 1] + (ys[i] - ys[i - 1]) * t;
    }
  }
  return ys[n - 1];
}

double _smoothLaneWidth = 3.6;

/// 路緣顏色（同 openpilot 相機畫面的紅色路緣）
const _roadEdgeColor = Color(0xE6FF4D4D);
/// 本車車頭方向（v2.0.11）：前輪轉角 = 方向盤角度 ÷ 轉向比（rad，右正；openpilot steeringAngleDeg 左正）。
/// opview 沒有 carParams，轉向比用一般車常見的 15（Corolla TSS2 約 13.9、RAV4 約 14.3–15.3）；限制 ±35°（前輪最大轉角）
const egoSteerRatio = 15.0;
double egoYawFromSteering(double? steeringDeg) {
  if (steeringDeg == null || !steeringDeg.isFinite) return 0;
  final wheel = (-steeringDeg / egoSteerRatio).clamp(-35.0, 35.0).toDouble();
  return wheel * math.pi / 180;
}

/// 未分類小客車（openpilot 視覺信心度 ≥ 0.5、車型沒認出來）：灰白色
const unclassifiedColor = Color(0xFFB4BAC2);

/// 車道線位置（相機座標 x = d + 1.52；右正）。i = 0 左外、1 左、2 右、3 右外
class LaneLines {
  final double Function(double d) l0, l1, l2, l3;
  /// 4 條都看不到、退回模型路徑時為 false
  final bool fromModel;
  /// 左 / 右側沒有車道：[l0] / [l3] 是路緣（不是車道線）
  final bool noLeft, noRight;
  /// 外側線的路緣比例 0–1（0 = 白色車道線、1 = 紅色路緣；切換時 0.4 秒漸變，見 [_LaneStability]）
  final double edgeMixL, edgeMixR;
  /// 模型路緣（標準差夠小才有；v2.0.13 路口 T 字 / 十字判斷用）
  final double Function(double)? edgeL, edgeR;
  const LaneLines(this.l0, this.l1, this.l2, this.l3, this.fromModel, {this.noLeft = false, this.noRight = false,
    double? edgeMixL, double? edgeMixR, this.edgeL, this.edgeR})
      : edgeMixL = edgeMixL ?? (noLeft ? 1 : 0), edgeMixR = edgeMixR ?? (noRight ? 1 : 0);
}

/// 畫面用的防跳動狀態（v2.0.11，2026-11-22 依使用者回報：停車時路緣與車道數跳來跳去）。
/// openpilot 的畫法是車道線透明度 = 機率、路緣透明度 = 1 − 標準差，不做「有 / 沒有」的二選一，所以模型抖動時只會稍微變淡變濃；
/// opview 的 3D 畫面要決定「畫幾條車道、外側是路緣還是車道線」，所以改成：
///   ① 機率、標準差先做時間平滑（時間常數 0.5 秒）再判斷，並有進出門檻（車道線 0.35 進 / 0.25 出，路緣標準差 0.9 進 / 1.1 出）
///   ② 「旁邊沒車道（畫路緣）」要連續成立 1.5 秒才切換
///   ③ 停車（< 0.5 m/s）時不切換：停車時模型輸出抖動最大，路口機車、行人、斑馬線最容易讓路緣忽近忽遠
///   ④ 外側線白 ↔ 紅、內側線虛 ↔ 實用 0.4 秒漸變，不會一幀跳過去
/// 只在畫面（smooth = true）用；測試（smooth = false）維持逐幀判斷，結果才可預期
class _LaneStability {
  final probS = List<double?>.filled(4, null);
  final stdS = List<double?>.filled(2, null);
  final lineOn = List<bool>.filled(4, false);
  final edgeOn = List<bool>.filled(2, false);
  final noLane = [false, false];
  final since = <DateTime?>[null, null];
  final mix = [0.0, 0.0];
  /// 已經有過一次判斷（第一次不受停車凍結、不等 1.5 秒）
  bool init = false;
}
var _stab = _LaneStability();

/// 指數平滑（依實際經過時間，和更新頻率無關）
double _ema(double? prev, double x, double dt, double tau) =>
    prev == null ? x : prev + (x - prev) * (1 - math.exp(-dt / tau));

/// 路緣判定的遲滯（上一次是否判定為「旁邊沒車道」）
bool _noLeftLane = false, _noRightLane = false;

/// 測試用：重設路緣判定的遲滯
void resetLaneEdgeState() {
  _noLeftLane = false; _noRightLane = false; _polyState.clear(); _settled.clear(); _settledAt = null;
  _stab = _LaneStability();
  _junc = _JunctionState();
}

/// 防跳動用的常數（見 [_LaneStability]）
const _probTau = .5, _lineOnProb = .35, _lineOffProb = .25, _edgeOnStd = .9, _edgeOffStd = 1.1;
const _noLaneHold = Duration(milliseconds: 1500), _edgeFade = .4, _stoppedSpeed = .5;

/// 路緣離本車道線多近就算「旁邊沒車道」（m）：進入 2.6、離開 3.0（防閃爍）
const _noLaneEnter = 2.6, _noLaneExit = 3.0;

/// 由 modelV2 laneLines 組出 4 條車道線；機率 < 0.3 的線用相鄰線 ± 車道寬補，
/// 量到的寬度不合理（0–45 m 任一處 < 2.5 或 > 5 m）整條改用車道寬，避免外側線亂跳
/// [smooth]：車道線做柔化（[_settleLine]：重新擬合＋時間平滑；畫面用。測試不平滑，結果才可預期）
LaneLines laneLinesFrom(UIState s, double laneW, double Function(double) center,
    {bool stale = false, bool smooth = false}) {
  // 畫面用（smooth）：依實際經過時間平滑、停車時不切換（見 [_LaneStability]）
  final live = smooth && !stale;
  final now = DateTime.now();
  final dt = !live || _settledAt == null ? 1.0
      : (now.difference(_settledAt!).inMicroseconds / 1e6).clamp(0.0, 1.0).toDouble();
  if (live) _settledAt = now;
  final hold = live && _stab.init && s.vEgo < _stoppedSpeed; // 停車：維持上一次的判斷
  bool valid(int i) => !stale && s.laneLineProbs.length > i &&
      s.laneLineX[i].length > 2 && s.laneLineY[i].length == s.laneLineX[i].length;
  final on = List<bool>.generate(4, (i) {
    if (!valid(i)) return false;
    final raw = s.laneLineProbs[i];
    if (!live) return raw >= .3;
    final p = _stab.probS[i] = _ema(_stab.probS[i], raw, dt, _probTau);
    if (!hold) _stab.lineOn[i] = _stab.lineOn[i] ? p >= _lineOffProb : p >= _lineOnProb;
    return _stab.lineOn[i];
  });
  double Function(double)? line(int i) =>
      on[i] ? _fitLine(s.laneLineX[i], s.laneLineY[i], smoothKey: smooth ? i : null) : null;
  final m1 = line(1), m2 = line(2);
  final fromModel = m1 != null || m2 != null;
  late final double Function(double) l1, l2;
  if (m1 != null && m2 != null) {
    l1 = m1;
    // 本車道寬不合理時以左線為準
    l2 = _widthOk(m1, m2, true) ? m2 : (d) => m1(d) + laneW;
  } else if (m1 != null) {
    l1 = m1; l2 = (d) => m1(d) + laneW;
  } else if (m2 != null) {
    l2 = m2; l1 = (d) => m2(d) - laneW;
  } else {
    l1 = (d) => center(d) - laneW / 2; l2 = (d) => center(d) + laneW / 2;
  }
  final m0 = line(0), m3 = line(3);
  final double Function(double) lane0 = m0 != null && _widthOk(l1, m0, false) ? m0 : (d) => l1(d) - laneW;
  final double Function(double) lane3 = m3 != null && _widthOk(l2, m3, true) ? m3 : (d) => l2(d) + laneW;
  // 路緣（roadEdges[0] 左、[1] 右；標準差 < 1 才用）：離本車道線不到 2.6 m（容不下一個車道）→ 那一側沒有車道
  bool edgeOk(int i) {
    if (stale || !fromModel || s.roadEdgeStds.length <= i ||
        s.roadEdgeX[i].length <= 2 || s.roadEdgeY[i].length != s.roadEdgeX[i].length) {
      return false;
    }
    final raw = s.roadEdgeStds[i];
    if (!live) return raw < 1;
    final sd = _stab.stdS[i] = _ema(_stab.stdS[i], raw, dt, _probTau);
    if (!hold) _stab.edgeOn[i] = _stab.edgeOn[i] ? sd < _edgeOffStd : sd < _edgeOnStd;
    return _stab.edgeOn[i];
  }
  final edgeFits = [for (var i = 0; i < 2; i++)
    edgeOk(i) ? _fitLine(s.roadEdgeX[i], s.roadEdgeY[i], smoothKey: smooth ? 4 + i : null) : null];
  double edgeY(int i, double d) => edgeFits[i]?.call(d) ?? 0;
  const ref = 10.0; // 判定用的距離
  final rawLeft = edgeFits[0] != null && l1(ref) - edgeY(0, ref) < (_noLeftLane ? _noLaneExit : _noLaneEnter);
  final rawRight = edgeFits[1] != null && edgeY(1, ref) - l2(ref) < (_noRightLane ? _noLaneExit : _noLaneEnter);
  // 畫面用：連續成立 1.5 秒才切換、停車時不切換
  bool settle(int side, bool raw) {
    if (!live) return raw;
    final cur = _stab.noLane[side];
    if (raw == cur || hold) {
      _stab.since[side] = null;
      return cur;
    }
    final t0 = _stab.since[side] ??= now;
    if (!_stab.init || now.difference(t0) >= _noLaneHold) {
      _stab.noLane[side] = raw;
      _stab.since[side] = null;
    }
    return _stab.noLane[side];
  }
  // 判定為「沒車道」但這一幀沒有路緣可畫 → 這一幀照車道線畫（判定保留）
  final noLeft = settle(0, rawLeft) && edgeFits[0] != null;
  final noRight = settle(1, rawRight) && edgeFits[1] != null;
  if (!stale) { _noLeftLane = live ? _stab.noLane[0] : noLeft; _noRightLane = live ? _stab.noLane[1] : noRight; }
  if (live) {
    _stab.init = true;
    final step = dt / _edgeFade;
    _stab.mix[0] = (_stab.mix[0] + (noLeft ? step : -step)).clamp(0.0, 1.0).toDouble();
    _stab.mix[1] = (_stab.mix[1] + (noRight ? step : -step)).clamp(0.0, 1.0).toDouble();
  }
  // 路緣至少離本車道線 0.3 m（平滑取小 / 取大，交會處不折角）
  double Function(double) o0 = noLeft ? (d) => _softMin(edgeY(0, d), l1(d) - .3) : lane0;
  double Function(double) o3 = noRight ? (d) => _softMax(edgeY(1, d), l2(d) + .3) : lane3;
  var i1 = l1, i2 = l2;
  if (live) {
    o0 = _settleLine(10, o0, dt); i1 = _settleLine(11, i1, dt);
    i2 = _settleLine(12, i2, dt); o3 = _settleLine(13, o3, dt);
  }
  return LaneLines(o0, i1, i2, o3, fromModel, noLeft: noLeft, noRight: noRight,
      edgeMixL: live ? _stab.mix[0] : null, edgeMixR: live ? _stab.mix[1] : null,
      edgeL: edgeFits[0], edgeR: edgeFits[1]);
}

// ───────────────────────── 路口 / 轉彎（v2.0.13） ─────────────────────────

/// 路口顯示的車速上限（m/s，約 43 km/h）：高速時打方向燈是變換車道，不是轉彎
const junctionMaxSpeed = 12.0;
/// 方向燈關掉（或觸發條件消失）後保留多久、淡入淡出時間（秒）
const junctionHold = Duration(milliseconds: 1500);
const junctionFade = .5;

/// 模型路徑（相機座標 x 前、y 右）→ (d, y) 折線（d = x − 1.52，radarState 基準），只取沿路徑 [maxLen] 公尺內。
/// 急轉時 x 不再增加、y 一直變大，所以用折線而不是 y = f(x)
List<(double, double)> pathPolyline(List<double> xs, List<double> ys, {double maxLen = 60}) {
  final out = <(double, double)>[];
  var len = 0.0;
  for (var i = 0; i < xs.length && i < ys.length; i++) {
    if (!xs[i].isFinite || !ys[i].isFinite) break;
    final p = (xs[i] - radarToCamera, ys[i]);
    if (out.isNotEmpty) {
      len += math.sqrt(math.pow(p.$1 - out.last.$1, 2) + math.pow(p.$2 - out.last.$2, 2));
      if (len > maxLen) break;
    }
    out.add(p);
  }
  return out;
}

/// 路徑方向（相對本車正前方，rad，右正）第一次達到 [deg] 度的位置（前方距離 d）；沒有回傳 null。
/// [right]：true 只看右轉、false 只看左轉、null 兩邊都看。路徑點太密時（低速）每 1.5 m 取一段，避免雜訊
double? pathTurnPoint(List<(double, double)> pl, double deg, {bool? right, double maxD = 40}) {
  if (pl.length < 2) return null;
  final lim = deg * math.pi / 180;
  var a = pl.first;
  for (var i = 1; i < pl.length; i++) {
    final b = pl[i];
    final dd = b.$1 - a.$1, dy = b.$2 - a.$2;
    if (dd * dd + dy * dy < 1.5 * 1.5) continue;
    if (a.$1 > maxD) return null;
    final h = math.atan2(dy, dd);
    if ((right != false && h >= lim) || (right != true && h <= -lim)) return a.$1;
    a = b;
  }
  return null;
}

/// 路口中心距離：模型路徑轉 30° 的位置 [turnD] 推算（右側通行：右轉切進橫向道路近側車道、左轉切進遠側）。
/// 沒有轉彎點回傳 null
double? junctionCenter({required double? turnD, required bool right, required double width}) {
  if (turnD == null) return null;
  final c = right ? turnD + width / 2 - 3 : turnD + 1;
  return c.clamp(0.0, 40.0).toDouble();
}

/// 路口畫面資料
class JunctionView {
  /// 0–1 漸變
  final double alpha;
  /// true = 有橫向道路（打方向燈的路口）；false = 只有沿路徑的轉彎車道
  final bool cross;
  /// 轉彎方向（右轉）
  final bool right;
  /// 轉彎另一側也有道路（十字）；false = T 字
  final bool otherSide;
  /// 路口中心距離、橫向道路寬（m）、停止線距離（本車道線畫到這裡）
  final double dist, width, dStop;
  /// 模型路徑折線 (d, y)
  final List<(double, double)> path;
  const JunctionView({required this.alpha, required this.cross, required this.right, required this.otherSide,
    required this.dist, required this.width, required this.dStop, required this.path});
}

class _JunctionState {
  double alpha = 0;
  double? dist;
  bool cross = false, right = false, otherSide = true;
  DateTime? last, lastTrigger;
  /// 另一側路緣判斷和目前相反持續了多久（秒）
  double flipT = 0;
}

/// 路口另一側有沒有路（v2.0.13，依使用者建議用路緣判定）：在路口範圍（[d0]–[d1]）取樣模型路緣，
/// 路緣都貼著本方向道路（離本車道線不到一個車道寬 + 1 m）→ 那一側是連續的路緣，沒有路（T 字）；
/// 路緣離開、或標準差太大不可靠（路口處路緣通常會散開）→ 有路（十字）。[left]：判斷左側
bool junctionSideOpen(LaneLines ln, double laneW, double d0, double d1, {required bool left}) {
  final e = left ? ln.edgeL : ln.edgeR;
  if (e == null) return true;
  final a = math.max(d0, 3.0), b = math.max(d1, a + 4);
  var hug = 0, n = 0;
  for (var i = 0; i <= 4; i++) {
    final d = a + (b - a) * i / 4;
    final gap = left ? ln.l1(d) - e(d) : e(d) - ln.l2(d);
    if (!gap.isFinite) continue;
    n++;
    if (gap < laneW + 1.0) hug++;
  }
  return n == 0 || hug < n - 1; // 5 點裡至少 4 點貼著才算沒有路
}
var _junc = _JunctionState();

/// 路口 / 轉彎判斷（每次畫面更新呼叫一次；依實際經過時間漸變）。不用顯示時回傳 null。
///   ・打方向燈、車速 < 43 km/h，而且「本車道兩條線都看不到」或「模型路徑往方向燈那邊轉 30° 以上（35 m 內）」→ 路口
///     另一側：剛進入時那一側判斷「旁邊沒車道」（路緣貼著本車道）→ 沒有路（T 字），否則十字
///   ・沒打方向燈但模型路徑急轉 45° 以上（30 m 內）、低速 → 只畫沿路徑的轉彎車道（停車場、彎道）
JunctionView? updateJunction(UIState s, LaneLines ln, double laneW, {bool stale = false, DateTime? now}) {
  final t = now ?? DateTime.now();
  final dt = _junc.last == null ? 0.0 : (t.difference(_junc.last!).inMicroseconds / 1e6).clamp(0.0, .5).toDouble();
  _junc.last = t;
  final pl = !stale && s.pathX.length > 2 && s.pathY.length == s.pathX.length
      ? pathPolyline(s.pathX, s.pathY) : const <(double, double)>[];
  final blink = s.leftBlinker == s.rightBlinker ? 0 : s.rightBlinker ? 1 : -1; // 雙黃燈不算
  final slow = s.vEgo < junctionMaxSpeed;
  final turn30 = blink == 0 ? null : pathTurnPoint(pl, 30, right: blink > 0, maxD: 35);
  final trigCross = !stale && slow && blink != 0 && (!ln.fromModel || turn30 != null);
  final sharpR = pathTurnPoint(pl, 45, right: true, maxD: 30), sharpL = pathTurnPoint(pl, 45, right: false, maxD: 30);
  final trigTurn = !stale && slow && !trigCross && (sharpR != null || sharpL != null);
  if (trigCross) {
    if (!_junc.cross || _junc.alpha <= 0) {
      _junc.otherSide = !(blink > 0 ? ln.noLeft : ln.noRight); // 剛進入：先用「旁邊沒車道」的判斷
      _junc.flipT = 0;
    }
    _junc.cross = true;
    _junc.right = blink > 0;
    _junc.lastTrigger = t;
  } else if (trigTurn) {
    if (_junc.alpha <= 0) {
      _junc.cross = false;
      _junc.right = sharpR != null && (sharpL == null || sharpR <= sharpL);
    }
    _junc.lastTrigger = t;
  }
  final active = _junc.lastTrigger != null && t.difference(_junc.lastTrigger!) < junctionHold;
  _junc.alpha = (_junc.alpha + (active ? dt : -dt) / junctionFade).clamp(0.0, 1.0).toDouble();
  if (active && _junc.alpha <= 0 && dt == 0) _junc.alpha = .01; // 第一幀（沒有 dt）也開始淡入
  if (_junc.alpha <= 0) {
    _junc.dist = null;
    _junc.cross = false;
    return null;
  }
  final w = (laneW * 4).clamp(10.0, 16.0).toDouble(); // 橫向道路：雙向各兩車道
  final tp = pathTurnPoint(pl, 30, right: _junc.right, maxD: 40);
  final est = _junc.cross ? junctionCenter(turnD: tp, right: _junc.right, width: w) : tp;
  final prev = _junc.dist;
  _junc.dist = prev == null ? (est ?? (_junc.cross ? 14.0 : 6.0))
      : est != null ? prev + (est - prev) * (1 - math.exp(-dt / .6))
      : prev - s.vEgo * dt; // 看不到轉彎點：照本車車速往前移
  final dist = _junc.dist = _junc.dist!.clamp(-10.0, 45.0).toDouble();
  // T 字 / 十字：路口範圍的另一側路緣（持續 0.8 秒才改，避免路緣抖動時來回跳）
  if (_junc.cross && !stale) {
    final open = junctionSideOpen(ln, laneW, dist - w / 2, dist + w / 2, left: _junc.right);
    _junc.flipT = open == _junc.otherSide ? 0 : _junc.flipT + dt;
    if (_junc.flipT >= .8) { _junc.otherSide = open; _junc.flipT = 0; }
  }
  return JunctionView(alpha: _junc.alpha, cross: _junc.cross, right: _junc.right, otherSide: _junc.otherSide,
      dist: dist, width: w, dStop: _junc.cross ? dist - w / 2 - 4.5 : dist - 2, path: pl);
}

/// 車道寬（m）：左右車道線 10 m 處的間距，限制 2.8–4.2，平滑
double laneWidthFrom(UIState s) {
  var target = 3.6;
  if (s.laneLineProbs.length >= 3 && s.laneLineProbs[1] >= .4 && s.laneLineProbs[2] >= .4 &&
      s.laneLineX[1].isNotEmpty && s.laneLineX[2].isNotEmpty) {
    final w = _interp(10, s.laneLineX[2], s.laneLineY[2]) - _interp(10, s.laneLineX[1], s.laneLineY[1]);
    if (w.isFinite && w > 2 && w < 6) target = w.clamp(2.8, 4.2).toDouble();
  }
  _smoothLaneWidth += (target - _smoothLaneWidth) * .15;
  return _smoothLaneWidth;
}

// ───────────────────────── 畫面 ─────────────────────────

class _Label {
  final String text;
  final Offset at;
  final Color color;
  final bool lead;
  final int priority;
  const _Label(this.text, this.at, this.color, this.lead, this.priority);
}

class LaneModelPainter extends CustomPainter {
  final UIState state;
  final List<SceneObject> scene;
  final double odo;
  final bool stale, metric, blinkOn;
  /// 動畫相位 0–1（4 秒一圈）：前車狙擊鏡外圈旋轉
  final double phase;
  LaneModelPainter({required this.state, required this.scene, required this.odo, required this.stale,
    required this.metric, required this.blinkOn, this.phase = 0});

  /// 車道線畫到 50 m（2026-11-20：原本 90 m；追車視角不需要看太遠，遠處車道線也最不穩）
  static const _far = 50.0;
  /// 目標顯示距離（v2.0.11 依使用者需求）：前車 L1 最遠 150 m（原本 80，曾改 90），其他周圍目標 50 m（同車道畫的範圍）。
  /// 150 m 經距離壓縮後約畫在 98 m 處：橫向 HUD 車寬約 34 px、直向約 19 px，仍在地平線下方
  static const leadMaxD = 150.0, aroundMaxD = 50.0;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final cam = LaneCamera(size);
    final accent = UiPalette.current.accent;
    final engaged = state.status == UIStatus.engaged;
    final laneW = laneWidthFrom(state);

    // 模型路徑（相機座標 x = d + 1.52）：只在 4 條車道線都看不到時當本車道中心
    final hasPath = state.pathX.length > 2 && state.pathY.length > 2 && !stale;
    double center(double d) => hasPath ? _interp(math.max(0, d + radarToCamera), state.pathX, state.pathY) : 0;
    // 車道線：照模型偵測到的實際位置（和目標同一個座標），見 laneLinesFrom
    final ln = laneLinesFrom(state, laneW, center, stale: stale, smooth: true);

    _sky(canvas, size, cam, accent);

    // 取樣點（近密遠疏）
    final near = cam.near;
    final ds = <double>[for (var i = 0; i <= 44; i++) near + math.pow(i / 44, 1.5).toDouble() * (_far - near)];
    List<Offset> edge(double Function(double) y, [double off = 0]) => [
      for (final d in ds) cam.project(d, y(d) + off, 0) ?? Offset.zero];

    final egoColor = stale ? const Color(0xFF3A4350) : engaged ? accent : const Color(0xFF8A96A8);
    // 一般的車道畫法（路面、本車道、盲點、車道線、變換車道箭頭）
    void drawLanes(bool laneChangeArrows) {
      // 路面（外側車道線再往外 0.8 m；沒車道那一側到路緣為止）
      final left = edge(ln.l0, ln.noLeft ? 0 : -.8), right = edge(ln.l3, ln.noRight ? 0 : .8);
      final road = Path()..addPolygon([...left, ...right.reversed], true);
      canvas.drawPath(road, Paint()..shader = ui.Gradient.linear(
        Offset(0, cam.horizonY), Offset(0, size.height),
        [const Color(0xFF141B26), const Color(0xFF26303E)]));

      // 本車道（啟用時主色，未啟用灰色）
      final egoL = edge(ln.l1), egoR = edge(ln.l2);
      final lanePath = Path()..addPolygon([...egoL, ...egoR.reversed], true);
      canvas.drawPath(lanePath, Paint()..shader = ui.Gradient.linear(
        Offset(0, size.height), Offset(0, cam.horizonY),
        [egoColor.withAlpha(0x66), egoColor.withAlpha(0x18), egoColor.withAlpha(0)], [0, .55, 1]));

      // 盲點（相鄰車道本車旁）
      if (!stale && state.leftBlindspot && !ln.noLeft) _laneTint(canvas, cam, ln.l0, ln.l1, const Color(0x70FF3B30));
      if (!stale && state.rightBlindspot && !ln.noRight) _laneTint(canvas, cam, ln.l2, ln.l3, const Color(0x70FF3B30));

      // 車道線：外側實線、內側虛線（捲動）；旁邊沒車道時外側是紅色路緣，本車道那條線改實線
      // 外側：白色車道線 ↔ 紅色路緣漸變；內側：虛線 ↔ 實線漸變（旁邊沒車道時本車道線是實線）
      _outerLine(canvas, cam, ln.l0, ln.edgeMixL);
      _outerLine(canvas, cam, ln.l3, ln.edgeMixR);
      _innerLine(canvas, cam, ln.l1, ln.edgeMixL);
      _innerLine(canvas, cam, ln.l2, ln.edgeMixR);

      // 方向燈：目標車道（相鄰車道中央）箭頭；那一側沒車道就不畫
      if (!stale && blinkOn && laneChangeArrows) {
        if (state.leftBlinker && !ln.noLeft) _chevrons(canvas, cam, (d) => (ln.l0(d) + ln.l1(d)) / 2);
        if (state.rightBlinker && !ln.noRight) _chevrons(canvas, cam, (d) => (ln.l2(d) + ln.l3(d)) / 2);
      }
    }

    // 路口 / 轉彎（v2.0.13）：停止線以內照常畫車道，以外淡出，改畫路口與沿模型路徑的轉彎車道
    final jn = updateJunction(state, ln, laneW, stale: stale);
    if (jn == null) {
      drawLanes(true);
    } else {
      final yStop = (cam.project(jn.dStop, 0, 0)?.dy ?? size.height).clamp(0.0, size.height).toDouble();
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(0, yStop, size.width, size.height));
      drawLanes(false);
      canvas.restore();
      if (jn.alpha < 1) {
        canvas.save();
        canvas.clipRect(Rect.fromLTRB(0, 0, size.width, yStop));
        canvas.saveLayer(Offset.zero & size, Paint()..color = Color.fromRGBO(0, 0, 0, 1 - jn.alpha));
        drawLanes(false);
        canvas.restore();
        canvas.restore();
        canvas.saveLayer(Offset.zero & size, Paint()..color = Color.fromRGBO(0, 0, 0, jn.alpha));
      }
      _junction(canvas, cam, jn, ln, laneW, egoColor);
      if (jn.alpha < 1) canvas.restore();
    }

    // 目標（由遠到近），再畫本車，最後畫標籤（前車 L1 優先，其他重疊時往上移一格，仍重疊就不畫）
    final labels = <_Label>[];
    for (final o in scene) {
      if (o.d > (o.kind == SceneKind.lead1 ? leadMaxD : aroundMaxD) || o.d < -2) continue;
      final l = _object(canvas, cam, size, o, accent);
      if (l != null) labels.add(l);
    }
    _egoCar(canvas, cam, stale ? 0 : egoYawFromSteering(state.steeringAngleDeg), _egoColor(accent, engaged));
    _labels(canvas, size, labels);

    if (stale) {
      canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0x66000000));
    }
  }

  Color _egoColor(Color accent, bool engaged) =>
      stale ? const Color(0xFF59626E) : engaged ? accent : const Color(0xFFB8C4D4);

  void _sky(Canvas c, Size size, LaneCamera cam, Color accent) {
    final hy = cam.horizonY;
    c.drawRect(Offset.zero & size, Paint()..shader = ui.Gradient.linear(Offset.zero, Offset(0, size.height),
      [const Color(0xFF070B12), const Color(0xFF0E1622), const Color(0xFF0A0F17)],
      [0, (hy / size.height).clamp(0.0, 1.0), 1]));
    // 地平線光暈
    c.drawRect(Rect.fromLTRB(0, hy - size.height * .06, size.width, hy + size.height * .02),
      Paint()..shader = ui.Gradient.linear(Offset(0, hy - size.height * .06), Offset(0, hy + size.height * .02),
        [accent.withAlpha(0), accent.withAlpha(0x26), accent.withAlpha(0)], [0, .75, 1]));
  }

  double _fade(double d) => (1 - (d - 38) / (_far - 38)).clamp(0.0, 1.0);

  void _strip(Canvas c, LaneCamera cam, double Function(double) line, double d0, double d1,
      double width, Color color) {
    final pts = <Offset>[], back = <Offset>[];
    const steps = 4;
    for (var i = 0; i <= steps; i++) {
      final d = d0 + (d1 - d0) * i / steps;
      final a = cam.project(d, line(d) - width / 2, 0), b = cam.project(d, line(d) + width / 2, 0);
      if (a == null || b == null) return;
      pts.add(a);
      back.add(b);
    }
    final alpha = _fade((d0 + d1) / 2);
    if (alpha <= 0) return;
    c.drawPath(Path()..addPolygon([...pts, ...back.reversed], true),
      Paint()..color = color.withAlpha((color.a * 255 * alpha).round().clamp(0, 255)));
  }

  static const _laneLineColor = Color(0xE6E9EEF5);

  void _solidLine(Canvas c, LaneCamera cam, double Function(double) line, [Color? color, double width = .16]) {
    for (var d = cam.near; d < _far; d += 6) {
      _strip(c, cam, line, d, d + 6.2, width, color ?? _laneLineColor);
    }
  }

  void _dashedLine(Canvas c, LaneCamera cam, double Function(double) line, [double opacity = 1]) {
    final phase = odo % 10;
    final color = _withOpacity(const Color(0xCCE9EEF5), opacity);
    for (var s = cam.near - 10 - phase; s < _far; s += 10) {
      final d0 = math.max(cam.near, s), d1 = s + 4;
      if (d1 <= d0) continue;
      _strip(c, cam, line, d0, d1, .15, color);
    }
  }

  static Color _withOpacity(Color c, double k) => c.withAlpha((c.a * 255 * k).round().clamp(0, 255));

  /// 外側線：[mix] 0 = 白色車道線、1 = 紅色路緣（寬 0.16 → 0.2 m），中間漸變
  void _outerLine(Canvas c, LaneCamera cam, double Function(double) line, double mix) =>
      _solidLine(c, cam, line, Color.lerp(_laneLineColor, _roadEdgeColor, mix), .16 + .04 * mix);

  /// 本車道線：[mix] 0 = 虛線、1 = 實線（旁邊沒車道），中間兩種疊著漸變
  void _innerLine(Canvas c, LaneCamera cam, double Function(double) line, double mix) {
    if (mix < 1) _dashedLine(c, cam, line, 1 - mix);
    if (mix > 0) _solidLine(c, cam, line, _withOpacity(_laneLineColor, mix));
  }

  void _laneTint(Canvas c, LaneCamera cam, double Function(double) yl, double Function(double) yr, Color color) {
    final l = <Offset>[], r = <Offset>[];
    for (var d = -8.0; d <= 4; d += 2) {
      final a = cam.project(d, yl(d), 0), b = cam.project(d, yr(d), 0);
      if (a == null || b == null) return;
      l.add(a);
      r.add(b);
    }
    c.drawPath(Path()..addPolygon([...l, ...r.reversed], true), Paint()..color = color);
  }

  /// 方向燈：目標車道上三個往前的 V 形箭頭
  void _chevrons(Canvas c, LaneCamera cam, double Function(double) mid) {
    const amber = Color(0xFFFFB547);
    for (final d in [4.0, 10.0, 16.0]) {
      final y = mid(d);
      final pts = [cam.project(d, y - .9, 0), cam.project(d + 1.4, y, 0), cam.project(d, y + .9, 0),
        cam.project(d + .6, y + .9, 0), cam.project(d + 2.0, y, 0), cam.project(d + .6, y - .9, 0)];
      if (pts.any((e) => e == null)) continue;
      c.drawPath(Path()..addPolygon(pts.cast<Offset>(), true), Paint()..color = amber.withAlpha(0xD0));
    }
  }

  // ── 路口 / 轉彎（v2.0.13） ──

  static const _roadSurface = Color(0xFF222B39);
  static const _centerYellow = Color(0xE6FFC83D);

  /// 地面上的長方形（d0–d1 × y0–y1）
  void _groundQuad(Canvas c, LaneCamera cam, double d0, double d1, double y0, double y1, Color color) {
    final a = math.max(d0, cam.near);
    if (d1 <= a) return;
    final pts = [cam.project(a, y0, 0), cam.project(a, y1, 0), cam.project(d1, y1, 0), cam.project(d1, y0, 0)];
    if (pts.any((e) => e == null)) return;
    c.drawPath(Path()..addPolygon(pts.cast<Offset>(), true), Paint()..color = color);
  }

  /// 橫向的線（固定距離 [d]，y0–y1），寬 [width]
  void _crossLine(Canvas c, LaneCamera cam, double d, double y0, double y1, double width, Color color) =>
      _groundQuad(c, cam, d - width / 2, d + width / 2, math.min(y0, y1), math.max(y0, y1), color);

  /// 兩條曲線中間的路面（d0–d1）
  void _roadBand(Canvas c, LaneCamera cam, double Function(double) yl, double Function(double) yr,
      double d0, double d1, Color color) {
    final a = math.max(d0, cam.near);
    if (d1 <= a) return;
    final l = <Offset>[], r = <Offset>[];
    for (var i = 0; i <= 12; i++) {
      final d = a + (d1 - a) * i / 12;
      final p = cam.project(d, yl(d), 0), q = cam.project(d, yr(d), 0);
      if (p == null || q == null) continue;
      l.add(p);
      r.add(q);
    }
    if (l.length < 2) return;
    c.drawPath(Path()..addPolygon([...l, ...r.reversed], true), Paint()..color = color);
  }

  /// 折線上沿路徑長 [at] 的位置與單位切線
  static ((double, double), (double, double))? _alongPath(List<(double, double)> pl, double at) {
    var acc = 0.0;
    for (var i = 1; i < pl.length; i++) {
      final a = pl[i - 1], b = pl[i];
      final seg = math.sqrt(math.pow(b.$1 - a.$1, 2) + math.pow(b.$2 - a.$2, 2));
      if (seg < 1e-6) continue;
      if (acc + seg >= at) {
        final k = (at - acc) / seg;
        return ((a.$1 + (b.$1 - a.$1) * k, a.$2 + (b.$2 - a.$2) * k), ((b.$1 - a.$1) / seg, (b.$2 - a.$2) / seg));
      }
      acc += seg;
    }
    return null;
  }

  /// 沿模型路徑的帶狀區域（半寬 [hw]），從前方距離 [from] 起畫
  void _pathBand(Canvas c, LaneCamera cam, List<(double, double)> pl, double from, double hw, Color color) {
    final l = <Offset>[], r = <Offset>[];
    for (var at = 0.0; at <= 45; at += 1.5) {
      final p = _alongPath(pl, at);
      if (p == null) break;
      final ((d, y), (td, ty)) = p;
      if (d < from && td > .3) continue; // 停止線之前照一般車道畫
      // 右法線 = 切線順時針轉 90°：(−ty, td)
      final a = cam.project(d + ty * hw, y - td * hw, 0), b = cam.project(d - ty * hw, y + td * hw, 0);
      if (a == null || b == null) continue;
      l.add(a);
      r.add(b);
    }
    if (l.length < 2) return;
    c.drawPath(Path()..addPolygon([...l, ...r.reversed], true), Paint()..color = color);
  }

  /// 沿模型路徑的轉彎箭頭（方向依路徑切線）
  void _pathChevrons(Canvas c, LaneCamera cam, List<(double, double)> pl, double from, double to) {
    const amber = Color(0xFFFFB547);
    for (var at = 2.0; at <= 45; at += 5) {
      final p = _alongPath(pl, at);
      if (p == null) break;
      final ((d, y), (td, ty)) = p;
      if (d < from && td > .3) continue;
      if (d > to) break;
      // 箭頭在路徑座標（u 沿切線、v 沿右法線）的頂點 → 地面 (d, y)
      Offset? q(double u, double v) => cam.project(d + u * td - v * ty, y + u * ty + v * td, 0);
      final pts = [q(0, -.9), q(1.4, 0), q(0, .9), q(.6, .9), q(2.0, 0), q(.6, -.9)];
      if (pts.any((e) => e == null)) continue;
      c.drawPath(Path()..addPolygon(pts.cast<Offset>(), true), Paint()..color = amber.withAlpha(0xD0));
    }
  }

  /// 路口（v2.0.13）：橫向道路（十字或 T 字）、斑馬線、停止線、路口後的直行道路，再畫沿模型路徑的轉彎車道與箭頭
  void _junction(Canvas c, LaneCamera cam, JunctionView j, LaneLines ln, double laneW, Color egoColor) {
    // 本方向道路的左右緣（外側車道線再往外 0.8 m；沒車道那一側到路緣）
    double yl(double d) => ln.l0(d) - (ln.noLeft ? 0 : .8);
    double yr(double d) => ln.l3(d) + (ln.noRight ? 0 : .8);
    if (j.cross) {
      final d0 = j.dist - j.width / 2, d1 = j.dist + j.width / 2;
      final leftOpen = j.right ? j.otherSide : true, rightOpen = j.right ? true : j.otherSide;
      const far = 80.0;
      final yL = yl(d0), yR = yr(d0);
      final ya = leftOpen ? -far : yL, yb = rightOpen ? far : yR;
      // 停止線到路口之間的本方向路面、橫向道路、路口後的直行道路
      _roadBand(c, cam, yl, yr, j.dStop, d0, _roadSurface);
      _groundQuad(c, cam, d0, d1, ya, yb, _roadSurface);
      _roadBand(c, cam, yl, yr, d1, _far, const Color(0xCC1C2431));
      // 橫向道路兩側的路緣（本方向道路的開口留空）
      for (final d in [d0, d1]) {
        if (leftOpen) _crossLine(c, cam, d, -far, yL, .16, _laneLineColor);
        if (rightOpen) _crossLine(c, cam, d, yR, far, .16, _laneLineColor);
      }
      // 沒有路的那一側（T 字）：路緣直直接過去
      if (!leftOpen) _strip(c, cam, (_) => yL, d0, d1, .16, _laneLineColor);
      if (!rightOpen) _strip(c, cam, (_) => yR, d0, d1, .16, _laneLineColor);
      // 中央雙黃線與車道分隔虛線（路口範圍外才有）
      for (final (y0, y1, open) in [(-far, yL, leftOpen), (yR, far, rightOpen)]) {
        if (!open) continue;
        _crossLine(c, cam, j.dist - .12, y0, y1, .1, _centerYellow);
        _crossLine(c, cam, j.dist + .12, y0, y1, .1, _centerYellow);
        for (final dl in [j.dist - j.width / 4, j.dist + j.width / 4]) {
          for (var y = y0; y < y1; y += 6) {
            _crossLine(c, cam, dl, y, math.min(y + 3, y1), .12, const Color(0xB3E9EEF5));
          }
        }
      }
      // 斑馬線（停止線和橫向道路之間）、停止線（橫跨本車道）
      final z0 = j.dStop + .8, z1 = d0 - .5;
      if (z1 > z0) {
        final zl = yl(z0) + .4, zr = yr(z0) - .4;
        for (var y = zl; y + .45 <= zr; y += .9) {
          _groundQuad(c, cam, z0, z1, y, y + .45, const Color(0xB3E9EEF5));
        }
      }
      _crossLine(c, cam, j.dStop + .25, ln.l1(j.dStop), ln.l2(j.dStop), .4, _laneLineColor);
    } else {
      // 只有轉彎：沿路徑的路面（本車道 ± 一個車道寬）
      _pathBand(c, cam, j.path, j.dStop, laneW * 1.5, _roadSurface);
    }
    // 沿模型路徑的轉彎車道與箭頭
    _pathBand(c, cam, j.path, j.dStop, laneW / 2, egoColor.withAlpha(0x55));
    if (!stale && blinkOn) _pathChevrons(c, cam, j.path, j.dStop + 1, j.cross ? j.dist + j.width / 2 + 4 : j.dStop + 25);
  }

  // ── 目標 ──

  static Color classColor(RoadClass c) => switch (c) {
    RoadClass.car => const Color(0xFFE4E9F0),
    RoadClass.truck => const Color(0xFFFFB547),
    RoadClass.bus => const Color(0xFFFFD84D),
    RoadClass.motorcycle => const Color(0xFF5FD3FF),
    RoadClass.bicycle => const Color(0xFF6BE38A),
    RoadClass.person => const Color(0xFFFF7AC8),
    RoadClass.unknown => unclassifiedColor, // 未分類：灰白色小客車
  };

  _Label? _object(Canvas c, LaneCamera cam, Size size, SceneObject o, Color accent) {
    final lead = o.kind == SceneKind.lead1;
    final mark = lead ? (o.d < leadBoxRedDistance ? leadBoxRed : accent) : null;
    // 前車：車尾地面上的鎖定條
    if (mark != null) {
      final pts = [cam.project(o.d - .9, o.y - 1.2, 0), cam.project(o.d - .9, o.y + 1.2, 0),
        cam.project(o.d - .3, o.y + 1.2, 0), cam.project(o.d - .3, o.y - 1.2, 0)];
      if (pts.every((p) => p != null)) {
        c.drawPath(Path()..addPolygon(pts.cast<Offset>(), true), Paint()..color = mark.withAlpha(0xE0));
      }
    }
    final top = _model(c, cam, o.cls, o.d, o.y, classColor(o.cls), braking: o.braking, heading: o.heading);
    if (top == null) return null;
    // 前車鎖定：狙擊鏡（v2.0.10）；距離標籤移到狙擊鏡上方
    var labelAt = top;
    if (mark != null) {
      final scopeTop = _scope(c, cam, size, o, top, mark);
      if (scopeTop != null && scopeTop < top.dy) labelAt = Offset(top.dx, scopeTop);
    }
    // 標籤：距離（+ 相機辨識的車種）
    final dist = metric ? '${o.d.round()} m' : '${(o.d * 3.28084).round()} ft';
    final cls = o.classified ? roadClassLabel(o.cls) : '未分類';
    final color = mark ?? (o.kind == SceneKind.lead2 ? const Color(0xFFFFB547) : const Color(0xFFE6ECF4));
    return _Label(cls.isEmpty ? dist : '$cls $dist', labelAt, color, lead,
      lead ? 0 : o.kind == SceneKind.lead2 ? 1 : 2);
  }

  /// 前車 L1 的狙擊鏡標示：圓框套在車尾中央，十字線（中央留空不擋車）、外圈四段弧線慢慢旋轉。
  /// 顏色同鎖定條（20 公尺內紅色，其他主色）。回傳狙擊鏡最上緣的 y（放距離標籤）
  double? _scope(Canvas c, LaneCamera cam, Size size, SceneObject o, Offset top, Color color) {
    final ground = cam.project(o.d, o.y, 0);
    final l = cam.project(o.d, o.y - 1.0, 0), r = cam.project(o.d, o.y + 1.0, 0);
    if (ground == null || l == null || r == null) return null;
    final center = Offset((ground.dx + top.dx) / 2, (ground.dy + top.dy) / 2);
    final rad = (math.max((ground.dy - top.dy).abs(), (r.dx - l.dx).abs()) * .78)
        .clamp(10.0, size.shortestSide * .3).toDouble();
    final sw = (rad * .055).clamp(1.2, 3.0).toDouble();
    final glow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = sw * 3
      ..color = color.withAlpha(0x40)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = sw
      ..strokeCap = StrokeCap.round
      ..color = color.withAlpha(0xE6);
    // 主圓框
    c.drawCircle(center, rad, glow);
    c.drawCircle(center, rad, line);
    // 十字線：穿出圓框外一點，中央留空（不擋住車尾）
    for (var i = 0; i < 4; i++) {
      final a = i * math.pi / 2;
      final dir = Offset(math.cos(a), math.sin(a));
      c.drawLine(center + dir * (rad * .45), center + dir * (rad * 1.18), line);
    }
    // 中央小點
    c.drawCircle(center, sw * .9, Paint()..color = color.withAlpha(0xE6));
    // 圓框上的刻度（每 30°，十字線處除外）
    for (var i = 0; i < 12; i++) {
      if (i % 3 == 0) continue;
      final a = i * math.pi / 6;
      final dir = Offset(math.cos(a), math.sin(a));
      c.drawLine(center + dir * (rad * .9), center + dir * rad, line..strokeWidth = sw * .7);
    }
    line.strokeWidth = sw;
    // 外圈四段弧線，慢慢旋轉
    final outer = Rect.fromCircle(center: center, radius: rad * 1.3);
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = sw * 1.2
      ..strokeCap = StrokeCap.round
      ..color = color.withAlpha(0xB0);
    for (var i = 0; i < 4; i++) {
      c.drawArc(outer, phase * 2 * math.pi + i * math.pi / 2 + .25, math.pi / 2 - .5, false, arc);
    }
    return center.dy - rad * 1.32;
  }

  void _labels(Canvas c, Size size, List<_Label> labels) {
    labels.sort((a, b) => a.priority.compareTo(b.priority));
    final base = (size.height * .045).clamp(9.0, 22.0).toDouble();
    final placed = <Rect>[];
    for (final l in labels) {
      final fs = l.lead ? base : base * .82;
      final tp = TextPainter(text: TextSpan(text: l.text, style: TextStyle(fontSize: fs, color: l.color,
        fontWeight: l.lead ? FontWeight.w800 : FontWeight.w600, height: 1.2,
        shadows: const [Shadow(color: Color(0xCC000000), blurRadius: 4)])), textDirection: TextDirection.ltr)..layout();
      var box = Rect.fromLTWH(l.at.dx - tp.width / 2 - fs * .35, l.at.dy - tp.height - fs * .3 - fs * .18,
        tp.width + fs * .7, tp.height + fs * .36);
      if (placed.any((r) => r.overlaps(box))) {
        box = box.shift(Offset(0, -(box.height + 2)));
        if (!l.lead && placed.any((r) => r.overlaps(box))) continue;
      }
      placed.add(box);
      if (l.lead) {
        c.drawRRect(RRect.fromRectAndRadius(box, Radius.circular(fs * .4)), Paint()..color = const Color(0xB0101722));
      }
      tp.paint(c, Offset(box.left + fs * .35, box.top + fs * .18));
    }
  }

  /// 畫一個車種模型，回傳頂部中心的畫面座標（放標籤）。
  /// [heading]（v2.0.13）：同向＝車尾朝本車（原本的畫法）；對向＝車頭朝本車（近端畫頭燈、車頭 / 車斗前後對調）；
  /// 橫放＝車身沿橫向（近端是側面，車尾 / 車頭在左右兩端，看得到的那一端畫尾燈 / 頭燈）。
  /// 車身各部分用「沿車身的位置 u（0 = 車尾）」描述，依方向換成畫面座標的長方體；[d] 一律是最靠近本車那一面的距離
  Offset? _model(Canvas c, LaneCamera cam, RoadClass cls, double d, double y, Color color,
      {bool braking = false, bool dim = false, bool ego = false, VehicleHeading heading = VehicleHeading.same}) {
    final base = dim ? color.withAlpha(0xB0) : color;
    final shadow = Paint()..color = const Color(0x80000000);
    const dark = Color(0xFF0B0F14);
    const glass = Color(0xFF1B2532);
    const headLight = Color(0xFFFFF1C2);
    final tail = braking ? const Color(0xFFFF3030) : const Color(0xFF9C1A1A);
    if (cls == RoadClass.person) heading = VehicleHeading.same; // 行人不分方向
    final (len, wid) = vehicleSize(cls);
    final cross = heading == VehicleHeading.crossLeft || heading == VehicleHeading.crossRight;
    final onc = heading == VehicleHeading.oncoming;
    final toRight = heading == VehicleHeading.crossRight;
    final dc = d + wid / 2; // 橫放時車身中心線的距離
    /// 沿車身 u → 橫放時的橫向位置
    double crossY(double u) => toRight ? y - len / 2 + u : y + len / 2 - u;
    double topZ;
    void footprint(double l, double hw) {
      final (d0, d1, y0, y1) = cross
          ? (dc - hw - .2, dc + hw + .2, y - l / 2 - .2, y + l / 2 + .2)
          : (d - .2, d + l + .2, y - hw - .2, y + hw + .2);
      final p = [cam.project(d0, y0, 0), cam.project(d0, y1, 0), cam.project(d1, y1, 0), cam.project(d1, y0, 0)];
      if (p.every((e) => e != null)) c.drawPath(Path()..addPolygon(p.cast<Offset>(), true), shadow);
    }
    /// 車身的一部分：u0–u1 沿車身、半寬 hw、高 z0–z1。[end] = 前後端面（車尾 / 車頭）的顏色，[side] = 側面
    void part(double u0, double u1, double hw, double z0, double z1, Color col,
        {Color? end, Color? side, (double, double)? sideBand, (double, double)? endBand}) {
      if (!cross) {
        final a = onc ? d + len - u1 : d + u0, b = onc ? d + len - u0 : d + u1;
        _box(c, cam, a, b, y, hw, z0, z1, col, rear: end, side: side, sideBand: sideBand, rearBand: endBand);
      } else {
        // 橫放：近端面（_box 的 rear）是車的側面、左右兩面（_box 的 side）是車頭 / 車尾
        _box(c, cam, dc - hw, dc + hw, (crossY(u0) + crossY(u1)) / 2, (u1 - u0) / 2, z0, z1, col,
            rear: side, side: end, sideBand: endBand, rearBand: sideBand);
      }
    }
    /// 燈：同向畫尾燈（煞車亮）、對向畫頭燈；橫放畫在看得到的那一端
    void lights(double hw, double z0, double z1, {bool single = false}) {
      if (!cross) {
        _tailLights(c, cam, d, y, hw, z0, z1, onc ? headLight : ego ? const Color(0xFFB02020) : tail,
            braking && !onc, single: single);
        return;
      }
      final rearY = crossY(0), frontY = crossY(len);
      // 攝影機在 y = 0：往右開的車尾端朝 −y，車尾在右側（rearY > 0）才看得到；往左開相反
      if (toRight ? rearY > 0 : rearY < 0) _endLights(c, cam, rearY, dc, hw, z0, z1, tail, braking, single: single);
      if (toRight ? frontY < 0 : frontY > 0) _endLights(c, cam, frontY, dc, hw, z0, z1, headLight, false, single: single);
    }
    switch (cls) {
      case RoadClass.truck:
        footprint(6, 1.1);
        void cab() => part(4.3, 6.0, 1.05, .4, 2.1, base.withAlpha(0xFF), end: glass);
        void chassis() => part(.3, 5.7, 1.0, 0, .45, dark);
        void box() => part(0, 4.2, 1.1, .5, 2.45, base);
        // 畫家演算法：離攝影機遠的先畫（對向時車頭在近端；橫放時離本車橫向遠的那一端先畫）
        if (onc) {
          box(); chassis(); cab();
        } else if (cross) {
          chassis();
          if (crossY(5.15).abs() > crossY(2.1).abs()) { cab(); box(); } else { box(); cab(); }
        } else {
          cab(); chassis(); box();
        }
        lights(1.1, .6, .82);
        topZ = 2.45;
      case RoadClass.bus:
        footprint(8, 1.1);
        part(.4, 7.6, 1.0, 0, .32, dark);
        part(0, 8, 1.1, .3, 2.75, base, sideBand: (1.55, 2.35), endBand: (1.5, 2.4));
        lights(1.1, .55, .85);
        topZ = 2.75;
      case RoadClass.motorcycle:
        footprint(1.9, .35);
        part(0, 1.9, .2, .2, .85, const Color(0xFF2A3340));
        part(.65, 1.25, .25, .85, 1.5, base);
        part(.8, 1.12, .15, 1.5, 1.78, base);
        lights(.12, .6, .74, single: true);
        topZ = 1.78;
      case RoadClass.bicycle:
        footprint(1.7, .3);
        part(0, 1.7, .06, .3, .9, const Color(0xFF3A4452));
        part(.55, 1.05, .2, .9, 1.55, base);
        part(.68, .92, .12, 1.55, 1.8, base);
        topZ = 1.8;
      case RoadClass.person:
        footprint(.35, .25);
        _box(c, cam, d, d + .3, y, .17, 0, .85, const Color(0xFF39404C));
        _box(c, cam, d - .02, d + .32, y, .23, .85, 1.45, base);
        _box(c, cam, d + .05, d + .27, y, .11, 1.47, 1.72, base);
        topZ = 1.72;
      case RoadClass.car:
      case RoadClass.unknown:
        footprint(4.4, .9);
        part(.3, 4.1, .82, 0, .3, dark);
        part(0, 4.4, .9, .28, .9, base);
        part(1.0, 3.2, .74, .9, 1.42, base, end: glass, side: glass);
        lights(.9, .62, .8);
        topZ = 1.42;
    }
    if (cross) return cam.project(dc, y, topZ + .25);
    return cam.project(d + (cls == RoadClass.person ? .15 : .5), y, topZ + .25);
  }

  /// 橫放車輛的端面燈（v2.0.13）：在 y = [yFace] 的端面上，沿距離方向 [dc] ± [hw]
  void _endLights(Canvas c, LaneCamera cam, double yFace, double dc, double hw, double z0, double z1, Color color,
      bool braking, {bool single = false}) {
    final spans = single ? [(dc - .08, dc + .08)] : [(dc - hw + .05, dc - hw + .38), (dc + hw - .38, dc + hw - .05)];
    for (final (a, b) in spans) {
      final pts = [cam.project(a, yFace, z0), cam.project(b, yFace, z0), cam.project(b, yFace, z1),
        cam.project(a, yFace, z1)];
      if (pts.any((e) => e == null)) continue;
      final path = Path()..addPolygon(pts.cast<Offset>(), true);
      if (braking) {
        c.drawPath(path, Paint()..color = const Color(0x99FF2020)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
      }
      c.drawPath(path, Paint()..color = color);
    }
  }

  /// 本車（v2.0.11）：小客車造型，車頭依前輪轉角 [yaw]（rad，右正）繞後軸轉向。
  /// 每一面依外法線是否朝向攝影機決定畫不畫（轉彎時看得到側面）；凸的長方體看得到的面互不重疊，不用排序
  void _egoCar(Canvas c, LaneCamera cam, double yaw, Color color) {
    const rear = -4.4, pivot = -3.4; // 車尾、後軸（車尾前 1 m）
    final cs = math.cos(yaw), sn = math.sin(yaw);
    // 本車座標（u 沿車身往前、v 往右）→ 畫面
    (double, double) world(double u, double v) { final du = u - pivot; return (pivot + du * cs - v * sn, du * sn + v * cs); }
    Offset? p(double u, double v, double z) { final (d, y) = world(u, v); return cam.project(d, y, z); }
    final camD = -cam.camBack;
    // 外法線（本車座標 nu, nv）朝向攝影機：法線 · (攝影機 − 面中心) > 0
    bool facing(double nu, double nv, double cu, double cv) {
      final (wd, wy) = world(cu, cv);
      final nd = nu * cs - nv * sn, ny = nu * sn + nv * cs;
      return nd * (camD - wd) + ny * (0 - wy) > 0;
    }
    void face(List<Offset?> pts, Color col) {
      if (pts.any((e) => e == null)) return;
      final path = Path()..addPolygon(pts.cast<Offset>(), true);
      c.drawPath(path, Paint()..color = col);
      c.drawPath(path, Paint()..color = const Color(0x40000000)..style = PaintingStyle.stroke..strokeWidth = .8);
    }
    void box(double u0, double u1, double hw, double z0, double z1, Color col, {Color? glass}) {
      final um = (u0 + u1) / 2;
      if (facing(0, -1, um, -hw)) {
        face([p(u0, -hw, z0), p(u1, -hw, z0), p(u1, -hw, z1), p(u0, -hw, z1)], _shade(glass ?? col, .62));
      }
      if (facing(0, 1, um, hw)) {
        face([p(u0, hw, z0), p(u1, hw, z0), p(u1, hw, z1), p(u0, hw, z1)], _shade(glass ?? col, .62));
      }
      if (facing(1, 0, u1, 0)) {
        face([p(u1, -hw, z0), p(u1, hw, z0), p(u1, hw, z1), p(u1, -hw, z1)], _shade(glass ?? col, .84));
      }
      if (z1 < cam.camHeight) {
        face([p(u0, -hw, z1), p(u0, hw, z1), p(u1, hw, z1), p(u1, -hw, z1)], _shade(col, 1.12));
      }
      if (facing(-1, 0, u0, 0)) {
        face([p(u0, -hw, z0), p(u0, hw, z0), p(u0, hw, z1), p(u0, -hw, z1)], _shade(glass ?? col, .84));
      }
    }
    // 地面陰影
    final sh = [p(rear - .2, -1.1, 0), p(rear - .2, 1.1, 0), p(rear + 4.6, 1.1, 0), p(rear + 4.6, -1.1, 0)];
    if (sh.every((e) => e != null)) c.drawPath(Path()..addPolygon(sh.cast<Offset>(), true), Paint()..color = const Color(0x80000000));
    box(rear + .3, rear + 4.1, .82, 0, .3, const Color(0xFF0B0F14));
    box(rear, rear + 4.4, .9, .28, .9, color);
    box(rear + 1.0, rear + 3.2, .74, .9, 1.42, color, glass: const Color(0xFF1B2532));
    // 尾燈（車尾看得到才畫）
    if (facing(-1, 0, rear, 0)) {
      for (final (a, b) in [(-.85, -.52), (.52, .85)]) {
        face([p(rear - .01, a, .62), p(rear - .01, b, .62), p(rear - .01, b, .8), p(rear - .01, a, .8)],
            const Color(0xFFB02020));
      }
    }
  }

  /// 長方體：d0（車尾，靠近攝影機）→ d1，橫向 y ± hw，高度 z0 → z1。看得到的面：車尾、頂、靠攝影機那側
  void _box(Canvas c, LaneCamera cam, double d0, double d1, double y, double hw, double z0, double z1, Color color,
      {Color? rear, Color? side, (double, double)? sideBand, (double, double)? rearBand}) {
    Offset? p(double d, double yy, double z) => cam.project(d, yy, z);
    void face(List<Offset?> pts, Color col) {
      if (pts.any((e) => e == null)) return;
      final path = Path()..addPolygon(pts.cast<Offset>(), true);
      c.drawPath(path, Paint()..color = col);
      c.drawPath(path, Paint()..color = const Color(0x40000000)..style = PaintingStyle.stroke..strokeWidth = .8);
    }
    final y0 = y - hw, y1 = y + hw;
    // 側面（目標在右邊看得到左側面，反之亦然）
    if (y0 > 0) {
      face([p(d0, y0, z0), p(d1, y0, z0), p(d1, y0, z1), p(d0, y0, z1)], _shade(side ?? color, .62));
      if (sideBand != null) {
        face([p(d0 + .4, y0, sideBand.$1), p(d1 - .4, y0, sideBand.$1), p(d1 - .4, y0, sideBand.$2),
          p(d0 + .4, y0, sideBand.$2)], const Color(0xFF1B2532));
      }
    } else if (y1 < 0) {
      face([p(d0, y1, z0), p(d1, y1, z0), p(d1, y1, z1), p(d0, y1, z1)], _shade(side ?? color, .62));
      if (sideBand != null) {
        face([p(d0 + .4, y1, sideBand.$1), p(d1 - .4, y1, sideBand.$1), p(d1 - .4, y1, sideBand.$2),
          p(d0 + .4, y1, sideBand.$2)], const Color(0xFF1B2532));
      }
    }
    // 頂面
    if (z1 < cam.camHeight) {
      face([p(d0, y0, z1), p(d0, y1, z1), p(d1, y1, z1), p(d1, y0, z1)], _shade(color, 1.12));
    }
    // 車尾
    face([p(d0, y0, z0), p(d0, y1, z0), p(d0, y1, z1), p(d0, y0, z1)], _shade(rear ?? color, .84));
    if (rearBand != null) {
      face([p(d0, y0 + .15, rearBand.$1), p(d0, y1 - .15, rearBand.$1), p(d0, y1 - .15, rearBand.$2),
        p(d0, y0 + .15, rearBand.$2)], const Color(0xFF1B2532));
    }
  }

  void _tailLights(Canvas c, LaneCamera cam, double d, double y, double hw, double z0, double z1, Color color,
      bool braking, {bool single = false}) {
    final spans = single ? [(y - .08, y + .08)] : [(y - hw + .05, y - hw + .38), (y + hw - .38, y + hw - .05)];
    for (final (a, b) in spans) {
      final pts = [cam.project(d - .01, a, z0), cam.project(d - .01, b, z0), cam.project(d - .01, b, z1),
        cam.project(d - .01, a, z1)];
      if (pts.any((e) => e == null)) continue;
      final path = Path()..addPolygon(pts.cast<Offset>(), true);
      if (braking) {
        c.drawPath(path, Paint()..color = const Color(0x99FF2020)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
      }
      c.drawPath(path, Paint()..color = color);
    }
  }

  static Color _shade(Color c, double k) {
    int ch(double v) => (v * 255 * k).round().clamp(0, 255);
    return Color.fromARGB((c.a * 255).round(), ch(c.r), ch(c.g), ch(c.b));
  }

  @override
  bool shouldRepaint(LaneModelPainter old) => true;
}
