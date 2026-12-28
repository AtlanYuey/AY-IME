-- AY-IME: v, u and i, which no pinyin begins with.
--
--   v123*456     56088, 123×456=56088 (first with = behind it), 五万六千零八十八, 伍万陆仟零捌拾捌, …
--   v123.45      一百二十三点四五, 壹佰贰拾叁元肆角伍分, …
--   v2026.1.1    2026年1月1日, 二〇二六年一月一日, 星期四, …      v18:30  十八点三十分, 下午6点30分
--   vu4e00       一 (a Unicode code point)
--   umumu        林: the names of the parts of a character
--   isj          14:30, irq  2026年12月28日, …: ay_info.lua
--
-- P: digits and signs behind v belong to it, a … i choose a candidate instead. T: the candidates.
-- F: "use" and "up" stay English words; the notes (how 林 is read) are ours, not 万象's.
local P, T, F = {}, {}, {}
local notes = {}
local info = require("ay_info")

-- ---------------------------------------------------------------- arithmetic

local FUNCTIONS = {
    sqrt = math.sqrt, abs = math.abs, ln = math.log,
    log = function(x) return math.log(x, 10) end,
    sin = function(x) return math.sin(math.rad(x)) end,
    cos = function(x) return math.cos(math.rad(x)) end,
    tan = function(x) return math.tan(math.rad(x)) end,
}

-- The value of `text`, nil if it is not a complete calculation.
local function evaluate(text)
    local at = 1
    local sum
    local function take(pattern)
        local found = text:match("^" .. pattern, at)
        if found then at = at + #found end
        return found
    end
    local function atom()
        local number = take("%d+%.?%d*") or take("%.%d+")
        local value
        if number then
            value = tonumber(number)
            if value and value == math.floor(value) and value < 1e15 then value = math.floor(value) end
        elseif take("%(") then
            value = sum()
            if not value then return nil end
            if not take("%)") and at <= #text then return nil end   -- the last ones may be missing
        else
            local name = take("%l+")
            if name == "pi" then value = math.pi
            elseif name and FUNCTIONS[name] and text:sub(at, at) == "(" then
                value = atom()
                value = value and FUNCTIONS[name](value)
            end
        end
        while value and take("%%") do value = value / 100 end
        return value
    end
    local factor
    local function power()
        local base = atom()
        if base and take("%^") then
            local exponent = factor()
            if not exponent then return nil end
            local value = base ^ exponent
            if math.type(base) == "integer" and value == math.floor(value) and math.abs(value) < 2 ^ 53 then value = math.floor(value) end
            return value
        end
        return base
    end
    factor = function()
        local sign = take("[-+]")
        if not sign then return power() end
        local value = factor()
        return value and (sign == "-" and -value or value)
    end
    local function product()
        local value = factor()
        while value do
            local operator = take("[*/]")
            if not operator then break end
            local other = factor()
            if not other then return nil end
            if operator == "*" then
                local exact = value * other
                -- Whole numbers wrap around silently, fractions only get less exact.
                value = math.type(exact) == "integer" and math.abs((value + 0.0) * other) > 2 ^ 62 and (value + 0.0) * other or exact
            else
                if other == 0 then return nil end
                value = value / other
            end
        end
        return value
    end
    sum = function()
        local value = product()
        while value do
            local operator = take("[-+]")
            if not operator then break end
            local other = product()
            if not other then return nil end
            value = operator == "+" and value + other or value - other
        end
        return value
    end
    local value = sum()
    if not value or at <= #text or value ~= value or value == math.huge or value == -math.huge then return nil end
    return value
end

-- As people write it: 0.3, not 0.30000000000000004.
local function written(value)
    if math.type(value) == "integer" then return tostring(value) end
    if value == math.floor(value) and math.abs(value) < 1e15 then return string.format("%d", math.floor(value)) end
    local text = string.format("%.12g", value)
    if text:find("e") and math.abs(value) >= 1e-9 and math.abs(value) < 1 then
        text = string.format("%.15f", value):gsub("0+$", "")
    end
    return text
end

-- ---------------------------------------------------------------- numbers in Chinese

local LOW = { digits = { [0] = "零", "一", "二", "三", "四", "五", "六", "七", "八", "九" }, places = { "", "十", "百", "千" } }
local HIGH = { digits = { [0] = "零", "壹", "贰", "叁", "肆", "伍", "陆", "柒", "捌", "玖" }, places = { "", "拾", "佰", "仟" } }
local GROUPS = { "", "万", "亿", "万亿" }

