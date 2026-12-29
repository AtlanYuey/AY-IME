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
-- The engine's own language model sees the few characters right in front. If the front end has the
-- small model that reads the whole text (shared/sense), it is asked for the first words, too: the
-- property "ay_ask" goes out, and the answer is in the file that the property "ay_sense" names.
local M = { asked = 0 }

local LIMIT = 32             -- as many as the language model has looked at
-- How much better (natural logarithm) another word has to fit than one that was chosen once; a word
-- that was chosen often gives way less easily.
local LEARNED_CHAR = 2
local LEARNED_WORD = 5

-- What both say together. The engine's scores lie far apart for words that go with the one in front
-- (上班 against 上半), which must not settle it alone, and the more often a word was chosen the less
-- the model can push it down. Found with tools/sense, see docs/SENSE.md.
local ASKED = 12             -- AY_SENSE_WORDS
local SENSE = 2              -- how much the model counts
local CLOSE, BEYOND = 2, 0.5 -- the engine's lead counts by half behind the first two points
local HOLD = 6               -- the most that the model takes from a word that was chosen once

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
    env.base = (env.engine.schema.config:get_double("translator/initial_quality") or 0) + 1
    env.dictionary = Memory(env.engine, env.engine.schema)
    env.known, env.kept = {}, 0
end

function M.fini(env)
    if env.dictionary and env.dictionary.disconnect then env.dictionary:disconnect() end
    env.dictionary, env.known = nil, nil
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

function M.func(input, env)
    local all, places, found = {}, {}, {}
    local stop, n, learned, others = nil, 0, 0, 0
    local bestLearned, bestOther = -math.huge, -math.huge   -- without regard to the text in front
    local next_one, state, control = input:iter()
    for cand in next_one, state, control do
        n = n + 1
        all[n] = cand
        stop = stop or cand._end
        local kind = cand.type
        if cand._end == stop and (kind == "user_phrase" or kind == "phrase") then
            -- quality = exp(weight of the word alone) + initial_quality + share of the input in full
            -- spelling; weight = weight of the word alone + how well it fits
            local phrase, alone = cand:to_phrase(), cand.quality - env.base
            if phrase and alone > 0 and alone < 1 then
                alone = math.log(alone)
                local item = { cand = cand, place = n, alone = alone, score = phrase.weight, learned = kind == "user_phrase" }
                if item.learned then
                    item.times = phrase.entry.commit_count
                    learned, bestLearned = learned + 1, math.max(bestLearned, alone)
                else
                    others, bestOther = others + 1, math.max(bestOther, alone)
                end
                places[#places + 1] = n
                found[#found + 1] = item
            end
        end
        if n == LIMIT then break end
    end
    if learned > 0 and others > 0 then
        local ahead = math.max(0, bestOther - bestLearned)
        for _, item in ipairs(found) do
            if item.learned then
                local times, up, bonus = math.max(1, item.times), ahead, LEARNED_WORD
                if utf8.len(item.cand.text) == 1 then
                    bonus = LEARNED_CHAR
                    local keys = env.engine.context.input:sub(item.cand.start + 1, item.cand._end)
                    local own = frequencies(env, keys)[item.cand.text]
                    if own then up = own - item.alone + math.max(0, bestOther - own) * (1 - 1 / times) end
                end
                item.score = item.score + up + math.log(times) + bonus
            end
        end
    end
    -- Without a learned word the engine has put them into the order of their scores itself.
    if learned > 0 and others > 0 then sort(found) end
    if sense(env, found) then sort(found) end
    for i, item in ipairs(found) do all[places[i]] = item.cand end
    for i = 1, n do yield(all[i]) end
    if n == LIMIT then
        for cand in next_one, state, control do yield(cand) end
    end
end

return M
