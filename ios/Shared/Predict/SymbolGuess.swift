import Foundation

/// Which punctuation is likely after the text in front of the caret: the row above the number
/// keypad. Everything that may be needed is in the row; the text decides about the order.
enum SymbolGuess {
    /// `pairs`: brackets come as one item with both halves.
    static func row(before: String, chinese: Bool, pairs: Bool) -> [String] {
        let line = String(before.reversed().prefix { !$0.isNewline }.reversed())
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var first: [String] = []

        // A bracket or quote that is still open: its other half, once there is something in it.
        if let open = openBracket(in: line), let close = Pairs.close(of: open), line.last != open { first.append(String(close)) }
        first += likely(after: trimmed, chinese: chinese)

        let brackets = chinese ? ["（）", "“”", "《》", "【】", "‘’"] : ["()", "\"\"", "[]"]
        let rest = chinese
            ? ["，", "。", "？", "！", "、", "：", "；"] + brackets + ["…", ".", "-", "/", "@", "～", "—", "·", "%", "+", "#"]
            : [",", ".", "?", "!", ":", ";"] + brackets + ["-", "/", "'", "@", "…", "•", "%", "+", "#"]
        var seen = Set<String>(), row: [String] = []
        for item in first + rest {
            for s in pairs || !Pairs.isPair(item) ? [item] : item.map(String.init) where seen.insert(s).inserted { row.append(s) }
        }
        return row
    }

    private static func likely(after line: String, chinese: Bool) -> [String] {
        let comma = chinese ? "，" : ",", stop = chinese ? "。" : ".", colon = chinese ? "：" : ":"
        guard let last = line.last else { return chinese ? ["“”", "《》", "（）", "#", "@", "-"] : ["\"\"", "(", "#", "@", "-"] }

        if last.isASCII, last.isNumber {
            return (chinese ? Array(UnitGuess.known(line).prefix(3)) : []) + afterNumber(line, comma, stop, colon)
        }
        if "+-×÷*/=".contains(last), line.dropLast().last(where: { $0 != " " })?.isNumber == true {
            return ["-", chinese ? "（）" : "()", ".", "¥", "$"]
        }
        if "¥$€£#".contains(last) { return ["-", ".", comma] }
        if "%℃°".contains(last) { return [comma, stop, "～", "-", "+", chinese ? "、" : ";", chinese ? "（）" : "()"] }
        if last.isASCII, last.isLetter {
            let word = line.split(separator: " ").last.map(String.init) ?? line
            if word.contains("@") || word.contains("://") || word.hasPrefix("www") { return [".", "/", "-", "_", "@", ":", "?", "="] }
            return chinese ? ["，", "。", ".", "@", "-", "_", "/", "？", "！", "：", "、"] : [",", ".", "?", "!", "'", "-", "@", ":", "/"]
        }
        if isHan(last) { return afterHan(line) }
        if "，、；：,;:".contains(last) { return chinese ? ["“”", "《》", "（）", "…"] : ["\"\"", "()"] }
        if "。？！….?!".contains(last) { return chinese ? ["“”", "《》", "（）", "！", "？", "…"] : ["\"\"", "()", "!", "?"] }
        if Pairs.open(of: last) != nil { return [comma, stop, chinese ? "、" : ";", chinese ? "？" : "?", chinese ? "！" : "!", colon] }
        return [comma, stop]
    }

    private static func afterNumber(_ line: String, _ comma: String, _ stop: String, _ colon: String) -> [String] {
        let number = String(line.reversed().prefix { $0.isASCII && ($0.isNumber || $0 == ".") }.reversed())
        let digits = number.filter(\.isNumber).count
        let front = line.dropLast(number.count).last
        // 3+5 → =, 2026-12 → -, 12:30 → : or the end.
        if let front, "+-×÷*/".contains(front), let before = line.dropLast(number.count + 1).last, before.isNumber {
            let same = String(front)
            let parts = line.split { !($0.isASCII && ($0.isNumber || $0 == ".")) }
            if front == "-" || front == "/", parts.dropLast().last?.count == 4 { return [same, comma, stop, "～", " "].filter { $0 != " " } }
            return ["=", same, "+", "-", "×", "÷", ".", "%"].reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }
        if front == ":" || front == "：" { return digits < 2 ? [".", comma, stop] : [comma, stop, "～", "-", ":"] }
        if front == "=" { return [comma, stop, ".", "+", "-"] }
        if front == "¥" || front == "$" || front == "€" || front == "£" { return [".", comma, stop, "～", "-", "/"] }
        let hasPoint = number.contains(".")
        let words = String(line.dropLast(number.count)).trimmingCharacters(in: .whitespaces)   // 上午 10
        var list = hasPoint ? ["%", comma, stop, "+", "-", "×", "=", "℃"] : ["%", ".", "+", "-", comma, stop, "×", "/", "=", colon, "℃"]
        if digits == 4, !hasPoint, let year = Int(number), (1900...2100).contains(year) { list = ["-", "/", ".", comma, stop, "～"] + list }
        else if digits <= 2, !hasPoint, let hour = Int(number), hour < 24, words.last.map({ "午晨晚天早在于到".contains($0) }) == true { list = [":"] + list }
        else if digits >= 7, !hasPoint { list = [comma, stop, "-"] + list }
        return list.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private static let questions = ["吗", "呢", "什么", "怎么", "怎样", "为何", "谁", "哪", "几", "多少", "是否", "是不是", "有没有",
                                    "能不能", "可不可以", "会不会", "要不要", "好不好", "行不行", "何时"]
    private static let speaking = ["说", "道", "问", "答", "写道", "表示", "认为", "指出", "如下", "例如", "比如", "注意", "包括", "分别是", "叫"]
    private static let exclaiming: Set<Character> = ["啊", "呀", "哇", "啦", "哈", "嘿", "耶", "吧"]

    private static func afterHan(_ line: String) -> [String] {
        // Only the sentence being written.
        let sentence = String(line.reversed().prefix { !"。？！?!；;…".contains($0) }.reversed())
        let clause = String(sentence.reversed().prefix { !"，,、：:".contains($0) }.reversed())
        let running = sentence.contains("，") || sentence.count > 16
        var list = running ? ["。", "，", "？", "！"] : ["，", "。", "？", "！"]
        func lead(_ s: String) { list.removeAll { $0 == s }; list.insert(s, at: 0) }
        if questions.contains(where: clause.contains) { lead("？") }
        else if let last = clause.last, exclaiming.contains(last) { lead("！") }
        else if speaking.contains(where: clause.hasSuffix) { lead("“”"); lead("：") }
        else if clause.hasSuffix("《") { lead("》") }
        else if sentence.contains("、"), clause.count <= 6 { lead("、") }
        return list + ["、", "：", "“”", "《》", "（）", "；", "…"].filter { !list.contains($0) }
    }

    private static func isHan(_ c: Character) -> Bool {
        c.unicodeScalars.first.map { (0x3400...0x9FFF).contains($0.value) || (0x20000...0x323AF).contains($0.value) } ?? false
    }

    /// The innermost bracket that is still open at the end of `line`.
    private static func openBracket(in line: String) -> Character? {
        var open: [Character] = []
        for c in line {
            if let last = open.last, Pairs.close(of: last) == c { open.removeLast() }
            else if Pairs.close(of: c) != nil { open.append(c) }
        }
        return open.last
    }
}
