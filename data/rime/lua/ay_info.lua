-- AY-IME: i and what one wants to know, in full pinyin or its initials (used by ay_modes.lua).
--
--   ishijian  isj   14:30, 下午2点30分, …      iriqi    irq   2026年12月28日, 2026-12-28, …
--   imingtian imt   12月29日, …                ixiazhousan    1月6日 (Wednesday of next week)
--   ixingqi   ixq   星期一, 周一, …            inongli  inl   农历十一月二十, …
--   ijieqi    ijq   小寒 1月5日, …             ijieri   ijr   元旦 1月1日, …
--   i                the most common ones, and how to get them
--
-- The lunar calendar and the solar terms are 万象's (lua/wanxiang/shijian.lua).
local M = {}

local WEEKDAYS = { "日", "一", "二", "三", "四", "五", "六" }
local ENGLISH_DAYS = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }
local ENGLISH_MONTHS = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" }

-- ---------------------------------------------------------------- days

-- The day `count` days after `t`; noon, so that no change of the clocks matters.
local function day(t, count)
    return os.date("*t", os.time({ year = t.year, month = t.month, day = t.day + (count or 0), hour = 12 }))
end

local function ymd(t) return string.format("%04d%02d%02d", t.year, t.month, t.day) end

local function between(from, to)
    local a = os.time({ year = from.year, month = from.month, day = from.day, hour = 12 })
    local b = os.time({ year = to.year, month = to.month, day = to.day, hour = 12 })
    return math.floor((b - a) / 86400 + 0.5)
end

local function away(days)
    return days == 0 and "今天" or days == 1 and "明天" or days == 2 and "后天" or "还有" .. days .. "天"
end

-- ISO 8601: the week belongs to the year of its Thursday.
local function week(t)
    return (day(t, 3 - (t.wday + 5) % 7).yday - 1) // 7 + 1
end

local function short(t) return t.month .. "月" .. t.day .. "日" end
local function long(t) return t.year .. "年" .. short(t) end
local function weekday(t) return "星期" .. WEEKDAYS[t.wday] end

local function dates(t, add, tools, note)
    add(long(t), note)
    add(string.format("%04d-%02d-%02d", t.year, t.month, t.day))
    add(short(t))
    add(short(t) .. " " .. weekday(t))
    add(long(t) .. " " .. weekday(t))
    add(string.format("%04d/%02d/%02d", t.year, t.month, t.day))
    add(string.format("%04d.%02d.%02d", t.year, t.month, t.day))
    add(tools.digits(t.year) .. "年" .. tools.chinese(t.month) .. "月" .. tools.chinese(t.day) .. "日")
    add(ymd(t))
end

-- 明天, 下周三: the year goes without saying.
local function near(t, add, tools, note)
    add(short(t), note)
    add(short(t) .. " " .. weekday(t))
    dates(t, add, tools)
end

local function away_by(count)
    return function(add, now, tools)
        local t = day(now, count)
        near(t, add, tools, weekday(t))
    end
end

-- ---------------------------------------------------------------- the lunar calendar

local LATE_MONTHS = { ["冬月"] = "十一月", ["腊月"] = "十二月" }

-- 丙午, 马, 冬月, 二十
local function lunar(t)
    if not Date2LunarDate then return nil end
    local year, animal, rest = tostring(Date2LunarDate(ymd(t))):match("^(.-)年%((.-)%)(.+)$")
    if not year then return nil end
    local month, date = rest:match("^(.-月)(.+)$")
    return year, animal, month, date
end

local function solar(year, month, date)
    if not LunarDate2Date then return nil end
    local y, m, d = tostring(LunarDate2Date(string.format("%04d%02d%02d", year, month, date), 0)):match("^(%d+)年(%d+)月(%d+)日$")
    return y and day({ year = tonumber(y), month = tonumber(m), day = tonumber(d) })
end

