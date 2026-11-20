package org.dragonpilot.opview

// 車種辨識（2026-11-19，v2.0.9）：移植自 sunnypilot-carrot-wip 的網頁版相機物件辨識
//
// carrot 的作法：瀏覽器端（viewer 裝置）跑 EfficientDet-Lite0（MediaPipe ObjectDetector），
// 從 webrtc 影像擷取一張圖 → 辨識 person / bicycle / car / motorcycle / bus / truck → 投影到地面 → 與雷達前車融合。
// opview 沒有 MediaPipe Web，改在 Android 端用 LiteRT（TensorFlow Lite）Interpreter 直接跑同一個模型檔：
//   ・模型：MediaPipe efficientdet_lite0 int8（Apache-2.0，sha256 0720bf24…c723bb），輸入 uint8 [1,320,320,3]
//   ・模型沒有內建後處理：輸出 StatefulPartitionedCall:0 = 原始框 [1,19206,4]（ty,tx,th,tw）、
//     StatefulPartitionedCall:1 = 分數 [1,19206,90]（已是機率）；anchors 從模型 metadata 取出存成 anchors.f32（yc,xc,h,w）
//   ・解碼：yc = ty*ah + ay、xc = tx*aw + ax、h = exp(th)*ah、w = exp(tw)*aw；同類別 NMS（IoU 0.5）
//   ・前處理：整張圖直接縮放成 320×320（不留黑邊；與 MediaPipe 的框位置一致，分數略有差異）
//
// 推論硬體（v2.0.9，設定「車種辨識硬體」）：
//   ・auto（預設）：GPU 可用時，GPU / CPU 各跑 3 次比速度，用快的那個（有些車機 GPU 反而比 CPU 慢）
//   ・gpu：LiteRT GPU delegate（OpenCL / OpenGL ES）；建立失敗自動退回 CPU
//   ・cpu：CPU 2 執行緒
//   int8 模型在 GPU 上由 delegate 反量化成 float 運算；不支援的運算（輸入量化等）留在 CPU（自動分割）。
//   GPU delegate 必須在建立它的執行緒上使用 → 全部在單一背景執行緒 worker 上
//
// Flutter 端（lib/services/object_detection.dart）用 MediaStreamTrack.captureFrame() 取得 JPEG，
// 透過 MethodChannel org.dragonpilot.opview/detector 的 detect 傳進來；推論在背景執行緒，不卡畫面。

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.tensorflow.lite.DataType
import org.tensorflow.lite.Interpreter
import org.tensorflow.lite.gpu.CompatibilityList
import org.tensorflow.lite.gpu.GpuDelegate
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.MappedByteBuffer
import java.nio.channels.FileChannel
import java.util.concurrent.Executors
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

class ObjectDetector private constructor(private val context: Context) {

