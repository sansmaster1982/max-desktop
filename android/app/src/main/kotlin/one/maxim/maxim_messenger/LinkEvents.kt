package one.maxim.maxim_messenger

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

/** Hints only. Never bind a socket, change networks, or expose network identifiers. */
internal class LinkEvents(context: Context, messenger: BinaryMessenger) : EventChannel.StreamHandler {
    private val manager = context.applicationContext.getSystemService(ConnectivityManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val channel = EventChannel(messenger, "maxim/network")
    private var current: ConnectivityManager.NetworkCallback? = null

    init { channel.setStreamHandler(this) }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        onCancel(null)
        if (manager == null || Build.VERSION.SDK_INT < 24) {
            events.endOfStream()
            return
        }
        val callback = object : ConnectivityManager.NetworkCallback() {
            private var active: Network? = null
            private var blocked = false
            private var validated: Boolean? = null

            private fun send(hint: String) {
                main.post { if (current === this) events.success(hint) }
            }

            override fun onAvailable(network: Network) {
                if (active == network) return
                active = network
                validated = null
                blocked = false
                send("available")
            }

            override fun onLost(network: Network) {
                if (active != network) return
                active = null
                send("lost")
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                if (active != network) return
                val next = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                if (!blocked && validated == false && next) send("available")
                validated = next
            }

            override fun onBlockedStatusChanged(network: Network, isBlocked: Boolean) {
                if (active != network || blocked == isBlocked) return
                blocked = isBlocked
                send(if (blocked) "blocked" else "available")
            }
        }
        current = callback
        try {
            manager.registerDefaultNetworkCallback(callback)
        } catch (_: RuntimeException) {
            current = null
            events.endOfStream() // Socket retry remains available on unsupported devices.
        }
    }

    override fun onCancel(arguments: Any?) {
        val previous = current ?: return
        current = null
        try {
            manager?.unregisterNetworkCallback(previous)
        } catch (_: RuntimeException) {
            // Already detached by Android.
        }
    }

    fun detach() {
        onCancel(null)
        channel.setStreamHandler(null)
    }
}
