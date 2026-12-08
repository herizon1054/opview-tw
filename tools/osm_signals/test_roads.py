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
# 連續性：上一次在中山路，平行側車道距離差不多時仍維持中山路
m1 = R.match(*ll(300, 15), 270, 12)
m2 = R.match(*ll(300, 14), 270, 12, prev={'way': 0, 'dir': -1})
check('連續性加分', (R.name(m1['way']), R.name(m2['way'])), ('中山路側車道', '中山路'))
# TDX 路名提示
m3 = R.match(*ll(300, 15), 270, 12, tdx_road='中山路')
check('TDX 路名提示', R.name(m3['way']), '中山路')
# Decider：12 m/s 進入距離 96 m
d = Decider(); seq = []
pos = 300.
for k in range(600):
  pos -= 12 * .05
  d.update(.05, pos if pos > -20 else None, 12, 0)
  seq.append(d.command())
first = next(i for i, c in enumerate(seq) if c); last = max(i for i, c in enumerate(seq) if c)
check('進入點 ≈ 96 m 前 + 0.5 s', round(300 - 12 * .05 * (first + 1)), 90)
check('通過 15 m 後解除（+0.5 s）', round(300 - 12 * .05 * (last + 1)), -21)
d = Decider()
for k in range(20): d.update(.05, 50, 12, 0)
check('方向盤 25° 取消', (d.command(), [d.update(.05, 50, 12, 25), d.command()][1]), ('blended', None))
d = Decider()
for k in range(20): d.update(.05, 120, 20, 0)
check('72 km/h 不進入', d.command(), None)
# 上下重疊：市民高架道路（橋、layer 1、單行東行）在中山路北邊 6 m
m = R.match(*ll(300, 3), 90, 12)
check('剛啟動在重疊路段 → 分不出來', m['ambiguous'], True)
m = R.match(*ll(300, 5), 90, 12, prev={'way': 0, 'dir': 1}, prev_trusted=True)
check('上一次可信在中山路 → 留在中山路（GPS 偏到高架那邊也一樣）', (R.name(m['way']), m['ambiguous']), ('中山路', False))
m = R.match(*ll(300, 1), 90, 25, prev={'way': 6, 'dir': 1}, prev_trusted=True)
check('上一次可信在高架 → 留在高架', (R.name(m['way']), m['ambiguous']), ('市民高架道路', False))
m = R.match(*ll(300, 3), 90, 12, prev={'way': 0, 'dir': 1}, prev_trusted=False)
check('上一次不可信 → 仍分不出來', m['ambiguous'], True)
m = R.match(*ll(1300, -8), 90, 12)
check('沒有重疊 → 可信', m['ambiguous'], False)
m = R.match(*ll(300, 3), 90, 12)
check('分不出來時兩層都列出', sorted(R.name(x['way']) for x in [m] + m['alts']), ['中山路', '市民高架道路'])
near = min((R.ahead(x) for x in [m] + m['alts'] if R.ahead(x)), key=lambda a: a['d'])
check('任一層前方號誌 → 中山路 400', round(near['d']), 100)
def run_dec(**kw):
  d = Decider()
  for k in range(20):
    d.update(.05, kw.get('d'), kw['v'], 0, stacked=kw.get('stacked', False), camera=kw.get('camera', False))
  return d.command()
check('重疊：75 km/h、號誌 100 m → 實驗模式', run_dec(d=100, v=75 / 3.6, stacked=True), 'blended')
check('不重疊：75 km/h → 不要求', run_dec(d=100, v=75 / 3.6), None)
check('重疊：82 km/h → 不要求', run_dec(d=100, v=82 / 3.6, stacked=True), None)
check('重疊：相機看到號誌（OSM 沒有）→ 實驗模式', run_dec(v=50 / 3.6, stacked=True, camera=True), 'blended')
check('不重疊：相機不算', run_dec(v=50 / 3.6, camera=True), None)
print(f'{ok} 通過')
