#!/usr/bin/env python3
"""合成地圖測試：python gen_test_osm.py → python build_tw_signals.py --pbf t.osm --out out → python test_roads.py out/tw_roads.bin.gz"""
import math, sys
from roads_ref import Roads, Decider
LAT0, LON0 = 25.05, 121.50
KX = 111320 * math.cos(math.radians(LAT0))
def ll(x, y): return LAT0 + y / 110540, LON0 + x / KX
R = Roads(sys.argv[1])
def run(x, y, hd, v, junctions=False, **kw):
  m = R.match(*ll(x, y), hd, v, **kw)
  if m is None: return None, None
  return R.name(m['way']), R.ahead(m, junctions)
ok = 0
def check(label, got, want):
  global ok
  print(('OK  ' if got == want else 'FAIL'), label, got, '' if got == want else f'(want {want})')
  ok += got == want
r = lambda a: None if a is None else (round(a['d']), None if a['center_d'] is None else round(a['center_d']), a['kind'])
# 中山路往東 x=100：前方號誌 400（不是側車道 600 的、不是高架）
n, a = run(150, 2, 90, 12); check('中山路東行 150', (n, r(a)), ('中山路', (250, 250, 1)))
n, a = run(100, -2, 90, 12, junctions=True); check('含路口 → 200 的巷口', (n, r(a)), ('中山路', (100, 100, 3)))
n, a = run(550, 1, 90, 12); check('跨過 400 拆段處 → 800', (n, r(a)), ('中山路', (250, 250, 1)))
n, a = run(650, 0, 270, 12); check('中山路西行 650 → 400', (n, r(a)), ('中山路', (250, 250, 1)))
n, a = run(350, 24, 90, 8); check('側車道 → 600 號誌', (n, r(a)), ('中山路側車道', (250, None, 1)))
n, a = run(300, 6, 90, 22.5); check('高架 70 km/h → 沒號誌', (n, a), ('市民高架道路', None))
n, a = run(300, 6, 270, 12); check('高架單行道逆向 → 不比對高架', n, '中山路')
n, a = run(400, -250, 0, 10); check('民生路北行 → 400 路口', (n, r(a)), ('民生路', (250, 250, 1)))
# 分隔道路：仁愛路東行 y=-8，號誌在 1470（往東 forward），中心 1500
n, a = run(1300, -8, 90, 12); check('仁愛路東行 → 號誌 1470、中心 1500', (n, r(a)), ('仁愛路', (170, 200, 1)))
n, a = run(1700, 8, 270, 12); check('仁愛路西行 → 1530 號誌（中心 1500）', (n, r(a)), ('仁愛路', (170, 200, 1)))
n, a = run(1508, -300, 0, 12, junctions=True); check('敦化路北行（沒號誌）含路口 → 中心', (n, r(a)), ('敦化路', (292, 300, 3)))
n, a = run(1508, -300, 0, 12); check('敦化路北行不含路口 → 無', (n, a), ('敦化路', None))
n, a = run(2500, -300, 0, 12); check('平交道（不含路口也算）', (n, r(a)), ('平交道路', (300, None, 4)))
# 連續性：上一次在中山路，平行側車道距離差不多時仍維持中山路
m1 = R.match(*ll(300, 15), 270, 12)
m2 = R.match(*ll(300, 14), 270, 12, prev={'way': 0, 'dir': -1})
check('連續性加分', (R.name(m1['way']), R.name(m2['way'])), ('中山路側車道', '中山路'))
# TDX 路名提示
m3 = R.match(*ll(300, 15), 270, 12, tdx_road='中山路')
check('TDX 路名提示', R.name(m3['way']), '中山路')
# Decider（第三版）：進入距離插值、維持到通過 10 m（2026-12-09）
check('進入距離 40/50/60/70/74/78/30/85/90/100 km/h', [round(Decider.enter_m(k / 3.6, 'short')) for k in (40, 50, 60, 70, 74, 78, 30, 85, 90, 100)],
      [30, 54, 78, 102, 112, 121, 30, 138, 150, 150])
check('進入距離 中（預設）40/60/90/100 km/h', [round(Decider.enter_m(k / 3.6)) for k in (40, 60, 90, 100)], [40, 88, 160, 160])
check('進入距離 長 30/40/60/90 km/h', [round(Decider.enter_m(k / 3.6, 'long')) for k in (30, 40, 60, 90)], [50, 50, 98, 170])
def approach(kph, start=300., stop_after=-80.):
  d = Decider('short'); seq = []; pos = start; v = kph / 3.6
  while pos > stop_after:
    pos -= v * .05
    d.update(.05, pos, v)
    seq.append((pos, d.command()))
  on = [p for p, c in seq if c]
  return (round(on[0]), round(on[-1])) if on else None
