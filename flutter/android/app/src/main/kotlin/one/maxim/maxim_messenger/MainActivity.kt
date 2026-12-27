package one.maxim.maxim_messenger

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.ContactsContract
import android.provider.ContactsContract.CommonDataKinds.Phone
import android.provider.ContactsContract.PhoneLookup
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterFragmentActivity() {
    private var attachmentExport: AttachmentExport? = null
    private var attachmentActions: MethodChannel? = null
    private var incomingShare: IncomingShare? = null
    private var calls: MethodChannel? = null
    private var officialApp: MethodChannel? = null
    private var phonebook: MethodChannel? = null
    private var darkQrShare: MethodChannel? = null
    private var chatTextKey: MethodChannel? = null
    private var outgoingTextKey: MethodChannel? = null
    private var linkEvents: LinkEvents? = null
    private val alerts = LocalAlerts()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        linkEvents = LinkEvents(this, flutterEngine.dartExecutor.binaryMessenger)
        alerts.attach(this, flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        if (android.os.Build.VERSION.SDK_INT >= 26) {
            fun keyChannel(name: String) = MethodChannel(
                messenger, name, StandardMethodCodec.INSTANCE,
                messenger.makeBackgroundTaskQueue()
            ).also { channel ->
                channel.setMethodCallHandler { call, result ->
                    if (call.method != "deriveV1") {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                    val password = call.argument<ByteArray>("password")
                    val salt = call.argument<ByteArray>("salt")
                    if (password == null || salt == null) {
                        password?.fill(0)
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    val key = try {
                        ChatTextKey.derive(password, salt)
                    } catch (_: Exception) {
                        // Dart handles unsupported providers. Never log input.
                        null
                    }
                    try {
                        result.success(key)
                    } finally {
                        key?.fill(0)
                    }
                }
            }
            // Keep one serial queue per direction. Reading history must not
            // hold up a new message, even when many rows are visible.
            chatTextKey = keyChannel("maxim/chat_text_key")
            outgoingTextKey = keyChannel("maxim/outgoing_text_key")
        }
        attachmentExport = AttachmentExport(this, messenger)
        attachmentActions = MethodChannel(
            messenger, "maxim/attachment_actions", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                AttachmentActions.handle(this, call, result)
            }
        }
        incomingShare = IncomingShare(applicationContext, messenger)
        if ((intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0) {
            receiveShare(intent)
        }
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "maxim/demo_call", DemoCallViewFactory(messenger, lifecycle)
        )
        officialApp = MethodChannel(messenger, "one.maxim/official_app").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "openOfficialMax") {
                    result.success(call.arguments == null && openOfficialMax())
                } else if (call.method == "openMaxWeb") {
                    result.success(call.arguments == null && openMaxWeb())
                } else {
                    result.notImplemented()
                }
            }
        }
        darkQrShare = MethodChannel(messenger, "maxim/dark_qr_share").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "sharePng") {
                    DarkQrProvider.share(this, call.arguments as? ByteArray, result)
                } else {
                    result.notImplemented()
                }
            }
        }
        val app = applicationContext
        phonebook = MethodChannel(
            messenger, "maxim/phonebook", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method != "lookup") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val args = call.arguments as? Map<*, *>
                val query = (args?.get("query") as? String)?.trim().orEmpty()
                val phone = args?.get("phone") as? Boolean
                if (phone == null || query.isEmpty() ||
                    (phone && !query.matches(Regex("""\+[1-9][0-9]{7,14}"""))) ||
                    (!phone && query.none { it.isLetter() })
                ) {
                    result.error("invalid", "Укажите имя или полный номер.", null)
                    return@setMethodCallHandler
                }
                try {
                    if (app.checkSelfPermission(Manifest.permission.READ_CONTACTS) !=
                        PackageManager.PERMISSION_GRANTED
                    ) {
                        result.error("permission", "Нет доступа к контактам.", null)
                    } else {
                        result.success(lookupPhonebook(app, query, phone))
                    }
                } catch (_: SecurityException) {
                    result.error("permission", "Нет доступа к контактам.", null)
                } catch (_: Exception) {
                    // Provider exceptions can contain a URI with the search term.
                    result.error("unavailable", "Не удалось прочитать контакты.", null)
                }
            }
        }
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "maxim/ordinary_call")
        calls = channel
        channel.setMethodCallHandler { call, result ->
            val session = CallWindow.current?.takeIf { it.channel === channel }
            when (call.method) {
                "open" -> result.success(CallWindow.open(this, channel, call.arguments))
                "post" -> result.success(session?.activity?.post(call.arguments as? String) == true)
                "close" -> {
                    session?.close()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun openMaxWeb(): Boolean {
        if (isFinishing || isDestroyed) return false
        return try {
            // This is a separate browser session. Never attach the number or a redirect.
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://web.max.ru/"))
                .addCategory(Intent.CATEGORY_BROWSABLE))
            true
        } catch (_: android.content.ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    private fun openOfficialMax(): Boolean {
        if (isFinishing || isDestroyed) return false
        return try {
            val launch = packageManager.getLaunchIntentForPackage("ru.oneme.app") ?: return false
            startActivity(launch)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun receiveShare(source: Intent) {
        if (source.action != Intent.ACTION_SEND && source.action != Intent.ACTION_SEND_MULTIPLE) return
        incomingShare?.accept(source)
        setIntent(Intent(this, MainActivity::class.java).setAction(Intent.ACTION_MAIN))
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receiveShare(intent)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (attachmentExport?.onResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        attachmentExport?.detach()
        attachmentExport = null
        attachmentActions?.setMethodCallHandler(null)
        attachmentActions = null
        incomingShare?.detach()
        incomingShare = null
        officialApp?.setMethodCallHandler(null)
        officialApp = null
        darkQrShare?.setMethodCallHandler(null)
        darkQrShare = null
        chatTextKey?.setMethodCallHandler(null)
        chatTextKey = null
        outgoingTextKey?.setMethodCallHandler(null)
        outgoingTextKey = null
        phonebook?.setMethodCallHandler(null)
        phonebook = null
        alerts.detach()
        linkEvents?.detach()
        linkEvents = null
        calls?.let { channel ->
            CallWindow.current?.takeIf { it.channel === channel }?.close()
            channel.setMethodCallHandler(null)
        }
        calls = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}

private const val PHONEBOOK_LIMIT = 30

private fun lookupPhonebook(
    context: Context, query: String, phone: Boolean
): List<Map<String, String>> {
    val base = if (phone) PhoneLookup.CONTENT_FILTER_URI else Phone.CONTENT_FILTER_URI
    val uri = base.buildUpon().appendPath(query)
        .appendQueryParameter(ContactsContract.LIMIT_PARAM_KEY, PHONEBOOK_LIMIT.toString())
        .apply {
            if (!phone) appendQueryParameter(Phone.SEARCH_PHONE_NUMBER_KEY, "0")
        }.build()
    val columns = arrayOf(
        ContactsContract.Contacts.DISPLAY_NAME,
        if (phone) PhoneLookup.NUMBER else Phone.NUMBER
    )
    val matches = linkedSetOf<Map<String, String>>()
    val cursor = context.contentResolver.query(uri, columns, null, null, null)
        ?: throw IllegalStateException()
    cursor.use {
        // Not every contacts provider honors the limit URI parameter.
        var read = 0
        while (read < PHONEBOOK_LIMIT && it.moveToNext()) {
            read++
            val number = it.getString(1)?.trim().orEmpty()
            if (number.isEmpty() || (phone && !samePhone(query, number))) continue
            val name = it.getString(0)?.trim().orEmpty()
            matches.add(mapOf("name" to name, "number" to number))
        }
    }
    return matches.toList()
}

// Some providers match only trailing digits. Do not return a different subscriber.
private fun samePhone(query: String, number: String): Boolean {
    val digits = number.filter { it in '0'..'9' }
    if (digits == query.drop(1)) return true
    if (!query.startsWith("+7") || query.length != 12 || number.contains('+')) return false
    val local = query.drop(2)
    return digits == local || digits == "8$local"
}
