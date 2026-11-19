// 橫向 HUD 的 TDX 路況（v2.0.9）：原本儀表介面左上角的路況卡（freeway_info.dart TdxRouteCard）
// 在四種橫向 HUD 都沒放。這裡把它拆成兩塊，依各樣式的空位擺放，外觀跟著樣式的配色：
//
//   路況資訊（ClusterTdxInfo）：前方車速＋壅塞分級、回堵（或車速驟降，黃底）、車道車速色塊
//   事件列（ClusterTdxEvents）：TDX 路況事件（施工、事故…），過長捲動，右邊是距離
//
//   樣式        路況資訊                          事件列
//   吉米        左側 SPEED 面板下方（km/h 下面）    道路畫面下緣
//   BMW 經典    道路畫面左上角                     道路畫面下緣
//   賓士經典    道路畫面左上角                     道路畫面下緣
//   藍寶堅尼    左側車速錶下方                     右側 G 力錶下方（標題列＋最多兩則事件，上緣與左卡對齊）
//               （不遮中央道路畫面；兩側錶上移讓出下方空間，見 LamboGeometry.sideCard）
//
// 道路畫面上方出現警示列（碰撞注意、巡航解除）時，畫面內的路況資訊往下讓一列；
// comma 警示（AlertRenderer，在道路畫面下方）出現時，畫面內的事件列暫時隱藏，警示結束再出現（藍寶堅尼在兩側，不受影響）。
// 內容與儀表介面的路況卡相同（資料來源 UIState.tdx*），沒有資料的部分不顯示。

import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:opview/selfdrive/ui/ui_state.dart';
import 'package:opview/services/tdx/tdx_traffic_core.dart' show tdxCongestionOf;
import 'package:opview/services/viewer_settings.dart' show LandscapeHud;
import 'dashboard_hud.dart' show tdxCongestionColor, tdxCongestedColor, tdxCongestionLabel;
import 'freeway_info.dart' show tdxCardDist;
import 'tdx_marquee.dart';
import 'cluster_hud.dart' show LamboGeometry;

/// 各樣式的面板配色（底、邊框、標籤色）
class ClusterTdxTheme {
  final Color fill, border, tag;
  final double radius;
  const ClusterTdxTheme(this.fill, this.border, this.tag, this.radius);

  static ClusterTdxTheme of(LandscapeHud style) => switch (style) {
    LandscapeHud.jimmy => const ClusterTdxTheme(Color(0xD90B1424), Color(0x5582A6D6), Color(0xFF6FB5FF), 10),
    // BMW / 賓士 / 藍寶堅尼：依使用者提供的 Gemini 版面配色（v2.0.9）——深灰藍底、淡藍灰邊框
    LandscapeHud.bmw => const ClusterTdxTheme(Color(0xE6121821), Color(0x99406A9E), Color(0xFF5B9BFF), 10),
    LandscapeHud.benz => const ClusterTdxTheme(Color(0xD9152238), Color(0xAA4C7FC9), Color(0xFF6FA8FF), 12),
    LandscapeHud.lambo => const ClusterTdxTheme(Color(0xE6141B2A), Color(0x995A6E8C), Color(0xFFFF2D2D), 10),
    LandscapeHud.off => const ClusterTdxTheme(Color(0xD9000000), Color(0x55FFFFFF), Color(0xFF6FB5FF), 10),
  };

  BoxDecoration get box => BoxDecoration(color: fill, borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: border, width: 1),
      boxShadow: [BoxShadow(color: border.withAlpha(0x33), blurRadius: 8)]);
}

const _dropFill = Color(0xF0F2B731);
const _dropInk = Color(0xFF1A1300);

bool clusterTdxInfoVisible(UIState s) =>
    s.isConnected && (s.tdxNextSpeedDisplay != null || s.tdxQueueInfo != null || s.tdxLanes != null);

bool clusterTdxEventsVisible(UIState s) => s.isConnected && s.tdxEventRows.isNotEmpty;

