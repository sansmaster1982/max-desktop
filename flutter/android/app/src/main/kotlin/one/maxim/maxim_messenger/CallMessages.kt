package one.maxim.maxim_messenger

import org.json.JSONObject
import java.net.URI

/** The offline check cannot request credentials. An explicit access check
 * can request one call token, but cannot place or join calls. UI thread only. */
internal class CallMessages(private val call: CallWindow) {
    private val pending = mutableMapOf<String, String>()
    private var generation = 0L
    private var checking = false
    private var accessRequested = false
    private var accessReplied = false
    var ready = false
        private set
    var canCapture = false
        private set
    var cancelling = false
        private set

    fun stop() {
        canCapture = false
        cancelling = true
    }

    private fun JSONObject.only(vararg fields: String) = keys().asSequence().all { it in fields }

    private fun validConfig(config: JSONObject): Boolean {
        if (!config.only("appVersion", "apiBaseUrl", "apiKey", "domain", "fastHangup")) return false
        if (call.accessCheck) return CallOrigins.forConfig(config.getString("apiBaseUrl")) == call.accessOrigin
        val url = URI(config.getString("apiBaseUrl"))
        return url.scheme == "https" && url.host != null && url.userInfo == null &&
            url.query == null && url.fragment == null
    }

    fun receive(text: String) {
        val obj = JSONObject(text)
        when (obj.opt("type")) {
            "report" -> {
                val name = obj.opt("name") as? String ?: return
                when {
                    name == "ready" && !ready -> ready = true
                    !ready -> return
                    call.accessCheck -> {
                        if (cancelling || name !in ACCESS_REPORTS) return
                        if (name == "access_ready" && !accessReplied) return
                    }
                    name !in REPORTS && (call.check || name !in AUTH_STAGES) -> return
                }
                if (name == "ended" || name == "error" || name == "cancel" || name == "access_ready") stop()
                call.report(name)
            }
            "checked" -> {
                if (call.check && checking && obj.opt("ok") is Boolean) {
                    checking = false
                    call.message(JSONObject().put("type", "checked").put("ok", obj.getBoolean("ok")).toString())
                }
            }
            "rpc" -> {
                if (call.check || !ready || generation < 1 || obj.optLong("generation") != generation) return
                val op = obj.getString("op")
                if (call.accessCheck && (op != "call_token" || accessRequested ||
                        !obj.only("type", "op", "id", "payload", "generation"))) return
                if (op !in OPERATIONS || (cancelling && op != "fast_hangup")) return
                val id = obj.getString("id")
                if (id.length !in 1..18 || id.any { it !in '0'..'9' } || id in pending || pending.size >= 8) return
                val payload = obj.getString("payload")
                if (op == "call_token" && payload != "{}") return
                if (call.accessCheck) accessRequested = true
                pending[id] = op
                call.message(JSONObject().put("type", "rpc").put("id", id).put("op", op)
                    .put("generation", generation).put("payload", payload).toString())
            }
        }
    }

    fun allow(obj: JSONObject): Boolean {
        if (!ready || (call.accessCheck && cancelling)) return false
        if (call.check) {
            if (checking || obj.opt("type") != "check" || obj.length() != 1) return false
            checking = true
            return true
        }
        if (obj.opt("type") == "reply") {
            if (!obj.only("type", "id", "raw")) return false
            val id = obj.getString("id")
            val op = pending[id] ?: return false
            val reply = JSONObject(obj.getString("raw"))
            if (!reply.only("ok", "result") || reply.opt("ok") !is Boolean) return false
            if (reply.getBoolean("ok")) {
                val result = reply.getJSONObject("result")
                val allowed = when (op) {
                    "call_token" -> result.only("token", "lifetimeTs", "refreshTs")
                    "fast_start" -> result.only("internalCallerParams", "rejectedParticipants")
                    "fast_join" -> result.only("internalCallerParams", "conversationId")
                    "fast_hangup" -> result.only("success")
                    else -> false
                }
                if (!allowed) return false
                if (call.accessCheck) {
                    if (op != "call_token" || (result.opt("token") as? String).isNullOrBlank()) return false
                    accessReplied = true
                }
            } else if (!reply.isNull("result")) return false
            pending.remove(id)
            return true
        }
        if (obj.opt("type") != "command" || !obj.only("type", "method", "args")) return false
        val args = obj.getJSONArray("args")
        if (call.accessCheck) {
            if (obj.opt("method") != "checkAccess" || generation != 0L ||
                args.length() != 1 || !validConfig(args.getJSONObject(0))) return false
            generation = 1L
            return true
        }
        return when (obj.getString("method")) {
            "stopTracks", "hangup" -> {
                if (args.length() != 0) return false
                stop()
                true
            }
            "audio", "video" -> canCapture && args.length() == 1 && args.opt(0) is Boolean &&
                (call.video || obj.getString("method") == "audio")
            "launch" -> {
                if (generation != 0L || cancelling || args.length() != 2) return false
                val intent = args.getJSONObject(0)
                val config = args.getJSONObject(1)
                if (!intent.only("generation", "mode", "contactId", "conversationId", "vcp", "accept",
                        "joinLink", "isVideo", "title") || intent.opt("isVideo") != call.video ||
                    intent.optString("mode") !in setOf("outgoing", "join", "incoming") ||
                    intent.optLong("generation") < 1 ||
                    !validConfig(config)) return false
                generation = intent.getLong("generation")
                canCapture = intent.opt("mode") != "incoming" || intent.opt("accept") == true
                true
            }
            else -> false
        }
    }

    companion object {
        private val OPERATIONS = setOf("call_token", "fast_start", "fast_join", "fast_hangup")
        private val AUTH_STAGES = setOf(
            "stage_token", "stage_auth_timeout", "stage_auth_network", "stage_auth_denied",
            "stage_auth_server", "stage_auth_sdk", "stage_auth_limit"
        )
        private val ACCESS_REPORTS = AUTH_STAGES + setOf(
            "access_ready", "stage_startup", "stage_assets", "stage_authorize", "error", "cancel"
        )
        private val REPORTS = setOf(
            "ringing", "active", "ended", "error", "permissions", "device_change",
            "stage_assets", "stage_startup", "stage_authorize", "stage_call", "stage_permissions",
            "stage_media", "audio_on", "audio_off", "video_on", "video_off", "cancel"
        )
    }
}
