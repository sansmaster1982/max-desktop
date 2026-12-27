package one.maxim.maxim_messenger

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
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

/** Only encrypted chat QR images, never the general media cache or login UI. */
class DarkQrProvider : FileProvider() {
    override fun onCreate(): Boolean {
        // Process death can interrupt a scheduled cleanup. Resume on startup.
        context?.applicationContext?.let { app ->
            io.execute {
                folder(app).listFiles()?.filter { name.matches(it.name) }?.forEach {
                    expire(app, it, remaining(it))
                }
            }
        }
        return super.onCreate()
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val fileName = uri.lastPathSegment ?: throw FileNotFoundException()
        val app = context ?: throw FileNotFoundException()
        if (mode != "r" || !name.matches(fileName) ||
            remaining(File(folder(app), fileName)) <= 0
        ) throw FileNotFoundException()
        return super.openFile(uri, mode) ?: throw FileNotFoundException()
    }

    companion object {
        private val io = Executors.newSingleThreadScheduledExecutor()
        private const val LIFETIME = 5 * 60 * 1000L
        private val name = Regex("[0-9a-f-]{36}\\.png")
        private fun folder(app: Context) = File(app.cacheDir, "dark-qr")
        private fun remaining(file: File): Long {
            val age = System.currentTimeMillis() - file.lastModified()
            return if (age in 0L until LIFETIME) LIFETIME - age else 0L
        }

        private fun expire(app: Context, file: File, delay: Long) {
            io.schedule({
                try {
                    val uri = FileProvider.getUriForFile(app, app.packageName + ".darkqr", file)
                    app.revokeUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                } finally {
                    file.delete()
                }
            }, delay, TimeUnit.MILLISECONDS)
        }

        fun share(owner: FlutterFragmentActivity, png: ByteArray?, result: MethodChannel.Result) {
            fun unavailable() = result.error("unavailable", "Сейчас нельзя поделиться QR.", null)
            if (png == null || png.isEmpty() || png.size > 4 * 1024 * 1024) {
                result.error("invalid", "Некорректное изображение QR.", null)
                return
            }
            val app = owner.applicationContext
            io.execute {
                val dir = folder(app)
                val file = File(dir, "${UUID.randomUUID()}.png")
                try {
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeByteArray(png, 0, png.size, bounds)
                    if (bounds.outMimeType != "image/png" || bounds.outWidth !in 1..2048 ||
                        bounds.outWidth != bounds.outHeight
                    ) {
                        result.error("invalid", "Некорректное изображение QR.", null)
                        return@execute
                    }
                    check(dir.isDirectory || dir.mkdir())
                    check(file.createNewFile())
                    file.writeBytes(png)
                    val uri = FileProvider.getUriForFile(app, app.packageName + ".darkqr", file)
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = "image/png"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        clipData = ClipData.newRawUri(null, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    check(send.resolveActivity(app.packageManager) != null)
                    expire(app, file, LIFETIME)
                    owner.runOnUiThread {
                        try {
                            check(!owner.isFinishing && !owner.isDestroyed &&
                                owner.lifecycle.currentState == Lifecycle.State.RESUMED)
                            val title = owner.getString(R.string.share_qr_title)
                            owner.startActivity(Intent.createChooser(send, title))
                            result.success(null)
                        } catch (_: RuntimeException) {
                            io.execute { file.delete() }
                            unavailable()
                        }
                    }
                } catch (_: Exception) {
                    file.delete()
                    unavailable()
                }
            }
        }
    }
}
