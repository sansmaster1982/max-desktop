package one.maxim.maxim_messenger

import java.net.URI

/** Only a parsed HTTPS authority may become a CSP source. The SDK can add
 * query parameters to individual requests, never to the configured base. */
internal object CallOrigins {
    fun forConfig(address: String): String? = parse(address, allowQuery = false)
    fun forRequest(address: String): String? = parse(address, allowQuery = true)

    private fun parse(address: String, allowQuery: Boolean): String? {
        if (address.length !in 1..8192) return null
        val url = runCatching { URI(address) }.getOrNull() ?: return null
        val host = url.host ?: return null
        if (url.scheme != "https" || url.rawUserInfo != null || (!allowQuery && url.rawQuery != null) ||
            url.rawFragment != null || url.normalize() != url || host.length > 253 ||
            !host.matches(Regex("[a-zA-Z0-9.-]+")) || host.endsWith('.')) return null
        val port = url.port
        if (port != -1 && port !in 1..65535) return null
        if (url.rawAuthority != (if (port == -1) host else "$host:$port")) return null
        val suffix = if (port == -1 || port == 443) "" else ":$port"
        return "https://" + host.lowercase() + suffix
    }
}
