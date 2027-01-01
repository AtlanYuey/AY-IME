package com.atlanyuey.ayime

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.Folders
import com.atlanyuey.ayime.engine.writeWhole
import com.atlanyuey.ayime.sync.KeyPlace
import com.atlanyuey.ayime.sync.SettingsPlace
import com.atlanyuey.ayime.sync.json
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.encodeToString

/** settings.json, for the keyboard and the app: they are one process. */
object Settings : SettingsPlace {
    private val state by lazy { MutableStateFlow(load()) }
    val flow: StateFlow<AYSettings> by lazy { state.asStateFlow() }
    override val now: AYSettings get() = state.value

    /** When the file was last written. */
    override val written: Long get() = Folders.settings.lastModified()

    private fun load(): AYSettings = runCatching { AYSettings.parse(Folders.settings.readText()) }.getOrDefault(AYSettings())

    @Synchronized
    override fun change(body: (AYSettings) -> AYSettings): AYSettings {
        val new = body(now).sanitized()
        if (new != now) {
            runCatching { Folders.settings.writeWhole(json.encodeToString(new).encodeToByteArray()) }
            state.value = new
        }
        return new
    }
}

/**
 * A file with keys and passwords. It is encrypted with a key that never leaves the security chip of the
 * phone, and it is in no backup.
 */
class SecretFile(name: String) : KeyPlace {
    private val file = File(Folders.root, "$name.secret")

    override fun read(): ByteArray? = runCatching {
        val b = file.readBytes()
        if (b[0] == PLAIN) return b.copyOfRange(1, b.size)
        val cipher = Cipher.getInstance(KIND)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, b, 1, 12))
        cipher.doFinal(b, 13, b.size - 13)
    }.getOrNull()

    override fun write(data: ByteArray) {
        val sealed = runCatching {
            val cipher = Cipher.getInstance(KIND)
            cipher.init(Cipher.ENCRYPT_MODE, key())
            byteArrayOf(SEALED) + cipher.iv + cipher.doFinal(data)
        }.getOrElse { byteArrayOf(PLAIN) + data }   // phones with a broken key store; the folder is private
        runCatching { file.writeWhole(sealed) }
    }

    override fun delete() {
        file.delete()
    }

    private companion object {
        const val KIND = "AES/GCM/NoPadding"
        const val ALIAS = "ayime"
        const val SEALED: Byte = 1
        const val PLAIN: Byte = 0

        @Synchronized
        fun key(): SecretKey {
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
            val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build()
            return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
                init(spec)
                generateKey()
            }
        }
    }
}
