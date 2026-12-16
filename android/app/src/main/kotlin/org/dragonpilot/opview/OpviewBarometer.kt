package org.dragonpilot.opview

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.SystemClock
import io.flutter.plugin.common.EventChannel

// 手機氣壓計（2026-12-16，依使用者「先確認讀不讀的到資料 讀的到就拿來用在高度跟導航判定 也一併紀錄」）
//
// EventChannel org.dragonpilot.opview/baro：
//   開始監聽時先送一筆 {"has": true/false, "name", "vendor", "res"（hPa 解析度）, "range"}，
//   之後每筆 {"p": 氣壓 hPa, "t": 開機後奈秒（SensorEvent.timestamp）}。
// TYPE_PRESSURE 不需要任何權限；沒有氣壓計的手機只送 has=false。取樣間隔要求 100 ms（實際由手機決定，多半 5～25 Hz）。
// 只讀，不寫任何系統設定。
class OpviewBarometer(context: Context) : EventChannel.StreamHandler {
    private val sm = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager?
    private val sensor: Sensor? = sm?.getDefaultSensor(Sensor.TYPE_PRESSURE)
    private var listener: SensorEventListener? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        val sink = events ?: return
        val s = sensor
        val info = HashMap<String, Any?>()
        info["has"] = s != null
        if (s != null) {
            info["name"] = s.name
            info["vendor"] = s.vendor
            info["res"] = s.resolution.toDouble()
            info["range"] = s.maximumRange.toDouble()
        }
        info["sdk"] = Build.VERSION.SDK_INT
        info["t"] = SystemClock.elapsedRealtimeNanos()
        sink.success(info)
        if (s == null || sm == null) return
        val l = object : SensorEventListener {
            override fun onSensorChanged(e: SensorEvent) {
                if (e.values.isEmpty()) return
                val m = HashMap<String, Any>()
                m["p"] = e.values[0].toDouble()
                m["t"] = e.timestamp
                sink.success(m)
            }
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        listener = l
        sm.registerListener(l, s, 100_000)
    }

    override fun onCancel(arguments: Any?) {
        listener?.let { sm?.unregisterListener(it) }
        listener = null
    }
}
