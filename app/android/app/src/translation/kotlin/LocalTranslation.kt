package app.watchparty.watch_party

import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.PowerManager
import androidx.lifecycle.Lifecycle
import com.google.mlkit.common.MlKit
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.common.model.RemoteModelManager
import com.google.mlkit.nl.translate.TranslateLanguage
import com.google.mlkit.nl.translate.TranslateRemoteModel
import com.google.mlkit.nl.translate.Translation
import com.google.mlkit.nl.translate.Translator
import com.google.mlkit.nl.translate.TranslatorOptions
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.Closeable

/** Only packaged in opt-in debug builds. All callbacks run on the main thread. */
class LocalTranslation(activity: MainActivity) : MethodChannel.MethodCallHandler, Closeable {
    private val slot = Any()
    private var pending: MethodChannel.Result? = null
    private var client: Translator? = null
    private val host = java.lang.ref.WeakReference(activity)

    private fun ready(): Boolean {
        val activity = host.get() ?: return false
        if (!activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) return false
        if (Build.VERSION.SDK_INT < 29) return true
        val power = activity.getSystemService(PowerManager::class.java) ?: return false
        return power.currentThermalStatus < PowerManager.THERMAL_STATUS_SEVERE
    }

    private fun finish(status: String, text: String? = null) {
        NativeLocalJob.release(slot)
        client?.close()
        client = null
        val reply = pending
        pending = null
        if (ready()) {
            reply?.success(mapOf("status" to status, "text" to text))
        } else {
            reply?.success(mapOf("status" to "cancelled"))
        }
    }

    override fun close() {
        // ML Kit tasks may outlive cancellation. Keep the slot occupied until
        // completion so the next request cannot race model removal.
        pending?.success(mapOf("status" to "cancelled"))
        pending = null
        client?.close()
        client = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "cancel") {
            close()
            result.success(mapOf("status" to "cancelled"))
            return
        }
        val activity = host.get()
        if (activity == null || !ready()) {
            result.success(mapOf("status" to "busy"))
            return
        }
        val source = call.argument<String>("source")
        val target = call.argument<String>("target")
        if (source == null || target == null || setOf(source, target) != setOf("hi", "en")) {
            result.success(mapOf("status" to "unsupported"))
            return
        }
        if (!NativeLocalJob.acquire(slot)) {
            result.success(mapOf("status" to "busy"))
            return
        }
        pending = result
        try {
            synchronized(LocalTranslation::class.java) {
                if (!initialized) {
                    MlKit.initialize(activity.applicationContext)
                    initialized = true
                }
            }
            val manager = RemoteModelManager.getInstance()
            val hindi = TranslateRemoteModel.Builder(TranslateLanguage.HINDI).build()
            when (call.method) {
                "check" -> manager.isModelDownloaded(hindi).addOnCompleteListener {
                    finish(when {
                        !it.isSuccessful -> "failed"
                        it.result -> "available"
                        else -> "missing"
                    })
                }
                "download" -> {
                    val network = requireNotNull(activity.getSystemService(ConnectivityManager::class.java))
                    val path = network.getNetworkCapabilities(network.activeNetwork)
                    if (path?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) != true ||
                        !path.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) {
                        finish("failed")
                        return
                    }
                    manager.download(hindi, DownloadConditions.Builder().requireWifi().build())
                        .addOnCompleteListener { finish(if (it.isSuccessful) "available" else "failed") }
                }
                "remove" -> manager.deleteDownloadedModel(hindi)
                    .addOnCompleteListener { finish(if (it.isSuccessful) "removed" else "failed") }
                "translate" -> {
                    val text = requireNotNull(call.argument<String>("text"))
                    val options = TranslatorOptions.Builder()
                        .setSourceLanguage(source).setTargetLanguage(target).build()
                    val translator = Translation.getClient(options)
                    client = translator
                    translator.translate(text).addOnCompleteListener {
                        if (it.isSuccessful) finish("ok", it.result) else finish("failed")
                    }
                }
                else -> finish("unsupported")
            }
        } catch (_: RuntimeException) {
            finish("failed")
        }
    }

    companion object {
        // Shared across Activity recreation. Only the main thread accesses this flag.
        private var initialized = false
    }
}
