package com.atlanyuey.ayime.sync

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.provider.Settings.Global
import com.atlanyuey.ayime.SecretFile
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.ai.AiStore
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.Engine
import com.atlanyuey.ayime.engine.Folders
import java.io.File
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.Executors
import kotlin.coroutines.resume
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext

/** This device as a member of its group: one node for the keyboard and the app. Main thread only. */
object Sync : SyncHome {
    /** Who wants the connections. */
    enum class Need {
        KEYBOARD, APP,

        /** The screen is on, and this is the keyboard in use: what is copied anywhere is here at once. iOS
         *  has nothing like it. */
        SCREEN,
    }

    private lateinit var context: Context
    private lateinit var scope: CoroutineScope
    lateinit var store: SyncStore
        private set
    lateinit var clouds: CloudStore
        private set
    override lateinit var setup: Setup
        private set
    lateinit var node: SyncNode
        private set
    override val files by lazy { SnapshotFiles(Folders.rimeUser) }

    /** Counts what the node tells, for who shows it. */
    private val told = MutableStateFlow(0)
    val changes: StateFlow<Int> get() = told

    private val needs = HashSet<Need>()
    private var ending: Job? = null
    private var telling: Job? = null

    fun init(context: Context, scope: CoroutineScope) {
        this.context = context.applicationContext
        this.scope = scope
        store = SyncStore(File(Folders.root, "sync.json"), SecretFile("device"), name(context), kind(context))
        clouds = CloudStore(SecretFile("cloud"), Folders.cloud)
        setup = Setup(Settings, AiStore, clouds, store, File(Folders.root, "settings-log.json"), kind(context))
        node = SyncNode(store, this, scope)
        node.onChange = { told.value++ }
        scope.launch { Settings.flow.drop(1).collect { restart(); tellSoon() } }
        scope.launch { AiStore.flow.drop(1).collect { tellSoon() } }
        scope.launch { clouds.flow.drop(1).collect { tellSoon() } }
        scope.launch { store.flow.map { it.group.isEmpty }.distinctUntilChanged().drop(1).collect { follow() } }
        scope.launch(Dispatchers.IO) { store.identity() }
        watchNetworks()
    }

    private fun kind(context: Context) = if (context.resources.configuration.smallestScreenWidthDp >= 600) "pad" else "phone"

    /** What the user called the device in the settings of Android, or else its model. */
    fun name(context: Context): String =
        runCatching { Global.getString(context.contentResolver, Global.DEVICE_NAME) }.getOrNull()?.trim()?.takeIf { it.isNotEmpty() }
            ?: Build.MODEL.let { if (it.startsWith(Build.MANUFACTURER, true)) it else "${Build.MANUFACTURER.replaceFirstChar(Char::uppercase)} $it" }

    // ---- lifetime

    fun need(who: Need, now: Boolean) {
        if (if (now) needs.add(who) else needs.remove(who)) follow()
    }

    /** Without other devices nothing has to be there when nobody looks. */
    private val isNeeded: Boolean get() = needs.any { it != Need.SCREEN || !store.group.isEmpty }

    private fun follow() {
        ending?.cancel()
        if (isNeeded) return restart()
        ending = scope.launch {
            delay(3000)   // the keyboard may only go from one text field to the next
            node.stop()
        }
    }

    private fun restart() {
        val wanted = Settings.now.sync
        if (!(wanted.enabled && wanted.ai) && AiStore.now.account) setAccount(false)
        if (isNeeded) node.start(wanted)
    }

    /** What was changed goes to the other devices a moment after the last touch. What just came from one of
     *  them is no news to it, and it says so at once. */
    private fun tellSoon() {
        telling?.cancel()
        telling = scope.launch {
            delay(1200)
            val version = withContext(Dispatchers.Default) { Setup.mark(setup.told(AYSettings.Sync())) }
            if (version == lastTold) return@launch
            lastTold = version
            node.push(setup = true)
        }
    }
    private var lastTold = ""

    // ---- SyncHome

    override fun <T> clips(body: (ClipLog) -> T): T = Clips.update(body)
    override fun take(clips: List<Clip>): Boolean = Clips.take(clips, store.me)
    override fun setAccount(any: Boolean) {
        AiStore.change { data, _ -> data.copy(account = any) }
    }

    override val canMerge: Boolean get() = Engine.isReady || Engine.isSwitching

