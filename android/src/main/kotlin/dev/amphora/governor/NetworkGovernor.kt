package dev.amphora.governor

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * Network state as a policy input, not an error source.
 *
 * The critical behaviour: a Wi-Fi → cellular handover kills the in-flight socket. That is a
 * TRANSIENT transport error followed by HEAD-and-resume, never a job failure. Treating it as a
 * failure is the bug that made the original AWS-SDK implementation feel broken on trains.
 */
class NetworkGovernor(context: Context) {

    private val cm = context.getSystemService(ConnectivityManager::class.java)

    private val _status = MutableStateFlow(NetworkStatus.UNAVAILABLE)

    /** To hear of a change by. It lags what it reports, so a decision asks [current] instead. */
    val status: StateFlow<NetworkStatus> = _status

    /** Of the network the system would use, not of every one it has: cellular stays up beside Wi-Fi. */
    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            // Follows every new default network, and also fires on metered↔unmetered flips (including
            // TEMPORARILY_NOT_METERED) without the network going away, so policy must be re-evaluated here too.
            _status.value = classify(caps)
        }

        /** Not called when another network takes over. */
        override fun onLost(network: Network) {
            _status.value = NetworkStatus.UNAVAILABLE
        }
    }

    fun start() {
        _status.value = current()
        cm.registerDefaultNetworkCallback(callback)
    }

    /** The network in use right now. */
    fun current(): NetworkStatus = classify(cm.activeNetwork?.let(cm::getNetworkCapabilities))

    fun stop() = cm.unregisterNetworkCallback(callback)

    private fun classify(caps: NetworkCapabilities?): NetworkStatus = when {
        caps == null || !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) ->
            NetworkStatus.UNAVAILABLE
        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) ||
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_TEMPORARILY_NOT_METERED) ->
            NetworkStatus.UNMETERED
        else -> NetworkStatus.METERED
    }
}

enum class NetworkStatus { UNAVAILABLE, METERED, UNMETERED }
enum class NetworkPolicy {
    ANY, UNMETERED_ONLY;

    fun permits(status: NetworkStatus): Boolean =
        if (this == UNMETERED_ONLY) status == NetworkStatus.UNMETERED else status != NetworkStatus.UNAVAILABLE
}
