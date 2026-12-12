// opview 主畫面（2026-12-12 改版，newmain 分支）
//   夜間道路主視覺（CustomPainter 以介面配色繪製，不用圖片）→ 進入 opview 主按鈕
//   → 毛玻璃面板清單：車型（點開選品牌 / 車型）/ 尋找愛車 / 顯示設定 / 裝置設定 → 離開程式
//   所有顏色讀 UiPalette.current，切換介面配色整頁自動跟著換
//   尋找愛車：車輛打 P 檔時自動記錄的手機 GPS 座標 → Google Maps 標點（services/parked_car.dart）
//
// 車型讀寫透過 comma 的 dashy serverd（lib/services/comma_models_api.dart），offroad 也能用；
// 寫入 dp_dev_model_selected，comma 重新開機後生效。
//
// 主畫面只需要找到 comma（mDNS / 快取 IP / 手動 IP）並連 :5088，不建立 WebRTC（見 ConnectionManager.setStreaming）。
// 讀到的車型清單存在 _lastModels（App 存活期間）：從 opview 畫面返回主畫面時立即顯示，再於背景更新；
// 背景更新失敗不清掉清單（只把狀態標成「上次讀取」）。錯誤只顯示一行簡短原因，完整內容寫 log。

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:opview/services/comma_models_api.dart';
import 'package:opview/services/parked_car.dart';
import 'package:opview/services/viewer_settings.dart';
import 'package:opview/services/float_window.dart';
import 'package:opview/selfdrive/ui/settings/viewer_settings_dialog.dart';
import 'package:opview/selfdrive/ui/settings/op_settings_link.dart';
import 'package:opview/selfdrive/ui/ui_palette.dart';
import 'package:opview/selfdrive/ui/settings/palette_picker.dart';

// App 存活期間保留最後一次讀到的車型清單（HomePage 每次回到主畫面都會重建）
CommaModels? _lastModels;
String? _lastModelsHost;

class HomePage extends StatefulWidget {
  final ViewerSettings settings;
  /// 目前或最近一次找到的 comma IP（ConnectionManager.lastKnownHost）
  final String? Function() hostGetter;
  final VoidCallback onEnterOpview;
  /// 讀不到 comma 時呼叫（重新搜尋 comma，IP 可能變了）
  final VoidCallback? onHostUnreachable;