/// TDX 事件類型圖示與顏色（依描述關鍵字）
(IconData, Color) tdxEventIcon(String what) {
  if (what.contains('事故')) return (Icons.car_crash_rounded, const Color(0xFFFF5A4E));
  if (what.contains('施工')) return (Icons.construction_rounded, const Color(0xFFFFA43A));
  if (what.contains('封閉') || what.contains('管制')) return (Icons.block_rounded, const Color(0xFFFF7A45));
  if (what.contains('壅塞') || what.contains('回堵') || what.contains('車多')) {
    return (Icons.traffic_rounded, const Color(0xFFF2B731));
  }
  if (what.contains('雨') || what.contains('霧') || what.contains('天候') || what.contains('風')) {
    return (Icons.cloud_rounded, const Color(0xFF8FB8FF));
  }
  if (what.contains('障礙') || what.contains('掉落')) return (Icons.report_rounded, const Color(0xFFFF7A45));
  return (Icons.warning_amber_rounded, const Color(0xFFF2B731));
}

/// 卡片底：上亮下暗的漸層＋細邊框＋同色淡光暈；左側一條強調色條
BoxDecoration _cardBox(ClusterTdxTheme t) => BoxDecoration(
  borderRadius: BorderRadius.circular(t.radius),
  gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [Color.alphaBlend(const Color(0x14FFFFFF), t.fill), t.fill]),
  border: Border.all(color: t.border, width: 1),
  boxShadow: [BoxShadow(color: t.border.withAlpha(0x40), blurRadius: 10), const BoxShadow(color: Color(0x66000000), blurRadius: 6, offset: Offset(0, 2))],
);

Widget _accentCard({required ClusterTdxTheme theme, required Color accent, required double k,
    required Widget child, EdgeInsets? padding}) => Container(
  decoration: _cardBox(theme),
  clipBehavior: Clip.antiAlias,
  // 左側強調色條用 Positioned 疊上去（不用 IntrinsicHeight：TdxMarquee 內有 LayoutBuilder，不支援 intrinsic 尺寸）
  child: Stack(children: [
    Padding(padding: padding ?? EdgeInsets.fromLTRB(10 * k, 6 * k, 9 * k, 6 * k), child: child),
    Positioned(left: 0, top: 0, bottom: 0, width: 3.5 * k, child: DecoratedBox(decoration: BoxDecoration(
      gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: [accent, accent.withAlpha(0x55)])))),
  ]),
);

/// 小膠囊（距離、件數、壅塞分級）
Widget _chip(String t, double k, {required Color color, bool filled = false}) => Container(
  padding: EdgeInsets.symmetric(horizontal: 5.5 * k, vertical: 1.5 * k),
  decoration: BoxDecoration(
    color: filled ? color : color.withAlpha(0x2E),
    borderRadius: BorderRadius.circular(20),
    border: Border.all(color: color.withAlpha(filled ? 0xFF : 0x88), width: .8)),
  child: Text(t, maxLines: 1, style: TextStyle(fontSize: 10.5 * k, height: 1.15, fontWeight: FontWeight.w700,
      color: filled ? const Color(0xFF0B1114) : color, fontFeatures: const [FontFeature.tabularFigures()])),
);

/// 路況資訊：左欄「前方車速」大字＋壅塞分級；右欄回堵（或車速驟降）、車道車速
class ClusterTdxInfo extends StatelessWidget {
  final UIState state;
  final ClusterTdxTheme theme;
  /// 字級倍率（依面板高度）
  final double k;
  /// 直排版（藍寶堅尼兩側窄卡片）：上面一列前方車速＋壅塞，下面回堵、車道；寬版是左右兩欄
  final bool stacked;
  const ClusterTdxInfo({super.key, required this.state, required this.theme, this.k = 1, this.stacked = false});

