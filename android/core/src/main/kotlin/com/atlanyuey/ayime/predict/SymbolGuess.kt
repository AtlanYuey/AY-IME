package com.atlanyuey.ayime.predict

/**
 * Which punctuation is likely after the text in front of the caret: the row above the number
 * keypad. Everything that may be needed is in the row; the text decides about the order.
 */
object SymbolGuess {
    /** [pairs]: brackets come as one item with both halves. */
    fun row(before: String, chinese: Boolean, pairs: Boolean): List<String> {
        val line = lastLine(before)
        val first = ArrayList<String>()

        // A bracket or quote that is still open: its other half, once there is something in it.
        val open = openBracket(line)
        if (open != null && line.last() != open) first += Pairs.closeOf(open).toString()
        first += likely(line.trim(), chinese)

        val rest = if (chinese) {
            "， 。 ？ ！ 、 ： ； （） “” 《》 【】 ‘’ … . - / @ ～ — · % + #"
        } else {
            ", . ? ! : ; () \"\" [] - / ' @ … • % + #"
        }.split(' ')
        val row = LinkedHashSet<String>()
        for (item in first + rest) if (pairs || !Pairs.isPair(item)) row += item else item.forEach { row += it.toString() }
        return row.toList()
    }

    private fun likely(line: String, chinese: Boolean): List<String> {
        val comma = if (chinese) "，" else ","
        val stop = if (chinese) "。" else "."
        val colon = if (chinese) "：" else ":"
        val last = line.lastOrNull()
            ?: return if (chinese) listOf("“”", "《》", "（）", "#", "@", "-") else listOf("\"\"", "(", "#", "@", "-")

        if (last.isDigitKey()) return (if (chinese) UnitGuess.known(line).take(3) else emptyList()) + afterNumber(line, comma, stop, colon)
        if (last in "+-×÷*/=" && line.dropLast(1).lastOrNull { it != ' ' }?.isDigit() == true) {
            return listOf("-", if (chinese) "（）" else "()", ".", "¥", "$")
        }
        if (last in "¥$€£#") return listOf("-", ".", comma)
        if (last in "%℃°") return listOf(comma, stop, "～", "-", "+", if (chinese) "、" else ";", if (chinese) "（）" else "()")
        if (last.isLatinKey()) {
            val word = line.split(' ').last { it.isNotEmpty() }
            if ('@' in word || "://" in word || word.startsWith("www")) return listOf(".", "/", "-", "_", "@", ":", "?", "=")
            return if (chinese) listOf("，", "。", ".", "@", "-", "_", "/", "？", "！", "：", "、")
            else listOf(",", ".", "?", "!", "'", "-", "@", ":", "/")
        }
        if (isHan(line.lastPoint()!!)) return afterHan(line)
        if (last in "，、；：,;:") return if (chinese) listOf("“”", "《》", "（）", "…") else listOf("\"\"", "()")
        if (last in "。？！….?!") return if (chinese) listOf("“”", "《》", "（）", "！", "？", "…") else listOf("\"\"", "()", "!", "?")
        if (Pairs.openOf(last) != null) {
            return listOf(comma, stop, if (chinese) "、" else ";", if (chinese) "？" else "?", if (chinese) "！" else "!", colon)
        }
        return listOf(comma, stop)
    }

    private fun afterNumber(line: String, comma: String, stop: String, colon: String): List<String> {
        fun isPart(c: Char) = c.isDigitKey() || c == '.'
        val number = line.takeLastWhile(::isPart)
        val digits = number.count { it.isDigitKey() }
        val front = line.dropLast(number.length).lastOrNull()
        // 3+5 → =, 2026-12 → -, 12:30 → : or the end.
        if (front != null && front in "+-×÷*/" && line.dropLast(number.length + 1).lastOrNull()?.isDigit() == true) {
            val same = front.toString()
            val parts = line.split(Regex("[^0-9.]+")).filter(String::isNotEmpty)
            if ((front == '-' || front == '/') && parts.dropLast(1).lastOrNull()?.length == 4) return listOf(same, comma, stop, "～")
            return listOf("=", same, "+", "-", "×", "÷", ".", "%").distinct()
        }
        if (front == ':' || front == '：') return if (digits < 2) listOf(".", comma, stop) else listOf(comma, stop, "～", "-", ":")
        if (front == '=') return listOf(comma, stop, ".", "+", "-")
        if (front != null && front in "¥$€£") return listOf(".", comma, stop, "～", "-", "/")
        val hasPoint = '.' in number
        val words = line.dropLast(number.length).trim()   // 上午 10
        val value = if (hasPoint) null else number.toIntOrNull()
        val usual = if (hasPoint) listOf("%", comma, stop, "+", "-", "×", "=", "℃")
        else listOf("%", ".", "+", "-", comma, stop, "×", "/", "=", colon, "℃")
        val lead = when {
            digits == 4 && value != null && value in 1900..2100 -> listOf("-", "/", ".", comma, stop, "～")
            digits <= 2 && value != null && value < 24 && words.isNotEmpty() && words.last() in "午晨晚天早在于到" -> listOf(":")
            digits >= 7 && !hasPoint -> listOf(comma, stop, "-")
            else -> emptyList()
        }
        return (lead + usual).distinct()
    }

    private val questions = listOf(
        "吗", "呢", "什么", "怎么", "怎样", "为何", "谁", "哪", "几", "多少", "是否", "是不是", "有没有",
        "能不能", "可不可以", "会不会", "要不要", "好不好", "行不行", "何时",
    )
    private val speaking = listOf("说", "道", "问", "答", "写道", "表示", "认为", "指出", "如下", "例如", "比如", "注意", "包括", "分别是", "叫")

    private fun afterHan(line: String): List<String> {
        // Only the sentence being written.
        val sentence = line.takeLastWhile { it !in "。？！?!；;…" }
        val clause = sentence.takeLastWhile { it !in "，,、：:" }
        val list = ArrayList(if ('，' in sentence || sentence.length > 16) listOf("。", "，", "？", "！") else listOf("，", "。", "？", "！"))
        fun lead(s: String) {
            list.remove(s)
            list.add(0, s)
        }
        when {
            questions.any { it in clause } -> lead("？")
            clause.isNotEmpty() && clause.last() in "啊呀哇啦哈嘿耶吧" -> lead("！")
            speaking.any(clause::endsWith) -> {
                lead("“”")
                lead("：")
            }
            '、' in sentence && clause.length <= 6 -> lead("、")
        }
        return list + listOf("、", "：", "“”", "《》", "（）", "；", "…").filter { it !in list }
    }

    private fun isHan(u: Int) = u in 0x3400..0x9fff || u in 0x20000..0x323af

    /** The innermost bracket that is still open at the end of [line]. */
    private fun openBracket(line: String): Char? {
        val open = ArrayDeque<Char>()
        for (c in line) {
            val last = open.lastOrNull()
            if (last != null && Pairs.closeOf(last) == c) open.removeLast() else if (Pairs.closeOf(c) != null) open += c
        }
        return open.lastOrNull()
    }
}