  const HomePage({
    super.key,
    required this.settings,
    required this.hostGetter,
    required this.onEnterOpview,
    this.onHostUnreachable,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  CommaModels? _models;
  String? _host;
  String? _brand; // null = 自動偵測
  String? _model;
  String? _status;
  bool _loading = false;
  bool _saving = false;
  bool _fresh = false; // 這次進主畫面後已成功讀過（false = 顯示的是上次讀取的清單）
  Timer? _poll;
  bool _modelExpanded = false; // 車型列點開後顯示品牌 / 車型選擇

  @override
  void initState() {
    super.initState();
    final cached = _lastModels;
    if (cached != null) {
      _applyModels(_lastModelsHost, cached);
      _status = null;
    } else {
      _status = '尋找 comma 中…';
    }
    _tryLoad(force: cached != null);
    // comma 還沒找到 / 還沒開機：每 3 秒再試，讀到車型清單就停
    _poll = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!_fresh) _tryLoad(force: true);
    });
  }

  void _applyModels(String? host, CommaModels m) {
    _host = host;
    _models = m;
    _model = m.selected.isEmpty ? null : m.selected;
    _brand = _model == null ? null : m.brandOf(_model!);
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<String?> _resolveHost() async => widget.hostGetter() ?? await loadManualCommaHost();

  Future<void> _tryLoad({bool force = false}) async {
    if (_loading || (_models != null && !force)) return;
    final host = await _resolveHost();
    if (!mounted) return;
    if (host == null) {
      if (_models == null) setState(() => _status = '尋找 comma 中…');
      return;
    }
    _loading = true;
    if (_models == null) setState(() => _status = '讀取車型中…');
    try {
      final m = await fetchCommaModels(host);
      if (!mounted) return;
      // 使用者正在改選（待確認）時不要蓋掉下拉選單，只更新清單與目前車型
      final keepPending = _models != null && _pendingDiffers;
      final brand = _brand, model = _model;
      _applyModels(host, m);
      if (keepPending) { _brand = brand; _model = model; }
      _lastModels = m;
      _lastModelsHost = host;
      _fresh = true;
      _status = null;
      debugPrint('[opview] home: models loaded from $host (${m.byBrand.length} brands, selected=${m.selected.isEmpty ? 'AUTO' : m.selected})');
    } catch (e) {
      // 已有清單（上次讀取）時不清掉、也不顯示錯誤，只把狀態標成「上次讀取」
      if (_models == null) _status = '未連線：${shortCommaError(e)}';
      debugPrint('[opview] home: load models failed $host: $e');
      widget.onHostUnreachable?.call();
    } finally {
      _loading = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _setIp() async {
    final v = await askCommaHost(context, _host ?? widget.hostGetter());
    if (v == null || !mounted) return;
    // 手動 IP 只在找不到 comma 時使用；這裡直接用輸入的 IP 讀一次
    _loading = true;
    setState(() => _status = '讀取車型中…');
    try {
      final m = await fetchCommaModels(v);
      if (!mounted) return;
      _applyModels(v, m);
      _lastModels = m;
      _lastModelsHost = v;
      _fresh = true;
      _status = null;
    } catch (e) {
      _status = '未連線：${shortCommaError(e)}（$v）';
      debugPrint('[opview] home: load models failed $v: $e');
    } finally {
      _loading = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _confirm() async {
    final host = _host;
    final messenger = ScaffoldMessenger.of(context);
    if (host == null || _models == null) return;
    if (_brand != null && _model == null) {
      messenger.showSnackBar(const SnackBar(content: Text('請選擇車型')));
      return;
    }
    final target = _brand == null ? null : _model; // null = 自動偵測
    setState(() => _saving = true);
    try {
      await selectCommaModel(host, target);
      debugPrint('[opview] home: model set to ${target ?? 'AUTO'} on $host');
      final m = await fetchCommaModels(host);
      if (!mounted) return;
      _lastModels = m;
      _lastModelsHost = host;
      setState(() => _applyModels(host, m));
      messenger.showSnackBar(SnackBar(content: Text(
          '已設定為「${target ?? '自動偵測'}」，${m.applyText}')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('設定失敗：$e')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String get _currentText {
    final m = _models;
    if (m == null) return '—';
    return m.selected.isEmpty ? '自動偵測' : m.selected;
  }

  bool get _pendingDiffers {
    final m = _models;
    if (m == null) return false;
    final pending = _brand == null ? '' : (_model ?? '');
    return pending != m.selected;
  }


  // ───────────── 改版 UI（2026-12-12）─────────────

  String get _layoutLabel => switch (widget.settings.layout) {
        ViewerLayout.dashboard => '儀表介面',
        ViewerLayout.classic => '原版介面',
        ViewerLayout.detailed => '儀表介面＋資訊框',
      };

  /// 標題 opview：多彩配色每個字母輪流用糖果色；單色配色 = 白字 + 主色圓點
  Widget _title() {
    const style = TextStyle(fontSize: 26, fontWeight: FontWeight.w600, letterSpacing: .5);
    final p = UiPalette.current;
    if (p.multiColors != null) {
      const word = 'opview';
      return Text.rich(TextSpan(style: style, children: [
        for (var i = 0; i < word.length; i++)
          TextSpan(text: word[i], style: TextStyle(color: p.multi(i))),
      ]));
    }
    return Text.rich(TextSpan(style: style, children: [
      const TextSpan(text: 'opview', style: TextStyle(color: Colors.white)),
      TextSpan(text: '.', style: TextStyle(color: p.accent)),
    ]));
  }

  /// 介面配色按鈕：玻璃膠囊 + 目前配色色點，點了開啟配色選擇
  Widget _paletteButton() {
    final p = UiPalette.current;
    return Material(
      color: Colors.white.withValues(alpha: .06),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999),
          side: BorderSide(color: Colors.white.withValues(alpha: .14))),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showPalettePicker(context, widget.settings),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.palette_outlined, size: 17, color: p.accent),
            const SizedBox(width: 7),
            const Text('介面配色', style: TextStyle(fontSize: 13, color: Colors.white)),
            const SizedBox(width: 8),
            for (var i = 0; i < p.swatch.length; i++)
              Padding(padding: EdgeInsets.only(left: i == 0 ? 0 : 2),
                child: Container(width: p.swatch.length > 1 ? 8 : 10,
                    height: p.swatch.length > 1 ? 8 : 10,
                    decoration: BoxDecoration(color: p.swatch[i], shape: BoxShape.circle))),
          ]),
        ),
      ),
    );
  }

  /// 夜間道路主視覺 + 標題列 + 狀態
  Widget _hero({required double height}) {
    final p = UiPalette.current;
    final connected = _models != null;
    final dotColor = connected ? ( _fresh ? p.accent : Colors.white54) : Colors.orangeAccent;
    return SizedBox(
      height: height,
      child: Stack(children: [
        Positioned.fill(child: CustomPaint(painter: _RoadPainter(p))),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [_title(), const Spacer(), _paletteButton()]),
            const Spacer(),
            Text(connected ? '準備出發' : '等待連線',
                style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800,
                    color: Colors.white, letterSpacing: 1)),
            const SizedBox(height: 6),
            Row(children: [
              Container(width: 8, height: 8,
                  decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle,
                      boxShadow: [BoxShadow(color: dotColor.withValues(alpha: .8), blurRadius: 8)])),
              const SizedBox(width: 8),
              Expanded(child: Text(
                connected ? 'comma 已連線・$_currentText' : (_status ?? '尋找 comma 中…'),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14, color: Colors.white70))),
              _stateChip(),
            ]),
          ]),
        ),
      ]),
    );
  }

  /// 狀態標籤：已讀取 / 上次讀取 / 讀取中 / 未連線
  Widget _stateChip() {
    final (text, color) = _models != null
        ? (_fresh ? ('已讀取', UiPalette.current.accent) : ('上次讀取', Colors.white54))
        : (_loading ? ('讀取中', Colors.white54) : ('未連線', Colors.orangeAccent));
    return Text(text, style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w600));
  }

  /// 進入 opview 主按鈕：配色漸層 + 微光暈
  Widget _primaryButton() {
    final p = UiPalette.current;
    return Container(
      height: 60,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(colors: [p.home, p.accent, Color.lerp(p.accent, Colors.white, .38)!]),
        boxShadow: [BoxShadow(color: p.accent.withValues(alpha: .35), blurRadius: 24,
            offset: const Offset(0, 6))],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: widget.onEnterOpview,
          child: const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(Icons.play_circle_filled, size: 28, color: Colors.black),
            SizedBox(width: 10),
            Text('進入 opview', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800,
                color: Colors.black, letterSpacing: .5)),
          ]),
        ),
      ),
    );
  }

  /// 面板清單列：圖示底 + 標題 / 狀態 + ›（顯示設定分類列的語言，圖示加低彩度底）
  Widget _menuRow({required IconData icon, required String title, required String status,
      required int colorIndex, required VoidCallback onTap, bool expanded = false}) {
    final p = UiPalette.current;
    final color = p.multi(colorIndex) ?? p.accent;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(children: [
          Container(
            width: 46, height: 46,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft, end: Alignment.bottomRight,
                colors: [
                  Color.alphaBlend(color.withValues(alpha: .34), p.raised),
                  Color.alphaBlend(color.withValues(alpha: .12), p.raised),
                ]),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: color.withValues(alpha: .35)),
              boxShadow: [BoxShadow(color: color.withValues(alpha: .18),
                  blurRadius: 10, offset: const Offset(0, 3))],
            ),
            child: Icon(icon, size: 23, color: color),
          ),
          const SizedBox(width: 15),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 16, color: Colors.white,
                fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(status, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: Colors.white54)),
          ])),
          Icon(expanded ? Icons.expand_less : Icons.chevron_right,
              size: 22, color: Colors.white38),
        ]),
      ),
    );
  }

  Widget _divider() => Padding(
      padding: const EdgeInsets.only(left: 77, right: 16),
      child: Divider(height: 1, color: Colors.white.withValues(alpha: .07)));

  /// 車型選擇（點「車型」列展開）：品牌 / 車型清單選擇 + 確認 + 設定 IP / 重新讀取
  Widget _modelEditor({required bool portrait}) {
    final m = _models;
    final brands = m?.byBrand.keys.toList() ?? const <String>[];
    final models = (m != null && _brand != null) ? (m.byBrand[_brand] ?? const <String>[]) : const <String>[];
    Widget dropdown<T>({required T? value, required String hint,
        required List<DropdownMenuItem<T>> items, required ValueChanged<T?>? onChanged}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: .05),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white.withValues(alpha: .1)),
        ),
        child: DropdownButtonHideUnderline(child: DropdownButton<T>(
          isExpanded: true, value: value, hint: Text(hint),
          dropdownColor: UiPalette.current.raised,
          items: items, onChanged: onChanged,
        )),
      );
    }
    final brandDd = dropdown<String?>(
      value: _brand, hint: '品牌',
      items: [
        const DropdownMenuItem<String?>(value: null, child: Text('自動偵測')),
        for (final b in brands)
          DropdownMenuItem<String?>(value: b, child: Text(b, overflow: TextOverflow.ellipsis)),
      ],
      onChanged: m == null ? null : (v) => setState(() { _brand = v; _model = null; }),
    );
    final modelDd = dropdown<String>(
      value: models.contains(_model) ? _model : null,
      hint: _brand == null ? '自動偵測（不指定車型）' : '車型',
      items: [for (final x in models)
        DropdownMenuItem(value: x, child: Text(x, overflow: TextOverflow.ellipsis))],
      onChanged: (m == null || _brand == null) ? null : (v) => setState(() => _model = v),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 2, 18, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (portrait) ...[brandDd, const SizedBox(height: 10), modelDd]
        else Row(children: [
          Expanded(flex: 2, child: brandDd),
          const SizedBox(width: 12),
          Expanded(flex: 3, child: modelDd),
        ]),
        const SizedBox(height: 12),
        SizedBox(height: 48, child: FilledButton.icon(
          style: FilledButton.styleFrom(
              backgroundColor: UiPalette.current.home, foregroundColor: Colors.black,
              disabledBackgroundColor: Colors.white.withValues(alpha: .06),
              disabledForegroundColor: Colors.white38,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
          // 選擇與 comma 目前車型相同時不需要再確認：按鈕停用並顯示「已是目前車型」
          onPressed: (m == null || _saving || !_pendingDiffers) ? null : _confirm,
          icon: _saving
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(m != null && !_pendingDiffers ? Icons.check_circle_outline : Icons.check),
          label: Text(m != null && !_pendingDiffers ? '已是目前車型' : '確認變更',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        )),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: Text.rich(TextSpan(children: [
            const TextSpan(text: '目前車型：', style: TextStyle(color: Colors.white70)),
            TextSpan(text: _currentText,
                style: TextStyle(color: UiPalette.current.accent, fontWeight: FontWeight.bold)),
            if (_pendingDiffers)
              TextSpan(text: '　（待確認：${_brand == null ? '自動偵測' : (_model ?? '未選車型')}）',
                  style: const TextStyle(color: Colors.orangeAccent)),
          ]), style: const TextStyle(fontSize: 14))),
          TextButton(onPressed: _setIp, child: const Text('設定 IP')),
          IconButton(tooltip: '重新讀取', icon: const Icon(Icons.refresh, size: 20),
              onPressed: _loading ? null : () => _tryLoad(force: true)),
        ]),
        if (_models != null)
          Text('變更車型後：${_models!.applyText}',
              style: const TextStyle(fontSize: 11, color: Colors.white38)),
        if (_status != null)
          Padding(padding: const EdgeInsets.only(top: 4),
              child: Text(_status!, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: Colors.white54))),
      ]),
    );
  }

  /// 毛玻璃面板：車型 / 尋找愛車 / 顯示設定 / 裝置設定
  Widget _panel({required bool portrait}) {
    final p = UiPalette.current;
    final modelStatus = _models == null
        ? (_status ?? '尋找 comma 中…')
        : '${_brand ?? '自動偵測'}・$_currentText';
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(Colors.white.withValues(alpha: .07), p.card),
            Color.alphaBlend(p.accent.withValues(alpha: .04), p.card),
          ]),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: .11)),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .45),
            blurRadius: 28, offset: const Offset(0, 10))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        _menuRow(icon: Icons.directions_car_outlined, title: '車型', status: modelStatus,
            colorIndex: 2, expanded: _modelExpanded,
            onTap: () => setState(() => _modelExpanded = !_modelExpanded)),
        if (_modelExpanded) _modelEditor(portrait: portrait),
        _divider(),
        // 尋找愛車：記錄狀態改變時（打 P 檔記錄完成）跟著更新小字
        ListenableBuilder(listenable: ParkedCar.instance, builder: (_, __) =>
            _menuRow(icon: Icons.where_to_vote_outlined, title: '尋找愛車',
                status: _findCarSub(), colorIndex: 3, onTap: _findCar)),
        _divider(),
        _menuRow(icon: Icons.settings_outlined, title: '顯示設定',
            status: '$_layoutLabel・3D ${widget.settings.objectDetection ? '開' : '關'}',
            colorIndex: 1, onTap: _openSettings),
        _divider(),
        _menuRow(icon: Icons.tune, title: '裝置設定', status: 'comma 設定網頁',
            colorIndex: 0, onTap: () => openOpSettings(context, widget.hostGetter() ?? _host)),
      ]),
    );
  }

  /// 尋找愛車：有記錄 → 開 Google Maps；沒有 → 提示怎麼記錄
  bool _findingCar = false; // 開地圖中：連點不重複開

  Future<void> _findCar() async {
    if (_findingCar) return;
    final messenger = ScaffoldMessenger.of(context);
    final car = ParkedCar.instance;
    await car.load();
    if (!mounted) return;
    final s = car.spot;
    // 連點時提示不排隊：先清掉目前和排隊中的提示，只顯示最新一則
    messenger.clearSnackBars();
    if (s == null) {
      messenger.showSnackBar(const SnackBar(content: Text(
          '尚未記錄停車位置：在 opview 連線中，車輛打 P 檔時會自動記錄')));
      return;
    }
    _findingCar = true;
    final bool ok;
    try {
      ok = await car.openInMaps();
    } finally {
      _findingCar = false;
    }
    if (!mounted) return;
    messenger.clearSnackBars();
    messenger.showSnackBar(SnackBar(content: Text(ok
        ? '停車位置記錄於 ${s.timeText(DateTime.now())}${s.accuracy == null ? '' : '（誤差約 ${s.accuracy!.round()} 公尺）'}'
        : '無法開啟 Google Maps：${s.lat.toStringAsFixed(6)}, ${s.lon.toStringAsFixed(6)}')));
  }

  /// 尋找愛車按鈕下方的小字：記錄時間 / 記錄中 / 失敗原因 / 尚未記錄
  String _findCarSub() {
    final car = ParkedCar.instance;
    if (car.recording) return '記錄位置中…';
    final s = car.spot;
    final t = s?.timeText(DateTime.now());
    // 這次記錄失敗：按鈕仍會開上一筆記錄，小字標明沿用哪一筆
    if (car.lastError != null) return t == null ? '記錄失敗：${car.lastError}' : '記錄失敗，沿用 $t';
    return t == null ? '尚未記錄（P 檔自動記錄）' : '$t 記錄';
  }

  Future<void> _openSettings() async {
    unawaited(FloatWindow.instance.refreshPermission()); // 懸浮窗權限狀態：開設定時重新查（2026-12-10）
    await showDialog<void>(context: context,
        builder: (_) => ViewerSettingsDialog(settings: widget.settings, opHost: widget.hostGetter));
    if (mounted) setState(() {}); // 顯示設定狀態小字（介面樣式 / 3D）跟著更新
  }


  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final portrait = size.height > size.width;
    final p = UiPalette.current;
    Widget content(double heroHeight) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _hero(height: heroHeight),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _primaryButton(),
                const SizedBox(height: 14),
                _panel(portrait: portrait),
                const SizedBox(height: 10),
                Center(child: TextButton.icon(
                  onPressed: () => SystemNavigator.pop(),
                  icon: const Icon(Icons.power_settings_new, size: 21, color: Colors.redAccent),
                  label: const Text('離開程式',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold,
                          color: Colors.white70)),
                )),
              ]),
            ),
          ]);
    return Scaffold(
      backgroundColor: p.homeBg ?? Colors.black,
      body: SafeArea(child: LayoutBuilder(builder: (context, constraints) {
        // 直向且車型未展開：整頁塞進一屏不捲動，主視覺高度依剩餘空間伸縮
        // （系統字體放大時面板變高，主視覺自動變矮，「離開程式」不會被擠出畫面）
        if (portrait && !_modelExpanded) {
          return Center(child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SizedBox(
              height: constraints.maxHeight,
              child: Column(children: [
                Expanded(child: _hero(height: double.infinity)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    _primaryButton(),
                    const SizedBox(height: 14),
                    _panel(portrait: true),
                    const SizedBox(height: 10),
                    Center(child: TextButton.icon(
                      onPressed: () => SystemNavigator.pop(),
                      icon: const Icon(Icons.power_settings_new, size: 21, color: Colors.redAccent),
                      label: const Text('離開程式',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold,
                              color: Colors.white70)),
                    )),
                  ]),
                ),
              ]),
            ),
          ));
        }
        // 橫向 / 車型展開：可捲動，主視覺固定較矮
        return SingleChildScrollView(
          child: Center(child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: content(portrait ? 300 : 190),
          )),
        );
      })),
    );
  }
}

