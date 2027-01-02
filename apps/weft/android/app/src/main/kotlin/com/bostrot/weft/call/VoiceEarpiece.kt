package com.bostrot.weft.call

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Raise-to-listen for voice messages: `com.bostrot.weft/voice_earpiece`.
///
/// The call code's two halves, reused for a voice note: [ProximityLock] blanks
/// the screen against the ear, and the receiver is picked the way Telecom picks
/// it for a call — communication mode with the earpiece as the communication
/// device. The policy (only while playing, never with a headset, never during a
/// call, pause when lowered) lives in `voice_earpiece.dart`, where it is tested.
object VoiceEarpiece {
    private const val NAME = "com.bostrot.weft/voice_earpiece"

    /// Closer than this reads as "at the ear". Most sensors only report 0 or
    /// their maximum range, so the cut-off matters only on the few that measure.
    private const val NEAR_CM = 5f

    private var channel: MethodChannel? = null

    /// The window the channel belongs to.
    private var host: Context? = null
    private var listener: SensorEventListener? = null
    private var routed = false

    fun register(context: Context, engine: FlutterEngine) {
        val app = context.applicationContext
        host = context
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, NAME).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasSensor" -> result.success(proximitySensor(app) != null)
                    "startMonitoring" -> result.success(start(app))
                    "stopMonitoring" -> {
                        stop(app)
                        result.success(null)
                    }
                    "hasHeadset" -> result.success(hasHeadset(app))
                    "route" -> {
                        route(app, call.argument<Boolean>("earpiece") ?: false)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /// Nothing when a newer window than [context] has registered since.
    fun detach(context: Context) {
        if (host !== context) return
        host = null
        stop(context.applicationContext)
        channel?.setMethodCallHandler(null)
        channel = null
    }

    private fun proximitySensor(context: Context): Sensor? =
        (context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager)
            ?.getDefaultSensor(Sensor.TYPE_PROXIMITY)

    private fun start(context: Context): Boolean {
        if (listener != null) return true
        val sensors = context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return false
        val sensor = proximitySensor(context) ?: return false
        val threshold = minOf(NEAR_CM, sensor.maximumRange)
        val next = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                val distance = event.values.firstOrNull() ?: return
                channel?.invokeMethod("onProximity", mapOf("near" to (distance < threshold)))
            }

            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
        }
        if (!sensors.registerListener(next, sensor, SensorManager.SENSOR_DELAY_NORMAL)) return false
        listener = next
        ProximityLock.setEnabled(context, true)
        return true
    }

    private fun stop(context: Context) {
        val current = listener ?: return
        listener = null
        (context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager)?.unregisterListener(current)
        ProximityLock.setEnabled(context, false)
        if (routed) route(context, false)
    }

    private fun hasHeadset(context: Context): Boolean {
        val audio = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return false
        return audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any { it.type in headsetTypes }
    }

    @Suppress("DEPRECATION")
    private fun route(context: Context, earpiece: Boolean) {
        val audio = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        routed = earpiece
        if (earpiece) {
            audio.mode = AudioManager.MODE_IN_COMMUNICATION
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                audio.availableCommunicationDevices
                    .firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE }
                    ?.let { audio.setCommunicationDevice(it) }
            } else {
                audio.isSpeakerphoneOn = false
            }
        } else {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                audio.clearCommunicationDevice()
            }
            audio.mode = AudioManager.MODE_NORMAL
        }
    }

    private val headsetTypes = buildSet {
        add(AudioDeviceInfo.TYPE_WIRED_HEADSET)
        add(AudioDeviceInfo.TYPE_WIRED_HEADPHONES)
        add(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)
        add(AudioDeviceInfo.TYPE_BLUETOOTH_SCO)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) add(AudioDeviceInfo.TYPE_USB_HEADSET)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) add(AudioDeviceInfo.TYPE_HEARING_AID)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            add(AudioDeviceInfo.TYPE_BLE_HEADSET)
            add(AudioDeviceInfo.TYPE_BLE_SPEAKER)
        }
    }
}
