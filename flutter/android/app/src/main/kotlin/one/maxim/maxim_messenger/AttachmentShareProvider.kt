package one.maxim.maxim_messenger

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import androidx.lifecycle.Lifecycle
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Serves only staged originals. Each item has its own directory, even for duplicate names. */
class AttachmentShareProvider : FileProvider() {
    override fun onCreate(): Boolean {
        val created = super.onCreate()
        context?.applicationContext?.let { app ->
            // Restore pending cleanups after process death, including interrupted downloads.
            cleanup.execute {
                val root = folder(app)
                if (root.canonicalFile != root) return@execute
                for (batch in root.listFiles().orEmpty()) {
                    if (!batchId.matches(batch.name) || batch.canonicalFile != batch) continue
                    for (item in batch.listFiles().orEmpty()) {
                        if (!itemId.matches(item.name) || item.canonicalFile != item) continue
                        for (file in item.listFiles().orEmpty()) {
                            if (isStaged(root, file)) expire(app, file, remaining(file))
                        }
                    }
                }
            }
        }
        return created
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val root = folder(context ?: throw FileNotFoundException())
        val parts = uri.pathSegments
        if (mode != "r" || parts.size != 4 || parts.first() != "shared") {
            throw FileNotFoundException()
        }
        val file = File(File(File(root, parts[1]), parts[2]), parts[3])
        if (!isStaged(root, file) || remaining(file) == 0L) throw FileNotFoundException()
        return super.openFile(uri, mode) ?: throw FileNotFoundException()
    }

    companion object {
        private const val LIFETIME = 60 * 60 * 1000L
        private const val BINARY = "application/octet-stream"
        private val cleanup = Executors.newSingleThreadScheduledExecutor()
        private val batchId = Regex("[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")
        private val itemId = Regex("[0-9]|[12][0-9]|3[01]")
        private val mimePattern = Regex("[a-z0-9][a-z0-9.+_-]{0,126}/[a-z0-9][a-z0-9.+_-]{0,126}")
        private fun folder(app: Context) = File(app.cacheDir.canonicalFile, "maxim-share")
        private fun isStaged(root: File, file: File): Boolean {
            val item = file.parentFile ?: return false
            val batch = item.parentFile ?: return false
            return batch.parentFile == root && batchId.matches(batch.name) && itemId.matches(item.name) &&
                file.canonicalFile == file && file.isFile
        }

        private fun uri(app: Context, file: File) =
            FileProvider.getUriForFile(app, app.packageName + ".attachmentshare", file)

        private fun remaining(file: File): Long {
            val age = System.currentTimeMillis() - file.lastModified()
            return if (age in 0L until LIFETIME) LIFETIME - age else 0L
        }

        private fun expire(app: Context, file: File, delay: Long) {
            cleanup.schedule({
                if (!isStaged(folder(app), file)) return@schedule
                runCatching {
                    app.revokeUriPermission(uri(app, file), Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                file.delete()
                file.parentFile?.delete()
                file.parentFile?.parentFile?.delete() // Only succeeds once the batch is empty.
            }, delay, TimeUnit.MILLISECONDS)
        }

        private fun mimeType(file: File, hint: String): String {
            val extension = file.extension.lowercase()
            if (extension == "darkm") return BINARY
            return MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
                ?: hint.substringBefore(';').trim().lowercase().takeIf(mimePattern::matches)
                ?: BINARY
        }

        private fun commonType(types: Set<String>): String {
            types.singleOrNull()?.let { return it }
            val family = types.first().substringBefore('/')
            return if (types.all { it.substringBefore('/') == family }) "$family/*" else "*/*"
        }

        fun share(owner: FlutterFragmentActivity, entries: List<*>, reply: MethodChannel.Result) {
            require(entries.size in 1..32)
            val app = owner.applicationContext
            val staged = File(app.cacheDir, "maxim-share")
            val root = folder(app)
            val types = linkedSetOf<String>()
            val files = entries.mapIndexed { index, entry ->
                val args = entry as Map<*, *>
                val name = args["name"] as String
                val source = File(args["path"] as String)
                require(AttachmentActions.isSafeName(name) && source.startsWith(staged) && source.name == name)
                // The cache directory itself may have an Android alias. Disallow links within it.
                val file = File(root, source.relativeTo(staged).path)
                require(isStaged(root, file) && file.parentFile?.name == index.toString() &&
                    file.length() > 0)
                types.add(mimeType(file, args["mimeType"] as String))
                file
            }
            val batch = checkNotNull(files.first().parentFile?.parentFile)
            require(files.all { it.parentFile?.parentFile == batch })
            val streams = files.mapTo(ArrayList()) { uri(app, it) }
            val clip = ClipData(null, types.toTypedArray(), ClipData.Item(streams.first()))
            for (i in 1 until streams.size) clip.addItem(ClipData.Item(streams[i]))
            val single = streams.size == 1
            val send = Intent(if (single) Intent.ACTION_SEND else Intent.ACTION_SEND_MULTIPLE).apply {
                type = commonType(types)
                if (single) putExtra(Intent.EXTRA_STREAM, streams.first())
                else putParcelableArrayListExtra(Intent.EXTRA_STREAM, streams)
                clipData = clip
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(send, null)
            // Start the lifetime after the entire batch has downloaded.
            val now = System.currentTimeMillis()
            check(batch.setLastModified(now))
            files.forEach { check(it.setLastModified(now)) }
            files.forEach { expire(app, it, LIFETIME) }
            owner.runOnUiThread {
                try {
                    check(!owner.isFinishing && !owner.isDestroyed &&
                        owner.lifecycle.currentState == Lifecycle.State.RESUMED)
                    owner.startActivity(chooser)
                    reply.success(true)
                } catch (_: RuntimeException) {
                    files.forEach { expire(app, it, 0) }
                    reply.success(false)
                }
            }
        }
    }
}
