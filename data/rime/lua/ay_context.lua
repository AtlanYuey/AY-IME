-- AY-IME: the text in front of the caret, for choosing the next word.
--
-- librime looks at the word it wrote last. It knows nothing of the text before that, nor of a caret
-- that was put somewhere else. The front end hands over the characters in front of the caret as the
-- property "ay_before" when a new word begins; the language model finds them as if just written.
local M = {}

function M.init(env)
    env.connection = env.engine.context.property_update_notifier:connect(function(context, name)
        if name ~= "ay_before" then return end
        local history = context.commit_history
        local text = context:get_property("ay_before")
        history:clear()
        if text ~= "" then history:push("ay_before", text) end
    end)
end

function M.fini(env)
    if env.connection then env.connection:disconnect() end
end

function M.func(_, _)
    return 2   -- kNoop: every key goes on to the next one
end

return M