  @override
  Widget build(BuildContext context) {
    final speed = state.tdxNextSpeedDisplay;
    final c = speed == null ? Colors.white54 : tdxCongestionColor(state.tdxCongestion);
    final label = tdxCongestionLabel(state.tdxCongestion);
    final unit = state.isMetric ? 'km/h' : 'mph';
    final muted = TextStyle(fontSize: 10 * k, color: Colors.white54, height: 1.1, letterSpacing: .3);
    final body = TextStyle(fontSize: 12.5 * k, color: Colors.white.withAlpha(225), height: 1.1);
    final dist = TextStyle(fontSize: 10.5 * k, color: Colors.white60, height: 1.1,
        fontFeatures: const [FontFeature.tabularFigures()]);

    // 左欄：前方車速
    final left = Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min, children: [
      Text('前方車速', style: muted),
      SizedBox(height: 2 * k),
      Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic,
          mainAxisSize: MainAxisSize.min, children: [
        Text(speed == null ? '—' : '$speed', style: TextStyle(fontSize: 26 * k, fontWeight: FontWeight.w800,
            color: c, height: 1, shadows: [Shadow(color: c.withAlpha(0x66), blurRadius: 8)])),
        SizedBox(width: 2 * k),
        Text(unit, style: muted),
      ]),
      if (speed != null && label.isNotEmpty) ...[SizedBox(height: 3 * k), _chip(label, k, color: c)],
    ]);

    // 右欄：回堵 / 驟降、車道
    final rows = <Widget>[];
    final q = state.tdxQueueInfo;
    if (q != null) {
      final len = '${tdxCardDist(q.len)}${q.open ? '+' : ''}';
      final where = q.d < 50 ? '回堵中' : tdxCardDist(q.d);
      if (state.tdxDropText.isNotEmpty) {
        rows.add(Container(
          padding: EdgeInsets.symmetric(horizontal: 5 * k, vertical: 2.5 * k),
          decoration: BoxDecoration(color: _dropFill, borderRadius: BorderRadius.circular(5 * k)),
          child: Row(children: [
            Icon(Icons.trending_down_rounded, size: 13 * k, color: _dropInk),
            SizedBox(width: 3 * k),
            Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
                child: Text('驟降 降至 ${q.min} $unit', style: body.copyWith(color: _dropInk, fontWeight: FontWeight.w800)))),
            SizedBox(width: 4 * k),
            Text(where, style: dist.copyWith(color: _dropInk, fontWeight: FontWeight.w800)),
          ])));
      } else {
        rows.add(Row(children: [
          Icon(Icons.linear_scale_rounded, size: 13 * k, color: tdxCongestedColor),
          SizedBox(width: 4 * k),
          Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Row(
              mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic, children: [
            Text('回堵 ', style: muted),
            Text(len, style: body.copyWith(color: tdxCongestedColor, fontWeight: FontWeight.w800)),
            SizedBox(width: 5 * k),
            Text('均速 ${q.avg}', style: muted),
          ]))),
          SizedBox(width: 4 * k),
          Text(where, style: dist),
        ]));
      }
    }
    final lanes = state.tdxLanes;
    if (lanes != null) {
      if (rows.isNotEmpty) rows.add(SizedBox(height: (stacked ? 3 : 5) * k));
      rows.add(Row(children: [
        Text('內', style: muted.copyWith(fontSize: 9 * k)),
        SizedBox(width: 3 * k),
        Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Row(
            mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < lanes.speeds.length; i++) ...[
            if (i > 0) SizedBox(width: 2.5 * k),
            Container(
              width: 27 * k, height: 15 * k, alignment: Alignment.center,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(3.5 * k),
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: () {
                  final col = tdxCongestionColor(tdxCongestionOf('Freeway',
                      state.isMetric ? lanes.speeds[i] : (lanes.speeds[i] / kmToMile).round()));
                  return [Color.alphaBlend(const Color(0x33FFFFFF), col), col];
                }())),
              child: Text('${lanes.speeds[i]}', style: TextStyle(fontSize: 10.5 * k, height: 1,
                  fontWeight: FontWeight.w800, color: const Color(0xFF0B1114)))),
          ],
          SizedBox(width: 3 * k),
          Text('外', style: muted.copyWith(fontSize: 9 * k)),
        ]))),
        SizedBox(width: 4 * k),
        Text(tdxCardDist(lanes.d), style: dist),
      ]));
    }

    if (stacked) {
      return _accentCard(theme: theme, accent: c, k: k, padding: EdgeInsets.fromLTRB(10 * k, 5 * k, 9 * k, 5 * k),
          child: Column(
          mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // 前方車速放在 Expanded＋FittedBox：卡片太窄（或系統字型較寬）時整組縮小，不會溢出
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Row(
              mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
            Text('前方', style: muted),
            SizedBox(width: 4 * k),
            Text(speed == null ? '—' : '$speed', style: TextStyle(fontSize: 22 * k, fontWeight: FontWeight.w800,
                color: c, height: 1, shadows: [Shadow(color: c.withAlpha(0x66), blurRadius: 8)])),
            SizedBox(width: 2 * k),
            Text(unit, style: muted),
          ]))),
          if (speed != null && label.isNotEmpty) ...[SizedBox(width: 4 * k), _chip(label, k, color: c)],
        ]),
        if (rows.isNotEmpty) ...[
          SizedBox(height: 3 * k),
          Container(height: 1, color: Colors.white.withAlpha(0x1A)),
          SizedBox(height: 3 * k),
          ...rows,
        ],
      ]));
    }
    return _accentCard(theme: theme, accent: c, k: k, child: rows.isEmpty
        ? left
        : Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            left,
            Container(width: 1, height: 44 * k, margin: EdgeInsets.symmetric(horizontal: 8 * k),
                color: Colors.white.withAlpha(0x1F)),
            Expanded(child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch, children: rows)),
          ]));
  }
}

