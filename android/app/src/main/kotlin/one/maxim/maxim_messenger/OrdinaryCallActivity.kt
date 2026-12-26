package one.maxim.maxim_messenger

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.pm.PackageManager
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.ViewGroup
import android.view.WindowManager
import android.webkit.ConsoleMessage
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.PermissionRequest
import android.webkit.WebChromeClient
import android.webkit.WebSettings
import android.webkit.WebView
import android.widget.FrameLayout
import android.widget.TextView
import org.json.JSONObject
import kotlin.concurrent.thread

/** A foreground-only call. Leaving this screen releases the camera and microphone. */
class OrdinaryCallActivity : Activity() {
    private val ui = Handler(Looper.getMainLooper())
    private var call: CallWindow? = null
    private lateinit var messages: CallMessages
    private var loader: Thread? = null
    private var web: WebView? = null
    private var pending: PermissionRequest? = null
    private var visible = false
    private var permissionDialog = false
    private val startupTimeout = Runnable { fail("stage_assets") }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val session = CallWindow.current
        if (session == null || session.id != intent.getStringExtra("instance") || session.activity != null) {
            finish()
            return
        }
        call = session
        session.activity = this
        messages = CallMessages(session)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE or WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        title = session.title
        setContentView(TextView(this).apply {
            text = if (session.diagnostic) session.title + "…" else when (session.uiLanguage) {
                "en" -> "Preparing call…"
                "es" -> "Preparando llamada…"
                "pt" -> "Preparando chamada…"
                "fr" -> "Préparation de l’appel…"
                "uz" -> "Qo‘ng‘iroq tayyorlanmoqda…"
                "be" -> "Падрыхтоўка выкліку…"
                else -> "Подготовка звонка…"
            }
            textSize = 18f
            gravity = Gravity.CENTER
            setTextColor(Color.WHITE)
            setBackgroundColor(BACKGROUND)
        })
        ui.postDelayed(startupTimeout, 45000L)
        val app = applicationContext
        loader = thread(name = "MAXIM call assets") {
            val files = runCatching { CallAssets.load(app) }.getOrNull()
            ui.post {
                if (call !== session) return@post
                try {
                    if (files == null) fail("stage_assets") else showPage(session, files)
                } catch (_: Exception) {
                    fail("stage_assets")
                }
            }
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun showPage(session: CallWindow, files: Map<String, ByteArray>) {
        val view = WebView(this)
        web = view
        view.isSaveEnabled = false
        view.setBackgroundColor(BACKGROUND)
        view.settings.apply {
            allowFileAccess = false
            allowContentAccess = false
            setGeolocationEnabled(false)
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            cacheMode = WebSettings.LOAD_NO_CACHE
            javaScriptCanOpenWindowsAutomatically = false
            mediaPlaybackRequiresUserGesture = false
            javaScriptEnabled = true
        }
        CookieManager.getInstance().setAcceptThirdPartyCookies(view, false)
        // Only the packaged HTML language tag changes. SDK bytes stay untouched.
        val html = files.getValue("index.html").decodeToString()
            .replaceFirst("<html lang=\"ru\">", "<html lang=\"" + session.uiLanguage + "\">")
        val localizedFiles = files + ("index.html" to html.encodeToByteArray())
        view.webViewClient = CallPage(localizedFiles, session.check, session.video, session.accessOrigin) {
            if (call === session) fail(when {
                !messages.ready -> "stage_assets"
                session.accessCheck -> "stage_auth_sdk"
                else -> "stage_media"
            })
        }
        view.webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(consoleMessage: ConsoleMessage) = true
            override fun onPermissionRequest(request: PermissionRequest) = askPermission(request)
            override fun onPermissionRequestCanceled(request: PermissionRequest) {
                if (pending === request) pending = null
            }
        }
        view.addJavascriptInterface(object {
            @JavascriptInterface
            fun postMessage(json: String?) {
                if (json == null || json.length !in 1..MAX_MESSAGE) return
                ui.post {
                    if (call !== session || web !== view || view.url != CallPage.PAGE) return@post
                    try {
                        messages.receive(json)
                        if (messages.ready) ui.removeCallbacks(startupTimeout)
                    } catch (_: Exception) {
                        fail("stage_startup")
                    }
                }
            }
        }, "MaximNative")
        setContentView(FrameLayout(this).apply {
            fitsSystemWindows = true
            setBackgroundColor(BACKGROUND)
            addView(view, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        })
        view.loadUrl(CallPage.PAGE)
    }

    internal fun post(json: String?): Boolean {
        val view = web ?: return false
        if (json == null || json.length !in 1..MAX_MESSAGE || view.url != CallPage.PAGE) return false
        return try {
            if (!messages.allow(JSONObject(json))) return false
            view.evaluateJavascript("window.maximReceive(" + JSONObject.quote(json) + ")", null)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun required(request: PermissionRequest): List<String>? {
        val session = call ?: return null
        if (!visible || session.diagnostic || !messages.canCapture || web?.url != CallPage.PAGE ||
            request.origin.toString().trimEnd('/') != CallPage.ORIGIN || request.resources.isEmpty()) return null
        val permissions = mutableListOf<String>()
        for (resource in request.resources) {
            when (resource) {
                PermissionRequest.RESOURCE_AUDIO_CAPTURE -> permissions.add(Manifest.permission.RECORD_AUDIO)
                PermissionRequest.RESOURCE_VIDEO_CAPTURE ->
                    if (session.video) permissions.add(Manifest.permission.CAMERA) else return null
                else -> return null
            }
        }
        return permissions
    }

    private fun granted(permission: String) = checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private fun askPermission(request: PermissionRequest) {
        val needed = required(request)
        if (needed == null || pending != null || permissionDialog) {
            request.deny()
            if (call?.diagnostic == false && !messages.cancelling) fail("stage_permissions")
            return
        }
        val missing = needed.filterNot(::granted)
        if (missing.isEmpty()) {
            request.grant(request.resources)
            return
        }
        pending = request
        permissionDialog = true
        requestPermissions(missing.toTypedArray(), MEDIA_PERMISSIONS)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != MEDIA_PERMISSIONS) return
        permissionDialog = false
        val request = pending ?: return
        pending = null
        if (grantResults.isNotEmpty() && required(request)?.all(::granted) == true) {
            request.grant(request.resources)
        } else {
            request.deny()
            fail("stage_permissions")
        }
    }

    private fun fail(stage: String) {
        val session = call ?: return
        session.report(stage)
        session.report("error")
        session.close()
    }

    @Deprecated("Call activity opts out of predictive back")
    override fun onBackPressed() {
        val session = call ?: return finish()
        if (session.diagnostic || !messages.ready || messages.cancelling) {
            session.close()
            return
        }
        messages.stop()
        web?.evaluateJavascript("window.callsUI?.stopTracks();window.callsUI?.hangup();", null)
        session.report("cancel")
        ui.postDelayed({ session.close() }, 6500L)
    }

    override fun onStart() {
        super.onStart()
        visible = true
    }

    override fun onStop() {
        visible = false
        call?.let {
            if (!messages.cancelling && !it.diagnostic) it.report("cancel")
            it.close()
        }
        super.onStop()
    }

    override fun onDestroy() {
        call?.close()
        super.onDestroy()
    }

    internal fun dispose() {
        call = null
        messages.stop()
        ui.removeCallbacksAndMessages(null)
        loader?.interrupt()
        loader = null
        pending?.deny()
        pending = null
        web?.let { view ->
            view.removeJavascriptInterface("MaximNative")
            view.stopLoading()
            (view.parent as? ViewGroup)?.removeView(view)
            view.destroy()
        }
        web = null
        if (!isFinishing && !isDestroyed) finish()
    }

    companion object {
        private const val MAX_MESSAGE = 1048576
        private const val MEDIA_PERMISSIONS = 741
        private val BACKGROUND = Color.rgb(16, 23, 34)
    }
}