/// 夜間道路主視覺（2026-12-12 重繪）：天空漸層、星點、遠山剪影、地平線城市燈火、
/// 彎向右側消失點的道路面、發光車道線、中央行駛路徑光帶、透視格線與路面反光。
/// 顏色全部來自介面配色（accent / home / card），切換配色自動跟著換，不用圖片。
class _RoadPainter extends CustomPainter {
  final OpPalette palette;
  const _RoadPainter(this.palette);

  // 固定種子的偽隨機（星點 / 燈火位置每次畫都一樣，不閃爍）
  double _rand(int i, int salt) {
    final v = math.sin(i * 127.1 + salt * 311.7) * 43758.5453;
    return v - v.floorToDouble();
  }

  Offset _quad(Offset a, Offset c, Offset b, double t) {
    final u = 1 - t;
    return Offset(
      u * u * a.dx + 2 * u * t * c.dx + t * t * b.dx,
      u * u * a.dy + 2 * u * t * c.dy + t * t * b.dy,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final accent = palette.accent;
    final rect = Offset.zero & size;
    final horizon = h * .58;
    final vanish = Offset(w * .68, horizon);

    // ── 天空：近黑 → 配色卡片底 → 地平線附近泛起主色 ──
    canvas.drawRect(rect, Paint()..shader = ui.Gradient.linear(
      rect.topCenter, Offset(w / 2, horizon),
      [Colors.black, Color.alphaBlend(accent.withValues(alpha: .08), palette.card),
       Color.alphaBlend(accent.withValues(alpha: .22), palette.card)],
      const [0, .62, 1],
    ));
    // 地平線大光暈
    canvas.drawCircle(vanish, w * .72, Paint()
      ..shader = ui.Gradient.radial(vanish, w * .72,
          [accent.withValues(alpha: .30), accent.withValues(alpha: 0)]));
    // 星點
    for (var i = 0; i < 90; i++) {
      final x = _rand(i, 1) * w;
      final y = _rand(i, 2) * horizon * .92;
      final a = .12 + _rand(i, 3) * .5 * (1 - y / horizon);
      canvas.drawCircle(Offset(x, y), _rand(i, 4) > .92 ? 1.2 : .65,
          Paint()..color = Colors.white.withValues(alpha: a));
    }
    // 遠山剪影（兩層，後層淡、前層深）
    void mountains(double base, double amp, Color color, int salt) {
      final path = Path()..moveTo(0, horizon + 2);
      for (var i = 0; i <= 8; i++) {
        final x = w * i / 8;
        final y = horizon - base - amp * (0.35 + _rand(i, salt) * .65) *
            (1 - (x / w - .68).abs() * .55);
        if (i == 0) {
          path.lineTo(x, y);
        } else {
          final px = w * (i - 1) / 8;
          path.quadraticBezierTo((px + x) / 2, y - amp * .18, x, y);
        }
      }
      path..lineTo(w, horizon + 2)..close();
      canvas.drawPath(path, Paint()..color = color);
    }
    mountains(h * .015, h * .075,
        Color.alphaBlend(accent.withValues(alpha: .14), Colors.black), 7);
    mountains(0, h * .045,
        Color.alphaBlend(accent.withValues(alpha: .07), Colors.black), 11);
    // 城市燈火（地平線兩側，往消失點聚集）
    for (var i = 0; i < 130; i++) {
      final side = _rand(i, 21) > .42 ? 1 : -1;
      final spread = math.pow(_rand(i, 22), 1.6).toDouble();
      final x = vanish.dx + side * spread * w * .62;
      if (x < 0 || x > w) continue;
      final y = horizon - _rand(i, 23) * h * .022 + spread * h * .01;
      final warm = _rand(i, 24) > .45;
      final c = warm ? Color.lerp(accent, Colors.white, .45)! : accent;
      final r = .6 + _rand(i, 25) * 1.3;
      canvas.drawCircle(Offset(x, y), r * 2.6,
          Paint()..color = c.withValues(alpha: .10)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2));
      canvas.drawCircle(Offset(x, y), r,
          Paint()..color = c.withValues(alpha: .35 + _rand(i, 26) * .55));
    }

    // ── 地面與道路面 ──
    canvas.drawRect(Rect.fromLTRB(0, horizon, w, h), Paint()
      ..shader = ui.Gradient.linear(Offset(0, horizon), Offset(0, h),
          [Color.alphaBlend(accent.withValues(alpha: .13), Colors.black), Colors.black]));
    // 道路邊界曲線（左緣 / 右緣，彎向消失點）
    final leftA = Offset(-w * .28, h), leftC = Offset(w * .16, h * .76),
        leftB = Offset(vanish.dx - w * .045, horizon);
    final rightA = Offset(w * 1.18, h), rightC = Offset(w * .94, h * .74),
        rightB = Offset(vanish.dx + w * .055, horizon);
    final road = Path()
      ..moveTo(leftA.dx, leftA.dy)
      ..quadraticBezierTo(leftC.dx, leftC.dy, leftB.dx, leftB.dy)
      ..lineTo(rightB.dx, rightB.dy)
      ..quadraticBezierTo(rightC.dx, rightC.dy, rightA.dx, rightA.dy)
      ..close();
    canvas.drawPath(road, Paint()..shader = ui.Gradient.linear(
      Offset(0, horizon), Offset(0, h),
      [Color.alphaBlend(accent.withValues(alpha: .20), Colors.black),
       Color.alphaBlend(accent.withValues(alpha: .05), Colors.black)],
    ));
    canvas.save();
    canvas.clipPath(road);
    // 路面中央反光（沿行駛方向的柔光）
    canvas.drawCircle(Offset(w * .52, h * 1.02), w * .62, Paint()
      ..shader = ui.Gradient.radial(Offset(w * .52, h * 1.02), w * .62,
          [accent.withValues(alpha: .20), accent.withValues(alpha: 0)]));
    // 透視橫格線（往地平線加密）
    final grid = Paint()..color = accent.withValues(alpha: .08)..strokeWidth = 1;
    for (var i = 1; i <= 9; i++) {
      final t = i / 9;
      final y = horizon + (h - horizon) * t * t;
      canvas.drawLine(Offset(0, y), Offset(w, y), grid);
    }
    // 中央行駛路徑光帶（寬 → 窄，往消失點收束）
    final bandA = Offset(w * .26, h), bandC = Offset(w * .46, h * .76);
    final band = Path()
      ..moveTo(bandA.dx, bandA.dy)
      ..quadraticBezierTo(bandC.dx, bandC.dy, vanish.dx - w * .012, horizon)
      ..lineTo(vanish.dx + w * .02, horizon)
      ..quadraticBezierTo(w * .68, h * .78, w * .66, h)
      ..close();
    canvas.drawPath(band, Paint()
      ..shader = ui.Gradient.linear(Offset(0, horizon), Offset(0, h),
          [accent.withValues(alpha: .06), accent.withValues(alpha: .42)])
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
    canvas.drawPath(band, Paint()
      ..shader = ui.Gradient.linear(Offset(0, horizon), Offset(0, h),
          [Colors.white.withValues(alpha: .02), Colors.white.withValues(alpha: .13)]));
    // 路面燈火反光（短豎光痕）
    for (var i = 0; i < 46; i++) {
      final t = math.pow(_rand(i, 31), 1.8).toDouble();
      final y = horizon + (h - horizon) * t;
      final lx = _quad(leftA, leftC, leftB, 1 - t * .92).dx;
      final rx = _quad(rightA, rightC, rightB, 1 - t * .92).dx;
      final x = lx + _rand(i, 32) * (rx - lx);
      final len = 3 + t * h * .05;
      canvas.drawLine(Offset(x, y), Offset(x, y + len), Paint()
        ..color = accent.withValues(alpha: .05 + _rand(i, 33) * .13)
        ..strokeWidth = 1 + t * 1.6
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5));
    }
    canvas.restore();

    // ── 車道線：多層光暈 + 白色芯 ──
    void lane(Offset a, Offset c, Offset b, double alpha, double width) {
      final path = Path()
        ..moveTo(a.dx, a.dy)
        ..quadraticBezierTo(c.dx, c.dy, b.dx, b.dy);
      for (final (scale, aMul, blur) in [(3.2, .16, 7.0), (1.8, .35, 3.5), (1.0, 1.0, 1.2)]) {
        canvas.drawPath(path, Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width * scale
          ..strokeCap = StrokeCap.round
          ..color = accent.withValues(alpha: alpha * aMul)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur));
      }
      canvas.drawPath(path, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(.8, width * .42)
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: alpha * .8));
    }
    lane(Offset(w * .015, h), Offset(w * .30, h * .76),
        Offset(vanish.dx - w * .038, horizon), .75, 3.4);   // 左邊線
    lane(Offset(w * .985, h), Offset(w * .90, h * .75),
        Offset(vanish.dx + w * .048, horizon), .75, 3.4);   // 右邊線
    lane(bandA, bandC, Offset(vanish.dx - w * .012, horizon), .38, 2); // 路徑左緣
    lane(Offset(w * .66, h), Offset(w * .68, h * .78),
        Offset(vanish.dx + w * .02, horizon), .38, 2);      // 路徑右緣
    // 中央虛線（透視縮短）
    final dashA = Offset(w * .47, h), dashC = Offset(w * .57, h * .77),
        dashB = Offset(vanish.dx + w * .004, horizon);
    for (var i = 0; i < 7; i++) {
      final t0 = i / 7, t1 = t0 + .045;
      canvas.drawLine(_quad(dashA, dashC, dashB, t0), _quad(dashA, dashC, dashB, t1),
          Paint()
            ..color = Colors.white.withValues(alpha: .16 + t0 * .1)
            ..strokeWidth = 3.2 * (1 - t0) + .7
            ..strokeCap = StrokeCap.round);
    }
    // 消失點亮芯
    canvas.drawCircle(vanish, w * .05, Paint()
      ..shader = ui.Gradient.radial(vanish, w * .05,
          [Colors.white.withValues(alpha: .35), accent.withValues(alpha: 0)]));

    // ── 暗角 + 下緣淡出（與下方內容銜接）──
    canvas.drawRect(rect, Paint()
      ..shader = ui.Gradient.radial(Offset(w * .5, h * .46), w * .85,
          [Colors.black.withValues(alpha: 0), Colors.black.withValues(alpha: .42)],
          const [.55, 1]));
    canvas.drawRect(Rect.fromLTRB(0, h * .74, w, h), Paint()
      ..shader = ui.Gradient.linear(Offset(0, h * .74), Offset(0, h),
          [Colors.black.withValues(alpha: 0), Colors.black.withValues(alpha: .92)]));
  }

  @override
  bool shouldRepaint(_RoadPainter old) => old.palette.id != palette.id;
}
