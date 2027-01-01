package com.atlanyuey.ayime.keyboard

import android.content.Context
import android.graphics.Canvas
import android.graphics.RectF
import android.text.TextUtils
import com.atlanyuey.ayime.engine.Candidate
import com.atlanyuey.ayime.engine.Snapshot
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/** All the candidates, over the keys. Their widths are quarters of the row, so that the grid lines up. */
class CandidatePanel(context: Context, style: Style) : Part(context, style) {
    var onSelect: (Int) -> Unit = {}
    var onPress: () -> Unit = {}
    var onCollapse: () -> Unit = {}
    var onBackspace: () -> Unit = {}
    var onReinput: () -> Unit = {}
    var onMore: () -> Unit = {}
    var onDelete: (Int) -> Unit = {}
    var showPinyin = true
    var header = 52f
        set(value) {
            field = value
            place()
        }

    private class Cell(val x: Float, val row: Int, val width: Float)

    private var candidates: List<Candidate> = emptyList()
    private var cells: List<Cell> = emptyList()
    private var highlighted = 0
    private var input = ""
    private var preedit = ""
    private var more = false
    private var asked = -1
    private var font = Pen.paint(style.candidateFont, style.fontSize)

    private val grid = Scroller(this, vertical = true).apply {
        item = { x, y ->
            val row = (y / ROW).toInt()
            cells.indexOfFirst { it.row == row && x >= it.x && x < it.x + it.width }.takeIf { it >= 0 }
        }
        onPress = { this@CandidatePanel.onPress() }
        onSelect = { candidates.getOrNull(it)?.let { c -> this@CandidatePanel.onSelect(c.index) } }
        onLongPress = { candidates.getOrNull(it)?.let { c -> onDelete(c.index) } }
        onScrolled = ::askForMore
    }
    private val buttons = Buttons(this)
    private val collapse = buttons.add(Buttons.Button("收起候选", Icon.UP) { onCollapse() })
    private val backspace = buttons.add(Buttons.Button("删除", Icon.DELETE, reach = 4f) { onBackspace() })
    private val reinput = buttons.add(Buttons.Button("重输", text = "重输", reach = 4f) { onReinput() })

    override fun styled() {
        font = Pen.paint(style.candidateFont, style.fontSize)
        place()
    }

    fun update(snapshot: Snapshot) {
        preedit = snapshot.preedit
        more = snapshot.hasMore
        highlighted = snapshot.highlighted
        val list = snapshot.candidates
        val longer = snapshot.input == input && candidates.isNotEmpty() && list.size > candidates.size && list.subList(0, candidates.size) == candidates
        input = snapshot.input
        if (list != candidates) {
            candidates = list
            if (!longer) grid.changed()
            asked = -1
            arrange()
        }
        invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) = place()

    private fun place() {
        val size = Buttons.ROUND
        collapse.frame.set(w - 12 - size, (header - size) / 2, w - 12, (header + size) / 2)
        grid.frame.set(0f, header, max(0f, w - SIDE), h)
        val each = max(0f, min(48f, (h - header - 12 - 8) / 2))
        backspace.frame.set(w - SIDE + 6, header + 6, w - 6, header + 6 + each)
        reinput.frame.set(w - SIDE + 6, header + 14 + each, w - 6, header + 14 + 2 * each)
        arrange()
        invalidate()
    }

    private fun arrange() {
        val unit = max(1f, grid.frame.width() / 4)
        var column = 0
        var row = 0
        cells = candidates.map {
            val units = ceil((font.measureText(it.text) + 24) / unit).toInt().coerceIn(1, 4)
            if (column + units > 4) {
                column = 0
                row++
            }
            Cell(column * unit, row, units * unit).also { column += units }
        }
        grid.length = if (cells.isEmpty()) 0f else (row + 1) * ROW
    }

    private fun askForMore() {
        if (!more || asked == candidates.size) return
        val last = ((grid.offset + grid.frame.height()) / ROW).toInt()
        if ((cells.getOrNull(candidates.size - 12)?.row ?: 0) > last) return
        asked = candidates.size
        onMore()
    }

    override fun down(f: Finger) {
        if (!buttons.down(f) && grid.frame.contains(f.x, f.y)) grid.down(f)
    }

    override fun move(f: Finger) = if (buttons.has(f)) buttons.move(f) else grid.move(f)
    override fun up(f: Finger) = if (buttons.has(f)) buttons.up(f) else grid.up(f)
    override fun cancel(f: Finger) = if (buttons.has(f)) buttons.cancel(f) else grid.cancel(f)
    override fun computeScroll() = grid.computeScroll()

    override fun paint(c: Canvas) {
        if (showPinyin) {
            val font = pen.font(13f)
            val s = TextUtils.ellipsize(preedit, font, collapse.frame.left - 24, TextUtils.TruncateAt.START).toString()
            Pen.left(c, s, 14f, header / 2, font, style.secondaryText)
        }
        CandidateBar.paintRound(c, pen, style, collapse, buttons.glow.of(collapse))
        pen.box(c, style.separator, 0f, header - hair, w, hair, 0f)
        val f = grid.frame
        c.save()
        c.clipRect(f)
        for (i in candidates.indices) {
            val cell = cells[i]
            val y = f.top + cell.row * ROW - grid.offset
            if (y + ROW < f.top) continue
            if (y > f.bottom) break
            CandidateBar.paintCandidate(c, pen, style, font, candidates[i].text, cell.x + 5, y + 7, cell.width - 10, ROW - 14, candidates[i].index == highlighted, grid.glow.of(i), 12f)
            pen.box(c, style.separator, cell.x + cell.width - hair, y + 10, hair, ROW - 20, 0f)
            pen.box(c, style.separator, cell.x, y + ROW - hair, cell.width, hair, 0f)
        }
        c.restore()
        for (b in listOf(backspace, reinput)) {
            pen.box(c, if (buttons.glow.of(b) > 0) style.pressedKey else style.key, b.frame, style.keyRadius)
            b.icon?.let { pen.icon(c, it, b.frame.centerX(), b.frame.centerY(), 22f, style.keyText) }
            Pen.center(c, b.text, b.frame.centerX(), b.frame.centerY(), pen.font(15f), style.keyText)
        }
        if (more) askForMore()
    }

    override fun spots(): List<Spot> = buttons.spots() + candidates.indices.mapNotNull { i ->
        val y = grid.frame.top + cells[i].row * ROW - grid.offset
        if (y < grid.frame.top - ROW / 2 || y > grid.frame.bottom - ROW / 2) null
        else Spot(RectF(cells[i].x, y, cells[i].x + cells[i].width, y + ROW), candidates[i].text, candidates[i].index == highlighted) { onSelect(candidates[i].index) }
    }

    private companion object {
        const val SIDE = 58f
        const val ROW = 50f
    }
}
