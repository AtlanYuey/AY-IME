-- AY-IME: what the user writes about.
--
-- Whoever has chosen 刻晴 and 圣遗物 will soon want 可莉 and 班尼特, too. ay_topics.bin says which words
-- belong to which topic (made by tools/hotwords/build_words.py); the words that were chosen so far say
-- which topics matter here. The words of these topics then come up by themselves, before any of them was
-- chosen. Nothing is stored for it: the personal dictionary says it all, on every device that has it.
local M = {}

local LIFT = 4               -- how far (natural logarithm) the words of a favourite topic come up
local ENOUGH = 4             -- half of it after so many telling words
local NOW, FADE = 2, 0.93    -- the last few words count as well, each less than the one behind it

local data, first, count     -- the table: 6 bytes for each word and topic, sorted by the word's hash
local parent = {}            -- topic → the more general one it is part of
local interest, recent       -- topic → how much the chosen words tell
local strength = {}          -- topic → 0 … 1, worked out from both
local known, kept = {}, 0

local function hash(text)
    local h = 2166136261
    for i = 1, #text do h = ((h ~ text:byte(i)) * 16777619) & 0xFFFFFFFF end
    return h
end

local function read()
    data = ""
    for _, folder in ipairs({ rime_api.get_user_data_dir(), rime_api.get_shared_data_dir() }) do
        local file = io.open(folder .. "/ay_topics.bin", "rb")
        if file then
            local text = file:read("a") or ""
            file:close()
            local head, parents, rows = text:match("^(AYT1\n[^\n]*\n)([^\n]*)\n()")
            if head and (#text - rows + 1) % 6 == 0 then
                data, first, count = text, rows, (#text - rows + 1) // 6
                for number in parents:gmatch("%d+") do parent[#parent + 1] = tonumber(number) end
                return
            end
        end
    end
end

--- The topics of a word: { topic, how much it tells (0 … 1), … }
local function topics(text)
    local list = known[text]
    if list then return list end
    list = {}
    if not data then read() end
    if data ~= "" then
        local want, low, high = hash(text), 0, count
        while low < high do
            local middle = (low + high) // 2
            if string.unpack(">I4", data, first + middle * 6) < want then low = middle + 1 else high = middle end
        end
        while low < count do
            local at, topic, tells = string.unpack(">I4BB", data, first + low * 6)
            if at ~= want then break end
            list[#list + 1], list[#list + 2] = topic, tells / 100
            low = low + 1
        end
    end
    if kept >= 500 then known, kept = {}, 0 end
    known[text], kept = list, kept + 1
    return list
end

local function work_out()
    strength = {}
    for topic, sum in pairs(interest) do
        local now = math.min(1, (recent[topic] or 0) / NOW) * 0.7
        strength[topic] = 1 - (1 - sum / (sum + ENOUGH)) * (1 - now)
    end
    for topic, much in pairs(strength) do
        local general = parent[topic] or 0
        if general > 0 then strength[general] = math.max(strength[general] or 0, much * 0.6) end
    end
end

local function add(text, times)
    local list = topics(text)
    for i = 1, #list, 2 do
        interest[list[i]] = (interest[list[i]] or 0) + list[i + 1] * times
    end
    return list
end

--- Reads the personal dictionary, once.
function M.open(memory)
    if interest then return end
    interest, recent = {}, {}
    if not memory:user_lookup("", true) then return end
    for entry in memory:iter_user() do
        if entry.commit_count > 0 and utf8.len(entry.text) > 1 then
            add(entry.text, math.min(3, 1 + math.log(entry.commit_count)))
        end
    end
    known, kept = {}, 0
    work_out()
end

--- A word was chosen.
function M.chosen(text)
    if not interest or (utf8.len(text) or 0) < 2 then return end
    local list = add(text, 0.5)
    for topic, much in pairs(recent) do recent[topic] = much * FADE end
    for i = 1, #list, 2 do recent[list[i]] = (recent[list[i]] or 0) + list[i + 1] end
    work_out()
end

--- How far a word comes up, natural logarithm.
function M.lift(text)
    if not next(strength) or #text < 6 then return 0 end
    local list, best = topics(text), 0
    for i = 1, #list, 2 do best = math.max(best, strength[list[i]] or 0) end
    return best * LIFT
end

return M
