package org.dragonpilot.opview

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round
import kotlin.math.sin

// 紅綠燈燈色 / 箭頭判讀（v2.0.13，2026-11-23）
//
// 移植自 sunnypilot-carrot-cockpit-tw v0.6.5（MIT，openpilot/selfdrive/carrot/web/src/features/drive/contents/vision/
// signal_lamps.js、signal_glyph.js）：EfficientDet 找到燈頭（COCO traffic light）後，分析框內的發光像素：
//   ① 每個像素依亮度、色差判斷是不是亮著的綠 / 黃 / 紅燈（pixelColor）
//   ② 同色像素連成一塊（允許小間隙：LED 點陣燈中間有縫），過濾太小、太長、太散、碰到框邊、不夠亮的區塊
//   ③ 區塊夠大時和 8 個方向 × 3 種粗細 × 空心 / 實心的箭頭樣板比對（IoU ≥ 0.6 且明顯勝過第二名）→ 箭頭，否則圓燈
//   ④ 整理：重疊的不同顏色（黃燈外圈常帶紅色光暈）只留一個、圓燈出現兩種顏色 / 三種顏色同時亮 / 超過 4 個 → 不可信，回傳空
// 和 cockpit 不同（刻意簡化）：
//   ・沒有移植「局部對比」備援（signal_contrast.js：強光、逆光時低對比燈的第二次搜尋），只用嚴格的第一次判斷 → 判讀不出來時不顯示
//   ・燈頭框從原始解析度的 JPEG 解碼（BitmapRegionDecoder），像素比 640 寬的偵測畫面多（cockpit 用串流的原始畫面）
// 只顯示，不影響 openpilot 控制。
object SignalReader {
    data class Lamp(val color: String, val shape: String)

    private val COLORS = arrayOf("green", "yellow", "red")

    /// 亮著的燈色：0 綠、1 黃、2 紅、-1 不是燈（門檻同 cockpit pixelColor）
    private fun pixelColor(r: Int, g: Int, b: Int): Int {
        val mx = max(r, max(g, b)); val mn = min(r, min(g, b))
        if (mx < 86 || mx - mn < 42 || mx - mn < mx * .36f) return -1
        if (g > r * 1.35f && g > b * .88f) return 0
        if (r >= g * .92f && g >= r * .55f && b < g * .64f) return 1
        if (r > g * 3.1f && r > b * 1.55f) return 2
        return -1
    }

    private class Blob(val color: String, var shape: String, val minX: Int, val minY: Int, val w: Int, val h: Int,
                       val n: Int, var drop: Boolean = false) {
        val cx get() = minX + w / 2f
        val cy get() = minY + h / 2f
    }

    /// [argb]：燈頭框內的像素（寬 [width] × 高 [height]，Android ARGB_8888）。回傳亮著的燈（依排列方向由左到右 / 由上到下）
    fun read(argb: IntArray, width: Int, height: Int): List<Lamp> {
        val pixels = width * height
        if (width < 8 || height < 8 || argb.size < pixels) return emptyList()
        val mask = ByteArray(pixels)
        val rgb = IntArray(pixels * 3)
        var dark = 0
        for (i in 0 until pixels) {
            val p = argb[i]
            val r = (p shr 16) and 0xFF; val g = (p shr 8) and 0xFF; val b = p and 0xFF
            rgb[i * 3] = r; rgb[i * 3 + 1] = g; rgb[i * 3 + 2] = b
            mask[i] = pixelColor(r, g, b).toByte()
            if (max(r, max(g, b)) < 102) dark++
        }
        // 燈頭外殼應該是暗的：暗像素不到 20% → 不是燈頭（或過曝），不判讀
        if (dark < pixels * .20f) return emptyList()
        val smallGap = min(3, max(1, round(min(width, height) / 19f).toInt()))
        val lamps = components(mask, rgb, width, height, smallGap).toMutableList()
        val wideGap = min(7, round(min(width, height) / 9f).toInt())
        if (wideGap > smallGap && (lamps.isEmpty() || lamps.any { it.shape == "color" })) {
            // 間隙放大再找一次：分段的箭頭（箭身和箭頭分開）連起來
            for (glyph in components(mask, rgb, width, height, wideGap)) {
                if (glyph.shape == "color") continue
                val nearby = lamps.filter {
                    it.color == glyph.color && abs(it.cx - glyph.cx) < (it.w + glyph.w) * .5f &&
                        abs(it.cy - glyph.cy) < (it.h + glyph.h) * .5f
                }
                if (nearby.any { it.shape != "color" } || nearby.size > 1) continue
                if (nearby.isNotEmpty()) lamps[lamps.indexOf(nearby[0])] = glyph else lamps.add(glyph)
            }
        }
        if (lamps.isEmpty()) return emptyList()
        return resolve(lamps, width >= height)
    }

