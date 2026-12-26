package one.maxim.maxim_messenger

import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import java.io.ByteArrayInputStream

/** WebView has exactly one top-level document. Local requests always end
 * here, including those for nonexistent files. No network fallback for them. */
internal class CallPage(
    files: Map<String, ByteArray>, check: Boolean, video: Boolean,
    private val accessOrigin: String?, private val failed: () -> Unit
) : WebViewClient() {
    private val resources = files.mapKeys { ORIGIN + "/" + it.key }
    private val network = !check
    private val connect = when {
        check -> "'none'"
        accessOrigin != null -> accessOrigin
        else -> "'self' https: wss:"
    }
    private val microphone = if (check || accessOrigin != null) "()" else "(self)"
    private val camera = if (check || accessOrigin != null || !video) "()" else "(self)"
    private val headers = mapOf(
        "Cache-Control" to "no-store",
        "X-Content-Type-Options" to "nosniff",
        "Referrer-Policy" to "no-referrer",
        "Cross-Origin-Resource-Policy" to "same-origin",
        "Permissions-Policy" to "camera=$camera, microphone=$microphone, geolocation=()",
        "Content-Security-Policy" to (
            "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'unsafe-inline'; " +
            "media-src blob: 'self'; worker-src blob: 'self'; img-src 'self' data: blob:; " +
            "connect-src $connect; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
        )
    )

    @Deprecated("For Android 6")
    override fun shouldOverrideUrlLoading(view: WebView, url: String) = true
    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true

    override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
        if (request.isForMainFrame || request.url.toString() in resources) failed()
    }

    override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
        failed()
        return true
    }

    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
        val url = request.url
        val key = url.toString()
        val file = resources[key]
        if (file != null && request.method == "GET" && request.isForMainFrame == (key == PAGE)) {
            return WebResourceResponse(
                if (key == PAGE) "text/html" else "text/javascript", "UTF-8", 200, "OK",
                headers, ByteArrayInputStream(file)
            )
        }
        // The offline module check never leaves this origin. The separate
        // access check only needs the SDK's HTTPS API, never a media socket.
        if (network && !request.isForMainFrame && url.scheme == "https" && url.userInfo == null &&
            !url.host.isNullOrEmpty() && !url.host.equals(HOST, ignoreCase = true) &&
            (accessOrigin == null || CallOrigins.forRequest(key) == accessOrigin)) return null
        // A local policy block is never an authentication rejection (401/403).
        return WebResourceResponse(
            "text/plain", "UTF-8", 400, "Blocked by MAXIM", headers, ByteArrayInputStream(ByteArray(0))
        )
    }

    companion object {
        private const val HOST = "appassets.androidplatform.net"
        const val ORIGIN = "https://" + HOST
        const val PAGE = ORIGIN + "/index.html"
    }
}
