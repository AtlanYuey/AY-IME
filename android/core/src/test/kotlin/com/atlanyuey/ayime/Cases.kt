package com.atlanyuey.ayime

import java.io.File
import org.junit.Assert.fail

/** The repository, whose cases all editions share, and the tables made by prepare-data.sh. */
object Cases {
    val repo = File(System.getProperty("repo")!!)
    private val tables = File(repo, "android/data/keyboard/Predict")
    fun table(name: String): File = File(tables, name)
    fun lines(path: String): List<String> = File(repo, path).readLines()
}

/** Goes through all of them before it fails, so one run tells everything that is wrong. */
class Checks {
    private val failed = ArrayList<String>()
    fun check(name: String, ok: Boolean, detail: () -> Any? = { "" }) {
        if (!ok) failed += "$name ${detail()}"
    }

    fun <T> same(name: String, wanted: T, got: T) = check(name, wanted == got) { "wanted <$wanted>, got <$got>" }

    companion object {
        fun checks(body: Checks.() -> Unit) {
            val all = Checks().apply(body)
            if (all.failed.isNotEmpty()) fail(all.failed.joinToString("\n"))
        }
    }
}
