package com.atlanyuey.ayime.predict

/**
 * What is likely behind a number, by the words in front of it: ℃ for a temperature, ° for a drink or
 * an angle, 元 for a price. `data/rime/ay_units.txt` does the same for a unit that is being typed.
 */
object UnitGuess {
    private fun rule(words: String, units: String) = words.split(' ') to units.split(' ')

    private val about = listOf(
        rule("气温 温度 体温 水温 温 热 冷 发烧 摄氏 零下 零上 空调 天气", "℃ 度 °"),
        rule("华氏", "℉ 度"),
        rule("酒精 酒 啤 度数", "° 度 %vol"),
        rule("角度 角 旋转 转 倾斜 斜 北纬 南纬 东经 西经 坡", "° 度 圈"),
        rule("近视 散光 眼镜", "度 °"),
        rule("价格 价 钱 卖 买 付 花了 工资 费 贵 便宜 红包 转账 收 赚 欠 预算 一共 总共", "元 块 万 块钱 多"),
        rule("体重 重 称 瘦 胖", "kg 斤 公斤 g 克 吨"),
        rule("身高 长 宽 高 深 厚 尺寸 直径 半径", "cm 米 厘米 m mm 寸"),
        rule("跑了 跑 走了 走 距离 距 离 路程 骑了 骑 远 里程", "公里 km 米 步"),
        rule("时速 速度 车速 速 限速", "km/h 公里 m/s"),
        rule("面积 房子 户型 客厅 卧室 办公室", "㎡ 平方 平米 亩"),
        rule("容量 体积 喝了 喝 水 油", "mL 毫升 L 升 杯"),
        rule("电池 充电宝", "mAh 毫安 % 块"),
        rule("电量 占 率 增长 下降 上涨 下跌 涨了 跌了 涨 跌 提高 降低 折扣 比例 超过 完成了 进度", "% 倍 个百分点"),
        rule("功率", "W 瓦 kW"),
        rule("电压", "V 伏"),
        rule("电流", "A 安 mA"),
        rule("内存 硬盘 存储 流量 文件 显存", "GB G MB TB"),
        rule("等了 等 过了 过 再 还有 迟到 睡了 用了 花 提前 休息", "分钟 小时 天 秒 年"),
        rule("今年 年龄 岁数 孩子 儿子 女儿 才", "岁 年 岁了"),
        rule("上午 下午 早上 晚上 今晚 明晚 明早 今早 中午 凌晨 傍晚 昨晚 明天 后天", "点 : 点半 点钟"),
    )
    private val usual = "个 元 % 天 度 号 点 年 月 人 次 岁 分钟 ℃ 块 多".split(' ')

    /** Units for the number at the end of [text], only those that the text gives a reason for. */
    fun known(text: String): List<String> {
        val (front, number) = split(text) ?: return emptyList()
        val whole = number.toIntOrNull()
        if (number.length == 4 && whole != null && whole in 1900..2100) return listOf("年")
        if (front.endsWith("年") && whole != null && whole in 1..12) return listOf("月", "级")
        if (front.endsWith("月") && whole != null && whole in 1..31) return listOf("日", "号")
        if (front.endsWith("第")) return listOf("个", "次", "名", "章", "页", "天", "季", "集")
        // The last word that says something; of two at one place the longer one.
        val line = front.takeLastWhile { it !in "。！？!?\n；;" }.takeLast(24)
        var end = -1
        var length = 0
        var best = emptyList<String>()
        for ((words, units) in about) {
            for (word in words) {
                val at = line.lastIndexOf(word)
                if (at < 0) continue
                val stop = at + word.length
                if (stop > end || (stop == end && word.length > length)) {
                    end = stop
                    length = word.length
                    best = units
                }
            }
        }
        return best
    }

    /** Everything to offer behind the number at the end of [text]; empty if there is none. */
    fun after(text: String): List<String> {
        if (split(text) == null) return emptyList()
        val first = known(text)
        return first + usual.filter { it !in first }
    }

    private fun split(text: String): Pair<String, String>? {
        val number = text.takeLastWhile { it.isDigitKey() || it == '.' }
        if (number.isEmpty() || !number.last().isDigitKey() || number.length >= 7) return null
        val front = text.dropLast(number.length).trimEnd(' ')   // 气温 30
        // A code, a name with a number or a calculation, no amount.
        val c = front.lastOrNull()
        if (c != null && (c.isLatinKey() || c in "-/:=+*#@_$¥€£：×÷")) return null
        return front to number
    }
}
