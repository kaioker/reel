-- Reel inside mpv (Linux, Windows and macOS): Reel's keys, its playlist panel, pasting and dropping, and saving
-- where you are. reel-mpv starts mpv with this script (it's built into reel-mpv) and hands it the session to play.
-- Anything to do with your playlists or reading links is done by reel-mpv itself (`reel-mpv --json …`, see
-- Backend.swift), so it stays in ReelCore — the same code as the Mac app. This script only draws and reacts.
--
-- Written for mpv 0.37 and later (Ubuntu 24.04 has 0.37). Newer mpv adds a few niceties it uses when they're
-- there: reading the clipboard itself (0.40) and typing a name (mp.input, 0.39).
local mp = require "mp"
local utils = require "mp.utils"
local msg = require "mp.msg"
local unpack = unpack or table.unpack

local EXE = os.getenv("REEL_MPV_EXE")
local SESSION_FILE = os.getenv("REEL_MPV_SESSION")
if not EXE or not SESSION_FILE then
    msg.warn("Reel's script is started by reel-mpv; on its own it does nothing")
    return
end

-- MARK: Talking to reel-mpv

--- Runs `reel-mpv --json <args…>`. With `done`, in the background (done gets the answer, or nil); without, waits.
local function backend(args, done)
    local cmd = { name = "subprocess", args = { EXE, "--json", unpack(args) }, capture_stdout = true,
                  capture_stderr = true, playback_only = false }
    local function answer(res)
        if not res or res.status ~= 0 then
            msg.warn("reel-mpv " .. args[1] .. " failed: " .. tostring(res and (res.stderr ~= "" and res.stderr or res.error_string)))
            return nil
        end
        local v = utils.parse_json(res.stdout or "")
        if type(v) == "table" and v.error then msg.warn("reel-mpv " .. args[1] .. ": " .. v.error); return nil end
        return v
    end
    if done then
        mp.command_native_async(cmd, function(ok, res) done(ok and answer(res) or nil) end)
    else
        return answer(mp.command_native(cmd))
    end
end

-- MARK: What's playing

local playlist = nil      -- { id, name } — or nil for things opened on their own (played through once, not kept)
local tracks = {}         -- every track of it, in order (skipped ones too); a track's `entry` is its id in mpv's list
local entry_track = {}    -- mpv playlist entry id → track
local current = nil       -- the track playing
local start_for, start_time = nil, nil   -- start this track at this spot (once)
local last_time, last_duration = nil, nil
local shuffled = false
local panel_open, sel, top = false, 1, 1
local render                                  -- (defined with the panel)

local function index_of(t)
    for i, x in ipairs(tracks) do if x == t then return i end end
end

--- mpv's position (0-based) for one of its entries, or nil.
local function entry_pos(id)
    if not id then return nil end
    local n = mp.get_property_number("playlist-count", 0)
    for i = 0, n - 1 do
        if mp.get_property_number("playlist/" .. i .. "/id") == id then return i end
    end
end

local function current_entry()
    local pos = mp.get_property_number("playlist-pos", -1)
    if pos < 0 then return nil end
    return mp.get_property_number("playlist/" .. pos .. "/id")
end

--- Puts a track at the end of mpv's list and returns its entry id.
local function append_entry(t)
    mp.commandv("loadfile", t.location, "append")
    local n = mp.get_property_number("playlist-count", 0)
    local id = mp.get_property_number("playlist/" .. (n - 1) .. "/id")
    entry_track[id] = t
    t.entry = id
    return id
end

--- mpv's list in the playlist's order (skipped tracks aren't in it). Left alone while shuffled.
local function sync_order()
    if shuffled then return end
    local k = 0
    for _, t in ipairs(tracks) do
        if t.entry then
            local p = entry_pos(t.entry)
            if p and p ~= k then mp.commandv("playlist-move", tostring(p), tostring(k)) end
            if p then k = k + 1 end
        end
    end
end

local function first_playable(list, from)
    for i = from or 1, #list do if list[i].playable then return i end end
    for i = 1, #list do if list[i].playable then return i end end
end

--- Shows a playlist (or tracks opened on their own) and loads `start`, at `time`, paused or not.
local function load_list(pl, list, start, time, paused)
    mp.commandv("stop")
    playlist, tracks, entry_track, current, shuffled = pl, list or {}, {}, nil, false
    for _, t in ipairs(tracks) do
        t.entry = nil
        if t.playable then append_entry(t) end
    end
    -- playlists go round to the first track at the end, as on the Mac; things opened on their own play once
    mp.set_property("loop-playlist", pl and "inf" or "no")
    mp.set_property_bool("pause", paused and true or false)
    local i = (start and tracks[start] and tracks[start].playable) and start or first_playable(tracks, start)
    sel, top = i or 1, 1
    if i then
        start_for, start_time = tracks[i], time
        mp.set_property_number("playlist-pos", entry_pos(tracks[i].entry))
    elseif #tracks == 0 then
        panel_open = true      -- nothing to play yet: show where pasting and dropping will go
    end
    render()
end

-- Just before a file opens: look up links that only last a while, and give it its own title, volume and loop.
mp.add_hook("on_load", 5, function()
    local t = entry_track[current_entry()]
    if not t then return end
    if t.resolve then
        local r = backend({ "resolve", t.kind, t.source })
        if r and r.location then
            mp.set_property("stream-open-filename", r.location)
            if r.headers and next(r.headers) then
                local h = {}
                for k, v in pairs(r.headers) do h[#h + 1] = k .. ": " .. v end
                mp.set_property_native("file-local-options/http-header-fields", h)
            end
        else
            mp.osd_message("Couldn't reach “" .. t.title .. "”", 3)
        end
    end
    mp.set_property("file-local-options/force-media-title", t.title)
    if t.level and t.level ~= 0 then
        mp.set_property("file-local-options/af", string.format("lavfi=[volume=%.2fdB]", t.level))
    end
    mp.set_property("file-local-options/loop-file", t.loop and "inf" or "no")
    local s = (start_for == t and start_time) or t.resume
    start_for, start_time = nil, nil
    if s and s > 1 then mp.set_property("file-local-options/start", tostring(s)) end
end)

-- MARK: Saving where you are

--- Tells reel-mpv where you are (the spot to reopen at, a long video's place, what playing found out).
local function record(wait)
    local t = current
    if not t then return end
    local time = mp.get_property_number("time-pos") or last_time
    local duration = mp.get_property_number("duration") or last_duration
    local live = (duration == nil and mp.get_property_bool("seekable") == false) or nil
    -- the spot in a long video, kept here too so coming back to it this run starts there
    if duration and duration >= 600 and time and time > 30 and time < duration - 30 then t.resume = time else t.resume = nil end
    local json = utils.format_json({ playlist = playlist and playlist.id or nil, track = t.id, source = t.source,
                                     time = time, duration = duration, live = live })
    if wait then backend({ "record", json }) else backend({ "record", json }, function() end) end
end

mp.observe_property("time-pos", "number", function(_, v) if v then last_time = v end end)
mp.observe_property("duration", "number", function(_, v) if v then last_duration = v end end)
mp.observe_property("pause", "bool", function(_, paused) if paused then record() end end)
mp.add_periodic_timer(10, function()
    if current and not mp.get_property_bool("pause") then record() end
end)

mp.register_event("end-file", function(e)
    if current then
        if e.reason == "eof" then last_time = last_duration end     -- watched to the end: start there no more
        record()
    end
end)

mp.register_event("file-loaded", function()
    last_time, last_duration = nil, nil
    current = entry_track[current_entry()]
    if current then
        sel = index_of(current) or sel
        mp.set_property("title", current.title)
        record()
    end
    render()
end)

mp.register_event("shutdown", function() record(true) end)

-- MARK: Adding (paste and drop)

--- Puts tracks reel-mpv read into the list, before position `at` (or at the end), and plays the first if idle.
local function insert_tracks(list, at)
    at = at or #tracks + 1
    local idle = current_entry() == nil
    for k, t in ipairs(list) do
        table.insert(tracks, at + k - 1, t)
        if t.playable then append_entry(t) end
    end
    sync_order()
    if idle then
        for _, t in ipairs(list) do
            if t.entry then mp.set_property_number("playlist-pos", entry_pos(t.entry)); mp.set_property_bool("pause", false); break end
        end
    end
    render()
end

--- What you pasted or dropped: files (one per line) and links of any kind Reel reads.
local function add_text(text, at)
    if not text or text:match("^%s*$") then mp.osd_message("Nothing to paste", 2); return end
    mp.osd_message("Adding…", 30)
    backend({ "add", playlist and playlist.id or "-", tostring(at and at - 1 or -1), text }, function(r)
        if not r or not r.tracks or #r.tracks == 0 then mp.osd_message("Nothing Reel can play there", 3); return end
        insert_tracks(r.tracks, at)
        local n = #r.tracks
        mp.osd_message(string.format("Added %d track%s%s", n, n == 1 and "" or "s",
            playlist and (" to “" .. playlist.name .. "”") or ""), 3)
    end)
end

local function clipboard()
    local text = mp.get_property("clipboard/text")      -- mpv 0.40 and later
    if text and text ~= "" then return text end
    local r = backend({ "clipboard" })
    return r and r.text
end

-- Panel row under the pointer (for drops and clicks), or nil.
local row_at

-- Dropped files and links arrive as new entries in mpv's list that aren't Reel's: swap them for what Reel reads.
local pending = {}
local function collect_drops()
    local n = mp.get_property_number("playlist-count", 0)
    local found = {}
    for i = 0, n - 1 do
        local id = mp.get_property_number("playlist/" .. i .. "/id")
        if id and not entry_track[id] and not pending[id] then
            pending[id] = true
            found[#found + 1] = { id = id, name = mp.get_property("playlist/" .. i .. "/filename") }
        end
    end
    if #found == 0 then return end
    local names = {}
    for _, f in ipairs(found) do
        names[#names + 1] = f.name
        local p = entry_pos(f.id)
        if p then mp.commandv("playlist-remove", tostring(p)) end
        pending[f.id] = nil
    end
    add_text(table.concat(names, "\n"), panel_open and row_at() or nil)
end
local drop_timer = nil
mp.observe_property("playlist-count", "number", function()
    if drop_timer then drop_timer:kill() end
    drop_timer = mp.add_timeout(0.15, collect_drops)
end)

-- MARK: Commands

local function osd(text) mp.osd_message(text, 1.5) end

local function play_track(t)
    if not t then return end
    if not t.entry then
        -- a skipped track: still plays when you choose it, right after the current one
        append_entry(t)
        local cur = mp.get_property_number("playlist-pos", -1)
        mp.commandv("playlist-move", tostring(entry_pos(t.entry)), tostring(cur + 1))
    end
    mp.commandv("playlist-play-index", tostring(entry_pos(t.entry)))
    mp.set_property_bool("pause", false)
end

local function step_track(delta)
    if delta > 0 then mp.commandv("playlist-next", "force") else mp.commandv("playlist-prev", "force") end
end

local function switch_playlist(delta)
    local r = backend({ "playlists" })
    if not r or not r.playlists or #r.playlists == 0 then return end
    local n, i = #r.playlists, 0
    for k, p in ipairs(r.playlists) do if playlist and p.id == playlist.id then i = k end end
    if i ~= 0 and n == 1 then osd("Only one playlist"); return end
    local k = (i == 0) and (delta > 0 and 1 or n) or ((i - 1 + delta) % n) + 1
    local c = backend({ "playlist", r.playlists[k].id })
    if not c then return end
    record(true)
    -- its first track, paused if you were paused (as on the Mac)
    load_list({ id = c.id, name = c.name }, c.tracks, first_playable(c.tracks), nil, mp.get_property_bool("pause"))
    osd("“" .. c.name .. "”")
end

local function edit(t)
    backend({ "edit", utils.format_json(t) }, function() end)
end

local function toggle_loop()
    local t = current
    if not t then return end
    t.loop = not t.loop
    mp.set_property("file-local-options/loop-file", t.loop and "inf" or "no")
    if playlist then edit({ op = "loop", track = t.id, value = t.loop }) end
    osd(t.loop and "Loop on" or "Loop off")
    render()
end

local function toggle_shuffle()
    shuffled = not shuffled
    if shuffled then mp.commandv("playlist-shuffle") else mp.commandv("playlist-unshuffle"); sync_order() end
    osd(shuffled and "Shuffle on" or "Shuffle off")
end

local speeds = { 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2 }
local function change_speed(delta)
    local s = mp.get_property_number("speed", 1)
    local i = 4
    for k, v in ipairs(speeds) do if math.abs(v - s) < 0.01 then i = k end end
    if delta == 0 then i = 4 else i = math.max(1, math.min(#speeds, i + delta)) end
    mp.set_property_number("speed", speeds[i])
    osd(string.format("Speed %g×", speeds[i]))
end

local function toggle_subtitles()
    if mp.get_property("sid") == "no" then
        mp.set_property("sid", "auto")
        osd(mp.get_property("sid") == "no" and "No subtitles" or "Subtitles on")
    else
        mp.set_property("sid", "no")
        osd("Subtitles off")
    end
end

local function remove_selected()
    local t = tracks[sel]
    if not t then return end
    if playlist then edit({ op = "remove", playlist = playlist.id, track = t.id }) end
    table.remove(tracks, sel)
    if t.entry then
        entry_track[t.entry] = nil
        local p = entry_pos(t.entry)
        if p then mp.commandv("playlist-remove", tostring(p)) end
    end
    sel = math.max(1, math.min(sel, #tracks))
    osd("Removed “" .. t.title .. "”")
    render()
end

local function move_selected(delta)
    local to = sel + delta
    if not tracks[sel] or to < 1 or to > #tracks then return end
    local t = tracks[sel]
    tracks[sel], tracks[to] = tracks[to], tracks[sel]
    sel = to
    if playlist then edit({ op = "move", playlist = playlist.id, track = t.id, to = to - 1 }) end
    sync_order()
    render()
end

local input_ok, input = pcall(require, "mp.input")    -- mpv 0.39 and later
local function rename_selected()
    local t = tracks[sel]
    if not t then return end
    if not input_ok then osd("Renaming needs mpv 0.39 or later"); return end
    input.get({
        prompt = "Name: ", default_text = t.title,
        submit = function(text)
            input.terminate()
            text = text:gsub("^%s+", ""):gsub("%s+$", "")
            if text == "" then return end
            t.title = text
            if playlist then edit({ op = "rename-track", track = t.id, name = text }) end
            if t == current then mp.set_property("file-local-options/force-media-title", text); mp.set_property("title", text) end
            render()
        end,
    })
end

local function rename_playlist()
    if not playlist then osd("Not a playlist: these were opened on their own"); return end
    if not input_ok then osd("Renaming needs mpv 0.39 or later"); return end
    input.get({
        prompt = "Playlist name: ", default_text = playlist.name,
        submit = function(text)
            input.terminate()
            text = text:gsub("^%s+", ""):gsub("%s+$", "")
            if text == "" then return end
            playlist.name = text
            edit({ op = "rename-playlist", playlist = playlist.id, name = text })
            render()
        end,
    })
end

local function new_playlist()
    local p = backend({ "edit", utils.format_json({ op = "new-playlist" }) })
    if not p then return end
    record(true)
    load_list({ id = p.id, name = p.name }, {}, nil, nil, mp.get_property_bool("pause"))
    osd("New playlist “" .. p.name .. "”: paste or drop to add")
end

-- MARK: The playlist panel

local overlay = mp.create_osd_overlay("ass-events")

local function esc(s)
    return (tostring(s):gsub("\\", "\\\239\187\191"):gsub("{", "\\{"):gsub("}", "\\}"):gsub("\n", " "))
end

local function layout()
    local d = mp.get_property_native("osd-dimensions") or { w = 1280, h = 720 }
    local w, h = d.w or 1280, d.h or 720
    local row = math.max(18, math.min(44, math.floor(h / 16)))
    local pw = math.min(math.floor(w * 0.5), row * 18)
    return { w = w, h = h, row = row, x = w - pw, pw = pw, head = math.floor(row * 1.4), foot = math.floor(row * 0.9) }
end

local function visible_rows(L) return math.max(1, math.floor((L.h - L.head - L.foot) / L.row)) end

render = function()
    if not panel_open then overlay:remove(); return end
    local L = layout()
    overlay.res_x, overlay.res_y = L.w, L.h
    local rows = visible_rows(L)
    if sel < top then top = sel end
    if sel > top + rows - 1 then top = sel - rows + 1 end
    top = math.max(1, math.min(top, math.max(1, #tracks - rows + 1)))
    local fs, pad = math.floor(L.row * 0.62), math.floor(L.row * 0.4)
    local clip = string.format("\\clip(%d,%d,%d,%d)", L.x, 0, L.w, L.h)
    local function box(x, y, w, h, color, alpha)
        return string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c&H%s&\\1a&H%s&\\p1}m 0 0 l %d 0 %d %d 0 %d{\\p0}", x, y, color, alpha, w, w, h, h)
    end
    local function text(x, y, s, size, color, extra)
        return string.format("{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad1\\4a&HA0&\\1c&H%s&%s%s}%s", x, y, size, color, clip, extra or "", s)
    end
    local out = { box(L.x, 0, L.pw, L.h, "141414", "18") }
    local name = playlist and playlist.name or "Opened"
    out[#out + 1] = text(L.x + pad, math.floor(L.row * 0.3), esc(name), math.floor(fs * 1.15), "FFFFFF", "\\b1")
    out[#out + 1] = text(L.x + L.pw - pad - fs * 4, math.floor(L.row * 0.4), #tracks .. (#tracks == 1 and " track" or " tracks"), math.floor(fs * 0.8), "A0A0A0")
    if #tracks == 0 then
        out[#out + 1] = text(L.x + pad, L.head + pad, "Paste (Ctrl+V) or drop videos,\\Nfiles and links here", fs, "C8C8C8")
    end
    for i = top, math.min(#tracks, top + rows - 1) do
        local t = tracks[i]
        local y = L.head + (i - top) * L.row
        if i == sel then out[#out + 1] = box(L.x, y, L.pw, L.row, "FFFFFF", "D8") end
        local playing = (t == current)
        local mark = playing and "▶ " or "    "
        local color = playing and "D27BFF" or (t.playable and "FFFFFF" or "808080")
        local extra = (t.skip and "\\s1" or "")
        local tags = {}
        if t.loop then tags[#tags + 1] = "↻" end
        if t.live then tags[#tags + 1] = "● Live" end
        if t.level and t.level ~= 0 then tags[#tags + 1] = string.format("%+.0f dB", t.level) end
        local suffix = #tags > 0 and ("  {\\1c&HA0A0A0&\\s0}" .. table.concat(tags, " ")) or ""
        out[#out + 1] = text(L.x + pad, y + math.floor((L.row - fs) / 2) - 1, mark .. esc(t.title) .. suffix, fs, color, extra)
    end
    local hint = "Enter play · Del remove · Shift+↑↓ move · F2 rename · Ctrl+V paste · Ctrl+↑↓ playlists"
    out[#out + 1] = text(L.x + pad, L.h - L.foot + math.floor(L.foot * 0.2), hint, math.floor(fs * 0.7), "909090")
    overlay.data = table.concat(out, "\n")
    overlay:update()
end

mp.observe_property("osd-dimensions", "native", function() if panel_open then render() end end)

row_at = function()
    local m = mp.get_property_native("mouse-pos")
    if not m or not m.hover then return nil end
    local L = layout()
    if m.x < L.x or m.y < L.head or m.y > L.h - L.foot then return nil end
    local i = top + math.floor((m.y - L.head) / L.row)
    return math.min(i, #tracks + 1)
end

local panel_keys = {}
local function set_panel(open)
    panel_open = open
    if open then
        if current then sel = index_of(current) or sel end
        mp.add_forced_key_binding("MBTN_LEFT", "reel-panel-click", function()
            local i = row_at()
            if i and tracks[i] then sel = i; play_track(tracks[i]); render()
            elseif not i then set_panel(false) end
        end)
    else
        mp.remove_key_binding("reel-panel-click")
    end
    render()
end

-- MARK: Keys

local function bind(keys, name, fn, repeatable)
    for _, k in ipairs(keys) do
        mp.add_forced_key_binding(k, "reel-" .. name .. "-" .. k, fn, repeatable and { repeatable = true } or nil)
    end
end

bind({ "SPACE" }, "pause", function() mp.commandv("cycle", "pause") end)
-- exactly 10 s, as on the Mac (mpv's own arrow seeks jump to keyframes, which can be far apart)
bind({ "RIGHT" }, "forward", function() mp.commandv("seek", "10", "relative+exact") end, true)
bind({ "LEFT" }, "back", function() mp.commandv("seek", "-10", "relative+exact") end, true)
bind({ "UP" }, "up", function()
    if panel_open then sel = math.max(1, sel - 1); render() else step_track(-1) end
end, true)
bind({ "DOWN" }, "down", function()
    if panel_open then sel = math.min(#tracks, sel + 1); render() else step_track(1) end
end, true)
bind({ "Ctrl+LEFT", "Meta+LEFT" }, "prev-track", function() step_track(-1) end)
bind({ "Ctrl+RIGHT", "Meta+RIGHT" }, "next-track", function() step_track(1) end)
bind({ "Ctrl+UP", "Meta+UP" }, "prev-playlist", function() switch_playlist(-1) end)
bind({ "Ctrl+DOWN", "Meta+DOWN" }, "next-playlist", function() switch_playlist(1) end)
bind({ "Shift+UP" }, "move-up", function() if panel_open then move_selected(-1) end end, true)
bind({ "Shift+DOWN" }, "move-down", function() if panel_open then move_selected(1) end end, true)
bind({ "ENTER", "KP_ENTER" }, "enter", function() if panel_open then play_track(tracks[sel]) end end)
bind({ "DEL", "BS" }, "remove", function() if panel_open then remove_selected() end end)
bind({ "F2" }, "rename", function() if panel_open then rename_selected() end end)
bind({ "Shift+F2" }, "rename-playlist", rename_playlist)
bind({ "Ctrl+n", "Meta+n" }, "new-playlist", new_playlist)
bind({ "TAB", "Ctrl+p", "Meta+p" }, "panel", function() set_panel(not panel_open) end)
bind({ "ESC" }, "escape", function()
    if panel_open then set_panel(false)
    elseif mp.get_property_bool("fullscreen") then mp.set_property_bool("fullscreen", false) end
end)
bind({ "l", "L" }, "loop", toggle_loop)
bind({ "m", "M" }, "mute", function() mp.commandv("cycle", "mute"); osd(mp.get_property_bool("mute") and "Muted" or "Sound on") end)
bind({ "f", "F" }, "fullscreen", function() mp.commandv("cycle", "fullscreen") end)
bind({ "s", "S" }, "shuffle", toggle_shuffle)
bind({ "[" }, "slower", function() change_speed(-1) end)
bind({ "]" }, "faster", function() change_speed(1) end)
bind({ "=" }, "normal-speed", function() change_speed(0) end)
bind({ "v", "V" }, "subtitles", toggle_subtitles)
bind({ "Ctrl+v", "Meta+v" }, "paste", function() add_text(clipboard(), panel_open and row_at() or nil) end)
-- the wheel: volume (Shift: seek), or scrolls the panel under the pointer — as on the Mac
local function wheel(delta)
    if panel_open and row_at() then
        top = math.max(1, top - delta * 3); sel = math.max(top, math.min(sel, top + visible_rows(layout()) - 1)); render()
    else
        mp.commandv("add", "volume", tostring(delta * 5)); osd(string.format("Volume %d%%", mp.get_property_number("volume", 0)))
    end
end
bind({ "WHEEL_UP" }, "wheel-up", function() wheel(1) end, true)
bind({ "WHEEL_DOWN" }, "wheel-down", function() wheel(-1) end, true)
bind({ "Shift+WHEEL_UP" }, "seek-wheel-up", function() mp.commandv("seek", "5") end, true)
bind({ "Shift+WHEEL_DOWN" }, "seek-wheel-down", function() mp.commandv("seek", "-5") end, true)

-- MARK: Starting

local f = io.open(SESSION_FILE, "r")
local session = f and utils.parse_json(f:read("*a"))
if f then f:close() end
if type(session) ~= "table" then
    msg.error("Reel couldn't read what to play (" .. SESSION_FILE .. ")")
    return
end
load_list(session.playlist, session.tracks, (session.start or 0) + 1, session.startTime, session.paused)

-- For reel-mpv's tests: script-message reel-state prints the playlist as Reel sees it.
mp.register_script_message("reel-state", function()
    local names = {}
    for i, t in ipairs(tracks) do names[#names + 1] = (t == current and "*" or "") .. t.title end
    print("REEL-STATE playlist=" .. (playlist and playlist.name or "-") .. " tracks=" .. table.concat(names, " | ")
        .. " shuffled=" .. tostring(shuffled) .. " panel=" .. tostring(panel_open))
end)
