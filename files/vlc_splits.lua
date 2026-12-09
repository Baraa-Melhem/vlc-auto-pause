--[[
================================================================================
  VLC Video Splits
  File:        vlc_splits.lua   (install into lua/extensions only)
  Target:      VLC media player 3.0.x (Lua 5.1 runtime)
  Version:     2.1.0
  License:     MIT (see LICENSE) - SPDX-License-Identifier: MIT
================================================================================

  Makes a "split" of the video you are watching: a new playlist entry that
  plays only the part you chose (start-time / stop-time), so it behaves like
  a separate, shorter video. The original file is never copied or changed.

  Works with the Auto-Pause Analyzer: while a split plays, auto-pause counts
  from the split's start, so a split from 12:30 pauses at 13:30, 14:30 ...

  USE: View > Video Splits switches the tool on. The same View entry then
  becomes a sub-menu:
    - Mark split START here           remembers the current position
    - Mark split END here + open it   creates the split and plays it
    - New split from times...         type a start and end (e.g. 12:30, 25:00)
    - Cut whole video into parts...   e.g. 15-minute parts, queued in order
    - Save splits as playlist         "<video> - splits.xspf" next to the video;
                                      double-click it later to get them back
    - Deactivate                      (added by VLC) switches the tool off

  Feedback is on-screen text only; the two "..." items open a small window
  that closes again as soon as you press Create or Cancel.
================================================================================
--]]

local LOG_TAG = "[video-splits] "

-- Splits made in this session, per file URI: { {start=, stop=}, ... }
local splits = {}
local mark = nil          -- { uri=, t= } after "Mark split START here"
local dlg = nil

-- ============================================================================
-- HELPERS
-- ============================================================================
local function log(msg) vlc.msg.info(LOG_TAG .. msg) end

local function osd(text)
    if vlc.osd and vlc.osd.message then
        pcall(vlc.osd.message, text, nil, "top-left", 4000000)
    end
end

-- 754.5 -> "12:34.5", 3725 -> "1:02:05"
local function fmt(sec)
    sec = math.max(0, sec or 0)
    local whole = math.floor(sec)
    local tenths = math.floor((sec - whole) * 10 + 0.5)
    if tenths == 10 then whole, tenths = whole + 1, 0 end
    local h, m, s = math.floor(whole / 3600), math.floor(whole / 60) % 60, whole % 60
    local out
    if h > 0 then out = string.format("%d:%02d:%02d", h, m, s)
    else out = string.format("%02d:%02d", m, s) end
    if tenths > 0 then out = out .. "." .. tenths end
    return out
end