    private fun components(mask: ByteArray, rgb: IntArray, width: Int, height: Int, gap: Int): List<Blob> {
        val pixels = width * height
        val visited = BooleanArray(pixels)
        val stack = IntArray(pixels)
        val out = ArrayList<Blob>()
        for (i in 0 until pixels) {
            val code = mask[i].toInt()
            if (code < 0 || visited[i]) continue
            var n = 0; var len = 1
            var minX = width; var minY = height; var maxX = 0; var maxY = 0; var peak = 0
            visited[i] = true; stack[0] = i
            while (len > 0) {
                val k = stack[--len]; val x = k % width; val y = k / width
                n++
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                peak = max(peak, max(rgb[k * 3], max(rgb[k * 3 + 1], rgb[k * 3 + 2])))
                val left = max(0, x - gap); val right = min(width - 1, x + gap); val bottom = min(height - 1, y + gap)
                for (yy in max(0, y - gap)..bottom) {
                    for (xx in left..right) {
                        val p = yy * width + xx
                        if (!visited[p] && mask[p].toInt() == code) { stack[len++] = p; visited[p] = true }
                    }
                }
            }
            val w = maxX - minX + 1; val h = maxY - minY + 1
            if (minX == 0 || minY == 0 || maxX == width - 1 || maxY == height - 1 || min(w, h) < 3 ||
                max(w, h) > min(w, h) * 2.1f || n < max(6f, pixels * .0015f) || n > pixels * .31f || peak < 128 ||
                n.toFloat() / (w * h) < .17f) continue
            val shape = arrowShape(mask, width, minX, minY, w, h, code) ?: "color"
            if (shape == "color" && n.toFloat() / (w * h) < .40f) continue
            out.add(Blob(COLORS[code], shape, minX, minY, w, h, n))
        }
        return out
    }

    private fun resolve(lamps: List<Blob>, horizontal: Boolean): List<Lamp> {
        // 黃燈常帶紅 / 橘色光暈：重疊的不同顏色不能當成兩顆燈
        for (i in lamps.indices) for (j in i + 1 until lamps.size) {
            val a = lamps[i]; val b = lamps[j]
            if (a.color != b.color && abs(a.cx - b.cx) < (a.w + b.w) * .42f && abs(a.cy - b.cy) < (a.h + b.h) * .42f) {
                val colors = setOf(a.color, b.color)
                if ("yellow" in colors && "red" in colors) {
                    val amber = if (a.color == "yellow") a else b; val red = if (a.color == "red") a else b
                    if (amber.n >= red.n * .45f) { red.drop = true; continue }
                }
                return emptyList()
            }
        }
        val live = lamps.filter { !it.drop }
        val largest = live.maxOfOrNull { it.n } ?: 0
        val unique = live.filter { it.shape != "color" || it.n >= largest * .15f }
            .sortedBy { if (horizontal) it.minX else it.minY }
            .map { Lamp(it.color, it.shape) }
        val circles = unique.filter { it.shape == "color" }.map { it.color }.toSet()
        if (circles.size > 1) return emptyList()
        if (unique.size > 4 || unique.map { it.color }.toSet().size == 3) return emptyList()
        return unique.distinct()
    }

    // ── 箭頭樣板（17 × 17；同 cockpit signal_glyph.js）──
    private const val SIDE = 17
    private val DIRECTIONS = arrayOf("up", "up_right", "right", "down_right", "down", "down_left", "left", "up_left")

    private fun segDist(x: Double, y: Double, x1: Double, y1: Double, x2: Double, y2: Double): Double {
        val dx = x2 - x1; val dy = y2 - y1
        val t = (((x - x1) * dx + (y - y1) * dy) / (dx * dx + dy * dy)).coerceIn(0.0, 1.0)
        return hypot(x - x1 - t * dx, y - y1 - t * dy)
    }

    private fun template(angle: Double, thickness: Double, filled: Boolean): IntArray {
        val hits = ArrayList<Int>()
        for (i in 0 until SIDE * SIDE) {
            val u = 2 * ((i % SIDE + .5) / SIDE) - 1; val v = 2 * ((i / SIDE + .5) / SIDE) - 1
            // 基準方向：箭頭朝上
            val x = u * cos(angle) + v * sin(angle); val y = -u * sin(angle) + v * cos(angle)
            val shaft = segDist(x, y, 0.0, .92, 0.0, -.84)
            val head = min(segDist(x, y, 0.0, -.86, -.85, -.02), segDist(x, y, 0.0, -.86, .85, -.02))
            if (min(shaft, head) < thickness || (filled && y >= -.9 && y < .05 && abs(x) < y + .92)) hits.add(i)
        }
        return hits.toIntArray()
    }

    private val TEMPLATES: List<List<IntArray>> by lazy {
        DIRECTIONS.indices.map { idx ->
            listOf(.12, .21, .30).flatMap { th -> listOf(false, true).map { f -> template(idx * PI / 4, th, f) } }
        }
    }

    private fun arrowShape(mask: ByteArray, width: Int, minX: Int, minY: Int, w: Int, h: Int, code: Int): String? {
        if (min(w, h) < 9 || max(w, h) > min(w, h) * 1.85f) return null
        val bits = ByteArray(SIDE * SIDE)
        for (y in 0 until h) for (x in 0 until w) {
            if (mask[(minY + y) * width + minX + x].toInt() != code) continue
            // 每個原始像素蓋滿它在 17 × 17 上的範圍（小於 17 px 的燈也適用）
            val left = x * SIDE / w; val right = ((x + 1) * SIDE + w - 1) / w
            val top = y * SIDE / h; val bottom = ((y + 1) * SIDE + h - 1) / h
            for (j in top until bottom) for (k in left until right) bits[j * SIDE + k] = 1
        }
        val count = bits.count { it.toInt() == 1 }
        if (count < 35 || count > SIDE * SIDE * .78f) return null
        val ranked = TEMPLATES.mapIndexed { idx, variants ->
            var best = 0.0
            for (hit in variants) {
                var common = 0
                for (i in hit) common += bits[i]
                best = max(best, common.toDouble() / (hit.size + count - common))
            }
            DIRECTIONS[idx] to best
        }.sortedByDescending { it.second }
        val first = ranked[0]; val second = ranked[1]
        val margin = max(.065, .14 - .40 * (first.second - .60))
        return if (first.second >= .60 && first.second - second.second >= margin) first.first else null
    }
}
