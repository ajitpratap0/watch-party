package app.watchparty.watch_party

import io.sentry.Breadcrumb
import io.sentry.JsonSerializer
import io.sentry.SentryEvent
import io.sentry.SentryOptions
import io.sentry.protocol.App
import io.sentry.protocol.Device
import io.sentry.protocol.Mechanism
import io.sentry.protocol.Message
import io.sentry.protocol.OperatingSystem
import io.sentry.protocol.SdkVersion
import io.sentry.protocol.SentryException
import io.sentry.protocol.User
import java.io.File
import java.io.StringWriter
import java.nio.file.Files
import java.util.TimeZone
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DiagnosticsBridgeTest {
    private val secret = "https://private.invalid/SECRET12"

    @Test
    fun androidCrashKeepsTheTypeAndDropsWhatPeopleWrote() {
        val event = SentryEvent().apply {
            sdk = SdkVersion("sentry.java.android", "1")
            message = Message().apply { message = secret }
            user = User().apply { id = secret }
            transaction = secret
            serverName = secret
            breadcrumbs = listOf(Breadcrumb(secret))
            setExtra("room", secret)
            setTag("room", secret)
            contexts.setDevice(Device().apply {
                name = secret
                id = secret
                model = "Phone model"
                locale = "xx_YY"
                timezone = TimeZone.getTimeZone("Asia/Kolkata")
            })
            contexts.setOperatingSystem(OperatingSystem().apply { version = "15"; kernelVersion = secret })
            contexts.setApp(App().apply { appVersion = "1.2.3"; permissions = mapOf(secret to "granted") })
            contexts.put("custom", secret)
            exceptions = listOf(
                SentryException().apply {
                    type = "ActivityNotFoundException"
                    value = secret
                    mechanism = Mechanism().apply {
                        type = "UncaughtExceptionHandler"
                        description = secret
                        data = mapOf("intent" to secret)
                    }
                },
            )
        }
        val sent = StringWriter()
        JsonSerializer(SentryOptions()).serialize(DiagnosticsBridge.scrub(event), sent)
        assertFalse(sent.toString().contains("SECRET12"))
        assertTrue(sent.toString().contains("ActivityNotFoundException"))
        assertTrue(sent.toString().contains("Phone model"))
        assertTrue(sent.toString().contains("1.2.3"))
        assertTrue(sent.toString().contains("\"infer_ip\":\"never\""))
        assertFalse(sent.toString().contains("Kolkata"))
        assertFalse(sent.toString().contains("xx_YY"))
    }

    @Test
    fun turningOffClearsUnsentReportsOnly() {
        val root = Files.createTempDirectory("diagnostics").toFile()
        val cache = File(root, "cache")
        val files = File(root, "files")
        File(cache, "sentry/abc/outbox").mkdirs()
        File(cache, "sentry/abc/outbox/report").writeText("x")
        File(cache, "images").mkdirs()
        files.mkdirs()
        File(files, "INSTALLATION").writeText("x")
        File(files, "keep").writeText("x")

        assertTrue(DiagnosticsBridge.forget(cache, files))
        assertTrue(DiagnosticsBridge.forget(cache, files))
        assertTrue(cache.list().contentEquals(arrayOf("images")))
        assertTrue(files.list().contentEquals(arrayOf("keep")))
        root.deleteRecursively()
    }
}