-- "75", "1:15", "01:02:03", "12:30.5", "12.30" (dot as separator) -> seconds
local function parse_time(text)
    if not text then return nil end
    text = text:gsub("^%s+", ""):gsub("%s+$", ""):gsub(",", ".")
    if text == "" then return nil end
    if text:match("^%d+%.%d%d$") and not text:find(":") then
        text = text:gsub("%.", ":")          -- "12.30" typed as mm.ss
    end
    local parts = {}
    for p in text:gmatch("[^:]+") do parts[#parts + 1] = p end
    if #parts == 0 or #parts > 3 then return nil end
    local total = 0
    for i, p in ipairs(parts) do
        local n = tonumber(p)
        if not n or n < 0 then return nil end
        if i < #parts and (n ~= math.floor(n)) then return nil end
        if i > 1 and n >= 60 then return nil end
        total = total * 60 + n
    end
    return total
end

local function current()
    local input = vlc.object.input()
    if not input then return nil end
    local item = vlc.input.item()
    if not item then return nil end
    local ok, us = pcall(vlc.var.get, input, "time")
    local okl, len = pcall(vlc.var.get, input, "length")
    local length = (okl and type(len) == "number" and len > 0) and len / 1000000 or nil
    if not length then
        local d = item:duration()
        if d and d > 0 then length = d end
    end
    return {
        uri    = item:uri(),
        name   = item:name(),
        t      = (ok and type(us) == "number") and us / 1000000 or 0,
        length = length,
    }
end

-- "Wadi.mkv [Split 2: 12:30-25:00]" -> "Wadi"
local function base_name(name)
    name = name:gsub("%s*%[Split [^%]]*%]%s*$", "")
    return (name:gsub("%.%w%w%w?%w?$", ""))
end

local function split_title(name, start, stop, n)
    return string.format("%s [Split %d: %s-%s]", base_name(name), n, fmt(start), fmt(stop))
end

local function remember(uri, start, stop)
    splits[uri] = splits[uri] or {}
    for _, s in ipairs(splits[uri]) do
        if math.abs(s.start - start) < 0.05 and math.abs(s.stop - stop) < 0.05 then return #splits[uri] end
    end
    table.insert(splits[uri], { start = start, stop = stop })
    return #splits[uri]
end

local function make_item(uri, name, start, stop, n)
    return {
        path    = uri,
        name    = split_title(name, start, stop, n),
        options = { string.format("start-time=%.3f", start),
                    string.format("stop-time=%.3f", stop) },
    }
end

-- Validates and plays one split. Returns nil on success, or an error text.
local function open_split(info, start, stop)
    if not start or not stop then return "Use times like 12:30 or 1:02:30." end
    if stop <= start then return "The end must be after the start." end
    if info.length and start >= info.length then
        return "The start is after the end of the video (" .. fmt(info.length) .. ")."
    end
    if info.length and stop > info.length then stop = info.length end
    if stop - start < 1 then return "A split must be at least 1 second long." end
    local n = remember(info.uri, start, stop)
    local item = make_item(info.uri, info.name, start, stop, n)
    vlc.playlist.add({ item })
    osd(string.format("Split %d: %s - %s  (%s long)", n, fmt(start), fmt(stop), fmt(stop - start)))
    log(string.format("opened %s", item.name))
    return nil
end

-- Cuts the whole video into equal parts, plays part 1 and queues the rest in
-- order (VLC moves on to the next part when one ends). Returns the number of
-- parts, or nil and an error text.
local function cut_into_parts(info, minutes)
    if not info.length then return nil, "The video length is not known yet." end
    if not minutes or minutes <= 0 then return nil, "Type a number of minutes, e.g. 15." end
    local step = minutes * 60
    local count = math.ceil(info.length / step - 1e-6)
    if count > 500 then return nil, "That makes more than 500 parts - use a longer part." end
    local items = {}
    for i = 0, count - 1 do
        local a, b = i * step, math.min((i + 1) * step, info.length)
        if b - a >= 1 then
            items[#items + 1] = make_item(info.uri, info.name, a, b, remember(info.uri, a, b))
        end
    end
    vlc.playlist.add({ items[1] })
    if #items > 1 then
        local rest = {}
        for i = 2, #items do rest[#rest + 1] = items[i] end
        vlc.playlist.enqueue(rest)
    end
    osd(string.format("%d parts of %g min - playing part 1", #items, minutes))
    log(string.format("cut into %d parts of %g min", #items, minutes))
    return #items
end

-- ============================================================================
-- XSPF PLAYLIST (saved next to the video, merged with an existing one)
-- ============================================================================
local function xml(s)
    if vlc.strings.convert_xml_special_chars then
        return vlc.strings.convert_xml_special_chars(s)
    end
    return (s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

local function read_file(path)
    local f = vlc.io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

local function existing_tracks(text)
    local out = {}
    if not text then return out end
    for block in text:gmatch("<track>(.-)</track>") do
        local a = tonumber(block:match("start%-time=([%d%.]+)"))
        local b = tonumber(block:match("stop%-time=([%d%.]+)"))
        if a and b then out[#out + 1] = { start = a, stop = b } end
    end
    return out
end

local function save_playlist()
    local info = current()
    if not info then osd("Play a video first.") return end
    local list = splits[info.uri] or {}
    if not info.uri:match("^file://") then
        osd("Only local video files can be saved as a splits playlist.")
        return
    end
    local path = vlc.strings.make_path(info.uri)
    local dir, file = path:match("^(.*)[\\/]([^\\/]+)$")
    local stem = file:gsub("%.[^%.]+$", "")
    local target = dir .. "\\" .. stem .. " - splits.xspf"
    if not package.config:find("^\\") then target = dir .. "/" .. stem .. " - splits.xspf" end

    -- Merge with splits already saved for this video.
    local merged = {}
    local function add(s)
        for _, m in ipairs(merged) do
            if math.abs(m.start - s.start) < 0.05 and math.abs(m.stop - s.stop) < 0.05 then return end
        end
        merged[#merged + 1] = { start = s.start, stop = s.stop }
    end
    for _, s in ipairs(existing_tracks(read_file(target))) do add(s) end
    for _, s in ipairs(list) do add(s) end
    if #merged == 0 then osd("No splits yet - make one first.") return end
    table.sort(merged, function(x, y) return x.start < y.start or (x.start == y.start and x.stop < y.stop) end)

    -- Location relative to the playlist, so the folder can be moved or shared.
    local rel = info.uri:match("/([^/]+)$")
    local name = base_name(info.name)
    local lines = {
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<playlist xmlns="http://xspf.org/ns/0/" xmlns:vlc="http://www.videolan.org/vlc/playlist/ns/0/" version="1">',
        "\t<title>" .. xml(name .. " - splits") .. "</title>",
        "\t<trackList>",
    }
    for i, s in ipairs(merged) do
        lines[#lines + 1] = "\t\t<track>"
        lines[#lines + 1] = "\t\t\t<location>" .. xml(rel) .. "</location>"
        lines[#lines + 1] = "\t\t\t<title>" .. xml(split_title(name, s.start, s.stop, i)) .. "</title>"
        lines[#lines + 1] = '\t\t\t<extension application="http://www.videolan.org/vlc/playlist/0">'
        lines[#lines + 1] = "\t\t\t\t<vlc:id>" .. (i - 1) .. "</vlc:id>"
        lines[#lines + 1] = string.format("\t\t\t\t<vlc:option>start-time=%.3f</vlc:option>", s.start)
        lines[#lines + 1] = string.format("\t\t\t\t<vlc:option>stop-time=%.3f</vlc:option>", s.stop)
        lines[#lines + 1] = "\t\t\t</extension>"
        lines[#lines + 1] = "\t\t</track>"
    end
    lines[#lines + 1] = "\t</trackList>"
    lines[#lines + 1] = "</playlist>"

    local f = vlc.io.open(target, "wb")
    if not f then
        osd("Could not write next to the video (folder is read-only?).")
        log("cannot write " .. target)
        return
    end
    f:write(table.concat(lines, "\n") .. "\n")
    f:close()
    osd(string.format("Saved %d split(s): %s - splits.xspf", #merged, stem))
    log("saved " .. #merged .. " split(s) to " .. target)
end

-- ============================================================================
-- MENU ACTIONS
-- ============================================================================
local function mark_start()
    local info = current()
    if not info then osd("Play a video first.") return end
    mark = { uri = info.uri, t = info.t }
    osd("Split start marked at " .. fmt(info.t) .. " - now go to the end point")
    log("start marked at " .. fmt(info.t))
end

local function mark_end()
    local info = current()
    if not info then osd("Play a video first.") return end
    if not mark or mark.uri ~= info.uri then
        osd("Mark the split START first (View > Video Splits).")
        return
    end
    local a, b = mark.t, info.t
    if b < a then a, b = b, a end
    local err = open_split(info, a, b)
    if err then osd(err) else mark = nil end
end

local function close_dialog()
    if dlg then pcall(function() dlg:delete() end) dlg = nil end
end

local function times_dialog()
    local info = current()
    if not info then osd("Play a video first.") return end
    close_dialog()
    local start_default = (mark and mark.uri == info.uri) and mark.t or info.t
    dlg = vlc.dialog("New split")
    dlg:add_label("Start (e.g. 12:30 or 1:02:30):", 1, 1, 1, 1)
    local w_start = dlg:add_text_input(fmt(start_default), 2, 1, 1, 1)
    dlg:add_label("End:", 1, 2, 1, 1)
    local w_stop = dlg:add_text_input("", 2, 2, 1, 1)
    local status = dlg:add_label(info.length and ("Video length: " .. fmt(info.length)) or "", 1, 3, 2, 1)
    dlg:add_button("Create split", function()
        local err = open_split(info, parse_time(w_start:get_text()), parse_time(w_stop:get_text()))
        if err then status:set_text(err) dlg:update() else close_dialog() end
    end, 1, 4, 1, 1)
    dlg:add_button("Cancel", close_dialog, 2, 4, 1, 1)
    dlg:show()
end

local function parts_dialog()
    local info = current()
    if not info then osd("Play a video first.") return end
    if not info.length then osd("The video length is not known yet - try again in a moment.") return end
    close_dialog()
    dlg = vlc.dialog("Cut into parts")
    dlg:add_label("Part length in minutes:", 1, 1, 1, 1)
    local w_len = dlg:add_text_input("15", 2, 1, 1, 1)
    local status = dlg:add_label("Video length: " .. fmt(info.length), 1, 2, 2, 1)
    dlg:add_button("Create parts", function()
        local txt = (w_len:get_text() or ""):gsub(",", ".")
        local n, err = cut_into_parts(info, tonumber(txt))
        if n then close_dialog() else status:set_text(err) dlg:update() end
    end, 1, 3, 1, 1)
    dlg:add_button("Cancel", close_dialog, 2, 3, 1, 1)
    dlg:show()
end

-- ============================================================================
-- VLC EXTENSION API
-- ============================================================================
local MENU = {
    { "Mark split START here",          mark_start },
    { "Mark split END here + open it",  mark_end },
    { "New split from times...",        times_dialog },
    { "Cut whole video into parts...",  parts_dialog },
    { "Save splits as playlist",        save_playlist },
    -- VLC adds its own "Deactivate" entry under these.
}

function descriptor()
    return {
        title        = "Video Splits",
        version      = "2.1.0",
        shortdesc    = "Video Splits",
        description  = "Make a split of the current video that plays as its own "
                    .. "playlist entry. Auto-Pause Analyzer counts from the split's start.",
        capabilities = { "menu" },
    }
end

function menu()
    local titles = {}
    for i, m in ipairs(MENU) do titles[i] = m[1] end
    return titles
end

function trigger_menu(id)
    local m = MENU[id]
    if m then
        local ok, err = pcall(m[2])
        if not ok then
            osd("Video Splits error - see Tools > Messages")
            vlc.msg.err(LOG_TAG .. tostring(err))
        end
    end
end

function activate()
    osd("Video Splits on - open View > Video Splits for the options")
    log("activated")
end

function deactivate()
    close_dialog()
    log("deactivated")
end

function close()
    close_dialog()
end

-- Exposed only for the automated tests (they set __VLC_SPLITS_TEST first).
-- Top-level code must stay this plain: VLC scans extensions in a bare Lua
-- state where even rawget() does not exist.
if __VLC_SPLITS_TEST then
    __VLC_SPLITS_TEST = {
        parse_time = parse_time, fmt = fmt, open_split = open_split,
        save_playlist = save_playlist, current = current, mark_start = mark_start,
        mark_end = mark_end, split_title = split_title, existing_tracks = existing_tracks,
        cut_into_parts = cut_into_parts,
    }
end