/// 事件：
///   單行（吉米 / BMW / 賓士，道路畫面下緣）：類型圖示｜事件內容（捲動）｜＋件數｜距離膠囊
///   卡片（藍寶堅尼右側，stacked）：標題列（圖示＋「路況事件」＋件數＋最近距離），下面最多兩則事件各一行
class ClusterTdxEvents extends StatelessWidget {
  final UIState state;
  final ClusterTdxTheme theme;
  final double k;
  final bool stacked;
  const ClusterTdxEvents({super.key, required this.state, required this.theme, this.k = 1, this.stacked = false});

  Widget _typeIcon(String what, double size) {
    final (icon, color) = tdxEventIcon(what);
    return Container(
      width: size + 8 * k, height: size + 8 * k, alignment: Alignment.center,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color.withAlpha(0x2E),
          border: Border.all(color: color.withAlpha(0x99), width: .8)),
      child: Icon(icon, size: size, color: color));
  }

  @override
  Widget build(BuildContext context) {
    final ev = state.tdxEventRows;
    final first = ev.first;
    final (_, headColor) = tdxEventIcon(first.what);
    final textStyle = 13 * k;
    final distStyle = TextStyle(fontSize: 11 * k, height: 1.1, color: Colors.white70, fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()]);
    if (stacked) {
      Widget line(({String what, String dist}) e) => SizedBox(height: 18 * k, child: Row(children: [
        Icon(tdxEventIcon(e.what).$1, size: 12 * k, color: tdxEventIcon(e.what).$2),
        SizedBox(width: 5 * k),
        Expanded(child: TdxMarquee(text: e.what, fontSize: 12.5 * k, maxWidth: double.infinity, bare: true, showIcon: false)),
        if (e.dist.isNotEmpty) ...[SizedBox(width: 5 * k), Text(e.dist, style: distStyle)],
      ]));
      return _accentCard(theme: theme, accent: headColor, k: k, padding: EdgeInsets.fromLTRB(10 * k, 5 * k, 9 * k, 5 * k),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          _typeIcon(first.what, 11 * k),
          SizedBox(width: 6 * k),
          Flexible(child: Text('路況事件', maxLines: 1, softWrap: false, overflow: TextOverflow.fade,
              style: TextStyle(fontSize: 11 * k, height: 1.1, color: Colors.white,
              fontWeight: FontWeight.w800, letterSpacing: .5))),
          SizedBox(width: 5 * k),
          _chip('${ev.length} 件', k, color: theme.tag),
        ]),
        SizedBox(height: 4 * k),
        Container(height: 1, color: Colors.white.withAlpha(0x1A)),
        SizedBox(height: 3 * k),
        for (final e in ev.take(2)) line(e),
      ]));
    }
    final text = ev.map((e) => e.what).join(' / ');
    return _accentCard(theme: theme, accent: headColor, k: k,
      padding: EdgeInsets.fromLTRB(8 * k, 4 * k, 6 * k, 4 * k),
      child: SizedBox(height: 22 * k, child: Row(children: [
        _typeIcon(first.what, 12 * k),
        SizedBox(width: 7 * k),
        Expanded(child: TdxMarquee(text: text, fontSize: textStyle, maxWidth: double.infinity, bare: true, showIcon: false)),
        if (ev.length > 1) ...[SizedBox(width: 6 * k), _chip('+${ev.length - 1}', k, color: theme.tag)],
        if (first.dist.isNotEmpty) ...[SizedBox(width: 6 * k), _chip(first.dist, k, color: Colors.white70)],
      ])));
  }
}

/// 直排路況資訊卡最高的情況（前方車速＋車速驟降＋車道）約 76 × k，留一點餘量
const _stackedInfoH = 78.0;