    /** In a pause, see [Engine.mergeWhenIdle]. */
    override suspend fun mergeWords(): Boolean {
        var merged = emptyList<File>()
        withContext(Dispatchers.IO) { files.wake() }
        val ok = Engine.mergeWhenIdle(
            before = {
                files.beforeMerge()
                merged = files.others()
            },
            after = files::afterMerge,
        )
        // They are in the dictionary now; merging them every time again would only take time.
        if (ok) withContext(Dispatchers.IO) { merged.forEach { it.deleteRecursively() } }
        return ok
    }

    // ---- the network

    private val connectivity by lazy { context.getSystemService(ConnectivityManager::class.java) }
    private val discovery by lazy { context.getSystemService(NsdManager::class.java) }
    private val locals = LinkedHashSet<Network>()

    private fun watchNetworks() {
        for (kind in listOf(NetworkCapabilities.TRANSPORT_WIFI, NetworkCapabilities.TRANSPORT_ETHERNET)) {
            val request = NetworkRequest.Builder().addTransportType(kind).removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
            runCatching {
                connectivity.registerNetworkCallback(request, object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) { scope.launch { locals += network; node.connect(again = true) } }
                    override fun onLost(network: Network) { scope.launch { locals -= network } }
                })
            }
        }
    }

    /** Bound to the Wi-Fi a connection does not go through a VPN or proxy app; the other way is for the
     *  personal hotspot and cables. */
    override val routes: List<() -> Socket> get() = locals.map { n -> { n.socketFactory.createSocket() } } + listOf(::Socket)

    /** Android 17 asks the user before an app talks to devices in the same network. */
    val isAllowed: Boolean
        get() = Build.VERSION.SDK_INT < 37 || context.checkSelfPermission(Manifest.permission.ACCESS_LOCAL_NETWORK) == PackageManager.PERMISSION_GRANTED

    private val background = Executors.newSingleThreadExecutor { Thread(it, "nsd").apply { isDaemon = true } }

    private fun address(info: NsdServiceInfo): InetSocketAddress? {
        @Suppress("DEPRECATION")
        val hosts = if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)
        return hosts.filterIsInstance<Inet4Address>().firstOrNull()?.let { InetSocketAddress(it, info.port) }
    }

    override suspend fun find(service: String): InetSocketAddress? {
        val wanted = NsdServiceInfo().apply {
            serviceName = service
            serviceType = TYPE
        }
        return if (Build.VERSION.SDK_INT >= 34) suspendCancellableCoroutine { waiting ->
            var registered = false
            val callback = object : NsdManager.ServiceInfoCallback {
                override fun onServiceInfoCallbackRegistrationFailed(error: Int) { if (waiting.isActive) waiting.resume(null) }
                override fun onServiceUpdated(info: NsdServiceInfo) {
                    val found = address(info) ?: return
                    if (waiting.isActive) waiting.resume(found)
                    end()
                }
                override fun onServiceLost() {}
                override fun onServiceInfoCallbackUnregistered() {}
                @Synchronized fun end() {
                    if (registered) runCatching { discovery.unregisterServiceInfoCallback(this) }
                    registered = false
                }
            }
            registered = true
            runCatching { discovery.registerServiceInfoCallback(wanted, background, callback) }.onFailure {
                registered = false
                if (waiting.isActive) waiting.resume(null)
            }
            waiting.invokeOnCancellation { callback.end() }
        } else suspendCancellableCoroutine { waiting ->
            @Suppress("DEPRECATION")
            runCatching {
                discovery.resolveService(wanted, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, error: Int) { if (waiting.isActive) waiting.resume(null) }
                    override fun onServiceResolved(info: NsdServiceInfo) { if (waiting.isActive) waiting.resume(address(info)) }
                })
            }.onFailure { if (waiting.isActive) waiting.resume(null) }
        }
    }

    private var announced: NsdManager.RegistrationListener? = null

    override fun announce(service: String, port: Int) {
        announced?.let { runCatching { discovery.unregisterService(it) } }
        announced = null
        if (port == 0) return
        val info = NsdServiceInfo().apply {
            serviceName = service
            serviceType = TYPE
            this.port = port
        }
        val listener = object : NsdManager.RegistrationListener {
            override fun onRegistrationFailed(info: NsdServiceInfo, error: Int) {}
            override fun onUnregistrationFailed(info: NsdServiceInfo, error: Int) {}
            override fun onServiceRegistered(info: NsdServiceInfo) {}
            override fun onServiceUnregistered(info: NsdServiceInfo) {}
        }
        runCatching { discovery.registerService(info, NsdManager.PROTOCOL_DNS_SD, listener) }.onSuccess { announced = listener }
    }

    private const val TYPE = "_ayime._tcp"
}
