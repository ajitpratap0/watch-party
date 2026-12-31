package app.watchparty.watch_party

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.sentry.Sentry
import io.sentry.SentryEvent
import io.sentry.SentryOptions
import io.sentry.android.core.SentryAndroid
import io.sentry.protocol.App
import io.sentry.protocol.Device
import io.sentry.protocol.OperatingSystem
import java.io.File

/**
 * Starts Sentry's Android part once the viewer turns Diagnostics on, and clears
 * its files when they turn it off. The app's Dart side cannot filter Android's
 * own crashes, so [scrub] does it here.
 */
class DiagnosticsBridge(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "app.watchparty/diagnostics")

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val dsn = call.argument<String>("dsn")
                    val environment = call.argument<String>("environment")
                    if (dsn.isNullOrEmpty() || environment == null) {
                        result.error("invalid", "Missing diagnostics settings", null)
                    } else {
                        start(dsn, environment)
                        result.success(null)
                    }
                }
                "stop" -> {
                    // Usually closed from Dart already. Closing twice is harmless.
                    Sentry.close()
                    if (forget(context.cacheDir, context.filesDir)) {
                        result.success(null)
                    } else {
                        result.error("files", "Could not clear unsent reports", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() = channel.setMethodCallHandler(null)

    private fun start(dsn: String, environment: String) {
        SentryAndroid.init(context) { options ->
            options.dsn = dsn
            options.environment = environment
            options.isSendDefaultPii = false
            options.maxBreadcrumbs = 0
            options.beforeBreadcrumb = SentryOptions.BeforeBreadcrumbCallback { _, _ -> null }
            options.enableAllAutoBreadcrumbs(false)
            options.isAttachScreenshot = false
            options.isAttachViewHierarchy = false
            options.isAttachAnrThreadDump = false
            options.beforeSend = SentryOptions.BeforeSendCallback { event, _ -> scrub(event) }
        }
    }

    companion object {
        /** Keep the crash type, code locations, phone model and versions. Drop anything written or named by people. */
        fun scrub(event: SentryEvent): SentryEvent = event.apply {
            message = null
            user = null
            request = null
            serverName = null
            transaction = null
            breadcrumbs = null
            setExtras(null)
            setTags(null)
            // Without this Sentry looks up the city from the sender's IP address.
            sdk?.let { it.unknown = it.unknown.orEmpty() + ("settings" to mapOf("infer_ip" to "never")) }
            // Android adds the time zone, language, battery, permissions and more.
            // Copy what a fix needs, as SentryDiagnostics.scrub does.
            val device = contexts.device
            val os = contexts.operatingSystem
            val app = contexts.app
            val trace = contexts.trace
            contexts.keys().toList().forEach { contexts.remove(it) }
            device?.let {
                contexts.setDevice(Device().apply {
                    manufacturer = it.manufacturer
                    brand = it.brand
                    model = it.model
                    archs = it.archs
                    memorySize = it.memorySize
                    freeMemory = it.freeMemory
                    isLowMemory = it.isLowMemory
                })
            }
            os?.let {
                contexts.setOperatingSystem(OperatingSystem().apply {
                    name = it.name
                    version = it.version
                })
            }
            app?.let {
                contexts.setApp(App().apply {
                    appVersion = it.appVersion
                    appBuild = it.appBuild
                    inForeground = it.inForeground
                })
            }
            trace?.let { contexts.setTrace(it) }
            exceptions?.forEach { exception ->
                exception.value = null
                exception.mechanism?.apply {
                    description = null
                    data = null
                    meta = null
                }
            }
        }

        /** Unsent reports, and the random number that groups one install's reports. */
        fun forget(cache: File, files: File): Boolean =
            listOf(File(cache, "sentry"), File(files, "INSTALLATION"))
                .map { !it.exists() || it.deleteRecursively() }
                .all { it }
    }
}
