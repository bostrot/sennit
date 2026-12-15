package com.bostrot.weft.call

import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin
import com.cloudwebrtc.webrtc.audio.AudioSwitchManager
import io.flutter.embedding.engine.FlutterEngine

/// Keeps `flutter_webrtc`'s audio session with the engine that runs calls.
///
/// The plugin holds one *static* `AudioSwitchManager.instance` and every engine
/// that attaches it writes a new one there; every engine that detaches stops
/// whatever is there. Sennit runs several engines in one process — the UI, the
/// background connection, the push isolate, the notification-action engine,
/// the calendar mirror — so during a call the static could belong to any of
/// them. The call's engine then routed and stopped a manager that was not
/// holding the audio, and a background engine shutting down stopped the one
/// that was.
///
/// Two halves, one rule ("the UI engine owns call audio"):
///
///  * the UI engine [claim]s the manager its own attach created, and Dart asks
///    to [pin] it back before every step that starts, routes or stops audio;
///  * engines Sennit creates for background work never carry the plugin
///    ([keepOut]), so their shutdown cannot stop a call. The push and
///    notification-action engines belong to their plugins and live as long as
///    the process, so they only ever replace the static — which [pin] undoes.
object WebRtcAudioOwner {
    /// The manager the call engine's own attach created.
    private var owner: AudioSwitchManager? = null

    /// Called right after the UI engine registered its plugins, while the
    /// static is still the one that engine made.
    fun claim(): Any? {
        owner = AudioSwitchManager.instance
        return owner
    }

    /// The UI engine that made [claimed] is going away, and its manager with
    /// it — unless a newer UI engine has claimed one since, which a second
    /// activity starting before the first is destroyed does.
    fun release(claimed: Any?) {
        if (owner === claimed) owner = null
    }

    /// Puts the call engine's manager back. Returns whether it had been
    /// replaced.
    fun pin(): Boolean = pinTo(
        owner,
        read = { AudioSwitchManager.instance },
        write = { AudioSwitchManager.instance = it },
    )

    /// [pin]'s rule against any static, so it can be tested without the
    /// plugin: nothing to restore without an owner, nothing to do when the
    /// owner is already in place.
    internal fun <T : Any> pinTo(owner: T?, read: () -> T?, write: (T) -> Unit): Boolean {
        if (owner == null) return false
        if (read() === owner) return false
        write(owner)
        return true
    }

    /// Takes the plugin out of a background engine Sennit started, before
    /// anything in it could use or stop the audio session.
    ///
    /// Removing it detaches it, which stops the static manager: at this moment
    /// that is the fresh, inactive one this engine's own attach just made, so
    /// stopping it does nothing. Then the call engine's manager goes back.
    fun keepOut(engine: FlutterEngine) {
        try {
            engine.plugins.remove(FlutterWebRTCPlugin::class.java)
        } catch (_: Throwable) {
            // A build without the plugin, or one that never attached.
        }
        pin()
    }
}
