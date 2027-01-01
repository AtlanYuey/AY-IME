package com.atlanyuey.ayime.sync

import kotlinx.serialization.Serializable

/** A copied text. */
@Serializable
data class Clip(
    /** From the text, so the same text is the same item everywhere. */
    val id: String,
    val text: String,
    val time: Long,
    /** Device it was copied on; "" before there was a group. */
    val from: String,
    /** May go to other devices. */
    val shared: Boolean = true,
    /** Only known to have been copied after this time. */
    val since: Long? = null,
)

/** The texts copied on all devices of the group; the same rules as ios/Shared/Sync/Group.swift. */
@Serializable
class ClipLog {
    /** Newest first. */
    var items: List<Clip> = emptyList()
        private set

    /** Deleted here, or too large: not to be sent again. */
    private var hidden: Map<String, Long> = emptyMap()

    /** When something was last put on the clipboard of this device. */
    private var boardTime: Long = 0

    /** When the clipboard was last looked at. */
    var looked: Long = 0

    /** Items up to here were used or waved away. */
    private var handled: Long = 0
    private var offered: String? = null
    private var offeredAt: Long = 0

    /** A time for something that happens now: later than everything known, also when a clock is wrong. */
    fun next(now: Long): Long = maxOf(now, (items.firstOrNull()?.time ?: 0) + 1)

    // ---- here

    /** Something was copied on this device. [since]: some time after that, if it is not known when. */
    fun copied(id: String, text: String, by: String, shared: Boolean, now: Long, since: Long? = null) {
        val first = items.firstOrNull()
        if (first != null && first.id == id && first.time >= boardTime && (first.from != by || now - first.time < 2000)) {
            boardTime = first.time   // it came from another device, or programs that copy twice
            return
        }
        boardTime = next(now)
        if (bytes(text) <= MAX_BYTES) insert(Clip(id, text, boardTime, by, shared, since))
    }

    /** A picture or the like: nothing to keep, but not to be replaced by an older text either. */
    fun boardChanged(now: Long) {
        boardTime = next(now)
    }

    fun remove(id: String) {
        val item = items.firstOrNull { it.id == id } ?: return
        items = items - item
        hidden = hidden + (id to item.time)
    }

    fun clear() {
        hidden = hidden + items.associate { it.id to it.time }
        items = emptyList()
    }

    /** The group is gone: what came from it goes too, and nothing here is for the next one. */
    fun leaveGroup(me: String) {
        items = items.filter { it.from == me || it.from.isEmpty() }.map { it.copy(shared = false) }
        hidden = emptyMap()
        offered = null
    }

    private fun insert(clip: Clip) {
        val list = items.filter { it.id != clip.id }.toMutableList()
        val gone = hidden.toMutableMap()
        gone -= clip.id
        list.add(list.indexOfFirst { it.time < clip.time }.let { if (it < 0) list.size else it }, clip)
        var total = 0
        val end = list.withIndex().firstOrNull { (i, item) ->
            total += bytes(item.text)
            i >= LIMIT || total > MAX_TOTAL
        }?.index ?: list.size
        for (item in list.drop(end)) gone[item.id] = item.time
        items = list.take(end)
        hidden = if (gone.size > 120) gone.entries.sortedByDescending { it.value }.take(80).associate { it.toPair() } else gone
    }

    // ---- the others

    private fun toShare(now: Long): List<Clip> = items.filter { it.shared && it.time > now - MAX_AGE }.take(MAX_SHARED)

    /** What can be had here. */
    fun have(now: Long): Map<String, Long> = toShare(now).associate { it.id to it.time }

    /** What is known here but not to be had. The other side reads no more than 40. */
    fun seen(now: Long): Map<String, Long> {
        val have = have(now)
        val out = hidden + items.filter { it.id !in have }.associate { it.id to it.time }
        return if (out.size <= 40) out else out.entries.sortedByDescending { it.value }.take(40).associate { it.toPair() }
    }

    /** What a device lacks that knows [known]. */
    fun news(known: Map<String, Long>, now: Long): List<Clip> = toShare(now).filter { it.time > (known[it.id] ?: -1) }

    /** What a device has that is missing here. */
    fun wanted(have: Map<String, Long>): List<String> = have.filter { (id, time) ->
        val item = items.firstOrNull { it.id == id }
        when {
            item != null -> time > item.time
            (hidden[id] ?: -1) >= time -> false
            else -> items.size < LIMIT || time > (items.lastOrNull()?.time ?: 0)
        }
    }.keys.sorted()

    /** The texts another device asked for. From now on their time is what it is. */
    fun give(ids: Collection<String>, now: Long): List<Clip> {
        val out = toShare(now).filter { it.id in ids }
        items = items.map { if (it.id in ids) it.copy(since = null) else it }
        return out
    }

    /** Texts from another device; true if there was something new. */
    fun take(clips: List<Clip>, now: Long): Boolean {
        val news = clips.filter { clip ->
            if (clip.text.isEmpty() || clip.time <= 0) return@filter false
            val item = items.firstOrNull { it.id == clip.id }
            clip.time > (item?.time ?: hidden[clip.id] ?: 0)
        }
        // Copied here some time since the last look, and there since then too. Whoever copies on one
        // device and at once takes up this one wants that text.
        val mine = items.firstOrNull { it.since != null }
        if (mine?.since != null) {
            val theirs = news.map { it.time }.filter { it > mine.since && it < mine.time && now - it < 120_000 }.maxOrNull()
            if (theirs != null) insert(mine.copy(time = theirs - 1, since = null))
        }
        for (clip in news) if (bytes(clip.text) > MAX_BYTES) hidden = hidden + (clip.id to clip.time) else insert(clip)
        return news.isNotEmpty()
    }

    /** The newest text of all, if it is from another device and newer than what the clipboard here has.
     *  The caller puts it there. */
    fun forBoard(me: String): Clip? {
        val first = items.firstOrNull() ?: return null
        if (first.from == me || first.from.isEmpty() || first.time <= boardTime) return null
        boardTime = first.time
        return first
    }

    // ---- offer

    /** A text copied on another device a moment ago, for the candidate bar. It is offered for ten
     *  minutes, unless it is used or waved away. */
    fun offer(me: String, now: Long): Clip? {
        val first = items.firstOrNull() ?: return null
        if (first.from == me || first.from.isEmpty() || first.time <= handled) return null
        if (offered != first.id) {
            if (now - first.time >= 3_600_000) return null
            offered = first.id
            offeredAt = now
        }
        return first.takeIf { now - offeredAt < 600_000 }
    }

    fun endOffer() {
        handled = maxOf(handled, items.firstOrNull()?.time ?: 0)
    }

    companion object {
        const val LIMIT = 40
        private const val MAX_SHARED = 20

        /** Of one text. */
        const val MAX_BYTES = 256 * 1024
        private const val MAX_TOTAL = 2 * 1024 * 1024

        /** Older ones do not go to other devices. */
        const val MAX_AGE = 24 * 3_600_000L

        private fun bytes(s: String): Int = if (s.length > MAX_BYTES) s.length else s.toByteArray().size
    }
}
