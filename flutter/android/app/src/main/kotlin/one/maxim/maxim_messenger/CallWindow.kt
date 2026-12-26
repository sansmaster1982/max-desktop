package one.maxim.maxim_messenger

import android.app.Activity
import android.content.Intent
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.UUID

/** Single, short-lived channel binding. The intent never contains a session or call data. */
internal class CallWindow private constructor(
    val channel: MethodChannel, val video: Boolean, val check: Boolean,
    val accessOrigin: String?, val title: String, val uiLanguage: String
) {
    val accessCheck get() = accessOrigin != null
    val diagnostic get() = check || accessCheck
    val id = UUID.randomUUID().toString()
    var activity: OrdinaryCallActivity? = null

    fun message(json: String) {
        if (current === this) channel.invokeMethod("message", json)
    }

    fun report(name: String) {
        message(JSONObject().put("type", "report").put("name", name).toString())
    }

    fun close() {
        if (current !== this) return
        current = null
        activity?.dispose()
        activity = null
        channel.invokeMethod("closed", null)
    }

    companion object {
        var current: CallWindow? = null
            private set

        fun open(owner: Activity, channel: MethodChannel, args: Any?): Boolean {
            if (current != null || owner.isFinishing || owner.isDestroyed || args !is Map<*, *>) return false
            val check = args["check"] as? Boolean ?: return false
            val video = args["video"] as? Boolean ?: return false
            val accessCheck = if (args.containsKey("accessCheck")) {
                args["accessCheck"] as? Boolean ?: return false
            } else false
            if (accessCheck && (check || video)) return false
            val accessOrigin = if (accessCheck) {
                CallOrigins.forConfig(args["apiBaseUrl"] as? String ?: return false) ?: return false
            } else {
                if (args.containsKey("apiBaseUrl")) return false
                null
            }
            val language = (args["uiLanguage"] as? String)
                ?.takeIf { it in setOf("ru", "en", "es", "pt", "fr", "uz", "be") } ?: "ru"
            val title = if (accessCheck) when (language) {
                "en" -> "Checking call access"
                "es" -> "Comprobando el acceso a las llamadas"
                "pt" -> "Verificando o acesso às chamadas"
                "fr" -> "Vérification de l’accès aux appels"
                "uz" -> "Qo‘ng‘iroq qilish ruxsati tekshirilmoqda"
                "be" -> "Праверка доступу да званкоў"
                else -> "Проверка доступа к звонкам"
            } else (args["title"] as? String).orEmpty().take(128)
            val call = CallWindow(channel, video, check, accessOrigin, title, language)
            current = call
            return try {
                owner.startActivity(Intent(owner, OrdinaryCallActivity::class.java).putExtra("instance", call.id))
                true
            } catch (_: RuntimeException) {
                current = null
                false
            }
        }
    }
}
