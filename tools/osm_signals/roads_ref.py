#!/usr/bin/env python3
"""tw_roads.bin.gz 的道路比對 / 沿路找號誌 / 動態實驗模式判斷 —— Python 參考實作（2026-12-08）

和手機 lib/services/osm/osm_roads.dart、osm_exp_service.dart 的演算法一致（常數相同），用途：
  ・合成地圖測試（test_roads.py）
  ・之後拿實車記錄（exp.jsonl 的 GPS）離線重放，比對手機當時的判斷

上下重疊（高架 / 國道在上、一般道路在下）：位置一樣、方向一樣，GPS 分不出來（手機 GPS 高度誤差 10～20 m 也不可靠）。
  做法：先靠「連續性」——上一次比對是可信的，而且候選道路就是同一條或在端點相連（高架和底下的路只在匝道相連），
  就選那一條；沒有可信的上一次（剛啟動、GPS 中斷太久）→ 標記 ambiguous、各層候選放在 alts。
  ambiguous 時（2026-12-08 依使用者）：任一層前方有號誌在進入距離內且車速 < 80 km/h，或相機看到前方號誌 → 實驗模式。TDX 也是平面比對，一樣分不出上下，不拿來解這個問題。
比對（match）：
  目前位置 35 m 內、航向差 50° 內（雙向道兩個方向都試，單行道只試允許的方向）的線段，分數越低越好：
    距離 / 10 + 航向差 / 25
    ＋ 車速 > 80 km/h 卻不是國道 / 快速道路等級（motorway / trunk / 其 link）：+1.5
    ＋ 和上一次同一條路、同方向：−1.2（2026-12-17：已經在路尾端點上不加，osm_mapd pastEnd）；
      和上一條路共用任何一點（含接在中間點，osm_mapd connectedToLast）：−0.5
    ＋ TDX 對到國道（Freeway）：國道 / 快速道路等級 −1.0，其他 +1.0；TDX 對到非國道路段：motorway +1.0
    ＋ TDX 路名和 OSM 路名 / 編號相同：−0.8
沿路找號誌（ahead）：從比對位置沿行進方向走，經過的點有號誌（路口號誌、行人穿越號誌；設定開啟時含路口）就回傳距離；
  走到道路端點時接下一條：同名（或同編號）且轉角 < 60° 優先，否則轉角最小且 < 45°；最多 4 次、MAX_AHEAD_M。
  2026-12-17：接點可以是下一條路的起點、終點或中間點（osm_mapd findNextConnectedWay；中間點兩個方向都試，照單行道）。
  號誌只管某個方向（forward / backward）時，方向不同不算。
判斷（Decider）：同 AEM「接近停止線」的作法，只是在手機上算：
  進入距離 = clamp(車速 × 8 s, 60, 160)；距離 <= 進入距離 → 實驗模式；> 進入距離 + 30 m 或通過號誌 15 m → 解除；
  兩者都要連續 0.5 s。車速 <= 60 km/h 才允許（>= 70 km/h 關閉，中間維持）；方向盤 > 20° 取消（回到 <= 20° 1 秒後恢復）。
"""
import gzip
import math
import struct
from bisect import bisect_left

from build_tw_roads import CELL_M, CENTER, GRID, HEADER, KX, KY, LAT0, LINK, LON0, MAGIC, POINT, WAY, W_BRIDGE, W_ONEWAY, W_ONEWAY_REV, \
  W_TUNNEL

MATCH_RADIUS_M = 35.
MATCH_HEADING_DEG = 50.
MAX_AHEAD_M = 300.
STACK_RADIUS_M = 30.       # 上下重疊道路：這個距離內、行進方向差 < STACK_HEADING_DEG、高度層不同 → 只靠位置分不出來
STACK_HEADING_DEG = 30.
FAST_CLASSES = {0, 1, 8, 9}
ENTER_TIME_S, ENTER_MIN_M, ENTER_MAX_M = 8., 60., 160.
EXIT_EXTRA_M, PASS_M = 30., 15.
SPEED_ENTER_KPH, SPEED_EXIT_KPH = 60., 70.
STACKED_SPEED_KPH = 80.
STEER_CANCEL_DEG, STEER_RELEASE_S = 20., 1.
CONFIRM_S = 0.5