    companion object {
        const val CHANNEL = "org.dragonpilot.opview/detector"
        private const val TAG = "opview-detector"
        private const val MODEL = "detector/efficientdet_lite0.tflite"
        private const val ANCHORS = "detector/anchors.f32"
        private const val SIZE = 320
        private const val NUM_CLASSES = 90
        private const val IOU = 0.5f
        private const val MAX_RESULTS = 24
        private const val MAX_CANDIDATES = 100
        /// 只取車道上會遇到的類別（COCO 標籤索引：0 person、1 bicycle、2 car、3 motorcycle、5 bus、7 truck）
        private val WANTED = intArrayOf(0, 1, 2, 3, 5, 7)
        private val NAMES = mapOf(0 to "person", 1 to "bicycle", 2 to "car", 3 to "motorcycle", 5 to "bus", 7 to "truck")

        private var instance: ObjectDetector? = null

        fun register(engine: FlutterEngine, context: Context) {
            val detector = instance ?: ObjectDetector(context.applicationContext).also { instance = it }
            MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
                when (call.method) {
                    "detect" -> {
                        val bytes = call.argument<ByteArray>("jpeg")
                        val minScore = (call.argument<Double>("minScore") ?: 0.35).toFloat()
                        val accel = call.argument<String>("accel") ?: "auto"
                        // 辨識性能：ultra 最高 / high 高 = 左右兩塊；mid 中 / low 低 = 正中央一塊（中心對準消失點 centerX）
                        val high = call.argument<String>("mode").let { it == "high" || it == "ultra" }
                        val centerX = (call.argument<Double>("centerX") ?: 0.5).toFloat()
                        // 相機感光元件寬 / 高（1928 / 1208）：串流常是 1280×720，切塊要在「感光元件座標」是正方形
                        val sensorAspect = (call.argument<Double>("sensorAspect") ?: 0.0).toFloat()
                        if (bytes == null) { result.error("args", "jpeg missing", null); return@setMethodCallHandler }
                        detector.detectAsync(bytes, minScore, accel, high, centerX, sensorAspect) { map, err ->
                            when {
                                err == null -> result.success(map)
                                // 模型無法載入 / 建立（記憶體不足、不支援的指令集等）→ Flutter 端切回道路畫面
                                err.startsWith("load:") -> result.error("load", err.removePrefix("load:"), null)
                                else -> result.error("detect", err, null)
                            }
                        }
                    }
                    "release" -> { detector.releaseAsync(); result.success(true) }
                    else -> result.notImplemented()
                }
            }
        }

