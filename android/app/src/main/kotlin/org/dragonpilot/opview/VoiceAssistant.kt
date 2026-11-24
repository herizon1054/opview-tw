package org.dragonpilot.opview

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

// Gemini 語音助理（2026-11-24，見 GEMINI_ASSISTANT_zh-TW.md）的手機端功能：
//   listen      Android 語音辨識（SpeechRecognizer，zh-TW），回傳辨識文字；第一次使用時才要求麥克風權限
//   cancel      取消辨識
//   saveImage   道路截圖（JPEG bytes）存到相簿「Pictures/opview」
//   saveVideo   錄好的 MP4（App 快取裡的暫存檔）搬到相簿「Movies/opview」，成功後刪掉暫存檔
// Android 9 以下沒有 MediaStore 相對路徑：改存 App 專屬目錄（不需權限，但相簿看不到），回傳完整路徑。
// 不記錄、不保存語音內容；辨識結果只回傳給 Dart。
object VoiceAssistant {
    private const val CHANNEL = "org.dragonpilot.opview/assistant"
    const val REQ_MIC = 7311

    private var activity: Activity? = null
    private var recognizer: SpeechRecognizer? = null
    private var pending: MethodChannel.Result? = null
    /** 等待麥克風權限的辨識請求（權限結果回來後繼續） */
    private var waitingPermission: Pair<String, MethodChannel.Result>? = null

    fun register(engine: FlutterEngine, act: Activity) {
        activity = act
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(SpeechRecognizer.isRecognitionAvailable(act))
                "listen" -> listen(call.argument<String>("lang") ?: "zh-TW", result)
                "cancel" -> { finish(mapOf("error" to "cancelled")); result.success(null) }
                "saveImage" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name") ?: "opview_${System.currentTimeMillis()}.jpg"
                    if (bytes == null) { result.success(mapOf("error" to "沒有圖片資料")); return@setMethodCallHandler }
                    Thread {
                        val r = try { saveImage(act, bytes, name) } catch (e: Exception) { mapOf("error" to "${e.javaClass.simpleName} ${e.message}") }
                        act.runOnUiThread { result.success(r) }
                    }.start()
                }
                "saveVideo" -> {
                    val path = call.argument<String>("path")
                    val name = call.argument<String>("name") ?: File(path ?: "x.mp4").name
                    if (path == null) { result.success(mapOf("error" to "沒有檔案路徑")); return@setMethodCallHandler }
                    Thread {
                        val r = try { saveVideo(act, File(path), name) } catch (e: Exception) { mapOf("error" to "${e.javaClass.simpleName} ${e.message}") }
                        act.runOnUiThread { result.success(r) }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        finish(mapOf("error" to "cancelled"))
        activity = null
    }

    // ---- 語音辨識 ----

    private fun listen(lang: String, result: MethodChannel.Result) {
        val act = activity ?: run { result.success(mapOf("error" to "no_activity")); return }
        if (pending != null || waitingPermission != null) { result.success(mapOf("error" to "busy")); return }
        if (!SpeechRecognizer.isRecognitionAvailable(act)) {
            result.success(mapOf("error" to "unavailable")); return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            act.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            waitingPermission = lang to result
            try {
                act.requestPermissions(arrayOf(android.Manifest.permission.RECORD_AUDIO), REQ_MIC)
            } catch (e: Exception) {
                waitingPermission = null
                result.success(mapOf("error" to "permission", "detail" to (e.message ?: "")))
            }
            return
        }
        start(act, lang, result)
    }

    /** MainActivity.onRequestPermissionsResult 轉過來；是麥克風權限就回傳 true */
    fun onPermissionResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQ_MIC) return false
        val w = waitingPermission ?: return true
        waitingPermission = null
        val act = activity
        if (act == null || grantResults.isEmpty() || grantResults[0] != PackageManager.PERMISSION_GRANTED) {
            w.second.success(mapOf("error" to "permission"))
        } else {
            start(act, w.first, w.second)
        }
        return true
    }

    private fun start(act: Activity, lang: String, result: MethodChannel.Result) {
        pending = result
        try {
            recognizer?.destroy()
            val r = SpeechRecognizer.createSpeechRecognizer(act)
            recognizer = r
            r.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {}
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() {}
                override fun onPartialResults(partialResults: Bundle?) {}
                override fun onEvent(eventType: Int, params: Bundle?) {}
                override fun onError(error: Int) {
                    finish(mapOf("error" to errorName(error), "code" to error))
                }
                override fun onResults(results: Bundle?) {
                    val list = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION) ?: arrayListOf()
                    if (list.isEmpty() || list[0].isNullOrBlank()) finish(mapOf("error" to "no_match"))
                    else finish(mapOf("text" to list[0], "alternatives" to ArrayList(list.take(3))))
                }
            })
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, lang)
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 3)
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false)
                putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, act.packageName)
            }
            r.startListening(intent)
        } catch (e: Exception) {
            finish(mapOf("error" to "start_failed", "detail" to "${e.javaClass.simpleName} ${e.message}"))
        }
    }

    private fun finish(r: Map<String, Any>) {
        val p = pending
        pending = null
        try { recognizer?.destroy() } catch (_: Exception) {}
        recognizer = null
        try { p?.success(r) } catch (_: Exception) {}
    }

    private fun errorName(code: Int): String = when (code) {
        SpeechRecognizer.ERROR_NO_MATCH -> "no_match"
        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "timeout"
        SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "network"
        SpeechRecognizer.ERROR_AUDIO -> "audio"
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "permission"
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "busy"
        SpeechRecognizer.ERROR_CLIENT -> "client"
        SpeechRecognizer.ERROR_SERVER -> "server"
        else -> "error_$code"
    }

    // ---- 存到相簿 ----

    private fun saveImage(act: Activity, bytes: ByteArray, name: String): Map<String, Any> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, "image/jpeg")
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/opview")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = act.contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                ?: return mapOf("error" to "MediaStore insert failed")
            act.contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                ?: return mapOf("error" to "open output failed")
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            act.contentResolver.update(uri, values, null, null)
            return mapOf("ok" to "相簿 Pictures/opview/$name")
        }
        val dir = File(act.getExternalFilesDir(Environment.DIRECTORY_PICTURES) ?: act.filesDir, "opview")
        dir.mkdirs()
        val f = File(dir, name)
        f.writeBytes(bytes)
        return mapOf("ok" to f.absolutePath)
    }

    private fun saveVideo(act: Activity, src: File, name: String): Map<String, Any> {
        if (!src.exists() || src.length() == 0L) return mapOf("error" to "錄影檔是空的（可能沒有收到畫面）")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, "video/mp4")
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/opview")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = act.contentResolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                ?: return mapOf("error" to "MediaStore insert failed")
            act.contentResolver.openOutputStream(uri)?.use { out -> src.inputStream().use { it.copyTo(out) } }
                ?: return mapOf("error" to "open output failed")
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            act.contentResolver.update(uri, values, null, null)
            val size = src.length()
            src.delete()
            return mapOf("ok" to "相簿 Movies/opview/$name", "bytes" to size)
        }
        val dir = File(act.getExternalFilesDir(Environment.DIRECTORY_MOVIES) ?: act.filesDir, "opview")
        dir.mkdirs()
        val f = File(dir, name)
        val size = src.length()
        if (!src.renameTo(f)) { src.copyTo(f, overwrite = true); src.delete() }
        return mapOf("ok" to f.absolutePath, "bytes" to size)
    }
}
