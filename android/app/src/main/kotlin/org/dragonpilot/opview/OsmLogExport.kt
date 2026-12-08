package org.dragonpilot.opview

// OSM 號誌 → 動態實驗模式的判斷記錄匯出（2026-12-08，lib/services/osm/osm_exp_log.dart）
// MethodChannel org.dragonpilot.opview/osmlog：
//   exportLogs {root, sessions} → 把 root 底下最近 sessions 個資料夾打包成 zip，
//     Android 10 以上存到「下載/opview/」（MediaStore）並開啟分享；Android 9 以下留在 root（App 外部檔案目錄）。
//     回傳 "ok:<位置>" 或 "error: <原因>"。打包在背景執行緒。

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

object OsmLogExport {
    private const val TAG = "opview-osmlog"
    private const val CHANNEL = "org.dragonpilot.opview/osmlog"

    fun register(engine: FlutterEngine, context: Context) {
        val app = context.applicationContext
        val main = Handler(Looper.getMainLooper())
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "exportLogs" -> {
                    val root = call.argument<String>("root")
                    val sessions = call.argument<Int>("sessions") ?: 5
                    if (root == null) { result.error("args", "root missing", null); return@setMethodCallHandler }
                    Thread({
                        val r = try { export(app, File(root), sessions) } catch (t: Throwable) {
                            Log.w(TAG, "export failed", t); "error: ${t.message}"
                        }
                        main.post { result.success(r) }
                    }, "opview-osmlog-export").start()
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun export(context: Context, root: File, sessions: Int): String {
        val dirs = root.listFiles { f -> f.isDirectory }?.sortedBy { it.name }?.takeLast(sessions.coerceAtLeast(1))
        if (dirs.isNullOrEmpty()) return "error: 沒有記錄"
        val name = "opview-osm-${dirs.last().name}.zip"
        val tmp = File(context.cacheDir, name)
        ZipOutputStream(tmp.outputStream().buffered()).use { zip ->
            for (d in dirs) for (f in d.listFiles()?.sortedBy { it.name } ?: emptyList()) {
                if (!f.isFile) continue
                zip.putNextEntry(ZipEntry("${d.name}/${f.name}"))
                f.inputStream().use { it.copyTo(zip) }
                zip.closeEntry()
            }
        }
        try {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                val out = File(root, name)
                tmp.copyTo(out, overwrite = true)
                return "ok:${out.absolutePath}"
            }
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, "application/zip")
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/opview")
            }
            val uri = context.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: return "error: MediaStore insert failed"
            context.contentResolver.openOutputStream(uri)?.use { out -> tmp.inputStream().use { it.copyTo(out) } }
                ?: return "error: open output failed"
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "application/zip"
                putExtra(Intent.EXTRA_STREAM, uri)
                putExtra(Intent.EXTRA_SUBJECT, name)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(Intent.createChooser(send, "分享 OSM 實驗模式記錄").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return "ok:下載/opview/$name"
        } finally {
            tmp.delete()
        }
    }
}
