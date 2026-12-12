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
        local v = res and utils.parse_json(res.stdout or "")
        if type(v) == "table" and v.error then msg.warn("reel-mpv " .. args[1] .. ": " .. v.error); return nil, v.error end
        if not res or res.status ~= 0 then
            msg.warn("reel-mpv " .. args[1] .. " failed: " .. tostring(res and (res.stderr ~= "" and res.stderr or res.error_string)))
            return nil
        end
        return v
    end
    if done then
        -- done(answer) — or done(nil, why) when reel-mpv said why it couldn't
        mp.command_native_async(cmd, function(ok, res)
            if ok then done(answer(res)) else done(nil) end
        end)
    else
        return answer(mp.command_native(cmd))
    end
end

-- MARK: What's playing

local playlist = nil      -- { id, name } — or nil for things opened on their own (played through once, not kept)
local update = nil        -- a newer Reel: { tag, kind ("install", "install-windows" or "page"), page }
local tracks = {}         -- every track of it, in order (skipped ones too); a track's `entry` is its id in mpv's list
local entry_track = {}    -- mpv playlist entry id → track
local current = nil       -- the track playing
local start_for, start_time = nil, nil   -- start this track at this spot (once)
local last_time, last_duration = nil, nil
local shuffled = false
local panel_open, sel, top = false, 1, 1
local view = "tracks"     -- the panel shows the playlist ("tracks") or all your playlists ("playlists")
local lists, list_sel = {}, 1                 -- that list of playlists, and the one selected in it
local filter = nil                            -- search text while searching (Ctrl+F): only matches are shown
local render, set_panel                       -- (defined with the panel)
local save_settings                           -- (defined further down)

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
    -- tracks skipped (K) while they played, or played anyway: out of the order again once something else plays
    for _, t in ipairs(tracks) do
        if t.entry and not t.playable and t ~= current then
            local p = entry_pos(t.entry)
            entry_track[t.entry], t.entry = nil, nil
            if p then mp.commandv("playlist-remove", tostring(p)) end
        end
    end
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

local function osd(text, secs) mp.osd_message(text, secs or 1.5) end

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

--- Saves a change in the background. One at a time, in order: two quick presses each start reel-mpv, and the
--- second could otherwise finish first and leave the older value saved.
local edits, editing = {}, false
local function next_edit()
    local t = table.remove(edits, 1)
    if not t then editing = false; return end
    editing = true
    backend({ "edit", utils.format_json(t) }, next_edit)
