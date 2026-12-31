import Foundation

/// What is likely behind a number, by the words in front of it: ℃ for a temperature, ° for a drink or
/// an angle, 元 for a price. `data/rime/ay_units.txt` does the same for a unit that is being typed.
enum UnitGuess {
    private static let about: [(words: [String], units: [String])] = [
        (["气温", "温度", "体温", "水温", "温", "热", "冷", "发烧", "摄氏", "零下", "零上", "空调", "天气"], ["℃", "度", "°"]),
        (["华氏"], ["℉", "度"]),
        (["酒精", "酒", "啤", "度数"], ["°", "度", "%vol"]),
        (["角度", "角", "旋转", "转", "倾斜", "斜", "北纬", "南纬", "东经", "西经", "坡"], ["°", "度", "圈"]),
        (["近视", "散光", "眼镜"], ["度", "°"]),
        (["价格", "价", "钱", "卖", "买", "付", "花了", "工资", "费", "贵", "便宜", "红包", "转账", "收", "赚", "欠", "预算", "一共", "总共"],
         ["元", "块", "万", "块钱", "多"]),
        (["体重", "重", "称", "瘦", "胖"], ["kg", "斤", "公斤", "g", "克", "吨"]),
        (["身高", "长", "宽", "高", "深", "厚", "尺寸", "直径", "半径"], ["cm", "米", "厘米", "m", "mm", "寸"]),
        (["跑了", "跑", "走了", "走", "距离", "距", "离", "路程", "骑了", "骑", "远", "里程"], ["公里", "km", "米", "步"]),
        (["时速", "速度", "车速", "速", "限速"], ["km/h", "公里", "m/s"]),
        (["面积", "房子", "户型", "客厅", "卧室", "办公室"], ["㎡", "平方", "平米", "亩"]),
        (["容量", "体积", "喝了", "喝", "水", "油"], ["mL", "毫升", "L", "升", "杯"]),
        (["电池", "充电宝"], ["mAh", "毫安", "%", "块"]),
        (["电量", "占", "率", "增长", "下降", "上涨", "下跌", "涨了", "跌了", "涨", "跌", "提高", "降低", "折扣", "比例", "超过", "完成了", "进度"],
         ["%", "倍", "个百分点"]),
        (["功率"], ["W", "瓦", "kW"]),
        (["电压"], ["V", "伏"]),
        (["电流"], ["A", "安", "mA"]),
        (["内存", "硬盘", "存储", "流量", "文件", "显存"], ["GB", "G", "MB", "TB"]),
        (["等了", "等", "过了", "过", "再", "还有", "迟到", "睡了", "用了", "花", "提前", "休息"], ["分钟", "小时", "天", "秒", "年"]),
        (["今年", "年龄", "岁数", "孩子", "儿子", "女儿", "才"], ["岁", "年", "岁了"]),
        (["上午", "下午", "早上", "晚上", "今晚", "明晚", "明早", "今早", "中午", "凌晨", "傍晚", "昨晚", "明天", "后天"],
         ["点", ":", "点半", "点钟"]),
    ]
    private static let usual = ["个", "元", "%", "天", "度", "号", "点", "年", "月", "人", "次", "岁", "分钟", "℃", "块", "多"]

    /// Units for the number at the end of `text`, only those that the text gives a reason for.
    static func known(_ text: String) -> [String] {
        guard let (front, number) = split(text) else { return [] }
        if number.count == 4, !number.contains("."), let year = Int(number), (1900...2100).contains(year) { return ["年"] }
        if front.hasSuffix("年"), let month = Int(number), (1...12).contains(month) { return ["月", "级"] }
        if front.hasSuffix("月"), let day = Int(number), (1...31).contains(day) { return ["日", "号"] }
        if front.hasSuffix("第") { return ["个", "次", "名", "章", "页", "天", "季", "集"] }
        // The last word that says something; of two at one place the longer one.
        let sentence = front.reversed().prefix { !"。！？!?\n；;".contains($0) }.reversed()
        let line = String(sentence.suffix(24))
        var best: (end: String.Index, length: Int, units: [String])?
        for item in about {
            for word in item.words {
                guard let found = line.range(of: word, options: .backwards) else { continue }
                if let b = best, (b.end, b.length) >= (found.upperBound, word.count) { continue }
                best = (found.upperBound, word.count, item.units)
            }
        }
        return best?.units ?? []
    }

    /// Everything to offer behind the number at the end of `text`; empty if there is none.
    static func after(_ text: String) -> [String] {
        guard split(text) != nil else { return [] }
        let first = known(text)
        return first + usual.filter { !first.contains($0) }
    }

    private static func split(_ text: String) -> (front: String, number: String)? {
        let number = String(text.reversed().prefix { $0.isASCII && ($0.isNumber || $0 == ".") }.reversed())
        guard let last = number.last, last.isNumber, number.count < 7 else { return nil }
        var front = text.dropLast(number.count)
        while front.last == " " { front.removeLast() }   // 气温 30
        // A code, a name with a number or a calculation, no amount.
        if let c = front.last, c.isASCII, c.isLetter || "-/:=+*#@_$".contains(c) { return nil }
        if let c = front.last, "¥€£：×÷".contains(c) { return nil }
        return (String(front), number)
    }
}

/// Emoji and faces that go with a word (`data/rime/ay_faces.txt`, also used by lua/ay_symbols.lua).
struct Faces: Sendable {
    private var table: [String: [String]] = [:]

    init(text: String) {
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let parts = line.split(separator: "\t").map(String.init)
            guard parts.count > 1 else { continue }
            for word in parts[0].split(separator: " ") { table[String(word)] = Array(parts.dropFirst()) }
        }
    }

    func after(_ word: String) -> [String] { table[word] ?? [] }
}
