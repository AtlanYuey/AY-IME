package com.atlanyuey.ayime.ui

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.runtime.toMutableStateList
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation3.runtime.NavEntry
import androidx.navigation3.ui.NavDisplay
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.ai.AiStore
import com.atlanyuey.ayime.cloud.Cloud
import com.atlanyuey.ayime.engine.WordsUpdater
import com.atlanyuey.ayime.sync.Sync
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/** The pages of the app. */
@Serializable
sealed interface Place {
    @Serializable data object Home : Place
    @Serializable data object Guide : Place
    @Serializable data object Look : Place
    @Serializable data object FontList : Place
    @Serializable data object Typing : Place
    @Serializable data object Feel : Place
    @Serializable data object Ai : Place
    @Serializable data object Language : Place
    @Serializable data object Providers : Place
    @Serializable data class Service(val provider: String, val id: String?) : Place
    @Serializable data object Devices : Place
    @Serializable data class Device(val id: String) : Place
    @Serializable data object AddDevice : Place
    @Serializable data object Scan : Place
    @Serializable data object Clouds : Place
    @Serializable data object WebDav : Place
    @Serializable data class Storage(val slot: String) : Place
    @Serializable data object Words : Place
    @Serializable data object About : Place
    @Serializable data class Legal(val title: String, val file: String) : Place
}

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) intent?.data?.let(Desk::open)
        setContent {
            val settings by Settings.flow.collectAsStateWithLifecycle()
            Theme(settings.appearance.accent) { Pages() }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        intent.data?.let(Desk::open)
    }

    override fun onStart() {
        super.onStart()
        Sync.need(Sync.Need.APP, true)
        Cloud.tellSetup()
        if (WordsUpdater.isDue) Desk.scope.launch { WordsUpdater.update(applicationContext, asked = false) }
    }

    override fun onStop() {
        Sync.need(Sync.Need.APP, false)
        super.onStop()
    }
}

private val saver = listSaver<SnapshotStateList<Place>, String>(
    save = { all -> all.map { Json.encodeToString(Place.serializer(), it) } },
    restore = { all -> all.map { Json.decodeFromString(Place.serializer(), it) }.toMutableStateList() },
)

@Composable
private fun Pages() {
    val stack = rememberSaveable(saver = saver) { mutableListOf<Place>(Place.Home).toMutableStateList() }
    val go: (Place) -> Unit = remember { { place -> if (stack.lastOrNull() != place) stack += place } }

    NavDisplay(stack, onBack = { if (stack.size > 1) stack.removeAt(stack.lastIndex) }) { place ->
        NavEntry(place) {
            // A page that is on its way out must not take another one with it.
            val back = { if (stack.size > 1 && stack.last() == place) stack.removeAt(stack.lastIndex) }
            Show(place, { back() }, go) { stack.removeAll { it is Place.Service || it == Place.Providers } }
        }
    }
    val asked by Desk.place.collectAsStateWithLifecycle()
    LaunchedEffect(asked) {
        val place = asked ?: return@LaunchedEffect
        Desk.place.value = null
        if (stack.lastOrNull() == place) return@LaunchedEffect
        stack.removeRange(1, stack.size)
        stack += place
    }
    val link by Desk.link.collectAsStateWithLifecycle()
    link?.let { PairingSheet(it) }
    val cloud by Desk.cloud.collectAsStateWithLifecycle()
    cloud.pending?.let { PasswordSheet(it) }
}

@Composable
private fun Show(place: Place, back: () -> Unit, go: (Place) -> Unit, leaveServices: () -> Unit) = when (place) {
    Place.Home -> HomePage(go)
    Place.Guide -> GuidePage(back)
    Place.Look -> LookPage(back, go)
    Place.FontList -> FontPage(back)
    Place.Typing -> TypingPage(back)
    Place.Feel -> FeelPage(back)
    Place.Ai -> AiPage(back, go)
    Place.Language -> LanguagePage(back)
    Place.Providers -> ProvidersPage(back, go)
    is Place.Service -> ServicePage(AiStore.catalog.provider(place.provider), remember { place.id?.let { AiStore.now.service(it) } }, back, leaveServices)
    Place.Devices -> DevicesPage(back, go)
    is Place.Device -> DevicePage(place.id, back)
    Place.AddDevice -> AddDevicePage(back, go)
    Place.Scan -> ScanPage(back)
    Place.Clouds -> CloudsPage(back, go)
    Place.WebDav -> WebDavPage(back)
    is Place.Storage -> StoragePage(place.slot, back)
    Place.Words -> WordsPage(back)
    Place.About -> AboutPage(back, go)
    is Place.Legal -> LegalPage(place.title, place.file, back)
}