end
local function edit(t)
    edits[#edits + 1] = t
    if not editing then next_edit() end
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
    save_settings()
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

-- MARK: Changes from the backend (undo, sort, keeping)

--- Shows the playlist as reel-mpv now has it, carrying on with what's playing. `by_index`: the tracks got new ids
--- (kept as a new playlist), so the playing one is found by its place instead.
local function refresh_list(c, by_index)
    local keep = current and current.entry
    local cur_id, cur_i = current and current.id, current and index_of(current)
    local n = mp.get_property_number("playlist-count", 0)
    for i = n - 1, 0, -1 do
        if mp.get_property_number("playlist/" .. i .. "/id") ~= keep then mp.commandv("playlist-remove", tostring(i)) end
    end
    local old = current
    entry_track, tracks = {}, c.tracks or {}
    if playlist then playlist.name = c.name end
    current = nil
    for i, t in ipairs(tracks) do
        if keep and ((by_index and i == cur_i) or (not by_index and t.id == cur_id)) then
            t.entry, entry_track[keep], current = keep, t, t
        elseif t.playable then
            append_entry(t)
        end
    end
    -- the playing track isn't in the playlist any more: it finishes, then the playlist carries on
    if keep and not current then entry_track[keep], current = old, old end
    if shuffled then mp.commandv("playlist-shuffle") else sync_order() end
    sel = math.max(1, math.min(current and index_of(current) or sel, #tracks))
    render()
end

-- MARK: Track settings

--- The track K and the track-volume keys act on: the selected one while the panel is open, else what's playing.
local function target_track()
    if panel_open and view == "tracks" and tracks[sel] then return tracks[sel] end
    return current
end

local function toggle_skip()
    local t = target_track()
    if not t then return end
    t.skip = not t.skip
    t.playable = (not t.skip) and t.available ~= false
    if playlist then edit({ op = "skip", track = t.id, value = t.skip }) end
    if t.playable and not t.entry then
        append_entry(t); sync_order()
    elseif not t.playable and t.entry and t ~= current then
        local p = entry_pos(t.entry)
        entry_track[t.entry], t.entry = nil, nil
        if p then mp.commandv("playlist-remove", tostring(p)) end
    end
    osd(t.skip and ("Skipping “" .. t.title .. "”") or ("Playing “" .. t.title .. "” again"))
    render()
end

--- The track's own volume, in dB on top of mpv's (−24 to +12), as the Mac's ⌥⌘↑ / ⌥⌘↓. `delta` nil resets it.
local function change_level(delta)
    local t = target_track()
    if not t then return end
    local l = delta and math.max(-24, math.min(12, (t.level or 0) + delta)) or 0
    t.level = l
    if t == current then
        mp.set_property("file-local-options/af", l ~= 0 and string.format("lavfi=[volume=%.2fdB]", l) or "")
    end
    if playlist then edit({ op = "level", track = t.id, level = l }) end
    osd(l == 0 and "Track volume: normal" or string.format("Track volume %+d dB", l))
    render()
end

-- MARK: Your playlists, search, sort, undo

local function trim(text) return (text or ""):gsub("^%s+", ""):gsub("%s+$", "") end

--- Re-reads your playlists for the playlists list, selecting the shown one (or keeping the selection).
local function load_lists(keep_sel)
    local r = backend({ "playlists" })
    lists = r and r.playlists or {}
    if not keep_sel then
        list_sel = 1
        for i, p in ipairs(lists) do if playlist and p.id == playlist.id then list_sel = i end end
    end
    list_sel = math.max(1, math.min(list_sel, #lists))
end

local function show_view(v)
    view = v
    if v == "playlists" then load_lists() end
    render()
end

--- Opens one of your playlists from the list: its first track, paused if you were paused (as ⌘↑ / ⌘↓).
local function open_list(p)
    if not p then return end
    local c = backend({ "playlist", p.id })
    if not c then return end
    record(true)
    load_list({ id = c.id, name = c.name }, c.tracks, first_playable(c.tracks), nil, mp.get_property_bool("pause"))
    view = "tracks"
    osd("“" .. c.name .. "”")
    render()
end

local confirm = nil    -- { what, id, until }: a second press within 3 s does it
local function confirmed(what, id, prompt)
    local now = mp.get_time()
    if confirm and confirm.what == what and confirm.id == id and now < confirm["until"] then confirm = nil; return true end
    confirm = { what = what, id = id, ["until"] = now + 3 }
    mp.osd_message(prompt, 3)
    return false
end

local function delete_list()
    local p = lists[list_sel]
    if not p then return end
    if not confirmed("delete", p.id, "Press Delete again to delete “" .. p.name .. "” (Ctrl+Z brings it back)") then return end
    backend({ "edit", utils.format_json({ op = "delete-playlist", playlist = p.id }) })
    osd("Deleted “" .. p.name .. "”")
    if playlist and p.id == playlist.id then
        load_lists(true)
        local next_list = lists[math.min(list_sel, #lists)]
        if next_list then open_list(next_list); show_view("playlists") end
    else
        load_lists(true); render()
    end
end

local function clear_list()
    local p = (view == "playlists") and lists[list_sel] or playlist
    if not p then return end
    if not confirmed("clear", p.id, "Press Ctrl+Delete again to empty “" .. p.name .. "” (Ctrl+Z undoes it)") then return end
    backend({ "edit", utils.format_json({ op = "clear-playlist", playlist = p.id }) })
    if playlist and p.id == playlist.id then refresh_list({ name = playlist.name, tracks = {} }) end
    if view == "playlists" then load_lists(true) end
    osd("Emptied “" .. p.name .. "”")
    render()
end

local function move_list(delta)
    local to = list_sel + delta
    local p = lists[list_sel]
    if not p or to < 1 or to > #lists then return end
    backend({ "edit", utils.format_json({ op = "move-playlist", playlist = p.id, to = to - 1 }) })
    lists[list_sel], lists[to] = lists[to], lists[list_sel]
    list_sel = to
    render()
end

local function rename_list()
    local p = lists[list_sel]
    if not p or not input_ok then return end
    input.get({
        prompt = "Playlist name: ", default_text = p.name,
        submit = function(text)
            input.terminate()
            text = trim(text)
            if text == "" then return end
            edit({ op = "rename-playlist", playlist = p.id, name = text })
            p.name = text
            if playlist and playlist.id == p.id then playlist.name = text end
            render()
        end,
    })
end

--- Tracks that match the search, as positions in `tracks` (all of them when not searching).
local function shown()
    local out = {}
    local f = filter and filter:lower()
    for i, t in ipairs(tracks) do
        if not f or f == "" or t.title:lower():find(f, 1, true) or (t.subtitle or ""):lower():find(f, 1, true) then out[#out + 1] = i end
    end
    return out
end

local function search()
    if not input_ok then osd("Searching needs mpv 0.39 or later"); return end
    if view ~= "tracks" then view = "tracks" end
    if not panel_open then set_panel(true) end
    filter = ""
    input.get({
        prompt = "Search: ",
        edited = function(text)
            filter = text
            local m = shown()
            if m[1] then sel = m[1] end
            top = 1
            render()
        end,
        submit = function()
            input.terminate()
            local m = shown()
            filter = nil
            if m[1] then sel = m[1]; play_track(tracks[sel]) else osd("No match") end
            render()
        end,
        closed = function() filter = nil; render() end,
    })
end

local sorts = {
    { "title", "Title A–Z" }, { "title-reverse", "Title Z–A" }, { "shortest", "Shortest first" }, { "longest", "Longest first" },
}
local function sort_by(how, label)
    if not playlist then osd("Sorting is for playlists"); return end
    local c = backend({ "edit", utils.format_json({ op = "sort", playlist = playlist.id, name = how }) })
    if not c then return end
    refresh_list(c)
    osd("Sorted: " .. label:lower() .. " · Ctrl+Z to undo")
end

local function choose_sort()
    if not input_ok or not input.select then
        -- older mpv: each press goes on to the next order
        local i = 1
        for k, v in ipairs(sorts) do if v[1] == (playlist and playlist.sorted) then i = k % #sorts + 1 end end
        if playlist then playlist.sorted = sorts[i][1] end
        sort_by(sorts[i][1], sorts[i][2])
        return
    end
    local items = {}
    for _, v in ipairs(sorts) do items[#items + 1] = v[2] end
    input.select({ prompt = "Sort by: ", items = items, submit = function(i) sort_by(sorts[i][1], sorts[i][2]) end })
end

local function undo()
    local r = backend({ "edit", utils.format_json({ op = "undo" }) })
    if not r then osd("Nothing to undo"); return end
    local c = r.playlist
    if playlist and c.id == playlist.id then
        refresh_list(c)
    elseif view == "playlists" then
        load_lists(true)
    end
    if view == "playlists" then load_lists(true) end
    osd("Undid " .. r.label:lower() .. (playlist and c.id == playlist.id and "" or (" in “" .. c.name .. "”")))
    render()
end

--- The tracks opened on their own, described for reel-mpv (keeping them, or exporting them).
local function loose_tracks()
    local out = {}
    for _, t in ipairs(tracks) do
        out[#out + 1] = { name = t.title, source = t.source, loop = t.loop, skip = t.skip, level = t.level ~= 0 and t.level or nil }
    end
    return out
end

--- Ctrl+S: things opened on their own become one of your playlists (as the Mac's Save on "Not saved").
local function keep_tracks()
    if playlist then osd("“" .. playlist.name .. "” is already kept"); return end
    if #tracks == 0 then osd("Nothing to keep yet"); return end
    local function keep(name)
        local c = backend({ "edit", utils.format_json({ op = "keep", name = name, tracks = loose_tracks() }) })
        if not c then return end
        playlist = { id = c.id, name = c.name }
        mp.set_property("loop-playlist", "inf")
        refresh_list(c, true)
        osd("Kept as “" .. c.name .. "”")
    end
    if not input_ok then keep("") return end
    input.get({ prompt = "Keep as playlist: ", default_text = "", submit = function(text) input.terminate(); keep(trim(text)) end })
end

--- Ctrl+E: a .reel file to share (your Documents folder unless you type another path).
local function export_list()
    local name = (view == "playlists" and lists[list_sel] and lists[list_sel].name) or (playlist and playlist.name) or "Opened"
    local pid = (view == "playlists" and lists[list_sel] and lists[list_sel].id) or (playlist and playlist.id)
    local r = backend({ "edit", utils.format_json({ op = "export-path", name = name }) })
    local function export(path)
        local out = backend({ "edit", utils.format_json({ op = "export", path = path, playlist = pid, name = name,
                                                          tracks = (not pid) and loose_tracks() or nil }) })
        if out then mp.osd_message("Saved “" .. out.path .. "”", 4) else osd("Couldn't save it there") end
    end
    if not input_ok then if r then export(r.path) end return end
    input.get({ prompt = "Export to: ", default_text = r and r.path or "", submit = function(text)
        input.terminate()
        text = trim(text)
        if text ~= "" then export(text) end
    end })
end

-- MARK: Adding from a link or the file picker

local function open_location()
    if not input_ok then osd("Typing a link needs mpv 0.39 or later · paste it with Ctrl+V"); return end
    input.get({ prompt = "Open link: ", submit = function(text)
        input.terminate()
        add_text(text, panel_open and view == "tracks" and row_at() or nil)
    end })
end

local function choose_files()
    osd("Choose files…")
    backend({ "choose-files" }, function(r)
        local text = r and r.text or ""
        if text:match("^%s*$") then mp.osd_message("", 0); return end
        add_text(text, nil)
    end)
end

-- MARK: Remembered between runs (volume, shuffle)

local settings_timer = nil
save_settings = function()
    if settings_timer then settings_timer:kill() end
    settings_timer = mp.add_timeout(1, function()
        edit({ op = "settings", volume = mp.get_property_number("volume"), value = shuffled })
    end)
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

-- Shortens text to about `width` pixels at font size `fs`, ending in "…" (ASS can't do it itself, so this goes
-- by an average letter width; whole UTF-8 characters, never half of one).
local function fit(s, width, fs)
    local max = math.max(4, math.floor(width / (fs * 0.5)))
    local n, cut = 0, nil
    for pos in s:gmatch("()[^\128-\191]") do
        n = n + 1
        if n == max then cut = pos end
        if n > max then return s:sub(1, cut - 1) .. "…" end
    end
    return s
end

local function visible_rows(L) return math.max(1, math.floor((L.h - L.head - L.foot) / L.row)) end

render = function()
    if not panel_open then overlay:remove(); return end
    local L = layout()
    overlay.res_x, overlay.res_y = L.w, L.h
    local rows = visible_rows(L)
    local fs, pad = math.floor(L.row * 0.62), math.floor(L.row * 0.4)
    local clip = string.format("\\clip(%d,%d,%d,%d)", L.x, 0, L.w, L.h)
    local function box(x, y, w, h, color, alpha)
        return string.format("{\\an7\\pos(%d,%d)\\bord0\\shad0\\1c&H%s&\\1a&H%s&\\p1}m 0 0 l %d 0 %d %d 0 %d{\\p0}", x, y, color, alpha, w, w, h, h)
    end
    local function text(x, y, s, size, color, extra)
        return string.format("{\\an7\\pos(%d,%d)\\fs%d\\bord0\\shad1\\4a&HA0&\\1c&H%s&%s%s}%s", x, y, size, color, clip, extra or "", s)
    end
    local out = { box(L.x, 0, L.pw, L.h, "141414", "18") }
    local function row_y(k) return L.head + (k - 1) * L.row end
    local function title_y(k) return row_y(k) + math.floor((L.row - fs) / 2) - 1 end
    local hint

    if view == "playlists" then
        out[#out + 1] = text(L.x + pad, math.floor(L.row * 0.3), "‹ Playlists", math.floor(fs * 1.15), "FFFFFF", "\\b1")
        out[#out + 1] = text(L.x + L.pw - pad - fs * 4, math.floor(L.row * 0.4), #lists .. (#lists == 1 and " playlist" or " playlists"), math.floor(fs * 0.8), "A0A0A0")
        if list_sel < top then top = list_sel end
        if list_sel > top + rows - 1 then top = list_sel - rows + 1 end
        top = math.max(1, math.min(top, math.max(1, #lists - rows + 1)))
        for i = top, math.min(#lists, top + rows - 1) do
            local p, k = lists[i], i - top + 1
            if i == list_sel then out[#out + 1] = box(L.x, row_y(k), L.pw, L.row, "FFFFFF", "D8") end
            local here = playlist and p.id == playlist.id
            local count = p.count .. (p.count == 1 and " track" or " tracks")
            out[#out + 1] = text(L.x + pad, title_y(k), (here and "▶ " or "    ") .. esc(fit(p.name, L.pw - 2 * pad - fs * 6, fs))
                .. "  {\\1c&HA0A0A0&}" .. count, fs, here and "D27BFF" or "FFFFFF")
        end
        hint = "Enter open · F2 rename · Del delete · Shift+↑↓ move · Ctrl+N new · Ctrl+E export · Esc back"
    else
        local list = shown()
        local pos = 1
        for k, i in ipairs(list) do if i == sel then pos = k end end
        if pos < top then top = pos end
        if pos > top + rows - 1 then top = pos - rows + 1 end
        top = math.max(1, math.min(top, math.max(1, #list - rows + 1)))
        local name = playlist and playlist.name or "Opened"
        out[#out + 1] = text(L.x + pad, math.floor(L.row * 0.3), esc(fit(name, L.pw - 2 * pad - fs * 6, fs * 1.15)), math.floor(fs * 1.15), "FFFFFF", "\\b1")
        local count = filter and (#list .. " of " .. #tracks) or (#tracks .. (#tracks == 1 and " track" or " tracks"))
        out[#out + 1] = text(L.x + L.pw - pad - fs * 4, math.floor(L.row * 0.4), count, math.floor(fs * 0.8), "A0A0A0")
        if #tracks == 0 then
            out[#out + 1] = text(L.x + pad, L.head + pad, "Paste (Ctrl+V) or drop videos,\\Nfiles and links here", fs, "C8C8C8")
        end
        for k = top, math.min(#list, top + rows - 1) do
            local i = list[k]
            local t, r = tracks[i], k - top + 1
            if i == sel then out[#out + 1] = box(L.x, row_y(r), L.pw, L.row, "FFFFFF", "D8") end
            local playing = (t == current)
            local mark = playing and "▶ " or "    "
            local color = playing and "D27BFF" or (t.playable and "FFFFFF" or "808080")
            local extra = (t.skip and "\\s1" or "")
            local tags = {}
            if t.loop then tags[#tags + 1] = "↻" end
            if t.live then tags[#tags + 1] = "● Live" end
            if t.level and t.level ~= 0 then tags[#tags + 1] = string.format("%+.0f dB", t.level) end
            local tagtext = table.concat(tags, " ")
            local suffix = #tags > 0 and ("  {\\1c&HA0A0A0&\\s0}" .. tagtext) or ""
            local room = L.pw - 2 * pad - fs * 1.5 - (#tags > 0 and (#tagtext + 2) * fs * 0.5 or 0)
            out[#out + 1] = text(L.x + pad, title_y(r), mark .. esc(fit(t.title, room, fs)) .. suffix, fs, color, extra)
        end
        hint = (update and ("Ctrl+U update to " .. update.tag .. " · ") or "") .. (playlist and "Enter play · K skip · Del remove · Shift+↑↓ move · F2 rename · Ctrl+F search · Ctrl+Shift+S sort · Ctrl+Z undo · Shift+Tab playlists"
            or "Enter play · Del remove · Ctrl+S keep as a playlist · Ctrl+F search · Shift+Tab playlists")
    end
    out[#out + 1] = text(L.x + pad, L.h - L.foot + math.floor(L.foot * 0.2), esc(fit(hint, L.pw - 2 * pad, fs * 0.7)), math.floor(fs * 0.7), "909090")
    overlay.data = table.concat(out, "\n")
    overlay:update()
end

mp.observe_property("osd-dimensions", "native", function() if panel_open then render() end end)

--- Where the pointer is on the panel: "head", a row number counted from the top of what's shown, "below" (past
--- the last row), or nil (not on the panel).
local function panel_spot()
    local m = mp.get_property_native("mouse-pos")
    if not m or not m.hover then return nil end
    local L = layout()
    if m.x < L.x or m.y > L.h - L.foot then return nil end
    if m.y < L.head then return "head" end
    return math.floor((m.y - L.head) / L.row) + 1
end

--- The track position under the pointer (where a paste or drop goes), or nil. Past the last row: the end.
row_at = function()
    if not panel_open or view ~= "tracks" then return nil end
    local k = panel_spot()
    if type(k) ~= "number" then return nil end
    local list = shown()
    local i = list[top + k - 1]
    return i or (#tracks + 1)
end

set_panel = function(open)
    panel_open = open
    if open then
        if current then sel = index_of(current) or sel end
        mp.add_forced_key_binding("MBTN_LEFT", "reel-panel-click", function()
            local k = panel_spot()
            if k == nil then set_panel(false)
            elseif k == "head" then show_view(view == "tracks" and "playlists" or "tracks")
            elseif view == "playlists" then
                local i = top + k - 1
                if lists[i] then list_sel = i; open_list(lists[i]) end
            else
                local i = shown()[top + k - 1]
                if i then sel = i; play_track(tracks[i]); render() end
            end
        end)
    else
        mp.remove_key_binding("reel-panel-click")
        view, filter = "tracks", nil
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
-- moves the panel's selection (among the search matches while searching)
local function step_sel(delta)
    if view == "playlists" then list_sel = math.max(1, math.min(#lists, list_sel + delta)); render(); return end
    local list, pos = shown(), 0
    for k, i in ipairs(list) do if i == sel then pos = k end end
    pos = math.max(1, math.min(#list, pos + delta))
    if list[pos] then sel = list[pos] end
    render()
end
bind({ "UP" }, "up", function() if panel_open then step_sel(-1) else step_track(-1) end end, true)
bind({ "DOWN" }, "down", function() if panel_open then step_sel(1) else step_track(1) end end, true)
bind({ "Ctrl+LEFT", "Meta+LEFT" }, "prev-track", function() step_track(-1) end)
bind({ "Ctrl+RIGHT", "Meta+RIGHT" }, "next-track", function() step_track(1) end)
bind({ "Ctrl+UP", "Meta+UP" }, "prev-playlist", function() switch_playlist(-1) end)
bind({ "Ctrl+DOWN", "Meta+DOWN" }, "next-playlist", function() switch_playlist(1) end)
local function in_lists() return panel_open and view == "playlists" end
bind({ "Shift+UP" }, "move-up", function() if in_lists() then move_list(-1) elseif panel_open then move_selected(-1) end end, true)
bind({ "Shift+DOWN" }, "move-down", function() if in_lists() then move_list(1) elseif panel_open then move_selected(1) end end, true)
bind({ "ENTER", "KP_ENTER" }, "enter", function()
    if in_lists() then open_list(lists[list_sel]) elseif panel_open then play_track(tracks[sel]) end
end)
bind({ "DEL", "BS" }, "remove", function() if in_lists() then delete_list() elseif panel_open then remove_selected() end end)
bind({ "Ctrl+DEL", "Meta+DEL", "Ctrl+BS", "Meta+BS" }, "clear", clear_list)
bind({ "F2" }, "rename", function() if in_lists() then rename_list() elseif panel_open then rename_selected() end end)
bind({ "Shift+TAB" }, "playlists", function()
    if not panel_open then set_panel(true) end
    show_view(view == "tracks" and "playlists" or "tracks")
end)
bind({ "k", "K" }, "skip", toggle_skip)
bind({ "Ctrl+Alt+UP", "Meta+Alt+UP" }, "louder", function() change_level(1) end, true)
bind({ "Ctrl+Alt+DOWN", "Meta+Alt+DOWN" }, "quieter", function() change_level(-1) end, true)
bind({ "Ctrl+Alt+0", "Meta+Alt+0" }, "level-reset", function() change_level(nil) end)
bind({ "Ctrl+f", "Meta+f" }, "search", search)
bind({ "Ctrl+S", "Meta+S" }, "sort", choose_sort)
bind({ "Ctrl+z", "Meta+z" }, "undo", undo)
bind({ "Ctrl+s", "Meta+s" }, "keep", keep_tracks)
bind({ "Ctrl+e", "Meta+e" }, "export", export_list)
bind({ "Ctrl+O", "Meta+O" }, "open-location", open_location)
bind({ "Ctrl+o", "Meta+o" }, "choose-files", choose_files)
bind({ ",", }, "frame-back", function() mp.commandv("frame-back-step") end, true)
bind({ "." }, "frame-forward", function() mp.commandv("frame-step") end, true)
bind({ "Ctrl+t", "Meta+t" }, "on-top", function()
    mp.commandv("cycle", "ontop"); osd(mp.get_property_bool("ontop") and "Always on top" or "Not on top")
end)
bind({ "Ctrl+0", "Meta+0" }, "actual-size", function() mp.set_property_number("window-scale", 1) end)
bind({ "Shift+F2" }, "rename-playlist", rename_playlist)
bind({ "Ctrl+n", "Meta+n" }, "new-playlist", new_playlist)
bind({ "TAB", "Ctrl+p", "Meta+p" }, "panel", function() set_panel(not panel_open) end)
bind({ "ESC" }, "escape", function()
    if in_lists() then show_view("tracks")
    elseif panel_open then set_panel(false)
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
    if panel_open and view == "playlists" then
        step_sel(-delta)
    elseif panel_open and row_at() then
        top = math.max(1, top - delta * 3); sel = math.max(top, math.min(sel, top + visible_rows(layout()) - 1)); render()
    else
        mp.commandv("add", "volume", tostring(delta * 5)); osd(string.format("Volume %d%%", mp.get_property_number("volume", 0)))
    end
end
bind({ "WHEEL_UP" }, "wheel-up", function() wheel(1) end, true)
bind({ "WHEEL_DOWN" }, "wheel-down", function() wheel(-1) end, true)
bind({ "Shift+WHEEL_UP" }, "seek-wheel-up", function() mp.commandv("seek", "5") end, true)
bind({ "Shift+WHEEL_DOWN" }, "seek-wheel-down", function() mp.commandv("seek", "-5") end, true)

-- the on-screen controls' menu button and title (see mpvArguments in main.swift)
mp.register_script_message("panel", function() set_panel(not panel_open) end)

-- Files opened while Reel is already open (Windows: "Open with", or several files opened at once, which Explorer
-- starts one Reel for each of; the later ones hand theirs over here): they play on their own, as on the Mac.
-- Ones arriving close together are gathered into one list.
local opening, open_timer = {}, nil
mp.register_script_message("open", function(json)
    for _, path in ipairs(utils.parse_json(json or "") or {}) do opening[#opening + 1] = path end
    if open_timer then open_timer:kill() end
    open_timer = mp.add_timeout(0.4, function()
        local text = table.concat(opening, "\n")
        opening = {}
        mp.osd_message("Opening…", 30)
        backend({ "add", "-", "-1", text }, function(r)
            if not r or not r.tracks or #r.tracks == 0 then mp.osd_message("Nothing Reel can play there", 3); return end
            record(true)
            load_list(nil, r.tracks, 1, nil, false)
            mp.osd_message("", 0)
        end)
    end)
end)

-- MARK: Right-drag: ← → seeks (the whole window is the bar), ↑ ↓ volume — as on the Mac

local function clock(t)
    t = math.floor(t + 0.5)
    local h, m, sec = math.floor(t / 3600), math.floor(t % 3600 / 60), t % 60
    return h > 0 and string.format("%d:%02d:%02d", h, m, sec) or string.format("%d:%02d", m, sec)
end

local drag = nil
local function drag_spot(m)
    local d = mp.get_property_native("osd-dimensions") or {}
    return math.max(0, math.min(1, m.x / math.max(1, d.w or 1)))
end
local function drag_move(_, m)
    if not drag or not m then return end
    local dx, dy = m.x - drag.x, m.y - drag.y
    if not drag.axis then
        -- whichever way it moves first decides what this drag does
        if math.abs(dx) > 8 then drag.axis = "seek" elseif math.abs(dy) > 8 then drag.axis = "volume" else return end
    end
    if drag.axis == "seek" then
        local d = mp.get_property_number("duration")
        if not d or d <= 0 or mp.get_property_bool("seekable") == false then return end
        local f = drag_spot(m)
        drag.to = f
        mp.commandv("seek", tostring(f * 100), "absolute-percent+keyframes")     -- keyframes: quick while moving
        mp.osd_message(clock(f * d) .. " / " .. clock(d), 1)
    else
        local v = math.floor(math.max(0, math.min(130, drag.volume - dy / 2)) + 0.5)    -- 2 px a step
        mp.set_property_number("volume", v)
        mp.osd_message(string.format("Volume %d%%", v), 1)
    end
end
mp.add_forced_key_binding("MBTN_RIGHT", "reel-right-drag", function(e)
    if e.event == "down" then
        local m = mp.get_property_native("mouse-pos")
        if not m then return end
        drag = { x = m.x, y = m.y, volume = mp.get_property_number("volume", 100) }
        mp.observe_property("mouse-pos", "native", drag_move)
    elseif e.event == "up" then
        mp.unobserve_property(drag_move)
        -- land exactly where you let go
        if drag and drag.to then mp.commandv("seek", tostring(drag.to * 100), "absolute-percent+exact") end
        drag = nil
    end
end, { complex = true })

-- MARK: Black bars (Ctrl+Shift+B, on by default), as on the Mac
-- mpv's cropdetect filter reports where each frame is lit; the same rules as ReelCore's LetterboxTracker decide
-- what to cut (Sources/ReelCore/Letterbox.swift): the area lit over the last while, once it has held still for a
-- moment; picture turning up in a bar shows at once. (cropdetect can't tell a bar's straight edge from a dark
-- scene's soft one, so this cuts the lit area as it is; growing at once covers a dark opening.) The window keeps
-- its area as it takes the picture's new shape.

local bars_on = true
local NEAR = 0.012
local WHOLE = { x = 0, y = 0, w = 1, h = 1 }
local function rect(x, y, w, h) return { x = x, y = y, w = w, h = h } end
local function union(a, b)
    local x0, y0 = math.min(a.x, b.x), math.min(a.y, b.y)
    return rect(x0, y0, math.max(a.x + a.w, b.x + b.w) - x0, math.max(a.y + a.h, b.y + b.h) - y0)
end
local function outgrows(a, b)
    return a.x < b.x - NEAR / 2 or a.y < b.y - NEAR / 2 or a.x + a.w > b.x + b.w + NEAR / 2 or a.y + a.h > b.y + b.h + NEAR / 2
end
local function same(a, b)
    return math.abs(a.x - b.x) < NEAR / 2 and math.abs(a.y - b.y) < NEAR / 2
        and math.abs(a.x + a.w - b.x - b.w) < NEAR / 2 and math.abs(a.y + a.h - b.y - b.h) < NEAR / 2
end
--- An area as a crop: sides near the frame's edge moved onto it; nil when there's too little to cut or it's a sliver.
local function tidy(a)
    local x0, y0, x1, y1 = a.x, a.y, a.x + a.w, a.y + a.h
    if x0 <= NEAR then x0 = 0 end
    if y0 <= NEAR then y0 = 0 end
    if x1 >= 1 - NEAR then x1 = 1 end
    if y1 >= 1 - NEAR then y1 = 1 end
    local c = rect(x0, y0, x1 - x0, y1 - y0)
    if c.w < 0.2 or c.h < 0.2 or (c.w > 0.98 and c.h > 0.98) then return nil end
    return c
end
local function valid(c)
    if type(c) ~= "table" or #c ~= 4 then return nil end
    local r = rect(c[1], c[2], c[3], c[4])
    if r.x < 0 or r.y < 0 or r.x + r.w > 1.0001 or r.y + r.h > 1.0001 or r.w < 0.2 or r.h < 0.2 or same(r, WHOLE) then return nil end
    return r
end

local tracker = nil
local function new_tracker(remembered)
    tracker = { crop = valid(remembered) or WHOLE, recent = {}, steady_n = 0, steady_t = 0, last = nil, area = nil,
                memory = 40, shown = nil, track = current }
end

--- One frame's lit area (nil: dark all over) at `time` seconds; returns the new crop when it changes.
local function bars_add(box, time)
    local k = tracker
    if k.last and time > k.last and time - k.last < 3 then k.steady_t = k.steady_t + (time - k.last) end
    k.last = time
    if not box then return nil end
    local grew = outgrows(box, k.crop)
    if grew then k.memory = math.min(k.memory * 2, 1280) end
    k.recent[#k.recent + 1] = box
    while #k.recent > k.memory do table.remove(k.recent, 1) end
    local now = k.recent[1]
    for i = 2, #k.recent do now = union(now, k.recent[i]) end
    if k.area and not outgrows(now, k.area) then k.steady_n = k.steady_n + 1 else k.steady_n, k.steady_t = 0, 0 end
    k.area = now
    local bars = tidy(now) or WHOLE
    local new
    if grew then new = tidy(union(k.crop, bars)) or WHOLE
    elseif k.steady_n >= 6 and k.steady_t >= 1.5 then new = bars
    else return nil end
    if same(new, k.crop) then return nil end
    k.crop = new
    return new
end

local reshape_area = nil      -- the window's area before a crop changed, to keep once mpv reshapes it
local function show_crop(c)
    local w, h = mp.get_property_number("video-dec-params/w"), mp.get_property_number("video-dec-params/h")
    if not w or not h then return false end
    local d = mp.get_property_native("osd-dimensions") or {}
    if d.w and d.h and not mp.get_property_bool("fullscreen") and not mp.get_property_bool("window-maximized") then
        reshape_area = d.w * d.h
    end
    if same(c, WHOLE) then
        mp.set_property("video-crop", "")
    else
        local function px(v, of) return math.floor(v * of + 0.5) end
        mp.set_property("video-crop", string.format("%dx%d+%d+%d", px(c.w, w), px(c.h, h), px(c.x, w), px(c.y, h)))
    end
    tracker.shown = c
    return true
end

-- the window takes the cut picture's shape with the same area, so a tiny player stays tiny
mp.observe_property("video-out-params", "native", function(_, p)
    if not reshape_area or not p or not p.dw or not p.dh or p.dw == 0 then return end
    local scale = math.sqrt(reshape_area / (p.dw * p.dh))
    reshape_area = nil
    mp.set_property_number("window-scale", scale)
end)

local function sample_bars()
    if not bars_on or not tracker or not current or tracker.track ~= current then return end
    if tracker.shown ~= tracker.crop then show_crop(tracker.crop) end
    local m = mp.get_property_native("vf-metadata/reelcrop")
    local w, h = mp.get_property_number("video-dec-params/w"), mp.get_property_number("video-dec-params/h")
    local time = mp.get_property_number("time-pos")
    if type(m) ~= "table" or not w or not h or not time then return end
    local x1, x2 = tonumber(m["lavfi.cropdetect.x1"]), tonumber(m["lavfi.cropdetect.x2"])
    local y1, y2 = tonumber(m["lavfi.cropdetect.y1"]), tonumber(m["lavfi.cropdetect.y2"])
    if not x1 or not x2 or not y1 or not y2 then return end
    local box = (x2 > x1 and y2 > y1) and rect(x1 / w, y1 / h, (x2 - x1 + 1) / w, (y2 - y1 + 1) / h) or nil
    local new = bars_add(box, time)
    if new then
        show_crop(new)
        if playlist then
            edit({ op = "crop", track = current.id, crop = (not same(new, WHOLE)) and { new.x, new.y, new.w, new.h } or nil })
        end
        current.crop = (not same(new, WHOLE)) and { new.x, new.y, new.w, new.h } or nil
    end
end
-- a few looks a second to start with, then one a second (as the Mac app)
local bars_timer
bars_timer = mp.add_periodic_timer(0.25, function()
    sample_bars()
    local t = mp.get_property_number("time-pos", 0)
    bars_timer.timeout = (t < 10) and 0.25 or 1
end)

mp.register_event("file-loaded", function()
    if not bars_on then return end
    new_tracker(current and current.crop)
    if mp.get_property("video-crop", "") ~= "" then mp.set_property("video-crop", "") end
end)

local bars_filter = false
local function set_bars(on, quiet)
    bars_on = on
    if bars_filter then mp.commandv("vf", "remove", "@reelcrop"); bars_filter = false end
    if on then
        mp.commandv("vf", "append", "@reelcrop:cropdetect=limit=0.094:round=2:reset=1")
        bars_filter = true
        new_tracker(current and current.crop)
    else
        tracker = nil
        mp.set_property("video-crop", "")
    end
    if not quiet then
        osd(on and "Cutting black bars" or "Showing black bars")
        edit({ op = "settings", name = on and "on" or "off" })
    end
end
bind({ "Ctrl+B", "Meta+B" }, "black-bars", function() set_bars(not bars_on) end)

-- Windows: hover hotkeys (the launcher's keyboard hook, WindowsHotkeys.swift, reads the setting)
local hover_on = true
if mp.get_property("platform") == "windows" then
    bind({ "Ctrl+h" }, "hover-keys", function()
        hover_on = not hover_on
        edit({ op = "settings", hover = hover_on })
        mp.osd_message(hover_on and "Hover hotkeys on: Reel's keys work with the pointer over it, even while another app is active"
            or "Hover hotkeys off", 3)
    end)
end

-- MARK: Updates (Updater.swift): once a day Reel asks for a newer release; Ctrl+U installs it, or checks now

local function announce_update()
    osd(string.format("Reel %s is out · Ctrl+U to %s", update.tag, update.kind == "page" and "see it" or "update"), 6)
    render()
end

local function update_now()
    if not update then
        mp.osd_message("Looking for a new Reel…", 15)
        backend({ "update-check", "now" }, function(r)
            if r and r.tag then update = r; announce_update()
            elseif r and r.error then osd("Couldn't check for updates: " .. r.error, 4)
            elseif r and r.current then osd("This is the latest Reel (" .. r.current .. ")", 3)
            elseif r then osd("This Reel was built from source, so it doesn't update itself", 4)
            else osd("Couldn't check for updates", 3) end
        end)
        return
    end
    if update.kind == "page" then
        osd("Opening " .. update.tag .. "'s page…", 3)
        backend({ "open-page", update.page }, function() end)
        return
    end
    mp.osd_message("Downloading Reel " .. update.tag .. "…", 900)
    backend({ "update-install" }, function(r, why)
        if not r then osd("The update didn't install" .. (why and (": " .. why) or ""), 6); return end
        record(true)
        mp.osd_message("Reel " .. r.tag .. " is ready: opening again…", 5)
        mp.add_timeout(1, function() mp.command("quit") end)
    end)
end
bind({ "Ctrl+u", "Meta+u" }, "update", update_now)
mp.add_timeout(6, function()
    backend({ "update-check" }, function(r) if r and r.tag then update = r; announce_update() end end)
end)

-- MARK: Starting

local f = io.open(SESSION_FILE, "r")
local session = f and utils.parse_json(f:read("*a"))
if f then f:close() end
if type(session) ~= "table" then
    msg.error("Reel couldn't read what to play (" .. SESSION_FILE .. ")")
    return
end
load_list(session.playlist, session.tracks, (session.start or 0) + 1, session.startTime, session.paused)
if session.volume then mp.set_property_number("volume", session.volume) end
set_bars(session.cutBars ~= false, true)
hover_on = session.hoverKeys ~= false
if session.shuffle and session.playlist then shuffled = true; mp.commandv("playlist-shuffle") end
mp.observe_property("volume", "number", function(_, v) if v and v ~= session.volume then save_settings() end end)

-- For reel-mpv's tests: script-message reel-state prints the playlist as Reel sees it.
mp.register_script_message("reel-state", function()
    local names = {}
    for i, t in ipairs(tracks) do names[#names + 1] = (t == current and "*" or "") .. t.title end
    print("REEL-STATE playlist=" .. (playlist and playlist.name or "-") .. " tracks=" .. table.concat(names, " | ")
        .. " shuffled=" .. tostring(shuffled) .. " panel=" .. tostring(panel_open) .. " view=" .. view .. " shown=" .. #shown())
end)