-- { name, day, days from now until then }, the next ones first, beginning with the day `from`
local function terms(now, from)
    local list = {}
    local found = GetNowTimeJq and GetNowTimeJq(ymd(from or now))
    for _, line in ipairs(type(found) == "table" and found or {}) do
        local name, y, m, d = line:match("^(%S+)%s+(%d+)-(%d+)-(%d+)")
        if name then
            local t = day({ year = tonumber(y), month = tonumber(m), day = tonumber(d) })
            list[#list + 1] = { name, t, between(now, t) }
        end
    end
    return list
end

local SOLAR = { { "元旦", 1, 1 }, { "情人节", 2, 14 }, { "妇女节", 3, 8 }, { "劳动节", 5, 1 }, { "儿童节", 6, 1 },
                { "教师节", 9, 10 }, { "国庆节", 10, 1 }, { "圣诞节", 12, 25 } }
local LUNAR = { { "除夕", 1, 1, -1 }, { "春节", 1, 1 }, { "元宵节", 1, 15 }, { "端午节", 5, 5 }, { "七夕", 7, 7 },
                { "中秋节", 8, 15 }, { "重阳节", 9, 9 }, { "腊八节", 12, 8 } }
local SUNDAYS = { { "母亲节", 5, 2 }, { "父亲节", 6, 3 } }

local function holidays(now)
    local list = {}
    local function next_of(name, at)
        for year = now.year - 1, now.year + 1 do
            local t = at(year)
            local days = t and between(now, t)
            if days and days >= 0 then
                list[#list + 1] = { name, t, days }
                return
            end
        end
    end
    for _, h in ipairs(SOLAR) do
        next_of(h[1], function(year) return day({ year = year, month = h[2], day = h[3] }) end)
    end
    for _, h in ipairs(LUNAR) do
        next_of(h[1], function(year)
            local t = solar(year, h[2], h[3])
            return t and day(t, h[4])
        end)
    end
    for _, h in ipairs(SUNDAYS) do
        next_of(h[1], function(year)
            local first = day({ year = year, month = h[2], day = 1 })
            return day(first, (8 - first.wday) % 7 + 7 * (h[3] - 1))
        end)
    end
    next_of("清明节", function(year)
        for _, term in ipairs(terms(now, { year = year, month = 1, day = 1 })) do
            if term[1] == "清明" then return term[2] end
        end
    end)
    table.sort(list, function(a, b) return a[3] < b[3] or a[3] == b[3] and a[1] < b[1] end)
    return list
end

-- ---------------------------------------------------------------- what can be asked for

-- { its names: full pinyin first, how it is answered }
local topics = {
    { "shijian sj xianzai xz", function(add, now, tools)
        add(string.format("%02d:%02d", now.hour, now.min))
        tools.time(string.format("%d:%02d", now.hour, now.min), add)
        add(string.format("%02d:%02d:%02d", now.hour, now.min, now.sec))
        add(string.format("%04d-%02d-%02d %02d:%02d", now.year, now.month, now.day, now.hour, now.min))
    end },
    { "riqi rq jintian jt jinri", function(add, now, tools) dates(now, add, tools, weekday(now)) end },
    { "riqishijian rqsj shijianriqi sjrq", function(add, now, tools)
        local clock = string.format("%02d:%02d", now.hour, now.min)
        add(string.format("%04d-%02d-%02d %s", now.year, now.month, now.day, clock))
        add(long(now) .. " " .. clock)
        add(short(now) .. " " .. clock)
        add(string.format("%04d-%02d-%02d %s:%02d", now.year, now.month, now.day, clock, now.sec))
        tools.time(clock, function(text) add(long(now) .. text) end)
    end },
    { "xingqi xq zhou zhouji libai", function(add, now)
        add(weekday(now), "第" .. week(now) .. "周")
        add("周" .. WEEKDAYS[now.wday])
        add("第" .. week(now) .. "周")
        add(ENGLISH_DAYS[now.wday])
        add(short(now) .. " " .. weekday(now))
    end },
    { "mingtian mt mingri", away_by(1) },
    { "houtian ht", away_by(2) },
    { "dahoutian dht", away_by(3) },
    { "zuotian zt zuori", away_by(-1) },
    { "qiantian qt", away_by(-2) },
    { "daqiantian dqt", away_by(-3) },
    { "yuefen yf yue", function(add, now, tools)
        add(now.month .. "月")
        add(now.year .. "年" .. now.month .. "月")
        add(tools.chinese(now.month) .. "月")
        add(string.format("%04d-%02d", now.year, now.month))
        add(ENGLISH_MONTHS[now.month])
    end },
    { "nianfen nf nian jinnian jn", function(add, now, tools)
        local rest = between(now, { year = now.year, month = 12, day = 31 })
        add(now.year .. "年", "第" .. now.yday .. "天，还剩" .. rest .. "天")
        add(tools.digits(now.year) .. "年")
        local year, animal = lunar(now)
        if year then add(year .. animal .. "年", "农历") end
    end },
    { "nongli nl yinli", function(add, now)
        local year, animal, month, date = lunar(now)
        if not year then return end
        local plain = LATE_MONTHS[month] or month
        add("农历" .. plain .. date, year .. animal .. "年")
        add(plain .. date)
        add(year .. "年" .. plain .. date)
        add(year .. animal .. "年" .. month .. date)
        add(month .. date)
    end },
    { "shengxiao sx ganzhi gz", function(add, now)
        local year, animal = lunar(now)
        if not year then return end
        add(animal .. "年")
        add(year .. "年")
        add(year .. animal .. "年")
    end },
    { "jieqi jq", function(add, now)
        local count, last = 0, -1
        for _, from in ipairs({ now, { year = now.year + 1, month = 1, day = 1 } }) do
            for _, term in ipairs(terms(now, from)) do
                if count < 9 and term[3] > last then
                    count, last = count + 1, term[3]
                    add(term[1] .. " " .. short(term[2]), away(last))
                end
            end
        end
    end },
    { "jieri jr jiejiari jjr", function(add, now)
        for _, h in ipairs(holidays(now)) do add(h[1] .. " " .. short(h[2]), away(h[3])) end
    end },
    { "daojishi djs", function(add, now)
        for _, h in ipairs(holidays(now)) do
            if h[3] > 0 then add("距离" .. h[1] .. "还有" .. h[3] .. "天", short(h[2])) end
        end
    end },
    { "shijianchuo sjc", function(add)
        add(tostring(os.time()), "秒")
        add(tostring(os.time()) .. "000", "毫秒")
    end },
    { "beijingshijian bjsj beijing", function(add, _, tools)
        local there = os.date("!*t", os.time() + 8 * 3600)
        local clock = string.format("%02d:%02d", there.hour, there.min)
        add("北京时间 " .. clock, short(there))
        add(clock)
        tools.time(clock, function(text) add("北京时间" .. text) end)
        add("北京时间 " .. short(there) .. " " .. clock)
    end },
    { "suijishu sjs suiji", function(add)
        add(tostring(math.random(1, 100)), "1 到 100")
        add(tostring(math.random(1, 6)), "骰子")
        add(math.random(2) == 1 and "正面" or "反面", "硬币")
        add(string.format("%06d", math.random(0, 999999)), "六位数")
    end },
}

local WEEKS = { [""] = { 0, "本周" }, ben = { 0, "本周" }, zhe = { 0, "这周" }, xia = { 1, "下周" }, xiaxia = { 2, "下下周" },
                shang = { -1, "上周" }, shangshang = { -2, "上上周" } }
local DAYS = { yi = 1, er = 2, san = 3, si = 4, wu = 5, liu = 6, ri = 7, tian = 7 }

-- 下周三; 下周 alone: all seven days
local function weeks(typed, add, now, tools)
    for _, word in ipairs({ "zhou", "xingqi", "libai" }) do
        local which, name = typed:match("^(%l-)" .. word .. "(%l*)$")
        local week_, wanted = WEEKS[which], DAYS[name]
        if week_ and (wanted or name == "" and which ~= "") then
            local monday = 7 * week_[1] - (now.wday + 5) % 7
            if wanted then
                near(day(now, monday + wanted - 1), add, tools, week_[2] .. WEEKDAYS[wanted % 7 + 1])
            else
                for i = 0, 6 do
                    local t = day(now, monday + i)
                    add(short(t), week_[2] .. WEEKDAYS[t.wday])
                end
            end
            return true
        end
    end
    return false
end

local by_name, names = {}, {}
for _, topic in ipairs(topics) do
    for name in topic[1]:gmatch("%l+") do
        by_name[name] = topic[2]
        names[#names + 1] = name
    end
end

-- What to offer for `typed`, the letters behind i. add(text, comment); tools: digits, chinese and time of ay_modes.lua;
-- zone: seconds ahead of UTC, if the front end told (windows/server/RimeHost.cpp).
function M.answer(typed, add, tools, zone)
    local now = zone and os.date("!*t", os.time() + zone) or os.date("*t")
    if typed == "" then
        for _, name in ipairs({ "sj", "rq", "xq", "nl", "jr" }) do
            local first = true
            by_name[name](function(text) if first then add(text, "i" .. name) end first = false end, now, tools)
        end
        return
    end
    if by_name[typed] then return by_name[typed](add, now, tools) end
    if weeks(typed, add, now, tools) or #typed < 3 then return end
    -- Still being typed: the first answer to each name that begins like this.
    local seen = {}
    for _, name in ipairs(names) do
        local answer = by_name[name]
        if name:sub(1, #typed) == typed and not seen[answer] then
            seen[answer] = true
            local first = true
            answer(function(text, comment) if first then add(text, comment) end first = false end, now, tools)
        end
    end
end

return M
