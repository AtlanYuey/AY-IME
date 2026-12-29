-- AY-IME: learned words and all others in one order.
--
-- librime lists every word that was ever chosen in front of all others with the same pinyin, and
-- lets the language model sort only within these two groups. Choosing 区 once put it in front of 去
-- for good, even behind 我们一起. Here a learned word still comes first by default, but another one
-- that fits the text in front of it clearly better goes ahead of it.
--
-- The engine counts a learned word by how often it was chosen and forgets how common it is by
-- itself. For a single character that matters: 事, chosen once behind 一件, is no reason to offer it
-- before 是 everywhere. So a character starts from its own frequency and comes up a little more each
-- time it is chosen; a rare one from a name is the first after about three times.
--
-- With only the initials typed, nobody said which word is meant: "l" may be 了 as well as 里, whatever was
-- chosen for "li". There, learned words count by how much they are used, among all others; only what was
-- chosen for the same initials before (ay_learn.lua) comes first. Words of the topics that the user writes
-- about come up as well (ay_topics.lua).
--
-- How common a character is by itself, the dictionary does not know well: it was counted in written
-- text. ay_chars.txt says it for one syllable or one letter, counted in sentences that people say.
--
-- The engine's own language model sees the few characters right in front. If the front end has the
-- small model that reads the whole text (shared/sense), it is asked for the first words, too: the
-- property "ay_ask" goes out, and the answer is in the file that the property "ay_sense" names.
local topics, learn = require("ay_topics"), require("ay_learn")

local M = { asked = 0 }

local LIMIT = 32             -- as many as the language model has looked at
-- How much better (natural logarithm) another word has to fit than one that was chosen once; a word
-- that was chosen often gives way less easily.
local LEARNED_CHAR = 1.2
local LEARNED_WORD = 5
local NEAR = 0.7             -- how much the text in front counts for a single letter, which says so little
local SHORT = math.log(0.5)  -- what the engine takes off for a syllable of which only the initial is there
local AGAIN = 4              -- a word that was chosen for the same initials before

-- What both say together. The engine's scores lie far apart for words that go with the one in front
-- (上班 against 上半), which must not settle it alone, and the more often a word was chosen the less
-- the model can push it down. Found with tools/sense, see docs/SENSE.md.
local ASKED = 12             -- AY_SENSE_WORDS
local SENSE = 2              -- how much the model counts
local CLOSE, BEYOND = 2, 0.5 -- the engine's lead counts by half behind the first two points
local HOLD = 6               -- the most that the model takes from a word that was chosen once
local AGAINST = 1            -- how much of what ay_chars.txt says counts no more: the model knows it itself

local chars                  -- ay_chars.txt
local spoken = {}            -- keys → { character → logarithm of how likely it is meant, least = … }, or false

local function common(keys)
    local list = spoken[keys]
    if list ~= nil then return list end
    if not chars then
        local file = io.open(rime_api.get_shared_data_dir() .. "/ay_chars.txt", "rb")
        chars = "\n" .. (file and file:read("a") or "")
        if file then file:close() end
    end
    list = false
    local _, at = chars:find("\n" .. keys .. "\t", 1, true)
    if at then
        list = { least = 0 }
        for char, number in chars:sub(at + 1, chars:find("\n", at + 1, true)):gmatch("([^%d\n]+)(%d+)") do
            list[char] = tonumber(number) / -100
            list.least = math.min(list.least, list[char])
        end
    end
    spoken[keys] = list
    return list
end

--- The words chosen for the front part of the letters.
local function chosen(context)
    local text = ""
    for _, segment in ipairs(context.composition:toSegmentation():get_segments()) do
        if segment.status ~= "kSelected" and segment.status ~= "kConfirmed" then break end
        local cand = segment:get_selected_candidate()
        text = text .. (cand and cand.text or "")
    end
    return text
end

