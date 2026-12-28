-- AY-IME: learned words and all others in one order.
--
-- librime lists every word that was ever chosen in front of all others with the same pinyin, and
-- lets the language model sort only within these two groups. Choosing 区 once put it in front of 去
-- for good, even behind 我们一起. Here a learned word still comes first by default, but another one
-- that fits the text in front of it clearly better goes ahead of it.
local M = {}

local LIMIT = 32             -- as many as the language model has looked at
-- How much better (natural logarithm) another word has to fit than one that was chosen once; a word
-- that was chosen often gives way less easily.
local LEARNED_CHAR = 2
local LEARNED_WORD = 5

function M.init(env)
    env.base = (env.engine.schema.config:get_double("translator/initial_quality") or 0) + 1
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
                local item = { cand = cand, place = n, score = phrase.weight, learned = kind == "user_phrase" }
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
                item.score = item.score + ahead + math.log(math.max(1, item.times)) +
                    (utf8.len(item.cand.text) == 1 and LEARNED_CHAR or LEARNED_WORD)
            end
        end
        table.sort(found, function(a, b)
            if a.score ~= b.score then return a.score > b.score end
            return a.place < b.place
        end)
        for i, item in ipairs(found) do all[places[i]] = item.cand end
    end
    for i = 1, n do yield(all[i]) end
    if n == LIMIT then
        for cand in next_one, state, control do yield(cand) end
    end
end

return M
