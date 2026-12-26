package one.maxim.maxim_messenger

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.ArrayDeque
import java.util.UUID
import java.util.concurrent.Executors

/** Import only granted streams, before the sending activity's grant expires.
 * No provider path, account or recipient is ever accepted from an intent. */
internal class IncomingShare(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "maxim/incoming_share")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val pending = ArrayDeque<List<Map<String, String>>>()
    private var copying = 0
    private var detached = false
    private var overflow = false

    init {
        channel.setMethodCallHandler { call, result ->
            when {
                call.method != "takePending" -> result.notImplemented()
                pending.isNotEmpty() -> result.success(pending.removeFirst())
                overflow -> {
                    overflow = false
                    result.error("share_failed", null, null)
                }
                else -> result.success(emptyList<Any>())
            }
        }
    }

    fun detach() {
        detached = true
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }

    @Suppress("DEPRECATION")
    fun accept(source: Intent) {
        if (copying + pending.size >= 4) {
            overflow = true
            channel.invokeMethod("pending", null)
            return
        }
        copying++
        worker.execute {
            val folder = File(context.cacheDir, "incoming_share/" + UUID.randomUUID())
            val batch = try {
                val streams = linkedSetOf<Uri>()
                if (source.action == Intent.ACTION_SEND_MULTIPLE) {
                    source.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let {
                        require(it.size <= 10)
                        streams.addAll(it)
                    }
                } else {
                    source.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { streams.add(it) }
                }
                source.clipData?.let { clip ->
                    require(clip.itemCount <= 10)
                    for (index in 0 until clip.itemCount) {
                        clip.getItemAt(index).uri?.let { streams.add(it) }
                    }
                }
                if (streams.isEmpty()) {
                    val body = source.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString().orEmpty()
                    require(body.isNotBlank() && body.length <= 4000)
                    listOf(mapOf("text" to body))
                } else {
                    require(streams.size <= 10)
                    var left = 1024L * 1024 * 1024
                    streams.mapIndexed { index, uri ->
                        require(uri.scheme == "content" && !uri.authority.isNullOrBlank())
                        require(uri.authority!!.substringAfterLast('@') != context.packageName + ".darkqr")
                        require(context.checkUriPermission(uri, Process.myPid(), Process.myUid(),
                            Intent.FLAG_GRANT_READ_URI_PERMISSION) == PackageManager.PERMISSION_GRANTED)
                        val resolver = context.contentResolver
                        val mime = resolver.getType(uri).orEmpty().take(128)
                        val raw = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME),
                            null, null, null)?.use { cursor ->
                            if (cursor.moveToFirst()) cursor.getString(0) else null
                        }.orEmpty()
                        val ext = MimeTypeMap.getSingleton().getExtensionFromMimeType(mime)
                        val label = raw.filter { it >= ' ' && it !in "/\\:" && it !in '\u202a'..'\u202e' }
                            .trim(' ', '.').takeLast(64).ifBlank { "file-" + (index + 1) }
                        val name = if (ext != null && '.' !in label) "$label.$ext" else label
                        val dir = File(folder, index.toString())
                        require(dir.mkdirs())
                        val output = File(dir, name)
                        resolver.openInputStream(uri)!!.use { input ->
                            output.outputStream().buffered().use { out ->
                                val buffer = ByteArray(65536)
                                while (true) {
                                    val n = input.read(buffer)
                                    if (n < 0) break
                                    require(n > 0 && n <= left && !Thread.currentThread().isInterrupted)
                                    left -= n
                                    out.write(buffer, 0, n)
                                }
                            }
                        }
                        require(output.length() > 0)
                        mapOf("path" to output.path, "name" to name, "mime" to mime)
                    }
                }
            } catch (_: Exception) {
                folder.deleteRecursively()
                null
            }
            main.post {
                copying--
                if (detached) {
                    folder.deleteRecursively()
                } else {
                    if (batch == null) overflow = true else pending.add(batch)
                    channel.invokeMethod("pending", null)
                }
            }
        }
    }
}
