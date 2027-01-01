package com.atlanyuey.ayime.ai

import com.atlanyuey.ayime.sync.Sync
import com.atlanyuey.ayime.sync.SyncError

/** Translates with the service in use, or with [service]: here, or on a computer of the group. */
object Ai {
    suspend fun translate(text: String): String = translate(text, null)

    suspend fun translate(text: String, service: String?): String {
        val data = AiStore.now
        val id = service ?: data.activeId ?: throw AiFailure("还没有添加 AI 服务")
        val known = if (id == AiData.CHATGPT) null else data.service(id) ?: throw AiFailure("还没有添加 AI 服务")
        // 127.0.0.1 is the computer, not this phone.
        if (known != null && !AiUrl.isLoopback(known.url)) return AiClient.translate(text, known, data.prefs.target)
        return try {
            Sync.node.translate(text, id, data.prefs.target, needsAccount = known == null)
        } catch (_: SyncError.NotPaired) {
            throw AiFailure("这个服务在电脑上，请先在「设备互联」里添加电脑")
        } catch (_: SyncError.Unreachable) {
            throw AiFailure("连不上电脑，它要开机并和这台设备在同一个网络里")
        } catch (e: SyncError) {
            throw AiFailure(e.message.orEmpty())
        }
    }
}