check('50 km/h：約 54 m 前進入（+0.5 s）、通過 10 m 後解除（+0.5 s）', approach(50), (47, -17))
check('70 km/h：約 102 m 前進入', approach(70)[0], 92)
check('40 km/h：約 30 m 前進入', approach(40)[0], 24)
check('78 km/h：約 121 m 前進入（+0.5 s）', approach(78)[0], 109)
check('85 km/h：不要求', approach(85), None)
d = Decider('short')
for k in range(20): d.update(.05, 50, 50 / 3.6)
for k in range(20): d.update(.05, 50, 30 / 3.6)          # 減速到 30 km/h（進入距離變 30 m）：已進入就維持
check('已進入後減速仍維持', d.command(), 'blended')
for k in range(20): d.update(.05, None, 30 / 3.6)
check('目標消失 → 解除', d.command(), None)
def run_dec(**kw):
  d = Decider('short')
  for k in range(20):
    d.update(.05, kw.get('d'), kw['v'], stacked=kw.get('stacked', False), camera=kw.get('camera', False))
  return d.command()
check('重疊：相機看到但 OSM 沒有路口 → 不切', run_dec(v=50 / 3.6, stacked=True, camera=True), None)
check('重疊 50 km/h：OSM 號誌 50 m（相機沒看到）→ E2E', run_dec(d=50, v=50 / 3.6, stacked=True), 'blended')
check('重疊 75 km/h：OSM 號誌 100 m、相機沒確認 → 不切', run_dec(d=100, v=75 / 3.6, stacked=True), None)
check('重疊 75 km/h：相機確認 → 照 OSM 距離', run_dec(d=100, v=75 / 3.6, stacked=True, camera=True), 'blended')
check('重疊 85 km/h → 不介入', run_dec(d=60, v=85 / 3.6, stacked=True, camera=True), None)
# 上下重疊：市民高架道路（橋、layer 1、單行東行）在中山路北邊 6 m
m = R.match(*ll(300, 3), 90, 12)
check('剛啟動在重疊路段 → 分不出來', m['ambiguous'], True)
check('分不出來時兩層都列出', sorted(R.name(x['way']) for x in [m] + m['alts']), ['中山路', '市民高架道路'])
near = min((R.ahead(x) for x in [m] + m['alts'] if R.ahead(x)), key=lambda a: a['d'])
check('任一層前方號誌 → 中山路 400', round(near['d']), 100)
m = R.match(*ll(300, 5), 90, 12, prev={'way': 0, 'dir': 1}, prev_trusted=True)
check('上一次可信在中山路 → 留在中山路', (R.name(m['way']), m['ambiguous']), ('中山路', False))
m = R.match(*ll(300, 1), 90, 25, prev={'way': 6, 'dir': 1}, prev_trusted=True)
check('上一次可信在高架 → 留在高架', (R.name(m['way']), m['ambiguous']), ('市民高架道路', False))
m = R.match(*ll(300, 3), 90, 12, prev={'way': 0, 'dir': 1}, prev_trusted=False)
check('上一次不可信 → 仍分不出來', m['ambiguous'], True)
m = R.match(*ll(1300, -8), 90, 12)
check('沒有重疊 → 可信', m['ambiguous'], False)
# 相鄰平行道路
m = R.match(*ll(300, 10), 90, 12, prev={'way': 0, 'dir': 1}, prev_trusted=True)
check('相鄰平行道路：中山路旁的側車道', (R.name(m['way']), [R.name(x['way']) for x in m['adjacent']]), ('中山路', ['中山路側車道']))
m = R.match(*ll(1300, -8), 90, 12)
check('分隔道路對向車道不算相鄰（方向相反）', m['adjacent'], [])
def run_lim(d, kph, limit):
  dd = Decider('short')
  for k in range(20):
    dd.update(.05, d, kph / 3.6, limit_kph=limit)
  return dd.command()
check('85 km/h、號誌 120 m、一般上限 80 → 不介入', run_lim(120, 85, None), None)
check('85 km/h、號誌 120 m、省道上限 90 → E2E', run_lim(120, 85, 90), 'blended')
check('92 km/h、省道上限 90 → 不介入', run_lim(120, 92, 90), None)
print(f'{ok} 通過')
