package one.maxim.maxim_messenger

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.ParcelFileDescriptor
import androidx.core.content.FileProvider
import androidx.lifecycle.Lifecycle
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.zip.ZipFile

/** A separate, short-lived copy and read grant per viewing request. */
class AttachmentViewProvider : FileProvider() {
    override fun onCreate(): Boolean {
        val created = super.onCreate()
        context?.applicationContext?.let { app ->
            cleanup.execute {
                // Process death may have interrupted a pending cleanup.
                folder(app).listFiles()?.forEach { dir ->
                    dir.listFiles()?.forEach { expire(app, it, remaining(it)) }
                    dir.delete() // Only succeeds for an empty directory.
                }
            }
        }
        return created
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val app = context ?: throw FileNotFoundException()
        val parts = uri.pathSegments
        if (mode != "r" || parts.size != 3 ||
            remaining(File(File(folder(app), parts[1]), parts[2])) == 0L
        ) throw FileNotFoundException()
        return super.openFile(uri, mode) ?: throw FileNotFoundException()
    }

    companion object {
        private const val LIFETIME = 5 * 60 * 1000L
        private val cleanup = Executors.newSingleThreadScheduledExecutor()
        private fun folder(app: Context) = File(app.cacheDir, "attachment-view")
        private fun uri(app: Context, file: File) =
            FileProvider.getUriForFile(app, app.packageName + ".attachmentview", file)

        private fun remaining(file: File): Long {
            val age = System.currentTimeMillis() - file.lastModified()
            return if (age in 0L until LIFETIME) LIFETIME - age else 0L
        }

        private fun expire(app: Context, file: File, delay: Long) {
            cleanup.schedule({
                runCatching {
                    app.revokeUriPermission(uri(app, file), Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                file.delete()
                file.parentFile?.delete()
            }, delay, TimeUnit.MILLISECONDS)
        }

        private val types = mapOf(
            "pdf" to "application/pdf", "txt" to "text/plain", "csv" to "text/csv",
            "rtf" to "application/rtf", "doc" to "application/msword",
            "xls" to "application/vnd.ms-excel", "ppt" to "application/vnd.ms-powerpoint",
            "docx" to "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            "xlsx" to "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "pptx" to "application/vnd.openxmlformats-officedocument.presentationml.presentation",
            "odt" to "application/vnd.oasis.opendocument.text",
            "ods" to "application/vnd.oasis.opendocument.spreadsheet",
            "odp" to "application/vnd.oasis.opendocument.presentation"
        )

        // Never pass through a sender-supplied MIME or infer an app from a URL.
        private fun matches(file: File, extension: String, mime: String): Boolean {
            val bytes = ByteArray(1024)
            val count = file.inputStream().use { it.read(bytes) }
            if (count <= 0) return false
            val head = String(bytes, 0, count, Charsets.ISO_8859_1)
            return when (extension) {
                "pdf" -> head.startsWith("%PDF-")
                "rtf" -> head.startsWith("{\\rtf")
                "txt", "csv" -> !head.startsWith("MZ") && !head.startsWith("#!") &&
                    head.none { it < ' ' && it !in "\t\r\n" }
                "doc", "xls", "ppt" -> head.startsWith("\u00d0\u00cf\u0011\u00e0\u00a1\u00b1\u001a\u00e1")
                else -> head.startsWith("PK\u0003\u0004") && ZipFile(file).use { zip ->
                    if (zip.getEntry("AndroidManifest.xml") != null) return@use false
                    val required = when (extension) {
                        "docx" -> "word/document.xml"
                        "xlsx" -> "xl/workbook.xml"
                        "pptx" -> "ppt/presentation.xml"
                        else -> {
                            val type = zip.getEntry("mimetype") ?: return@use false
                            if (type.size != mime.length.toLong()) return@use false
                            val value = ByteArray(mime.length)
                            zip.getInputStream(type).use {
                                java.io.DataInputStream(it).readFully(value)
                            }
                            if (String(value, Charsets.US_ASCII) != mime) return@use false
                            "content.xml"
                        }
                    }
                    zip.getEntry(required) != null &&
                        zip.getEntry(required.substringBefore('/') + "/vbaProject.bin") == null
                }
            }
        }

        fun open(
            owner: FlutterFragmentActivity, source: File, name: String, hint: String,
            result: MethodChannel.Result
        ) {
            val app = owner.applicationContext
            val ext = File(name).extension.lowercase()
            val mime = types[ext] ?: return result.success(false)
            if (hint.isNotEmpty() && hint != "application/octet-stream" && hint != mime) {
                return result.success(false)
            }
            val dir = File(folder(app), UUID.randomUUID().toString())
            val copy = File(dir, name)
            try {
                check(dir.mkdirs() && copy.createNewFile())
                source.inputStream().use { input ->
                    val expected = input.channel.size()
                    copy.outputStream().use { check(input.copyTo(it) == expected) }
                }
                check(matches(copy, ext, mime))
                val uri = uri(app, copy)
                val intent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, mime)
                    clipData = ClipData.newRawUri(null, uri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                owner.runOnUiThread {
                    try {
                        check(!owner.isFinishing && !owner.isDestroyed &&
                            owner.lifecycle.currentState == Lifecycle.State.RESUMED)
                        owner.startActivity(intent)
                        expire(app, copy, remaining(copy))
                        result.success(true)
                    } catch (_: RuntimeException) {
                        expire(app, copy, 0)
                        result.success(false)
                    }
                }
            } catch (_: Exception) {
                copy.delete()
                dir.delete()
                result.success(false)
            }
        }
    }
}
