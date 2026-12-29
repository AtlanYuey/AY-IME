-- AY-IME: pinyin with a typo in it. nijao → 你好
--
-- What was typed is read as syllables in which now and then a key was missed for the one beside it,
-- two letters changed places, one is missing or there is one too many. How likely the syllables follow
-- one another (ay_syllables.bin, made by tools/typos/build_syllables.py) decides between the readings.
-- If one with a typo is more likely than the letters as they are, the engine is asked for its words,
-- and they are placed by how well they do against what the letters give as they are.
local M = {}

-- Natural logarithms of how often such things happen.
local BESIDE, ABOVE = -5.0, -5.8           -- a key beside the right one; in the row above or below
local SWAPPED = -5.3
local DOUBLED, SLIPPED, EXTRA = -5.5, -7.0, -9.5
local MISSING = -6.0
local FIRST = -0.7                         -- the first letter of a syllable is wrong less often
local SHORT, SHORT_AGAIN = -4.0, -0.7      -- only the first letter of a syllable, on purpose
local LONGEST = 7                          -- letters typed for one syllable
local PLAIN, CHANGED = 3, 7                -- readings kept at every letter: without and with typos

local names, ids, N, data, base            -- syllables, 1-based; the row of `begin` is 0
local prefixes = {}                        -- "zh" → the syllables that begin with it

local ROWS = { "qwertyuiop", "asdfghjkl", "zxcvbnm" }
local beside = {}
do
    local at = {}
    for y, row in ipairs(ROWS) do
        for x = 1, #row do at[row:sub(x, x)] = { x + (y == 2 and 0.5 or y == 3 and 1.5 or 0), y } end
    end
    for a, p in pairs(at) do
        beside[a] = {}
        for b, q in pairs(at) do
            local dx, dy = math.abs(p[1] - q[1]), math.abs(p[2] - q[2])
            if a ~= b and dy == 0 and dx < 1.1 then beside[a][b] = BESIDE
            elseif dy == 1 and dx < 0.6 then beside[a][b] = ABOVE end
        end
    end
end