def angdiff(a, b):
  return abs((a - b + 180.) % 360. - 180.)


def norm_name(s):
  return (s or '').replace(' ', '').replace('臺', '台')


class Roads:
  def __init__(self, path):
    raw = gzip.decompress(open(path, 'rb').read())
    h = HEADER.unpack_from(raw, 0)
    assert h[0] == MAGIC
    nw, npt, ns, nsb, ng, nc, nl = h[3:10]
    o = HEADER.size
    self.ways = [WAY.unpack_from(raw, o + i * WAY.size) for i in range(nw)]
    o += nw * WAY.size
    p = [POINT.unpack_from(raw, o + i * POINT.size) for i in range(npt)]
    o += npt * POINT.size
    self.lat = [q[0] / 1e7 for q in p]
    self.lon = [q[1] / 1e7 for q in p]
    self.flag = [q[2] for q in p]
    self.e7 = [(q[0], q[1]) for q in p]
    offs = struct.unpack_from(f'<{ns + 1}I', raw, o)
    o += (ns + 1) * 4
    self.strings = [raw[o + offs[i]:o + offs[i + 1]].decode('utf-8') for i in range(ns)]
    o += nsb
    g = [GRID.unpack_from(raw, o + i * GRID.size) for i in range(ng)]
    o += ng * GRID.size
    self.centers = [CENTER.unpack_from(raw, o + i * CENTER.size) for i in range(nc)]
    o += nc * CENTER.size
    self.center_of = dict(LINK.unpack_from(raw, o + i * LINK.size) for i in range(nl))
    self.gcell = [c for c, _ in g]
    self.gseg = [s for _, s in g]
    self.way_of = [0] * npt
    for wi, w in enumerate(self.ways):
      for k in range(w[0], w[0] + w[1]):
        self.way_of[k] = wi
    # 2026-12-17：每個點座標 → (道路, 點)（接點可以在另一條路的中間）
    self.at = {}
    for wi, w in enumerate(self.ways):
      for k in range(w[0], w[0] + w[1]):
        self.at.setdefault(self.e7[k], []).append((wi, k))

  def name(self, wi):
    w = self.ways[wi]
    return self.strings[w[6]] if w[6] != 0xFFFFFFFF else (self.strings[w[7]] if w[7] != 0xFFFFFFFF else '')

  def ident(self, wi):
    return self.name(wi) or f'_{self.ways[wi][2]}'

  def xy(self, i, kx=None):
    """平面座標（m）。kx 預設用這個點所在緯度（距離精確）；索引格子才用固定的 KX"""
    return (self.lon[i] - LON0) * (kx or 111320. * math.cos(math.radians(self.lat[i]))), (self.lat[i] - LAT0) * KY

  def seg_heading(self, s):
    kx = 111320. * math.cos(math.radians(self.lat[s]))
    x1, y1 = self.xy(s, kx)
    x2, y2 = self.xy(s + 1, kx)
    return math.degrees(math.atan2(x2 - x1, y2 - y1)) % 360.

  def seg_len(self, s):
    kx = 111320. * math.cos(math.radians(self.lat[s]))
    x1, y1 = self.xy(s, kx)
    x2, y2 = self.xy(s + 1, kx)
    return math.hypot(x2 - x1, y2 - y1)

  def _segs_near(self, lat, lon):
    cx, cy = int((lon - LON0) * KX // CELL_M), int((lat - LAT0) * KY // CELL_M)
    out = set()
    for dy in (-1, 0, 1):
      for dx in (-1, 0, 1):
        c = (cy + dy) * 8192 + cx + dx
        i = bisect_left(self.gcell, c)
        while i < len(self.gcell) and self.gcell[i] == c:
          out.add(self.gseg[i])
          i += 1
    return out

  def connected(self, wa, wb):
    a, b = self.ways[wa], self.ways[wb]
    ea = {self.e7[a[0]], self.e7[a[0] + a[1] - 1]}
    return self.e7[b[0]] in ea or self.e7[b[0] + b[1] - 1] in ea

  def touches(self, wa, wb):
    """兩條路共用任何一點（osm_mapd connectedToLast；只用在比對連續性）"""
    if wa == wb:
      return True
    a, b = self.ways[wa], self.ways[wb]
    pa = {self.e7[k] for k in range(a[0], a[0] + a[1])}
    return any(self.e7[k] in pa for k in range(b[0], b[0] + b[1]))

  def level(self, wi):
    """高度層：layer 有標用 layer，否則 橋 1 / 隧道 −1 / 平面 0"""
    w = self.ways[wi]
    return w[4] if w[4] != 0 else 1 if w[3] & W_BRIDGE else -1 if w[3] & W_TUNNEL else 0

  def match(self, lat, lon, heading, speed, prev=None, tdx_auth=None, tdx_road=None, prev_trusted=False):
    """→ dict(way, seg, t, dir, d, score, margin, n, ambiguous, stacked) 或 None
    prev_trusted：上一次比對可信（不是 ambiguous）"""
    kx = 111320. * math.cos(math.radians(lat))
    x, y = (lon - LON0) * kx, (lat - LAT0) * KY
    cands = []
    for s in self._segs_near(lat, lon):
      wi = self.way_of[s]
      w = self.ways[wi]
      x1, y1 = self.xy(s, kx)
      x2, y2 = self.xy(s + 1, kx)
      vx, vy = x2 - x1, y2 - y1
      l2 = vx * vx + vy * vy
      t = 0. if l2 == 0 else max(0., min(1., ((x - x1) * vx + (y - y1) * vy) / l2))
      d = math.hypot(x - (x1 + vx * t), y - (y1 + vy * t))
      if d > MATCH_RADIUS_M:
        continue
      hs = math.degrees(math.atan2(vx, vy)) % 360.
      opts = []
      if not w[3] & W_ONEWAY_REV:
        opts.append((angdiff(heading, hs), 1))
      if not w[3] & W_ONEWAY:
        opts.append((angdiff(heading, hs + 180.), -1))
      diff, dr = min(opts)
      if diff > MATCH_HEADING_DEG:
        continue
      cls = w[2]
      sc = d / 10. + diff / 25.
      if speed > 22.2 and cls not in FAST_CLASSES:
        sc += 1.5
      if prev is not None:
        if prev['way'] == wi and prev['dir'] == dr:
          past_end = (dr > 0 and s == w[0] + w[1] - 2 and t >= .999) or (dr < 0 and s == w[0] and t <= .001)
          if not past_end:
            sc -= 1.2
        elif self.touches(prev['way'], wi):
          sc -= .5
      if tdx_auth == 'Freeway':
        sc += -1. if cls in FAST_CLASSES else 1.
      elif tdx_auth is not None and cls in (0, 8):
        sc += 1.
      if tdx_road and norm_name(tdx_road) in (norm_name(self.name(wi)), norm_name(self.strings[w[7]] if w[7] != 0xFFFFFFFF else None)):
        sc -= .8
      cands.append((sc, wi, s, t, dr, d, hs if dr > 0 else (hs + 180.) % 360.))
    if not cands:
      return None
    cands.sort()
    best = cands[0]
    # 上下重疊
    stacked, seen = [], {best[1]}
    for c in cands:                      # 每條路只取分數最好的線段
      if c[1] not in seen and c[5] <= STACK_RADIUS_M and angdiff(c[6], best[6]) < STACK_HEADING_DEG \
         and self.level(c[1]) != self.level(best[1]):
        seen.add(c[1])
        stacked.append(c)
    ambiguous = False
    if stacked and best[5] <= STACK_RADIUS_M:
      cont = [c for c in [best] + stacked if prev is not None and prev_trusted and
              (c[1] == prev['way'] or self.touches(prev['way'], c[1]))]
      if cont:
        best = min(cont)
      else:
        ambiguous = True
    # 相鄰平行道路（同 osm_roads.dart）：30 m 內、方向差 < 30°、同高度層、和比對結果不相連
    adj, seen2 = [], {best[1]} | {c[1] for c in stacked}
    for c in cands:
      if c[1] not in seen2 and c[5] <= STACK_RADIUS_M and angdiff(c[6], best[6]) < STACK_HEADING_DEG \
         and self.level(c[1]) == self.level(best[1]) and not self.connected(best[1], c[1]):
        seen2.add(c[1])
        adj.append({'way': c[1], 'seg': c[2], 't': c[3], 'dir': c[4], 'd': c[5]})
    other = [c for c in cands if c[1] != best[1]]
    return {'adjacent': adj,'way': best[1], 'seg': best[2], 't': best[3], 'dir': best[4], 'd': best[5], 'score': best[0],
            'margin': (other[0][0] - best[0]) if other else None, 'n': len({c[1] for c in cands}),
            'ambiguous': ambiguous, 'stacked': len(stacked),
            'alts': [{'way': c[1], 'seg': c[2], 't': c[3], 'dir': c[4], 'd': c[5]} for c in stacked] if ambiguous else []}

  def ahead(self, m, junctions=False, max_m=MAX_AHEAD_M):
    """沿比對到的路往前找號誌 → dict(d 到號誌點, center_d 到路口中心（沒有對應中心 = None）, kind 1/2/3, road) 或 None
    到路口中心的距離 = 到號誌點距離 + 號誌點→中心 在行進方向上的投影（號誌畫在停止線前、中心在後面時 > d）"""
    wi, s, t, dr = m['way'], m['seg'], m['t'], m['dir']
    w = self.ways[wi]
    first, last = w[0], w[0] + w[1] - 1
    dist = (1. - t) * self.seg_len(s) if dr > 0 else t * self.seg_len(s)
    i = s + 1 if dr > 0 else s
    prev_h = self.seg_heading(s) if dr > 0 else (self.seg_heading(s) + 180.) % 360.
    hops = 0
    visited = {wi}
    while dist <= max_m:
      k = self._kind_at(i, dr, junctions)
      if k:
        return {'d': dist, 'center_d': self._center_d(i, dist, prev_h), 'kind': k, 'road': self.name(wi)}
      nxt = i + dr
      if first <= nxt <= last:
        dist += self.seg_len(min(i, nxt))
        prev_h = self.seg_heading(i) if dr > 0 else (self.seg_heading(nxt) + 180.) % 360.
        i = nxt
        continue
      # 道路端點：接下一條
      hops += 1
      if hops > 4:
        return None
      nb = self._next_way(wi, i, prev_h, visited)
      if nb is None:
        return None
      wi, dr, i = nb                       # 接點本身已經檢查過，下一步從下一點開始
      visited.add(wi)
      w = self.ways[wi]
      first, last = w[0], w[0] + w[1] - 1
      nxt = i + dr
      dist += self.seg_len(min(i, nxt))
      prev_h = self.seg_heading(i) if dr > 0 else (self.seg_heading(nxt) + 180.) % 360.
      i = nxt
    return None

  def _center_d(self, i, dist, h):
    ci = self.center_of.get(i)
    if ci is None:
      return None
    c = self.centers[ci]
    kx = 111320. * math.cos(math.radians(self.lat[i]))
    x, y = self.xy(i, kx)
    cx, cy = (c[1] / 1e7 - LON0) * kx, (c[0] / 1e7 - LAT0) * KY
    hr = math.radians(h)
    return dist + (cx - x) * math.sin(hr) + (cy - y) * math.cos(hr)

  def _kind_at(self, i, dr, junctions):
    """號誌（方向符合）> 平交道（bit4，種類 4）> 沒標號誌的路口（同 osm_roads.dart _kindAt）"""
    f = self.flag[i]
    k = f & 3
    if k in (1, 2) and not ((f & 4 and dr < 0) or (f & 8 and dr > 0)):
      return k
    if f & 16:
      return 4
    if k == 3 and junctions:
      return k
    return 0

  def _next_way(self, wi, i, prev_h, visited):
    """→ (道路, 方向 1 / −1, 接點) 或 None"""
    me = self.ident(wi)
    best = None
    for wj, j in self.at.get(self.e7[i], ()):
      if wj in visited:
        continue
      w = self.ways[wj]
      f0, f1 = w[0], w[0] + w[1] - 1
      same = self.ident(wj) == me and not me.startswith('_')
      for dr in (1, -1):
        if dr > 0 and (j >= f1 or w[3] & W_ONEWAY_REV):
          continue
        if dr < 0 and (j <= f0 or w[3] & W_ONEWAY):
          continue
        h = self.seg_heading(j) if dr > 0 else (self.seg_heading(j - 1) + 180.) % 360.
        turn = angdiff(h, prev_h)
        if same and turn < 60.:
          key = (0, turn)
        elif turn < 45.:
          key = (1, turn)
        else:
          continue
        if best is None or key < best[0]:
          best = (key, wj, dr, j)
    return None if best is None else (best[1], best[2], best[3])


class Decider:
  """動態 E2E 模式判斷（同 osm_roads.dart ExpDecider，2026-12-08 第三版）。command() → 'blended'（E2E）或 None（不介入）
  進入距離依車速插值 40 ～ 90 km/h（三段：短 30～150 m、中 40～160 m（預設）、長 50～170 m）；進入後維持到通過 10 m；>= 上限（80 / 省道號誌 90）不要求"""
  ENTER_KPH = (40., 90.)
  PROFILES = {'short': (30., 150.), 'mid': (40., 160.), 'long': (50., 170.)}   # 2026-12-09：路口號誌 E2E 切換距離
  PASS_M = 10.   # 2026-12-09：通過 10 m 就交回（原本 50 m）
  MAX_KPH = 80.
  MAX_KPH_HIGH = 90.    # 2026-12-09：省道上的號誌 / 平交道
  STACKED_OSM_KPH = 70.   # 2026-12-09：重疊 / 相鄰照 OSM 距離；>= 這個車速要相機確認（相機不單獨決定）

  def __init__(self, profile='mid'):
    self.profile = profile
    self.active = False
    self._pending, self._pending_t = False, 0.
    self.speed_ok = True
    self._sp_pending, self._sp_t = True, 0.

  @classmethod
  def enter_m(cls, v, profile='mid'):
    import numpy as _np
    return float(_np.interp(max(v, 0.) * 3.6, cls.ENTER_KPH, cls.PROFILES.get(profile, cls.PROFILES['mid'])))

  def update(self, dt, d, v, steer_deg=None, stacked=False, camera=False, limit_kph=None):
    enter = self.enter_m(v, self.profile)
    osm = d is not None and d >= -self.PASS_M and (self.active or d <= enter)
    cand = (osm and (camera or v * 3.6 < self.STACKED_OSM_KPH)) if stacked else osm
    if cand == self._pending:
      self._pending_t += dt
    else:
      self._pending, self._pending_t = cand, 0.
    if self._pending != self.active and self._pending_t >= CONFIRM_S - 1e-6:
      self.active = self._pending
    c = v * 3.6 < (self.MAX_KPH if limit_kph is None else limit_kph)
    if c == self._sp_pending:
      self._sp_t += dt
    else:
      self._sp_pending, self._sp_t = c, 0.
    if self._sp_pending != self.speed_ok and self._sp_t >= CONFIRM_S - 1e-6:
      self.speed_ok = self._sp_pending

  def command(self):
    return 'blended' if self.active and self.speed_ok else None
