-- AY-IME: what a word can also be written as, by the text in front of it.
--
-- Behind a number the words that go with numbers come first, and the sign of the first one right
-- behind it: 30 du -> 度 ℃ °, 酒精 30 du -> 度 ° %vol, 5 ke -> 克 g. Words for a mood or a thing bring
-- an emoji and a face, further back. The tables are ay_units.txt and ay_faces.txt.
local M = {}

local LIMIT = 40             -- candidates looked at
-- Words that go with a number. The engine knows nothing of numbers: 3 sheng began with 生.
local COUNTERS = {
    -- in the order of the engine
    "个元块度成年月日号点分秒天岁人次倍米克斤升吨亩里寸尺层楼栋件张条本只双对台辆位名家瓶包箱袋遍场局节万亿千百周期级集"
        .. "组排首篇句字多几头匹艘片户套座段圈滴盘桌口代角毛折环磅瓦伏安兆寸码页时",
    -- behind those with the same sound
    "份颗棵课刻间章平杯碗朵幅副支枝根架队届季版班乘除加减比至到回盒枚部步英",
}
-- These have a word with the same sound that is as likely behind a number: they come second.
local SOFT = "页时盒回根枚部步码班版除"
local LONG = "分钟 小时 公里 公斤 个月 星期 礼拜 点钟 点半 刻钟 年级 号楼 层楼 块钱 毛钱 万元 亿元 千元 百元 美元 日元 欧元 英镑 "
    .. "港币 韩元 分之 公顷 左右 以上 以下 以内 多个 多年 个人 岁了 点了 年前 天前 小时前 分钟前"

local units, faces, weight, soft

local function lines(name)
    local file = io.open(rime_api.get_shared_data_dir() .. "/" .. name, "r")
    if not file then return function() end end
    local next_line = file:lines()
    return function()
        while true do
            local line = next_line()
            if not line then file:close(); return nil end
            line = line:gsub("[\r\n]+$", "")
            if line ~= "" and line:sub(1, 1) ~= "#" then return line end
        end
    end
end

local function split(text, separator)
    local list = {}
    for part in (text .. separator):gmatch("(.-)" .. separator) do
        if part ~= "" then list[#list + 1] = part end
    end
    return list
end

local function load()
    units, faces, weight, soft = {}, {}, {}, {}
    for rank, list in ipairs(COUNTERS) do
        for _, code in utf8.codes(list) do weight[utf8.char(code)] = rank end
    end
    for _, code in utf8.codes(SOFT) do soft[utf8.char(code)] = true end
    for _, word in ipairs(split(LONG, " ")) do weight[word] = 1 end
    for line in lines("ay_units.txt") do
        local part = split(line, "\t")
        local unit = { signs = split(part[2] or "", " "), cases = {} }
        for _, case in ipairs(split(part[3] or "", ";")) do
            local words, signs = case:match("^%s*(.-): (.+)$")
            if words then unit.cases[#unit.cases + 1] = { words = split(words, "|"), signs = split(signs, " ") } end
        end
        units[part[1]] = unit
        weight[part[1]] = weight[part[1]] or 1
    end
    for line in lines("ay_faces.txt") do
        local part = split(line, "\t")
        local list = {}
        for i = 2, #part do list[#list + 1] = part[i] end
        for _, word in ipairs(split(part[1], " ")) do faces[word] = list end
    end
end

-- The signs for `unit` behind `text`: those of the last word in front that says what the number is.
local function signs(unit, text)
    local best, place = unit.signs, 0
    for _, case in ipairs(unit.cases) do
        for _, word in ipairs(case.words) do
            local from, at = 1, nil
            repeat
                at = text:find(word, from, true)
                if at then
                    if at > place then best, place = case.signs, at end
                    from = at + 1
                end
            until not at
        end
    end
    return best
end

-- The end of what was written: the property "ay_line" from the front end, or what librime saw itself.
local function before(context)
    local line = context:get_property("ay_line")
    if line and line ~= "" then return line end
    local parts = {}
    for _, record in ipairs(context.commit_history:to_table()) do parts[#parts + 1] = record.text end
    local text = table.concat(parts)
    if #text > 120 then text = text:sub(-120) end
    return text
end

function M.init(env)
    if not units then load() end
    local config = env.engine.schema.config
    env.faces = config:get_bool("ay_symbols/faces") ~= false
    env.face_at = config:get_int("ay_symbols/face_at") or 4
end

function M.func(input, env)
    local next_one, state, control = input:iter()
    local first = next_one(state, control)
    if not first then return end
    local all, n = { first }, 1
    local segment = env.engine.context.composition:back()
    local start, stop = first.start, first._end
    local typed = env.engine.context.input:sub(start + 1, stop)
    local text = start == 0 and before(env.engine.context) or ""
    local number = #typed > 1 and text:find("%d%s?$")
    local list = env.faces and not number and segment and faces[first.text] or
        env.faces and not number and segment and faces[first:get_genuine().text]
    if not number and not list then
        yield(first)
        for cand in next_one, state, control do yield(cand) end
        return
    end
    while n < LIMIT do
        local cand = next_one(state, control)
        if not cand then break end
        n = n + 1
        all[n] = cand
    end

    local extra, shown = {}, {}
    local function add(kind, words)
        for _, word in ipairs(words) do
            if not shown[word] then
                shown[word] = true
                local cand = Candidate(kind, start, stop, word, "")
                cand.preedit = first.preedit
                cand.quality = first.quality
                extra[#extra + 1] = cand
            end
        end
    end
    local out = {}
    if number then
        local counters, ahead = {}, {}
        for i, cand in ipairs(all) do
            local rank = cand._end == stop and weight[cand.text]
            if rank then counters[#counters + 1] = { cand = cand, place = i, rank = rank + (soft[cand.text] and 9 or 0) } end
        end
        table.sort(counters, function(a, b)
            if a.rank ~= b.rank then return a.rank < b.rank end
            return a.place < b.place
        end)
        local best = counters[1]
        if best then
            -- An uncertain one leaves the engine's first word where it is.
            if best.rank > 9 and best.place > 1 then out[1] = first; ahead[1] = true end
            for i = 1, math.min(3, #counters) do
                local item = counters[i]
                if i == 1 or (not ahead[item.place] and item.rank < 9) then
                    out[#out + 1] = item.cand
                    ahead[item.place] = true
                    local unit = #extra == 0 and units[item.cand.text]
                    if unit then
                        add("ay_sign", signs(unit, text))
                        for _, cand in ipairs(extra) do out[#out + 1] = cand end
                    end
                end
            end
        end
        for i, cand in ipairs(all) do
            if not ahead[i] and not shown[cand.text] then out[#out + 1] = cand end
        end
    else
        add("ay_face", list)
        -- Two behind the words, in front of those for a part of the input; the others further back.
        local given = 0
        local function give(count)
            while given < math.min(count, #extra) do
                given = given + 1
                out[#out + 1] = extra[given]
            end
        end
        for i, cand in ipairs(all) do
            if i > 1 and (i >= env.face_at or cand._end ~= stop) then give(2) end
            if #out >= env.face_at + 7 then give(#extra) end
            if not shown[cand.text] then out[#out + 1] = cand end
        end
        give(#extra)
    end
    for _, cand in ipairs(out) do yield(cand) end
    if n == LIMIT then
        for cand in next_one, state, control do
            if not shown[cand.text] then yield(cand) end
        end
    end
end

return M
