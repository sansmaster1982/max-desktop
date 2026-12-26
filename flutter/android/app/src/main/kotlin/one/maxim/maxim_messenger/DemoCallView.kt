package one.maxim.maxim_messenger

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

internal class DemoCallViewFactory(
    private val messenger: BinaryMessenger,
    private val lifecycle: Lifecycle
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        DemoCallView(context, MethodChannel(messenger, "maxim/demo_call/$viewId"), lifecycle)
}

/** One foreground, single-device test. No account, call SDK, signaling or JS bridge. */
private class DemoCallView(
    context: Context,
    private val channel: MethodChannel,
    private val lifecycle: Lifecycle
) : PlatformView {
    private val container = FrameLayout(context)
    private var web: WebView? = null
    private val observer = LifecycleEventObserver { _, event ->
        if (event == Lifecycle.Event.ON_PAUSE || event == Lifecycle.Event.ON_DESTROY) close()
    }

    init {
        lifecycle.addObserver(observer)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val started = runCatching { start(call.arguments) }.getOrDefault(false)
                    if (!started) close()
                    result.success(started)
                }
                "stop" -> {
                    close()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun start(device: Any?): Boolean {
        if (web != null || lifecycle.currentState != Lifecycle.State.RESUMED) return false
        val (permission, capture) = when (device) {
            "camera" -> Manifest.permission.CAMERA to PermissionRequest.RESOURCE_VIDEO_CAPTURE
            "microphone" -> Manifest.permission.RECORD_AUDIO to PermissionRequest.RESOURCE_AUDIO_CAPTURE
            else -> return false
        }
        val context = container.context
        fun granted() = context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
        if (!granted()) return false
        val html = context.assets.open("demo_call.html").bufferedReader().use { it.readText() }
        val view = WebView(context)
        web = view
        view.isSaveEnabled = false
        view.settings.apply {
            blockNetworkLoads = true
            allowFileAccess = false
            allowContentAccess = false
            setGeolocationEnabled(false)
            cacheMode = WebSettings.LOAD_NO_CACHE
            mediaPlaybackRequiresUserGesture = false
            javaScriptEnabled = true
        }
        view.webViewClient = object : WebViewClient() {
            @Deprecated("For Android 6")
            override fun shouldOverrideUrlLoading(view: WebView, url: String) = true
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest) =
                WebResourceResponse("text/plain", "UTF-8", null)

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (web === view) {
                    close()
                    channel.invokeMethod("status", "failed")
                }
                return true
            }
        }
        view.webChromeClient = object : WebChromeClient() {
            override fun onPermissionRequest(request: PermissionRequest) {
                if (web === view && lifecycle.currentState == Lifecycle.State.RESUMED &&
                    request.origin.toString().trimEnd('/') == ORIGIN &&
                    request.resources.singleOrNull() == capture && granted()
                ) request.grant(arrayOf(capture)) else request.deny()
            }

            // The packaged page emits fixed states only. Audio and video stay in the renderer.
            override fun onReceivedTitle(view: WebView, title: String?) {
                if (web !== view) return
                when (title) {
                    "recording", "playing", "preview", "finished", "failed" ->
                        channel.invokeMethod("status", title)
                }
            }
        }
        container.addView(view)
        // This reserved address only gives getUserMedia a secure origin. Never load a URL.
        view.loadDataWithBaseURL(
            "$ORIGIN/", html.replace("__DEVICE__", device.toString()), "text/html", "UTF-8", null
        )
        return true
    }

    private fun close() {
        val view = web ?: return
        web = null
        container.removeView(view)
        view.destroy()
    }

    override fun getView() = container

    override fun dispose() {
        channel.setMethodCallHandler(null)
        lifecycle.removeObserver(observer)
        close()
    }

    private companion object {
        const val ORIGIN = "https://call-test.invalid"
    }
}