        fun dispose() { instance?.releaseAsync() }
    }

    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "opview-detector").apply { priority = Thread.NORM_PRIORITY - 1 } }
    private val main = Handler(Looper.getMainLooper())

    private var interpreter: Interpreter? = null
    private var gpuDelegate: GpuDelegate? = null
    /// 目前載入時要求的硬體（auto / gpu / cpu）；設定改了就重新載入
    private var loadedAccel: String? = null
    /// 實際使用：GPU / CPU；gpuNote = GPU 沒用上的原因（不支援、建立失敗、比 CPU 慢）
    private var backend = "CPU"
    private var gpuNote: String? = null
    private var benchMs: String? = null
    private var anchors: FloatArray? = null
    private var input: ByteBuffer? = null
    private var floatInput = false
    private var boxIndex = 0
    private var scoreIndex = 1
    private var boxOut: ByteBuffer? = null
    private var scoreOut: ByteBuffer? = null
    private var pixels = IntArray(SIZE * SIZE)
    private var loadError: String? = null

    private fun ensureLoaded(accel: String): Boolean {
        if (interpreter != null && loadedAccel == accel) return true
        if (interpreter != null) closeInterpreter() // 設定改了：重新載入
        if (loadError != null && loadedAccel == accel) return false
        loadedAccel = accel
        loadError = null
        try {
            val model = mapAsset(MODEL)
            // 先用 CPU 建一個，確定輸入輸出格式（GPU 失敗時也用它）
            val cpu = Interpreter(model, Interpreter.Options().apply { setNumThreads(2) })
            val inT = cpu.getInputTensor(0)
            floatInput = inT.dataType() == DataType.FLOAT32
            // 兩個輸出：最後一維 4 = 框、90 = 分數（不依賴輸出順序）
            for (i in 0 until cpu.outputTensorCount) {
                val shape = cpu.getOutputTensor(i).shape()
                if (shape.last() == 4) boxIndex = i else if (shape.last() == NUM_CLASSES) scoreIndex = i
            }
            val n = cpu.getOutputTensor(boxIndex).shape()[1]
            val a = readAnchors()
            if (a.size != n * 4) throw IllegalStateException("anchors ${a.size / 4} != model $n")
            anchors = a
            input = ByteBuffer.allocateDirect(SIZE * SIZE * 3 * (if (floatInput) 4 else 1)).order(ByteOrder.nativeOrder())
            boxOut = ByteBuffer.allocateDirect(n * 4 * 4).order(ByteOrder.nativeOrder())
            scoreOut = ByteBuffer.allocateDirect(n * NUM_CLASSES * 4).order(ByteOrder.nativeOrder())

            gpuNote = null
            benchMs = null
            var chosen = cpu
            backend = "CPU"
            if (accel != "cpu") {
                val gpu = createGpuInterpreter(model)
                if (gpu != null) {
                    if (accel == "gpu") {
                        chosen = gpu; backend = "GPU"
                        cpu.close()
                    } else {
                        // auto：各跑 1 次暖機 + 3 次計時，用快的
                        val gMs = bench(gpu)
                        val cMs = bench(cpu)
                        benchMs = "比速：GPU %.0f／CPU %.0f 毫秒".format(gMs, cMs)
                        if (gMs < cMs) {
                            chosen = gpu; backend = "GPU"
                            cpu.close()
                        } else {
                            gpu.close(); gpuDelegate?.close(); gpuDelegate = null
                            gpuNote = "GPU 比 CPU 慢"
                        }
                    }
                }
            }
            interpreter = chosen
            Log.i(TAG, "model loaded: anchors=$n floatInput=$floatInput accel=$accel backend=$backend " +
                "${benchMs ?: ""} ${gpuNote ?: ""}")
            return true
        } catch (t: Throwable) {
            loadError = t.toString()
            Log.e(TAG, "model load failed", t)
            return false
        }
    }

    /// GPU delegate 版 Interpreter；裝置不支援或建立失敗回傳 null（原因記在 gpuNote）
    private fun createGpuInterpreter(model: MappedByteBuffer): Interpreter? {
        var delegate: GpuDelegate? = null
        return try {
            val compat = CompatibilityList()
            if (!compat.isDelegateSupportedOnThisDevice) {
                gpuNote = "此裝置 GPU 不支援"
                compat.close()
                return null
            }
            val opts = compat.bestOptionsForThisDevice
                .setQuantizedModelsAllowed(true)
                .setPrecisionLossAllowed(true) // FP16：快、精度損失對 2D 框可忽略
            compat.close()
            val d = GpuDelegate(opts)
            delegate = d
            val itp = Interpreter(model, Interpreter.Options().apply { addDelegate(d) })
            gpuDelegate = d
            itp
        } catch (t: Throwable) {
            Log.w(TAG, "GPU delegate failed, falling back to CPU", t)
            delegate?.close()
            gpuNote = "GPU 建立失敗"
            null
        }
    }

    /// 用全 0 輸入跑 1 次暖機 + 3 次，回傳平均毫秒
    private fun bench(itp: Interpreter): Double {
        fun once() {
            val inBuf = input!!; inBuf.rewind()
            val bo = boxOut!!; val so = scoreOut!!; bo.rewind(); so.rewind()
            itp.runForMultipleInputsOutputs(arrayOf<Any>(inBuf), mapOf<Int, Any>(boxIndex to bo, scoreIndex to so))
        }
        once()
        val t0 = SystemClock.elapsedRealtimeNanos()
        repeat(3) { once() }
        return (SystemClock.elapsedRealtimeNanos() - t0) / 3e6
    }

    private fun closeInterpreter() {
        interpreter?.close()
        interpreter = null
        gpuDelegate?.close()
        gpuDelegate = null
    }

    /// 需要 build.gradle 的 noCompress "tflite"（壓縮過的 asset 無法 openFd）
    private fun mapAsset(name: String): MappedByteBuffer =
        context.assets.openFd(name).use { fd ->
            FileInputStream(fd.fileDescriptor).use { s ->
                s.channel.map(FileChannel.MapMode.READ_ONLY, fd.startOffset, fd.declaredLength)
            }
        }

    private fun readAnchors(): FloatArray {
        val bytes = context.assets.open(ANCHORS).use { it.readBytes() }
        val fb = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        return FloatArray(fb.remaining()).also { fb.get(it) }
    }

    fun detectAsync(jpeg: ByteArray, minScore: Float, accel: String, high: Boolean, centerX: Float,
                    sensorAspect: Float, done: (Map<String, Any>?, String?) -> Unit) {
        worker.execute {
            val out = try { detect(jpeg, minScore, accel, high, centerX, sensorAspect) } catch (t: Throwable) {
                Log.w(TAG, "detect failed", t); null
            }
            main.post {
                if (out == null) done(null, loadError?.let { "load:$it" } ?: "detect failed") else done(out, null)
            }
        }
    }

    fun releaseAsync() {
        worker.execute {
            closeInterpreter()
            loadedAccel = null
            input = null; boxOut = null; scoreOut = null; anchors = null
            loadError = null
        }
    }

    // 2026-11-20 準確度修正（車型常認錯）：
    //   1. 不再把整張 16:10 畫面直接拉伸成 320×320——車子被橫向壓扁 1.6 倍，看起來又高又窄，小車常被認成貨車 / 大客車。
    //      改成切兩塊「正方形」（高 × 高，左右各一塊，中間重疊），比例不變、物體也放大約 1.6 倍，各推論一次再合併。
    //      畫面接近正方形（寬 / 高 ≤ 1.15）時只切中間一塊。與 MediaPipe（整張拉伸）刻意不同。
    //      辨識性能「中」（high = false）只切正中央一塊（中心對準消失點 [centerX]），推論 1 次；
    //      兩側近距離（相鄰車道約 16 m 內）看不到。「高」切左右兩塊，推論 2 次。
    //   2. 車輛類（小車 / 貨車 / 大客車）跨類別合併：同一台車同時被認成小車和貨車時只留分數高的；機車 / 單車同理
    //   3. 機車 / 單車上的騎士（行人框大半疊在機車框上）不另外當行人
    private fun detect(jpeg: ByteArray, minScore: Float, accel: String, high: Boolean, centerX: Float,
                       sensorAspect: Float): Map<String, Any>? {
        if (!ensureLoaded(accel)) return null
        val t0 = SystemClock.elapsedRealtime()

        // 解碼：先讀尺寸，再用 inSampleSize 降到 ≥ 640 寬（carrot 擷取上限 640），省記憶體
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= 640) sample *= 2
        val decoded = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size,
            BitmapFactory.Options().apply { inSampleSize = sample; inPreferredConfig = Bitmap.Config.ARGB_8888 }) ?: return null
        val fw = decoded.width; val fh = decoded.height
        // 切塊：在相機感光元件座標是正方形（實際視野寬 = 高）。串流若是 1280×720（16:9）而感光元件是 16:10，
        // 影像寬被拉長 1.11 倍，所以切塊寬 = 影像寬 / 感光元件寬高比（720 高 → 802 寬），縮成 320×320 時比例才正確。
        // 同 groundPoint：影像視為感光元件整個視野縮放而成。沒給 sensorAspect 時用正方形像素
        //   感光元件正方形（高 × 高）佔影像寬的 1 / 寬高比 → 切塊寬 = 影像寬 / sensorAspect、高 = 整個影像高
        val tw: Int; val th: Int
        if (sensorAspect > 0.3f) {
            tw = Math.round(fw / sensorAspect).coerceIn(1, fw); th = fh
        } else {
            tw = min(fw, fh); th = tw
        }
        // 切塊左上角（影像像素）
        val tiles: List<Pair<Int, Int>> = when {
            // 中：一塊，橫向中心對準消失點（超出畫面就靠邊）
            !high -> listOf((centerX.coerceIn(0f, 1f) * fw - tw / 2f).toInt().coerceIn(0, fw - tw) to (fh - th) / 2)
            // 高：左右兩塊（畫面寬度明顯大於一塊時）
            fw - tw > fw * 0.05f -> listOf(0 to 0, (fw - tw) to 0)
            else -> listOf((fw - tw) / 2 to (fh - th) / 2)
        }

        val cand = ArrayList<FloatArray>() // [cls, score, x0, y0, x1, y1]（整張畫面 0–1 正規化）
        var inferMs = 0L
        for ((tx, ty) in tiles) {
            val m = Matrix().apply { setScale(SIZE.toFloat() / tw, SIZE.toFloat() / th) }
            val tile = Bitmap.createBitmap(decoded, tx, ty, tw, th, m, true)
            // createBitmap 在「整張、不縮放」時會直接回傳原圖，不能回收（下一塊還要用）
            val sq = if (tile.width == SIZE && tile.height == SIZE) tile
                     else Bitmap.createScaledBitmap(tile, SIZE, SIZE, true).also { if (it !== tile && tile !== decoded) tile.recycle() }
            sq.getPixels(pixels, 0, SIZE, 0, 0, SIZE, SIZE)
            if (sq !== decoded) sq.recycle()
            val ti = SystemClock.elapsedRealtime()
            runModel()
            inferMs += SystemClock.elapsedRealtime() - ti
            decodeTile(minScore, tx, ty, tw, th, fw, fh, tiles.size > 1, cand)
        }
        decoded.recycle()
        cand.sortByDescending { it[1] }
        // 門檻低（0.2）時候選框可能上千個：只取分數最高的 100 個再合併，避免合併計算量暴增
        if (cand.size > MAX_CANDIDATES) cand.subList(MAX_CANDIDATES, cand.size).clear()

        // 合併：同一組類別（車輛 / 二輪 / 行人）IoU > 0.5，或小框有 70% 以上在大框裡（切塊邊緣被截半的同一台車）
        val kept = ArrayList<FloatArray>()
        for (c in cand) {
            val g = group(c[0].toInt())
            if (kept.any { group(it[0].toInt()) == g && (iou(it, c) > IOU || ioMin(it, c) > 0.7f) }) continue
            kept.add(c)
        }
        // 騎士：行人框有 50% 以上疊在機車 / 單車框上 → 不另外當行人
        val riders = kept.filter { it[0] == 1f || it[0] == 3f }
        val result = kept.filter { p -> p[0] != 0f || riders.none { r -> overlapOf(p, r) > 0.5f } }.take(MAX_RESULTS)
        val t2 = SystemClock.elapsedRealtime()

        return mapOf(
            "width" to bounds.outWidth,
            "height" to bounds.outHeight,
            "inferMs" to inferMs.toInt(),
            "totalMs" to (t2 - t0).toInt(),
            "tiles" to tiles.size,
            "backend" to backend,
            "gpuNote" to (gpuNote ?: ""),
            "bench" to (benchMs ?: ""),
            "objects" to result.map {
                mapOf("cls" to (NAMES[it[0].toInt()] ?: "car"), "score" to it[1].toDouble(),
                    "x0" to it[2].toDouble(), "y0" to it[3].toDouble(), "x1" to it[4].toDouble(), "y1" to it[5].toDouble())
            },
        )
    }

    /// pixels → 輸入張量 → 推論
    private fun runModel() {
        val itp = interpreter!!
        val inBuf = input!!
        inBuf.rewind()
        for (p in pixels) {
            val r = (p shr 16) and 0xFF; val g = (p shr 8) and 0xFF; val b = p and 0xFF
            if (floatInput) {
                inBuf.putFloat((r - 127.5f) / 127.5f); inBuf.putFloat((g - 127.5f) / 127.5f); inBuf.putFloat((b - 127.5f) / 127.5f)
            } else {
                inBuf.put(r.toByte()); inBuf.put(g.toByte()); inBuf.put(b.toByte())
            }
        }
        inBuf.rewind()
        val bo = boxOut!!; val so = scoreOut!!
        bo.rewind(); so.rewind()
        itp.runForMultipleInputsOutputs(arrayOf<Any>(inBuf), mapOf<Int, Any>(boxIndex to bo, scoreIndex to so))
        bo.rewind(); so.rewind()
    }

    /// 解一塊的輸出，換成整張畫面座標加進 [out]。
    /// 多塊時：框貼著切塊「內側」邊緣（被截斷）而且另一塊看得到完整的 → 丟掉，交給另一塊
    private fun decodeTile(minScore: Float, tx: Int, ty: Int, tw: Int, th: Int, fw: Int, fh: Int, multi: Boolean,
                           out: ArrayList<FloatArray>) {
        val boxes = boxOut!!.asFloatBuffer()
        val scores = scoreOut!!.asFloatBuffer()
        val anc = anchors!!
        val n = anc.size / 4
        val edge = 0.01f
        for (i in 0 until n) {
            var best = -1; var bestScore = minScore
            val base = i * NUM_CLASSES
            for (c in WANTED) {
                val s = scores.get(base + c)
                if (s >= bestScore) { bestScore = s; best = c }
            }
            if (best < 0) continue
            val tyv = boxes.get(i * 4); val txv = boxes.get(i * 4 + 1)
            val rh = boxes.get(i * 4 + 2); val rw = boxes.get(i * 4 + 3) // 高 / 寬的回歸值
            val ay = anc[i * 4]; val ax = anc[i * 4 + 1]; val ah = anc[i * 4 + 2]; val aw = anc[i * 4 + 3]
            val yc = tyv * ah + ay; val xc = txv * aw + ax
            val h = exp(rh) * ah; val w = exp(rw) * aw
            val bx0 = (xc - w / 2).coerceIn(0f, 1f); val bx1 = (xc + w / 2).coerceIn(0f, 1f)
            val by0 = (yc - h / 2).coerceIn(0f, 1f); val by1 = (yc + h / 2).coerceIn(0f, 1f)
            if (bx1 - bx0 < 0.004f || by1 - by0 < 0.004f) continue
            // 整張畫面座標
            val x0 = (tx + bx0 * tw) / fw; val x1 = (tx + bx1 * tw) / fw
            val y0 = (ty + by0 * th) / fh; val y1 = (ty + by1 * th) / fh
            if (!multi && (tx > 0 && bx0 < edge || tx + tw < fw && bx1 > 1 - edge)) {
                // 只有正中央一塊（辨識性能：中）：框被切塊左右邊緣截斷 → 橫向位置會偏，不用
                continue
            }
            if (multi) {
                // 左塊（tx = 0）的右緣、右塊的左緣是內側邊緣
                val innerRight = tx == 0 && tw < fw && bx1 > 1 - edge
                val innerLeft = tx > 0 && bx0 < edge
                val otherX0 = (fw - tw).toFloat() / fw; val otherX1 = tw.toFloat() / fw
                // 另一塊完整涵蓋這個框（框整個在重疊區內）→ 丟掉截斷版
                if (innerRight && x0 >= otherX0 + edge) continue
                if (innerLeft && x1 <= otherX1 - edge) continue
            }
            out.add(floatArrayOf(best.toFloat(), bestScore, x0, y0, x1, y1))
        }
    }

    /// 合併用的類別組：0 行人、1 二輪（單車 / 機車）、2 車輛（小車 / 大客車 / 貨車）
    private fun group(cls: Int): Int = when (cls) { 0 -> 0; 1, 3 -> 1; else -> 2 }

    /// 交集 / 較小框面積
    private fun ioMin(a: FloatArray, b: FloatArray): Float {
        val inter = inter(a, b)
        val m = min((a[4] - a[2]) * (a[5] - a[3]), (b[4] - b[2]) * (b[5] - b[3]))
        return if (m <= 0f) 0f else inter / m
    }

    /// 交集 / [a] 的面積
    private fun overlapOf(a: FloatArray, b: FloatArray): Float {
        val area = (a[4] - a[2]) * (a[5] - a[3])
        return if (area <= 0f) 0f else inter(a, b) / area
    }

    private fun inter(a: FloatArray, b: FloatArray): Float {
        val ix = max(0f, min(a[4], b[4]) - max(a[2], b[2]))
        val iy = max(0f, min(a[5], b[5]) - max(a[3], b[3]))
        return ix * iy
    }

    private fun iou(a: FloatArray, b: FloatArray): Float {
        val ix = max(0f, min(a[4], b[4]) - max(a[2], b[2]))
        val iy = max(0f, min(a[5], b[5]) - max(a[3], b[3]))
        val inter = ix * iy
        val ua = (a[4] - a[2]) * (a[5] - a[3]) + (b[4] - b[2]) * (b[5] - b[3]) - inter
        return if (ua <= 0f) 0f else inter / ua
    }
}
