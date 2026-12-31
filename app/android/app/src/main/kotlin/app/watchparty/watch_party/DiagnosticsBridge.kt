package app.watchparty.watch_party

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.sentry.Sentry
import io.sentry.SentryEvent
import io.sentry.SentryOptions
import io.sentry.android.core.SentryAndroid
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
        /** Keep the crash type, code locations and phone model. Drop anything written or named by people. */
        fun scrub(event: SentryEvent): SentryEvent = event.apply {
            message = null
            user = null
            request = null
            serverName = null
            transaction = null
            breadcrumbs = null
            setExtras(null)
            contexts.device?.apply {
                name = null
                id = null
            }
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
