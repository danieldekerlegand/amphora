package dev.amphora.governor

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.receiveAsFlow

/**
 * Network state as a policy input, not an error source.
 *
 * The critical behaviour: a Wi-Fi → cellular handover kills the in-flight socket. That is a
 * TRANSIENT transport error followed by HEAD-and-resume, never a job failure. Treating it as a
 * failure is the bug that made the original AWS-SDK implementation feel broken on trains.
 */
class NetworkGovernor(context: Context) {

    private val cm = context.getSystemService(ConnectivityManager::class.java)

    @Volatile private var last = NetworkStatus.UNAVAILABLE

    private val signal = Channel<Unit>(Channel.CONFLATED)

    /** Something about the network changed: ask [current] what. For one listener. */
    val changes: Flow<Unit> = signal.receiveAsFlow()

    /** Of the network the system would use, not of every one it has: cellular stays up beside Wi-Fi. */
    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            // Follows every new default network, and also fires on metered↔unmetered flips (including
            // TEMPORARILY_NOT_METERED) without the network going away, so policy must be re-evaluated here too.
            last = classify(caps)
            signal.trySend(Unit)
        }

        /** Data Saver or Doze took the network from this app alone, or gave it back. No other call tells. */
        override fun onBlockedStatusChanged(network: Network, blocked: Boolean) { signal.trySend(Unit) }

        /** Not called when another network takes over. */
        override fun onLost(network: Network) {
            last = NetworkStatus.UNAVAILABLE
            signal.trySend(Unit)
        }
    }

    fun start() {
        cm.registerDefaultNetworkCallback(callback)
        signal.trySend(Unit)
    }

    /** The network this app may use right now: none while the system keeps it from one, as Data Saver does. */
    fun current(): NetworkStatus = try {
        classify(cm.activeNetwork?.let(cm::getNetworkCapabilities)).also { last = it }
    } catch (refused: SecurityException) {
        // Android 11 can throw this for no reason (issue 163342798). What was heard last is the next best.
        last
    }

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
