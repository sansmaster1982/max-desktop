package one.maxim.maxim_messenger

import android.app.Activity
import android.content.Intent
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import kotlin.concurrent.thread

/** The document provider receives only the chosen name and the copied bytes.
 * Keep the input descriptor open while the player pauses and drops its cache.
 */
class AttachmentExport(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "maxim/attachment_export")
    private val requestCode = 0x4D58
    private var pending: MethodChannel.Result? = null
    private var source: FileInputStream? = null

    init {
        channel.setMethodCallHandler { call, reply ->
            if (call.method != "save") {
                reply.notImplemented()
                return@setMethodCallHandler
            }
            val name = call.argument<String>("name")
            val path = call.argument<String>("path")
            if (pending != null || activity.isFinishing || activity.isDestroyed ||
                name.isNullOrBlank() || name != File(name).name || path == null
            ) {
                reply.error("unavailable", null, null)
                return@setMethodCallHandler
            }
            pending = reply
            try {
                val file = File(path)
                check(file.isAbsolute && file.isFile)
                source = FileInputStream(file)
                val extension = File(name).extension.lowercase()
                val picker = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
                        ?: "application/octet-stream"
                    putExtra(Intent.EXTRA_TITLE, name)
                }
                activity.startActivityForResult(picker, requestCode)
            } catch (_: Exception) {
                closeSource()
                pending = null
                reply.error("unavailable", null, null)
            }
        }
    }

    fun onResult(request: Int, resultCode: Int, data: Intent?): Boolean {
        if (request != requestCode) return false
        val reply = pending ?: return true
        val uri = data?.data
        val input = source
        if (resultCode != Activity.RESULT_OK || uri?.scheme != "content" || input == null) {
            closeSource()
            pending = null
            if (resultCode == Activity.RESULT_CANCELED) reply.success(false)
            else reply.error("invalid", null, null)
            return true
        }
        val resolver = activity.applicationContext.contentResolver
        thread(name = "maxim-save") {
            val copied = try {
                input.use { stream ->
                    val expected = stream.channel.size()
                    val output = checkNotNull(resolver.openOutputStream(uri, "wt"))
                    output.use { check(stream.copyTo(it) == expected) }
                }
                true
            } catch (_: Exception) {
                false
            }
            activity.runOnUiThread {
                if (pending === reply) {
                    pending = null
                    source = null
                    if (copied) reply.success(true) else reply.error("write", null, null)
                }
            }
        }
        return true
    }

    private fun closeSource() {
        runCatching { source?.close() }
        source = null
    }

    fun detach() {
        channel.setMethodCallHandler(null)
        closeSource()
        pending?.success(false)
        pending = null
    }
}
