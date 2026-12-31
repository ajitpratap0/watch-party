package app.watchparty.watch_party

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Opens the phone's own file picker for one video. The person hands over that
 * file alone, so the app needs no storage permission, and nothing is copied.
 */
class VideoPicker(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "app.watchparty/video_picker")
    private var waiting: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method == "pick") pick(result) else result.notImplemented()
        }
    }

    private fun pick(result: MethodChannel.Result) {
        // A second tap replaces the first; only one picker can answer.
        waiting?.success(null)
        waiting = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
            // Older phones know MKV only by its other name.
            .putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("video/*", "application/x-matroska"))
            // A file still in the cloud can't keep up with jumps.
            .putExtra(Intent.EXTRA_LOCAL_ONLY, true)
        try {
            activity.startActivityForResult(intent, REQUEST)
        } catch (_: ActivityNotFoundException) {
            waiting = null
            result.error("unavailable", "No file picker", null)
        }
    }

    /** True when the result was for this picker. */
    fun onResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val result = waiting ?: return true
        waiting = null
        val uri = data?.data.takeIf { resultCode == Activity.RESULT_OK }
        result.success(uri?.let { mapOf("uri" to it.toString(), "name" to nameOf(it)) })
        return true
    }

    private fun nameOf(uri: Uri): String = try {
        activity.contentResolver
            .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
    } catch (_: RuntimeException) {
        // The provider is another app; a name is only a suggestion.
        null
    } ?: ""

    fun dispose() {
        channel.setMethodCallHandler(null)
        waiting = null
    }

    private companion object {
        const val REQUEST = 7301
    }
}
