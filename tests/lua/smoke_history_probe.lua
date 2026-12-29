-- Only appended to disposable copies of SimpleHistory and SimpleBookmark.
-- Observe what the real bindings draw, leaving dispatch and rendering intact.
local show, draw = mp.osd_message, mp.set_osd_ass
function mp.osd_message(text, ...)
    mp.commandv("script-message-to", "smoke_history", "observed-osd", text)
    return show(text, ...)
end
function mp.set_osd_ass(w, h, text)
    mp.commandv("script-message-to", "smoke_history", "observed-ass", text)
    return draw(w, h, text)
end