function M.load(path)
    local file = io.open(path, "rb")
    if not file then return false end
    local all = file:read("a")
    file:close()
    local cut = all:find("\n", 1, true)
    if not cut then return false end
    names, ids, prefixes = {}, {}, {}
    for name in all:sub(1, cut - 1):gmatch("%S+") do
        names[#names + 1] = name
        ids[name] = #names
        for n = 1, #name do
            local head = name:sub(1, n)
            prefixes[head] = prefixes[head] or {}
            table.insert(prefixes[head], #names)
        end
    end
    N, data, base = #names, all, cut
    return #all == cut + (N + 1) * N
end

local function follows(previous, id)
    return data:byte(base + previous * N + id) * -0.1
end

-- Any of the syllables that begin with these letters.
local sums = {}
local function begins(previous, head)
    local list = prefixes[head]
    if not list then return nil end
    local key = previous .. head
    local sum = sums[key]
    if not sum then
        sum = 0
        for _, id in ipairs(list) do sum = sum + math.exp(follows(previous, id)) end
        sum = math.log(sum)
        sums[key] = sum
    end
    return sum
end

-- The syllables that these letters were meant to be with one typo, and what that costs.
local nears, nearCount = {}, 0
local function near(typed)
    local known = nears[typed]
    if known then return known end
    local best = {}
    local function try(text, cost)
        local id = ids[text]
        if id and #text > 1 and (not best[id] or best[id] < cost) then best[id] = cost end
    end
    local n = #typed
    for p = 1, n do
        local head, c, tail = typed:sub(1, p - 1), typed:sub(p, p), typed:sub(p + 1)
        local first = p == 1 and FIRST or 0
        for b, cost in pairs(beside[c]) do try(head .. b .. tail, cost + first) end
        if n > 2 then
            local before, behind = typed:sub(p - 1, p - 1), tail:sub(1, 1)
            local cost = EXTRA
            if p > 1 and c == before then cost = DOUBLED
            elseif (before ~= "" and beside[c][before]) or (behind ~= "" and beside[c][behind]) then cost = SLIPPED end
            try(head .. tail, cost + first)
        end
        if p < n then try(head .. tail:sub(1, 1) .. c .. tail:sub(2), SWAPPED + first) end
    end
    if n < 6 then
        for p = 0, n do
            local head, tail = typed:sub(1, p), typed:sub(p + 1)
            for b in pairs(beside) do try(head .. b .. tail, MISSING + (p == 0 and FIRST or 0)) end
        end
    end
    local list = {}
    for id, cost in pairs(best) do
        if names[id] ~= typed then list[#list + 1] = { id, cost } end
    end
    table.sort(list, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end return a[1] < b[1] end)
    nearCount = nearCount + 1
    if nearCount > 3000 then nears, nearCount = {}, 0 end
    nears[typed] = list
    return list
end

-- A reading of the first letters: score (all), typing (only the typos and short forms), last (syllable),
-- short (its last one is only a letter), typos, text (what was meant), cuts (where syllables end: typed, meant).
local function better(a, b)
    if a.score ~= b.score then return a.score > b.score end
    return a.text < b.text
end

local function keep(list)
    table.sort(list, better)
    local plain, changed, seen, kept = 0, 0, {}, {}
    for _, r in ipairs(list) do
        local key = r.text .. "|" .. r.last
        if not seen[key] and (r.typos == 0 and plain < PLAIN or r.typos > 0 and changed < CHANGED) then
            seen[key] = true
            if r.typos == 0 then plain = plain + 1 else changed = changed + 1 end
            kept[#kept + 1] = r
        end
    end
    return kept
end

local function extend(r, id, lm, typing, short, typo, meant, to)
    return { score = r.score + lm + typing, typing = r.typing + typing, last = id, short = short,
             typos = r.typos + (typo and 1 or 0), text = r.text .. meant, from = r, to = to, syllable = meant }
end

local START = { score = 0, typing = 0, last = 0, short = false, typos = 0, text = "" }
local chart, charted = { [0] = { START } }, ""

local function fill(typed)
    local same = 0
    while same < #typed and same < #charted and typed:byte(same + 1) == charted:byte(same + 1) do same = same + 1 end
    for j = #chart, same + 1, -1 do chart[j] = nil end
    for j = same + 1, #typed do
        local found = {}
        for i = math.max(0, j - LONGEST), j - 1 do
            local before = chart[i]
            if #before > 0 then
                local piece = typed:sub(i + 1, j)
                local id = ids[piece]
                if id then
                    for _, r in ipairs(before) do found[#found + 1] = extend(r, id, follows(r.last, id), 0, false, false, piece, j) end
                end
                if #piece > 1 then
                    for _, other in ipairs(near(piece)) do
                        for _, r in ipairs(before) do
                            if r.typos < 3 then
                                found[#found + 1] = extend(r, other[1], follows(r.last, other[1]), other[2], false, true, names[other[1]], j)
                            end
                        end
                    end
                end
                if prefixes[piece] and (#piece == 1 and not piece:find("[aeiouv]") or piece == "zh" or piece == "ch" or piece == "sh") then
                    for _, r in ipairs(before) do
                        found[#found + 1] = extend(r, 0, begins(r.last, piece), r.short and SHORT_AGAIN or SHORT, true, false, piece, j)
                    end
                end
            end
        end
        chart[j] = keep(found)
    end
    charted = typed
end

-- The readings of all letters, the last syllable perhaps unfinished: the best one without a typo
-- (nil: there is none), and the best ones with typos.
function M.read(typed, most)
    fill(typed)
    local found = {}
    for _, r in ipairs(chart[#typed]) do
        if not r.short then found[#found + 1] = r end
    end
    for i = math.max(0, #typed - 6), #typed - 1 do
        local piece = typed:sub(i + 1)
        if prefixes[piece] then
            for _, r in ipairs(chart[i]) do
                found[#found + 1] = extend(r, 0, begins(r.last, piece), r.short and SHORT_AGAIN or 0, true, false, piece, #typed)
            end
        end
    end
    table.sort(found, better)
    local plain, changed, seen = nil, {}, {}
    for _, r in ipairs(found) do
        if r.typos == 0 then
            plain = plain or r
        elseif #changed < most and not seen[r.text] then
            seen[r.text] = true
            changed[#changed + 1] = r
        end
    end
    return plain, changed
end

-- In the list of candidates -----------------------------------------------------------------------

local ASK = 3                -- readings that the engine is asked for
local LONG = 20              -- only the best one of so many letters: a whole sentence takes the engine long
local PATIENCE = 0.012       -- seconds; no further reading after that, so that no key has to wait for them
local RANGE = 5              -- how much less likely than the best one they may be
local DOUBT = 2              -- the letters as they are may be this much more likely, and it still asks
local WORDS = 4              -- words offered in all
local FIRST_PLACE = 1        -- by how much the best one has to beat what the letters give, to go first
local FIRST_ANYWAY = 5       -- the same where the letters are whole syllables, or only a few
local SECOND_PLACE = 0       -- and to be offered behind it

-- The letters as typed, with spaces where the syllables of the reading end.
local function shown(typed, reading)
    local cuts = {}
    local r = reading
    while r and r.to do cuts[r.to] = true r = r.from end
    local out = {}
    for i = 1, #typed do
        out[#out + 1] = typed:sub(i, i)
        if cuts[i] and i < #typed then out[#out + 1] = " " end
    end
    return table.concat(out)
end

local function weight(cand)
    local phrase = cand:to_phrase()
    return phrase and phrase.weight
end

M.F = {}

function M.F.init(env)
    if not names then M.load(rime_api.get_shared_data_dir() .. "/ay_syllables.bin") end
    -- Without a dictionary of its own to learn into; what is chosen is learned by the main one.
    env.words = names and Component.Translator(env.engine, "ay_fix", "script_translator")
end

function M.F.fini(env)
    env.words = nil
end

local function corrections(env, typed, first)
    local plain, changed = M.read(typed, ASK)
    if #changed == 0 or (plain and changed[1].score <= plain.score - DOUBT) then return nil end
    local own = first and first._end - first.start == #typed and weight(first)
    if own then own = own + (plain and plain.typing or 0) end
    local found = {}
    local started = os.clock()
    for i, r in ipairs(changed) do
        if i > 1 and (#typed > LONG or os.clock() - started > PATIENCE) then break end
        if r.score > changed[1].score - RANGE then
            local segment = Segment(0, #r.text)
            segment.tags = Set({ "abc" })
            local translation = env.words:query(r.text, segment)
            if translation then
                local n = 0
                for cand in translation:iter() do
                    local w = cand._end == #r.text and weight(cand)
                    if w then found[#found + 1] = { cand = cand, score = w + r.typing, reading = r } end
                    n = n + 1
                    if not w or n == WORDS then break end
                end
            end
        end
    end
    table.sort(found, function(a, b) return a.score > b.score end)
    return found, own, plain and plain.typing == 0
end

function M.F.func(input, env)
    local typed, start
    local context = env.engine.context
    local segment = context.composition:back()
    if env.words and segment and segment:has_tag("abc") and not context:get_option("ascii_mode") then
        typed, start = context.input:sub(segment.start + 1, segment._end), segment.start
        -- Only consonants: short forms on purpose.
        if #typed < 3 or #typed > 40 or typed:find("[^a-z]") or not typed:find("[aeiouv]") then typed = nil end
    end
    if not typed then
        for cand in input:iter() do yield(cand) end
        return
    end
    local next_one, state, control = input:iter()
    local first = next_one(state, control)
    local found, own, whole = corrections(env, typed, first)
    if not found or not found[1] then
        if first then
            yield(first)
            for cand in next_one, state, first do yield(cand) end
        end
        return
    end

    -- What stays in front: an English word that was typed as it is, or a word fixed for these letters.
    local ahead, last = { first }, first
    if first and not own and first._end - first.start == #typed then
        own = math.huge
    end
    for _ = 2, 4 do
        if not last then break end
        last = next_one(state, last)
        ahead[#ahead + 1] = last
    end
    for i, cand in ipairs(ahead) do
        if cand.text:lower() == typed then
            own = math.huge
            if i > 1 then
                table.remove(ahead, i)
                table.insert(ahead, 2, cand)
            end
        end
    end

    local gain = own and found[1].score - own or math.huge
    local offered, seen = {}, {}
    for _, item in ipairs(found) do
        if #offered == WORDS or item.score < found[1].score - RANGE then break end
        local c = item.cand
        if not seen[c.text] then
            seen[c.text] = true
            c.start, c._end = start, start + #typed
            c.preedit = shown(typed, item.reading)
            if first then c.quality = first.quality end
            offered[#offered + 1] = c
        end
    end
    local place = 1
    if gain <= ((whole or #typed < 5) and FIRST_ANYWAY or FIRST_PLACE) then place = 2 end
    if place == 2 and gain <= SECOND_PLACE and own ~= math.huge then offered = {} end
    if own == math.huge or whole then offered = { offered[1] } end
    if place == 1 then
        yield(offered[1])
        if gain < 8 and ahead[1] then yield(table.remove(ahead, 1)) end
    elseif ahead[1] then
        yield(table.remove(ahead, 1))
        if own == math.huge and ahead[1] and ahead[1].text:lower() == typed then yield(table.remove(ahead, 1)) end
        if offered[1] then yield(offered[1]) end
    end
    for i = 2, #offered do yield(offered[i]) end
    for _, cand in ipairs(ahead) do yield(cand) end
    if last then
        for cand in next_one, state, last do yield(cand) end
    end
end

return M
