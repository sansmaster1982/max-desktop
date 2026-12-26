package one.maxim.maxim_messenger

import android.content.Context
import android.os.SystemClock
import android.util.AtomicFile
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.Proxy
import java.net.SocketTimeoutException
import java.net.URL
import java.security.MessageDigest
import javax.net.ssl.HttpsURLConnection

/** Only these two modules are downloaded. WebView receives the verified bytes,
 * never a writable file path, login session, cookie jar or remote script tag. */
internal object CallAssets {
    private const val MAX_BYTES = 4 * 1024 * 1024
    private val vendor = mapOf(
        "C5-Rnmn1.js" to "45bc3ec27aa249a77bd4e1ea234c85674d5421819d4a80ddbbf48f09a08a3586",
        "BgEk880G.js" to "46bcb172ea802aa9f47ef5632740ff898a301746147848572cd158a41f9ccdb8"
    )
    private val shell = listOf("index.html", "adapter.js", "main.mjs", "session.mjs")

    private fun read(source: InputStream, deadline: Long): ByteArray {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(32768)
        while (true) {
            check(!Thread.currentThread().isInterrupted && SystemClock.elapsedRealtime() < deadline)
            val n = source.read(buffer)
            if (n == -1) break
            require(out.size() + n <= MAX_BYTES)
            out.write(buffer, 0, n)
        }
        require(out.size() > 0)
        return out.toByteArray()
    }

    private fun verified(bytes: ByteArray, expected: String): ByteArray {
        val actual = MessageDigest.getInstance("SHA-256").digest(bytes)
        require(actual.joinToString("") { (it.toInt() and 255).toString(16).padStart(2, '0') } == expected)
        return bytes
    }

    private fun download(name: String, hash: String, deadline: Long): ByteArray {
        // Only a public, pinned asset GET may be repeated. No call or login
        // commands have run at this stage. Keep the original shared deadline.
        return try {
            fetch(name, hash, deadline)
        } catch (timeout: SocketTimeoutException) {
            if (Thread.currentThread().isInterrupted ||
                deadline - SystemClock.elapsedRealtime() < 1500L) throw timeout
            fetch(name, hash, deadline)
        }
    }

    private fun fetch(name: String, hash: String, deadline: Long): ByteArray {
        val remaining = deadline - SystemClock.elapsedRealtime()
        check(!Thread.currentThread().isInterrupted && remaining > 0)
        val address = URL("https://web.max.ru/_app/immutable/chunks/" + name)
        val conn = address.openConnection(Proxy.NO_PROXY) as HttpsURLConnection
        try {
            conn.instanceFollowRedirects = false
            conn.useCaches = false
            conn.allowUserInteraction = false
            conn.connectTimeout = minOf(10000L, remaining).toInt()
            conn.readTimeout = conn.connectTimeout
            conn.setRequestProperty("Accept-Encoding", "identity")
            require(conn.responseCode == 200)
            require((conn.contentEncoding ?: "identity").trim().equals("identity", true))
            val length = conn.getHeaderField("Content-Length")?.trim()?.toInt()
            val transfer = conn.getHeaderField("Transfer-Encoding")?.trim().orEmpty()
            require(length == null || length in 1..MAX_BYTES)
            require(transfer.isEmpty() || (length == null && transfer.equals("chunked", true)))
            val data = conn.inputStream.use { read(it, deadline) }
            require(length == null || data.size == length)
            return verified(data, hash)
        } finally {
            conn.disconnect()
        }
    }

    @Synchronized
    fun load(context: Context): Map<String, ByteArray> {
        val deadline = SystemClock.elapsedRealtime() + 30000L
        val contents = mutableMapOf<String, ByteArray>()
        for (name in shell) {
            val resource = "flutter_assets/assets/calls_web/" + name
            contents[name] = context.assets.open(resource).use { read(it, deadline) }
        }
        val dir = File(context.cacheDir, "maxim-calls/2.8.13-beta.10")
        require(dir.isDirectory || dir.mkdirs())
        val missing = mutableMapOf<AtomicFile, ByteArray>()
        for ((name, hash) in vendor) {
            val file = AtomicFile(File(dir, name))
            val cached = runCatching {
                file.openRead().use { verified(read(it, deadline), hash) }
            }.getOrNull()
            contents["vendor/" + name] = cached ?: download(name, hash, deadline).also {
                missing[file] = it
            }
        }
        // No partial network response becomes executable, even during a concurrent close.
        for ((file, bytes) in missing) {
            check(!Thread.currentThread().isInterrupted)
            val stream = file.startWrite()
            try {
                stream.write(bytes)
                file.finishWrite(stream)
            } catch (e: Exception) {
                file.failWrite(stream)
                throw e
            }
        }
        return contents
    }
}
