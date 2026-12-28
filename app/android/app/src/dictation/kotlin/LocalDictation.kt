package app.watchparty.watch_party

import android.Manifest
import android.annotation.TargetApi
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.speech.RecognitionListener
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.lifecycle.Lifecycle
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.Closeable
import java.util.Locale

internal fun installedLocale(tag: String, installed: List<String>): Boolean {
    val locale = Locale.forLanguageTag(tag)
    return locale.language.isNotEmpty() && locale.toLanguageTag().equals(tag, ignoreCase = true) &&
        installed.any { it.equals(tag, ignoreCase = true) }
}

// Keep only state and a token across Activity recreation, never a reference
// to the Activity, its callback or audio. All transitions run on main.
internal val dictationCapture = CaptureRelease()

internal class CaptureRelease {
    private var request: String? = null
    private var retryable = false
    val available get() = request == null

    fun acquire(id: String, idle: () -> Boolean): Boolean {
        // A new Flutter engine may have no reference to the previous ID.
        val prior = request
        if (prior != null && !confirm(prior, idle)) return false
        if (!NativeLocalJob.acquire(this)) return false
        request = id
        retryable = false
        return true
    }

    fun complete(id: String, released: Boolean, destroyed: Boolean) {
        if (request != id) return
        if (released) clear() else retryable = destroyed
    }

    fun confirm(id: String, idle: () -> Boolean): Boolean {
        if (available) return true
        // No early release while a callback is pending or after destroy failed.
        if (request != id || !retryable || !runCatching(idle).getOrDefault(false)) return false
        clear()
        return true
    }

    private fun clear() {
        request = null
        retryable = false
        NativeLocalJob.release(this)
    }
}

/** Opt-in debug bridge. No audio files, automatic downloads or general recognizer. */
class LocalDictation(private val activity: MainActivity) : MethodChannel.MethodCallHandler, Closeable {
    private val main = Handler(Looper.getMainLooper())
    private var active: Request? = null

    private fun idle() =
        activity.getSystemService(AudioManager::class.java)?.activeRecordingConfigurations?.isEmpty() == true

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *>
        val id = args?.get("id") as? String
        if (id.isNullOrEmpty()) return result.success(null)
        when (call.method) {
            "cancel" -> {
                val request = active
                if (request == null) return result.success(dictationCapture.confirm(id, ::idle))
                if (request.id != id) return result.success(true)
                request.cancelReplies.add(result)
                request.finish(null)
            }
            "start" -> {
                val tag = args["locale"] as? String
                // API 31-32 cannot check installed language assets before recording.
                if (Build.VERSION.SDK_INT < 33 || tag.isNullOrEmpty() || tag.length > 64 ||
                    active != null || !dictationCapture.acquire(id, ::idle)
                ) return result.success(null)
                val request = Request(id, result)
                active = request
                try {
                    request.prepare(tag)
                } catch (_: RuntimeException) {
                    request.finish(null)
                }
            }
            else -> result.notImplemented()
        }
    }

    override fun close() {
        active?.finish(null)
    }

    @TargetApi(33)
    private inner class Request(val id: String, val reply: MethodChannel.Result) : RecognitionListener {
        val cancelReplies = mutableListOf<MethodChannel.Result>()
        private var recognizer: SpeechRecognizer? = null
        private var listening = false
        private var finishing = false
        private var transcript: String? = null
        private val deadline = Runnable { finish(null) }

        private fun ready(): Boolean {
            val power = activity.getSystemService(PowerManager::class.java) ?: return false
            return activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
                activity.hasWindowFocus() && !activity.isFinishing &&
                power.currentThermalStatus < PowerManager.THERMAL_STATUS_SEVERE
        }

        fun prepare(tag: String) {
            if (!ready() || !SpeechRecognizer.isOnDeviceRecognitionAvailable(activity)) {
                return finish(null)
            }
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                .putExtra(RecognizerIntent.EXTRA_LANGUAGE, tag)
                .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false)
                .putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            val local = SpeechRecognizer.createOnDeviceSpeechRecognizer(activity)
            recognizer = local
            local.setRecognitionListener(this)
            main.postDelayed(deadline, 25_000)
            local.checkRecognitionSupport(intent, activity.mainExecutor, object : RecognitionSupportCallback {
                override fun onError(error: Int) = finish(null)

                override fun onSupportResult(support: RecognitionSupport) {
                    if (finishing || active !== this@Request) return
                    try {
                        if (!ready() || !installedLocale(tag, support.installedOnDeviceLanguages)) {
                            return finish(null)
                        }
                        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            // A permission dialog can pause the activity. Never start on resume.
                            activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 7251)
                            return finish(null)
                        }
                        if (!idle()) return finish(null)
                        listening = true
                        local.startListening(intent)
                    } catch (_: RuntimeException) {
                        finish(null)
                    }
                }
            })
        }

        fun finish(text: String?) {
            if (active !== this) return
            if (finishing) {
                if (text == null) transcript = null
                return
            }
            finishing = true
            main.removeCallbacks(deadline)
            transcript = text
            val local = recognizer
            recognizer = null
            if (listening && text == null) runCatching { local?.cancel() }
            if (runCatching { local?.destroy() }.isFailure) return complete(false, destroyed = false)
            if (listening) confirmRelease(25) else complete(true)
        }

        // cancel() is asynchronous. Wait for the recording indicator to
        // clear too. An unrelated active recording conservatively blocks us.
        private fun confirmRelease(attempts: Int) {
            main.postDelayed({
                if (runCatching { idle() }.getOrDefault(false)) {
                    complete(true)
                } else if (attempts > 1) {
                    confirmRelease(attempts - 1)
                } else {
                    complete(false)
                }
            }, 100)
        }

        private fun complete(released: Boolean, destroyed: Boolean = true) {
            if (active !== this) return
            dictationCapture.complete(id, released, destroyed)
            active = null
            if (released) {
                reply.success(if (runCatching { ready() }.getOrDefault(false)) transcript else null)
            } else {
                reply.error("release", "Microphone unavailable", null)
            }
            transcript = null
            cancelReplies.forEach { it.success(released) }
        }

        override fun onResults(results: Bundle?) {
            if (!finishing) finish(results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull())
        }

        override fun onError(error: Int) { if (!finishing) finish(null) }
        override fun onReadyForSpeech(params: Bundle?) = Unit
        override fun onBeginningOfSpeech() = Unit
        override fun onEndOfSpeech() = Unit
        override fun onRmsChanged(rmsdB: Float) = Unit
        override fun onBufferReceived(buffer: ByteArray?) = Unit
        override fun onPartialResults(partialResults: Bundle?) = Unit
        override fun onEvent(eventType: Int, params: Bundle?) = Unit
    }
}