/// 擺放位置（整個 HUD 座標）。[cam] = 道路畫面區（clusterCameraRect）。
/// info：(left, top, width)；events：(left, width) ＋ 上緣 [evTop]（藍寶堅尼，跟左側路況資訊對齊）
/// 或下緣距螢幕底 [evBottom]（其他樣式，貼道路畫面下緣）；k = 字級倍率
({double infoLeft, double infoTop, double infoWidth, double evLeft, double? evTop, double evBottom, double evWidth, double k})
    clusterTdxSlots(LandscapeHud style, Size size, Rect cam, {required bool bannerOn}) {
  final w = size.width, h = size.height;
  final u = math.min(w, h * 2.0); // 同 clusterUnit
  final k = (h / 385).clamp(.85, 1.25).toDouble();
  final banner = bannerOn ? 40.0 : 0.0;
  switch (style) {
    case LandscapeHud.jimmy:
      // 左側 SPEED 面板下方（km/h 字樣底緣約 80.5% 高，卡片從 81.5% 開始到底）。
      // 寬度收在面板斜邊以內（斜邊底端在 0.215 u），字級依剩下的高度縮放
      final kj = math.min(k * .85, (h * .185 - 4) / _stackedInfoH);
      return (infoLeft: u * .018, infoTop: h * .815, infoWidth: u * .19,
          evLeft: cam.left + 8, evTop: null, evBottom: h - cam.bottom + 8, evWidth: cam.width - 16, k: kj);
    case LandscapeHud.lambo:
      // 兩側錶下方（不遮中央道路畫面）：左路況資訊、右事件，兩張都從 78.5% 高開始、上緣對齊；
      // 字級依卡片寬度與高度（0.2 × 螢幕高）縮放，最高的內容也不會超出卡片區
      final g = LamboGeometry(size);
      final l = g.sideCard(true, size), r = g.sideCard(false, size);
      final kk = math.min(math.min(k, (l.width / 175).clamp(.8, 1.25).toDouble()), l.height / _stackedInfoH);
      return (infoLeft: l.left, infoTop: l.top, infoWidth: l.width,
          evLeft: r.left, evTop: r.top, evBottom: 0.0, evWidth: r.width, k: kk);
    default:
      // BMW / 賓士：道路畫面左上角、下緣。手機上道路畫面窄 → 直排卡；長條螢幕夠寬 → 左右兩欄
      return (infoLeft: cam.left + 8, infoTop: cam.top + 8 + banner, infoWidth: math.min(cam.width * .58, 300.0 * k),
          evLeft: cam.left + 8, evTop: null, evBottom: h - cam.bottom + 8, evWidth: cam.width - 16, k: k);
  }
}

/// ClusterHudView 用：路況資訊與事件列兩層（沒有資料不顯示）
List<Widget> clusterTdxLayers(LandscapeHud style, Size size, Rect cam, UIState s) {
  final info = clusterTdxInfoVisible(s);
  // comma 警示在中央畫面下方：畫面內的事件列讓位（藍寶堅尼在兩側，不用讓）
  final lambo = style == LandscapeHud.lambo;
  final events = clusterTdxEventsVisible(s) && (lambo || s.alertSize == 0);
  if (!info && !events) return const [];
  final theme = ClusterTdxTheme.of(style);
  final slot = clusterTdxSlots(style, size, cam, bannerOn: s.eventBannerFor(portrait: false).text.isNotEmpty);
  return [
    if (info)
      Positioned(left: slot.infoLeft, top: slot.infoTop, width: slot.infoWidth,
        // 寬度不到 260 × k（藍寶堅尼兩側、吉米 SPEED 面板、手機上的 BMW / 賓士）用直排版，右欄才不會被擠到縮小字
        child: IgnorePointer(child: RepaintBoundary(child: ClusterTdxInfo(state: s, theme: theme, k: slot.k,
            stacked: lambo || slot.infoWidth < 260 * slot.k)))),
    if (events)
      Positioned(left: slot.evLeft, top: slot.evTop, bottom: slot.evTop == null ? slot.evBottom : null,
        width: slot.evWidth,
        child: IgnorePointer(child: RepaintBoundary(child: ClusterTdxEvents(state: s, theme: theme, k: slot.k,
            stacked: lambo)))),
  ];
}