--- Puts what the model thinks into the scores. `list` has the best words first.
local function sense(env, list)
    local context = env.engine.context
    local path = context:get_property("ay_sense")
    if path == "" or #list < 2 then return false end
    local front = chosen(context)
    if (utf8.len(context:get_property("ay_line") .. front) or 0) < 2 then return false end
    M.asked = M.asked + 1
    local ask = { tostring(M.asked), front }
    for i = 1, math.min(#list, ASKED) do ask[#ask + 1] = list[i].cand.text end
    context:set_property("ay_ask", table.concat(ask, "\t"))
    local file = io.open(path, "rb")
    if not file then return false end
    local numbers = {}
    for number in (file:read(256) or ""):gmatch("%-?%d+") do numbers[#numbers + 1] = tonumber(number) end
    file:close()
    if numbers[1] ~= M.asked or #numbers ~= #ask - 1 then return false end
    local top, best = -math.huge, -math.huge
    for _, item in ipairs(list) do item.score = item.score - (item.shift or 0) * AGAINST end
    for i = 2, #numbers do
        top, best = math.max(top, list[i - 1].score), math.max(best, numbers[i])
    end
    for i, item in ipairs(list) do
        if i > ASKED then
            item.score = -math.huge   -- not asked for: they stay behind, in their order
        else
            local behind, less = top - item.score, SENSE * (best - numbers[i + 1]) / 100
            if behind > CLOSE then behind = CLOSE + (behind - CLOSE) * BEYOND end
            if item.learned then less = math.min(less, HOLD / math.max(1, item.times)) end
            item.score = -behind - less
        end
        item.place = i
    end
    return true
end

local function sort(list)
    table.sort(list, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return a.place < b.place
    end)
end

function M.init(env)
    env.base = env.engine.schema.config:get_double("translator/initial_quality") or 0
    env.dictionary = Memory(env.engine, env.engine.schema)
    env.known, env.kept = {}, 0
    if not env.dictionary then return end
    topics.open(env.dictionary)
    env.written = env.engine.context.commit_notifier:connect(function(context)
        learn.written(env.dictionary, context, topics.chosen)
    end)
end

function M.fini(env)
    if env.written then env.written:disconnect() end
    if env.dictionary and env.dictionary.disconnect then env.dictionary:disconnect() end
    env.written, env.dictionary, env.known = nil, nil, nil
end

--- How common the characters for these keys are by themselves (natural logarithm).
local function frequencies(env, keys)
    local list = env.known[keys]
    if list then return list end
    list = {}
    if env.dictionary and env.dictionary:dict_lookup(keys, false, 200) then
        for entry in env.dictionary:iter_dict() do
            list[entry.text] = math.max(list[entry.text] or -math.huge, entry.weight)
        end
    end
    if env.kept >= 100 then env.known, env.kept = {}, 0 end
    env.known[keys], env.kept = list, env.kept + 1
    return list
end

local TONES = { a = "āáǎà", e = "ēéěè", i = "īíǐì", o = "ōóǒò", u = "ūúǔù", v = "üǖǘǚǜ", n = "ńňǹ" }
local toneless = {}
for letter, list in pairs(TONES) do
    for _, code in utf8.codes(list) do toneless[utf8.char(code)] = letter end
end
local DIGITS = {}
for digit, list in pairs({ "", "abc", "def", "ghi", "jkl", "mno", "pqrs", "tuv", "wxyz" }) do
    for letter in list:gmatch(".") do DIGITS[letter] = tostring(digit) end
end

--- A syllable the way it is typed, by letters or on nine keys.
local function typed(code, digits)
    local text = code:gsub(utf8.charpattern, toneless)
    return digits and text:gsub(".", DIGITS) or text
end

--- How much a chosen word comes up. `best` is the most common of the others.
local function learned(env, item, keys, best, ahead)
    local times = math.max(1, item.times)
    if item.full then
        if not item.single then return ahead + math.log(times) + LEARNED_WORD end
        local own = item.own
        local up = own and own - item.alone + math.max(0, best - own) * (1 - 1 / times) or ahead
        return up + math.log(times) + LEARNED_CHAR
    end
    -- What it is used, and what it is by itself.
    return item.own and math.log(math.exp(item.alone) + math.exp(item.own)) - item.alone or 0
end

--- How common the characters among the candidates are by themselves: `own`.
local function weigh(env, found, keys)
    local list, sum = #keys <= 6 and common(keys), 0
    for _, item in ipairs(found) do
        if item.single then
            if not item.learned then
                item.own = item.alone
            elseif item.full then
                item.own = frequencies(env, keys)[item.cand.text]
            else
                item.own = frequencies(env, typed(item.cand.comment, keys:match("^%d")))[item.cand.text]
                item.own = item.own and item.own + SHORT
            end
            if item.own then sum = sum + math.exp(item.own) end
        end
    end
    if not list or sum == 0 then return false end
    sum = math.log(sum)
    for _, item in ipairs(found) do
        if item.own then
            local likely = list[item.cand.text]
            local own = likely and sum + likely or math.min(item.own, sum + list.least)
            if not item.learned then
                item.shift = own - item.alone
                -- Rounded, or equal ones lose their order.
                local far = item.score - item.alone
                item.score, item.alone = math.floor((own + far * (#keys == 1 and NEAR or 1)) * 1e6 + 0.5) / 1e6, own
            end
            item.own = own
        end
    end
    return true
end

function M.func(input, env)
    local all, places, found = {}, {}, {}
    local stop, n, chosen_before, moved = nil, 0, 0, false
    local keys, rest
    local next_one, state, control = input:iter()
    for cand in next_one, state, control do
        n = n + 1
        all[n] = cand
        if not stop then
            stop = cand._end
            keys = env.engine.context.input:sub(cand.start + 1, stop):gsub("[ ']", "")
            rest = #env.engine.context.input - cand.start
        end
        local kind = cand.type
        if cand._end == stop and (kind == "user_phrase" or kind == "phrase") then
            -- quality = exp(weight of the word alone) + initial_quality + share of the letters that
            -- spell a syllable in full; weight = weight of the word alone + how well it fits
            local phrase, value = cand:to_phrase(), cand.quality - env.base
            local spelled = math.floor(value * rest + 1e-6)
            local alone = value - spelled / rest
            if phrase and alone > 1e-13 and alone < 1 then
                alone = math.log(alone)
                local item = {
                    cand = cand, place = n, alone = alone, score = phrase.weight,
                    learned = kind == "user_phrase", full = spelled >= #keys, single = utf8.len(cand.text) == 1,
                }
                if item.learned then
                    item.times = phrase.entry.commit_count
                    chosen_before = chosen_before + 1
                end
                places[#places + 1] = n
                found[#found + 1] = item
            end
        end
        if n == LIMIT then break end
    end
    if #found > 1 then
        local mixed = chosen_before > 0 and chosen_before < #found
        moved = weigh(env, found, keys)
        local bestLearned, bestOther = -math.huge, -math.huge   -- without regard to the text in front
        for _, item in ipairs(found) do
            if item.learned then bestLearned = math.max(bestLearned, item.alone)
            else bestOther = math.max(bestOther, item.alone) end
        end
        local ahead = mixed and math.max(0, bestOther - bestLearned) or 0
        local again = not found[1].full and learn.choices(keys)
        for _, item in ipairs(found) do
            local up = topics.lift(item.cand.text)
            if item.learned and mixed then up = up + learned(env, item, keys, bestOther, ahead) end
            local times = again and again[item.cand.text]
            if times then up = up + (#keys > 1 and AGAIN + math.log(times) or math.log(1 + times)) end
            if up ~= 0 then item.score, moved = item.score + up, true end
        end
        -- Otherwise the engine has put them into the order of their scores itself.
        if moved or mixed then sort(found) end
        if found[1].full and sense(env, found) then sort(found) end
    end
    for i, item in ipairs(found) do all[places[i]] = item.cand end
    for i = 1, n do yield(all[i]) end
    if n == LIMIT then
        for cand in next_one, state, control do yield(cand) end
    end
end

return M
