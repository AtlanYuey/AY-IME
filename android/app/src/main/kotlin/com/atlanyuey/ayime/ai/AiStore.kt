package com.atlanyuey.ayime.ai

import android.content.Context
import com.atlanyuey.ayime.SecretFile
import com.atlanyuey.ayime.sync.AiPlace
import com.atlanyuey.ayime.sync.parseObject
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** The services and their keys. */
object AiStore : AiPlace {
    private val file by lazy { SecretFile("ai") }
    private val state by lazy { MutableStateFlow(file.read()?.let(::parseObject)?.let(AiData::from) ?: AiData()) }
    val flow: StateFlow<AiData> by lazy { state.asStateFlow() }
    override val now: AiData get() = state.value

    lateinit var catalog: AiCatalog
        private set

    fun init(context: Context) {
        catalog = AiCatalog.parse(runCatching { context.assets.open("ai/catalog.json").use { it.readBytes().decodeToString() } }.getOrDefault(""))
    }

    @Synchronized
    override fun change(body: (AiData, Long) -> AiData): AiData {
        val time = System.currentTimeMillis()
        val new = body(now, time)
        if (new != now) {
            val kept = new.withoutOldMarkers(time)
            file.write(kept.toJson().toString().encodeToByteArray())
            state.value = kept
        }
        return now
    }
}
