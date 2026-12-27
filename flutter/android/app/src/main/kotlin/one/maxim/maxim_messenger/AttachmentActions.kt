package one.maxim.maxim_messenger

import android.content.ContentValues
import android.content.Context
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream

/** Runs on a serial Flutter background queue. */
internal object AttachmentActions {
    fun handle(owner: FlutterFragmentActivity, call: MethodCall, reply: MethodChannel.Result) {
        val app = owner.applicationContext
        try {
            val args = call.arguments as Map<*, *>
            if (call.method == "shareFiles") {
                return AttachmentShareProvider.share(owner, args["files"] as List<*>, reply)
            }
            val name = args["name"] as String
            require(isSafeName(name))
            val mime = (args["mimeType"] as String).substringBefore(';').trim().lowercase()
            val path = File(args["path"] as String)
            require(path.isAbsolute)
            val source = path.canonicalFile
            require(allowed(app, source) && source.isFile)
            when (call.method) {
                "saveToGallery" -> reply.success(save(app, source, name, mime))
                "openDocument" -> AttachmentViewProvider.open(owner, source, name, mime, reply)
                else -> reply.notImplemented()
            }
        } catch (_: Exception) {
            reply.success(false)
        }
    }

    fun isSafeName(name: String) =
        name.isNotBlank() && name != "." && name != ".." &&
            name == File(name).name && name.toByteArray().size <= 255 &&
            name.none { it == '\\' || it.isISOControl() || it in '\u202a'..'\u202e' ||
                it in '\u2066'..'\u2069' }

    private fun allowed(app: Context, source: File): Boolean {
        if (source.startsWith(app.cacheDir.canonicalFile)) return true
        val media = source.parentFile ?: return false
        val account = media.parentFile ?: return false
        return media.name == "maxim_media" && (account.name.toLongOrNull() ?: 0L) > 0 &&
            account.parentFile == File(app.filesDir, "Maxim").canonicalFile
    }

    private val formats = mapOf(
        "image/jpeg" to "jpg", "image/png" to "png", "image/gif" to "gif",
        "image/webp" to "webp", "image/heif" to "heif", "image/heic" to "heic",
        "image/avif" to "avif", "video/mp4" to "mp4", "video/webm" to "webm",
        "video/3gpp" to "3gp", "video/x-matroska" to "mkv", "video/quicktime" to "mov"
    )

    // The server may transcode an attachment without changing its original name.
    // Probe and copy the same open descriptor, without loading the whole file.
    private fun detect(input: FileInputStream): String? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFileDescriptor(input.fd, null, bounds)
        if (bounds.outWidth > 0 && bounds.outHeight > 0) return bounds.outMimeType
        input.channel.position(0)
        val media = MediaMetadataRetriever()
        try {
            media.setDataSource(input.fd)
            if (media.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO) != "yes") {
                return null
            }
            return media.extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE)
        } finally {
            media.release()
        }
    }

    private fun save(app: Context, source: File, name: String, hint: String): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        source.inputStream().use { input ->
            val expected = input.channel.size()
            if (expected <= 0) return false
            val mime = detect(input) ?: return false
            val ext = formats[mime] ?: return false
            val kind = mime.substringBefore('/')
            if (hint.isNotEmpty() && hint != "application/octet-stream" &&
                hint.substringBefore('/') != kind) return false
            input.channel.position(0)
            val volume = MediaStore.VOLUME_EXTERNAL_PRIMARY
            val image = kind == "image"
            val collection = if (image) MediaStore.Images.Media.getContentUri(volume)
                else MediaStore.Video.Media.getContentUri(volume)
            val folder = if (image) Environment.DIRECTORY_PICTURES else Environment.DIRECTORY_MOVIES
            val base = name.substringBeforeLast('.').trim(' ', '.').ifEmpty { "MAXIM" }
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, "$base.$ext")
                put(MediaStore.MediaColumns.MIME_TYPE, mime)
                put(MediaStore.MediaColumns.RELATIVE_PATH, "$folder/MAXIM")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val resolver = app.contentResolver
            val uri = resolver.insert(collection, values) ?: return false
            try {
                checkNotNull(resolver.openOutputStream(uri, "w")).use {
                    check(input.copyTo(it) == expected)
                }
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                check(resolver.update(uri, values, null, null) == 1)
                return true
            } catch (_: Exception) {
                resolver.delete(uri, null, null)
                return false
            }
        }
    }
}
