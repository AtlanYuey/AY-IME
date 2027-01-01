package com.atlanyuey.ayime

import android.app.Application
import android.os.Build
import com.atlanyuey.ayime.ai.AiStore
import com.atlanyuey.ayime.cloud.Cloud
import com.atlanyuey.ayime.engine.DataInstaller
import com.atlanyuey.ayime.engine.Deployer
import com.atlanyuey.ayime.engine.Folders
import com.atlanyuey.ayime.engine.WordsUpdater
import com.atlanyuey.ayime.keyboard.Fonts
import com.atlanyuey.ayime.keyboard.KeyboardSync
import com.atlanyuey.ayime.sync.Clips
import com.atlanyuey.ayime.sync.Sync
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.launch

/** The keyboard and the app live in one process; a second one only compiles (BuildService). */
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        if (process().endsWith(":build")) return
        val scope = MainScope()
        Folders.init(this)
        Fonts.init(this)
        AiStore.init(this)
        Clips.init(this)
        Sync.init(this, scope)
        KeyboardSync.init(scope)
        Cloud.init(this, scope)
        DataInstaller.linkGrammar(this)
        Deployer.init(this, scope)
        scope.launch(Dispatchers.IO) {
            WordsUpdater.schedule(this@App)
            if (WordsUpdater.isDue) WordsUpdater.update(this@App, asked = false)
        }
    }

    private fun process(): String = if (Build.VERSION.SDK_INT >= 28) getProcessName() else
        runCatching { File("/proc/self/cmdline").readText().trim('\u0000') }.getOrDefault("")
}
