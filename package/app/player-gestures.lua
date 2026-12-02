local mp = require("mp")
local settings = { time_ms = 500, tolerance_x = 8, tolerance_y = 8 }
require("mp.options").read_options(settings, "67gestures")

local double_click_seconds = settings.time_ms / 1000
local pending, pressed

local function mouse_position()
    return mp.get_property_native("mouse-pos") or { x = 0, y = 0 }
end

local function nearby(a, b)
    return math.abs(a.x - b.x) <= settings.tolerance_x and math.abs(a.y - b.y) <= settings.tolerance_y
end

local function send(gesture)
    mp.commandv("script-message", "67-video-gesture", gesture)
end

local function clear_pending()
    if pending then
        pending.timer:kill()
        pending = nil
    end
end

local function begin_click(point)
    local now = mp.get_time()
    local is_double = pending and now - pending.started <= double_click_seconds and nearby(pending.point, point)
    if pending then
        clear_pending()
        if not is_double then send("single") end
    end
    return { point = point, started = now, is_double = is_double }
end

local function finish_click(click, point, canceled)
    if not click then return end
    if canceled or not nearby(click.point, point) then
        if click.is_double then send("single") end
        return
    end
    if click.is_double then
        send("double")
        return
    end
    local remaining = double_click_seconds - (mp.get_time() - click.started)
    if remaining <= 0 then
        send("single")
        return
    end
    click.timer = mp.add_timeout(remaining, function()
        pending = nil
        send("single")
    end)
    pending = click
end

mp.add_forced_key_binding("MBTN_LEFT", "67-video-click", function(event)
    local point = mouse_position()
    if event.event == "down" then
        pressed = begin_click(point)
    elseif event.event == "up" then
        local click = pressed
        pressed = nil
        finish_click(click, point, event.canceled)
    elseif event.event == "press" then
        finish_click(begin_click(point), point, false)
    end
end, { complex = true })
