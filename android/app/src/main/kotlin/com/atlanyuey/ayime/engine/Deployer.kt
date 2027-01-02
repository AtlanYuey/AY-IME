package com.atlanyuey.ayime.engine

import android.content.Context
import com.atlanyuey.ayime.Settings
import java.io.IOException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Compiles whenever that is necessary: at the first start, after an update, for a setting, for new words. */
object Deployer {
    sealed interface State {
        data object Idle : State
        data class Working(val isFirst: Boolean) : State
        data class Failed(val why: String) : State
    }

    private val now = MutableStateFlow<State>(State.Idle)
    val state: StateFlow<State> get() = now
    private lateinit var context: Context
    private lateinit var scope: CoroutineScope
    private var work: Job? = null
    private var again = false
    private var anew = false

    /** [scope] is on the main thread, where everything here is called. */
    @OptIn(FlowPreview::class)
    fun init(context: Context, scope: CoroutineScope) {
        this.context = context.applicationContext
        this.scope = scope
        scope.launch { Settings.flow.debounce(700).collect { ensure() } }
    }

    /** Compiles if what was compiled is not what the settings and the package ask for. */
    fun ensure() {
        if (work?.isActive == true) return
        work = scope.launch {
            if (withContext(Dispatchers.IO) { Builder.isNeeded(context, Settings.now) }) compile(false)
            goOn()
        }
    }

    /** Compiles in any case: there are new words, or ([fromScratch]) the user wants everything anew. */
    fun run(fromScratch: Boolean = false) {
        if (work?.isActive == true) {
            again = true
            anew = anew || fromScratch
            return
        }
        work = scope.launch {
            compile(fromScratch)
            goOn()
        }
    }

    private suspend fun compile(fromScratch: Boolean) {
        now.value = State.Working(EngineState.load().deployed == 0L)
        now.value = try {
            val outcome = Builder.run(context, Settings.now, fromScratch)
            if (outcome.ok) State.Idle else State.Failed(outcome.problem ?: "没有编译成功")
        } catch (e: IOException) {
            State.Failed("没有编译成功：${e.message}")
        }
    }

    /** What was asked for meanwhile, and settings that were changed meanwhile. */
    private suspend fun goOn() {
        while (again || (now.value == State.Idle && withContext(Dispatchers.IO) { Builder.isNeeded(context, Settings.now) })) {
            val fromScratch = anew
            again = false
            anew = false
            compile(fromScratch)
        }
    }
}
