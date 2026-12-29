-- AY-IME: what the engine does not learn by itself.
--
-- Letters: the engine knows how often a word was chosen, but not by which letters. Whoever picks 原神
-- for "ys" wants it there again, while 里, chosen for "li", has no business in front of 了 for "l". So the
-- choices for initials are kept by their letters, in ay_letters.txt in the user folder.
--
-- Pieces: a name that is not in any dictionary gets picked character by character. If these are written
-- one after the other, they become a word, so that the next time it is found as a whole.
local M = {}

local MOST = 1500            -- letters remembered
local LONGEST = 4            -- characters of a word made of pieces
local SOON = 6               -- seconds between two pieces, if the text in front of the caret is unknown
-- Next to these a single character is hardly ever part of a word.
local LOOSE = "的了吗呢吧啊呀嘛哦嗯哈是我你您他她它们在不就也都和与或有没说要去来到很太更最这那哪个着过还又再把被让给跟对向从比但而所以可能会想看做用"

local letters, order         -- letters → { word → how often }; the letters by age
local last                   -- the piece written last
local seen = {}              -- pairs written once, both at the first try
local loose

local function path() return rime_api.get_user_data_dir() .. "/ay_letters.txt" end

local function remember(keys, text)
    local words = letters[keys]
    if not words then
        words = {}
        letters[keys], order[#order + 1] = words, keys
    end
    words[text] = (words[text] or 0) + 1
end

local function read()
    letters, order = {}, {}
    local file = io.open(path(), "rb")
    if not file then return end
    local lines = 0
    for line in file:lines() do
        local keys, text = line:match("^([%w']+)\t([^\t\r]+)")
        if keys then remember(keys, text) end
        lines = lines + 1
    end
    file:close()
    if lines <= MOST * 4 then return end
    -- Every choice adds a line. Now and then only the later ones stay.
    file = io.open(path(), "wb")
    if not file then return end
    for i = math.max(1, #order - MOST + 1), #order do
        for text, times in pairs(letters[order[i]]) do
            for _ = 1, math.min(times, 3) do file:write(order[i], "\t", text, "\n") end
        end
    end
    file:close()
end

--- What was chosen for these letters so far, or nil: { word → how often }
function M.choices(keys)
    if not letters then read() end
    return letters[keys]
end

local function is_loose(text)
    if not loose then
        loose = {}
        for _, code in utf8.codes(LOOSE) do loose[code] = true end
    end
    return utf8.len(text) == 1 and loose[utf8.codepoint(text)] or false
end

local function store(memory, piece, times)
    local entry = DictEntry()
    entry.text, entry.custom_code = piece.text, piece.code .. " "
    memory:update_userdict(entry, times, "")
end

--- Two pieces that belong together become a word.
local function join(memory, context, piece)
    local before = last
    last = piece
    if not before then return end
    local long = utf8.len(before.text) + utf8.len(piece.text)
    if long > LONGEST or (utf8.len(before.text) > 1 and utf8.len(piece.text) > 1 and not before.made) then return end
    if is_loose(before.text) or is_loose(piece.text) then return end
    local front = context:get_property("ay_before")
    if front ~= "" then
        if front:sub(-#before.text) ~= before.text then return end
    elseif os.time() - before.time > SOON then
        return
    end
    local whole = {
        text = before.text .. piece.text, code = before.code .. " " .. piece.code,
        searched = before.searched or piece.searched, time = piece.time, made = true,
    }
    -- Picked from further back: it was a search, and once is enough. Otherwise only the second time.
    if not whole.searched and not seen[whole.text] then
        seen[whole.text] = true
        whole.made = false
    else
        store(memory, whole, 1)
        if before.made then store(memory, before, -1) end   -- 纳西 was only the way to 纳西妲
    end
    last = whole
end

--- Called for everything that is written. `tell(word)` hears each word.
function M.written(memory, context, tell)
    local segments = context.composition:toSegmentation():get_segments()
    local piece = { text = "", code = "", searched = false, time = os.time() }
    local pieces = 0
    for _, segment in ipairs(segments) do
        local cand = segment:get_selected_candidate()
        local phrase = cand and cand:get_genuine():to_phrase()
        if not phrase then
            if cand or segment._end > segment.start then last = nil return end   -- letters, signs
        else
            local code = table.concat(memory:decode(phrase.entry.code), " ")
            if code == "" then last = nil return end
            pieces = pieces + 1
            piece.text = piece.text .. phrase.text
            piece.code = piece.code == "" and code or piece.code .. " " .. code
            piece.searched = piece.searched or segment.selected_index > 0
            tell(phrase.text)
            if #segments == 1 and segment.start == 0 and segment._end == #context.input then
                local keys = context.input:gsub("[ ']", "")
                if #keys < utf8.len((code:gsub(" ", ""))) and keys:match("^%w+$") then
                    M.choices(keys)
                    remember(keys, phrase.text)
                    local file = io.open(path(), "ab")
                    if file then
                        file:write(keys, "\t", phrase.text, "\n")
                        file:close()
                    end
                end
            end
        end
    end
    if pieces == 0 then last = nil return end
    join(memory, context, piece)
end

return M