-- `digits` is a whole number without a sign, up to sixteen digits.
local function chinese(digits, style)
    digits = digits:gsub("^0+", "")
    if digits == "" then return style.digits[0] end
    if #digits > 16 then return nil end
    local out, zero = "", false
    for i = 1, #digits do
        local digit, place = tonumber(digits:sub(i, i)), #digits - i
        if digit == 0 then
            zero = true
        else
            if zero and out ~= "" then out = out .. style.digits[0] end
            zero = false
            out = out .. style.digits[digit] .. style.places[place % 4 + 1]
        end
        if place % 4 == 0 and place > 0 then
            local group = digits:sub(math.max(1, i - 3), i)
            -- 亿 stays even where nothing is between 万亿 and 亿
            if tonumber(group) > 0 then out = out .. (place == 12 and "万" or GROUPS[place // 4 + 1])
            elseif place == 8 and #digits > 12 then out = out .. "亿" end
        end
    end
    if style == LOW then out = out:gsub("^一十", "十") end
    return out
end

local function spelled(digits, style, zero)
    return (digits:gsub("%d", function(d) return d == "0" and zero or style.digits[tonumber(d)] end))
end

local function money(whole, fraction)
    local out = chinese(whole, HIGH)
    if not out then return nil end
    local jiao, fen = tonumber(fraction:sub(1, 1)) or 0, tonumber(fraction:sub(2, 2)) or 0
    local units = whole:find("[1-9]") and out .. "元" or ""
    if jiao == 0 and fen == 0 then return (units == "" and "零元" or units) .. "整" end
    if jiao > 0 then units = units .. HIGH.digits[jiao] .. "角" elseif units ~= "" then units = units .. "零" end
    return units .. (fen > 0 and HIGH.digits[fen] .. "分" or "整")
end

-- Everything a number can be written as.
local function number(text, add)
    local sign, whole, fraction = text:match("^(%-?)(%d+)%.?(%d*)$")
    if not whole or #fraction > 6 then return end
    whole = whole:gsub("^0+(%d)", "%1")
    local minus = sign == "-" and "负" or ""
    for _, style in ipairs({ LOW, HIGH }) do
        local out = chinese(whole, style)
        if out and fraction ~= "" then out = out .. "点" .. spelled(fraction, style, "零") end
        if out then add(minus .. out) end
    end
    if #fraction <= 2 then
        local sum = money(whole, fraction)
        if sum then add(minus .. sum, "金额") end
    end
    if #whole > 3 then
        local grouped = whole:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
        add(sign .. grouped .. (fraction ~= "" and "." .. fraction or ""))
    end
    if fraction == "" and sign == "" and #whole > 1 then add(spelled(whole, LOW, "〇")) end
end

-- ---------------------------------------------------------------- dates and times

local WEEKDAYS = { "日", "一", "二", "三", "四", "五", "六" }

local function date(text, short, add)
    local year, month, day
    if short then
        month, day = text:match("^(%d%d?)[-./](%d%d?)$")
        year = os.date("%Y")
    else
        year, month, day = text:match("^(%d%d%d%d)[-./](%d%d?)[-./](%d%d?)$")
    end
    year, month, day = tonumber(year), tonumber(month), tonumber(day)
    if not day or month < 1 or month > 12 or day < 1 or year < 1 then return false end
    local days = { 31, (year % 4 == 0 and year % 100 ~= 0 or year % 400 == 0) and 29 or 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
    if day > days[month] then return false end
    -- Sakamoto's rule for the day of the week
    local y = month < 3 and year - 1 or year
    local weekday = WEEKDAYS[(y + y // 4 - y // 100 + y // 400 + ({ 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 })[month] + day) % 7 + 1]
    local digits, words = month .. "月" .. day .. "日", chinese(tostring(month), LOW) .. "月" .. chinese(tostring(day), LOW) .. "日"
    if short then
        add(digits)
        add(words)
        add(digits .. " 星期" .. weekday)
        return true
    end
    add(year .. "年" .. digits)
    add(spelled(string.format("%04d", year), LOW, "〇") .. "年" .. words)
    add(year .. "年" .. digits .. " 星期" .. weekday)
    add(string.format("%04d-%02d-%02d", year, month, day))
    return true
end

local function time(text, add)
    local hour, minute, second = text:match("^(%d%d?):(%d%d):?(%d?%d?)$")
    hour, minute = tonumber(hour), tonumber(minute)
    if not minute or hour > 24 or minute > 59 or (tonumber(second) or 0) > 59 then return false end
    local rest = minute == 0 and "" or (minute < 10 and "零" or "") .. chinese(tostring(minute), LOW) .. "分"
    local part = hour < 5 and "凌晨" or hour < 8 and "早上" or hour < 12 and "上午" or hour < 13 and "中午" or hour < 18 and "下午" or "晚上"
    local twelve = hour > 12 and hour - 12 or hour
    add(part .. twelve .. "点" .. (minute == 0 and "" or minute .. "分"))
    add(chinese(tostring(hour), LOW) .. "点" .. rest)
    add(hour .. "时" .. minute .. "分" .. (second ~= "" and tonumber(second) .. "秒" or ""))
    return true
end

-- For ay_info.lua
local tools = {
    digits = function(n) return spelled(tostring(n), LOW, "〇") end,
    chinese = function(n) return chinese(tostring(n), LOW) end,
    time = time,
}

-- ---------------------------------------------------------------- v

local function answer(typed, add)
    local code = typed:match("^u%+?(%x+)$")
    if code then
        local point = tonumber(code, 16)
        if #code >= 2 and #code <= 6 and point >= 0x20 and point <= 0x10ffff and not (point >= 0x7f and point < 0xa0)
            and not (point >= 0xd800 and point < 0xe000) then
            add(utf8.char(point), string.format("U+%04X", point))
        end
        return
    end
    if not typed:find("%d") then return end
    local equation = typed:sub(-1) == "="
    if equation then typed = typed:sub(1, -2) end
    local known = date(typed, false, add) or time(typed, add)
    if typed:find("^%d+%.?%d*$") then
        number(typed, add)
        date(typed, true, add)   -- 12.28 is a number first
        return
    end
    local value = evaluate(typed)
    if value then
        local result = written(value)
        local pretty = typed:gsub("%*", "×"):gsub("(%d)/", "%1÷"):gsub("%)/", ")÷")
        if equation then add(pretty .. "=" .. result) end
        add(result)
        add(pretty .. "=" .. result)
        number(result, add)
        date(typed, true, add)
    elseif not known then
        add(typed, "接着输入")   -- 123* : the rest is still to come
    end
end

function T.init(env)
    env.parts = Component.Translator(env.engine, "wanxiang_reverse", "table_translator")
    env.readings = ReverseLookup("wanxiang")
    -- Which character sets a character belongs to; "a" is the list of common ones (通用规范汉字表).
    local ok, sets = pcall(function() return ReverseDb(rime_api.get_shared_data_dir() .. "/lua/data/charset.reverse.bin") end)
    env.sets = ok and sets or nil
end

function T.fini(env)
    env.parts, env.readings, env.sets = nil, nil, nil
end

-- 林 for mumu, before 相: the same part twice or three times.
local REPEATED = "林森从众多朋双吕品圭垚炎焱淼晶昌磊鑫犇羴猋骉聶轰羽比并竹丝弱兢棘枣哥出芔卉驫龘赫喆"

local function parts(code, seg, env)
    if not env.parts then return end
    local own = Segment(0, #code)
    own.tags = Set({ "wanxiang_reverse" })
    local translation = env.parts:query(code, own)
    if not translation then return end
    local half = #code % 2 == 0 and code:sub(1, #code // 2)
    local third = #code % 3 == 0 and code:sub(1, #code // 3)
    local repeated = half and half .. half == code or third and third .. third .. third == code
    local first, common, rare = {}, {}, {}
    local count = 0
    for cand in translation:iter() do
        count = count + 1
        if count > 200 or #first + #common >= 40 then break end
        local text = cand.text
        if repeated and REPEATED:find(text, 1, true) then first[#first + 1] = text
        elseif not env.sets or env.sets:lookup(text):find("a", 1, true) then common[#common + 1] = text
        elseif #rare < 20 and utf8.codepoint(text) < 0x20000 then rare[#rare + 1] = text end   -- the others no font shows
    end
    for _, list in ipairs({ first, common, rare }) do
        for _, text in ipairs(list) do
            local reading = env.readings and env.readings:lookup(text) or ""
            notes[text] = reading:match("^%S+")
            local cand = Candidate("ay_parts", seg.start, seg._end, text, notes[text] or "")
            cand.quality = 1000
            yield(cand)
        end
    end
end

function T.func(input, seg, env)
    if seg.start ~= 0 or seg._end ~= #env.engine.context.input then return end
    notes = {}
    local seen, kind = {}, "ay_number"
    local function add(text, comment)
        if seen[text] then return end
        seen[text] = true
        notes[text] = comment or kind == "ay_info" and "" or nil
        local cand = Candidate(kind, seg.start, seg._end, text, comment or "")
        cand.quality = 1000
        yield(cand)
    end
    local typed = input:match("^v(.+)$")
    if typed then return answer(typed, add) end
    typed = input:match("^i(%l*)$")
    if typed then
        kind = "ay_info"
        return info.answer(typed, add, tools, tonumber(env.engine.context:get_property("ay_zone")))
    end
    typed = input:match("^u(%l+)$")
    if typed then parts(typed, seg, env) end
end

-- ---------------------------------------------------------------- keys and English

local kAccepted, kNoop = 1, 2

-- What may follow v: a calculation, a date, a function or a code point.
local function belongs(text)
    return text:find("^v[-+(.%d][-+*/^%%().:%d%l]*=?$") or text:find("^v%l+%([-+*/^%%().%d%l]*=?$")
        or text:find("^vu%+?%x*$") and text:find("[%d+]")
end

function P.func(key, env)
    if key:release() or key:ctrl() or key:alt() or key:super() then return kNoop end
    local code = key.keycode
    if code == 0xff0d or code == 0xff8d then   -- Enter: nobody wants v123*456 as text
        local context = env.engine.context
        if not context.input:find("^v[-+(.%d]") or not context:has_menu() then return kNoop end
        context:confirm_current_selection()
        context:commit()
        return kAccepted
    end
    if code >= 0xffb0 and code <= 0xffb9 then code = code - 0xff80   -- the number pad
    elseif code >= 0xffaa and code <= 0xffaf then code = code - 0xff80 end
    if code <= 0x20 or code >= 0x7f then return kNoop end
    local context = env.engine.context
    local typed = context.input
    if typed:byte(1) ~= 0x76 or context.caret_pos ~= #typed or context:get_option("ascii_mode") then return kNoop end
    if code >= 0x61 and code <= 0x69 and typed:find("^v[-+(.%d].*[%d)%%=]$") then   -- a … i
        local segment = context.composition:back()
        if segment and context:has_menu() and segment.menu:get_candidate_at(code - 0x61) then
            context:select(code - 0x61)
            context:commit()
        end
        return kAccepted
    end
    if (code < 0x61 or code > 0x7a) and belongs(typed .. string.char(code)) then
        context:push_input(string.char(code))
        return kAccepted
    end
    return kNoop
end

function F.tags_match(_, env)
    local typed = env.engine.context.input
    return typed:find("^[uv].") ~= nil or typed:find("^i%l*$") ~= nil
end

-- i alone stays the letter, "in" and the like stay words. Otherwise what was asked for comes first, in one piece.
local function inform(translation, typed)
    local ours, others = {}, {}
    local function flush()
        local ahead = typed == "i" and 2 or 0
        for i, one in ipairs(others) do
            if one.text:lower() == typed and i > ahead then
                ahead = ahead + 1
                table.insert(others, ahead, table.remove(others, i))
            end
        end
        for i = 1, math.min(ahead, #others) do yield(others[i]) end
        for _, one in ipairs(ours) do yield(one) end
        for i = ahead + 1, #others do yield(others[i]) end
    end
    for cand in translation:iter() do
        if not ours then
            yield(cand)
        else
            if cand.type == "ay_info" then
                ours[#ours + 1] = notes[cand.text] and ShadowCandidate(cand, cand.type, cand.text, notes[cand.text]) or cand
            else
                others[#others + 1] = cand
            end
            if #others >= 8 then
                flush()
                ours = nil
            end
        end
    end
    if ours then flush() end
end

function F.func(translation, env)
    local typed = env.engine.context.input
    if typed:byte(1) == 0x69 then return inform(translation, typed) end
    local held, waiting = {}, typed:byte(1) == 0x75   -- u: until the English word turns up
    local count = 0
    for cand in translation:iter() do
        count = count + 1
        local own = cand.type:sub(1, 3) == "ay_"
        if own and notes[cand.text] then cand = ShadowCandidate(cand, cand.type, cand.text, notes[cand.text]) end
        if waiting and not own and cand.text:lower() == typed then
            waiting = false
            yield(cand)
        elseif waiting and count <= 80 then
            held[#held + 1] = cand
        else
            for _, one in ipairs(held) do yield(one) end
            held, waiting = {}, false
            yield(cand)
        end
    end
    for _, one in ipairs(held) do yield(one) end
end

return { P = P, T = T, F = F }
