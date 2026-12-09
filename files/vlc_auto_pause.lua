--[[
================================================================================
  VLC Auto-Pause Analyzer
  File:        vlc_auto_pause.lua
  Target:      VLC media player 3.0.x (Lua 5.1 runtime)
  Version:     2.1.0
  License:     MIT (see LICENSE) - SPDX-License-Identifier: MIT
================================================================================

  Pauses playback every 60 s of MEDIA time so a frame can be inspected; the
  native Space hotkey resumes as usual. Feedback is OSD-only: no dialog is
  ever opened, so keyboard focus never leaves the video window.

  ONE FILE, TWO ROLES - install the same file into both folders:

    %APPDATA%\vlc\lua\intf\vlc_auto_pause.lua        (the engine)
    %APPDATA%\vlc\lua\extensions\vlc_auto_pause.lua  (the View-menu switch)

  1. Engine (lua/intf). A background interface thread that polls the input
     with vlc.misc.mwait(). It is the only part that can pause on time:
     VLC 3.x extensions get no timer and no reliable periodic callback.
     Load it on every start by adding to %APPDATA%\vlc\vlcrc:
         [lua]   lua-intf=vlc_auto_pause
         [core]  extraintf=luaintf
     (Tools > Preferences > All > Interface > Main interfaces: tick "Lua
     interpreter"; then Main interfaces > Lua > Lua interface name.)
     Or per launch:
         vlc.exe --extraintf=luaintf --lua-intf=vlc_auto_pause
     The engine starts IDLE (CONFIG.start_enabled) so ordinary viewing is
     never interrupted.

  2. Switch (lua/extensions). View > "Auto-Pause Analyzer (60s)" turns the
     engine on (ticked) or off (unticked) through a shared libvlc variable.
     If the engine is not loaded the extension falls back to its own
     event-driven checks (meta_changed / playing_changed / input_changed).
     Those events are not periodic, so fallback pauses are best-effort; the
     OSD says "limited mode" when this happens.

  BEHAVIOUR
  - Pauses at 01:00, 02:00, 03:00 ... of the media timeline (align_to_grid).
  - Splits: in a playlist entry with a start-time (made by the Video Splits
    extension, vlc_splits.lua) the count starts at the split start, so a
    split from 12:30 pauses at 13:30, 14:30 ... and the OSD shows the time
    into the split.
    Set align_to_grid = false for "60 s after wherever playback resumed".
  - Space resumes; the next target is already one interval ahead, so it
    never re-pauses on the same mark.
  - Manual pause/resume mid-interval keeps the countdown (media time).
  - Seeking (timeline click, arrow-key jumps, chapter skip, frame-stepping
    across a mark while paused) re-targets to the next mark after the new
    position instead of pausing straight away.
  - Seek detection scales with playback rate, so 2x/4x playback is not
    mistaken for a jump.
  - VLC 3.x refreshes the input "time" only ~4x per second and not on pause,
    so a pause lands on the first refresh at/after the mark: 0-0.25 s late
    (e.g. 01:00.150). In exchange the position VLC displays and the logged
    timestamp are the exact paused frame, never a stale "00:59".
  - Each pause is logged with a millisecond timestamp (Tools > Messages,
    verbosity 0+, filter "auto-pause") for your notes.

  Tested on VLC 3.0.24 (Win32, Lua 5.1): grid and relative modes, resume
  without re-pause, seek back/forward while playing, seek while paused,
  4x rate, engine idle until enabled, View-menu switch via libvlc variable.

  OVERRIDES without editing this file (engine only), e.g. for testing:
      --lua-config "vlc_auto_pause={interval_sec=30,start_enabled=true}"
================================================================================
--]]

-- ============================================================================
-- CONFIGURATION
-- ============================================================================
local CONFIG = {
    interval_sec       = 60,     -- pause every N seconds of media time
    align_to_grid      = true,   -- pause on N, 2N, 3N ... rather than "N after resume"
    start_enabled      = false,  -- engine state at VLC start (View menu toggles it)
    osd                = true,   -- show on-screen messages
    osd_position       = "top-right",
    osd_duration_sec   = 4,
    seek_tolerance_sec = 1.5,    -- media-time drift beyond this counts as a seek
    poll_playing_ms    = 200,    -- engine poll while playing far from a mark
    poll_idle_ms       = 500,    -- engine poll while paused / stopped / disabled
    resume_guard_sec   = 1.0,    -- never issue two pauses closer than this (wall clock)
}

local LOG_TAG     = "[auto-pause] "
local VAR_ENABLED = "auto-pause-enabled"   -- shared on the libvlc object
local VAR_ENGINE  = "auto-pause-engine"    -- true while the intf engine runs

-- ============================================================================
-- SMALL HELPERS
-- ============================================================================
local function log(msg)
    if vlc and vlc.msg then vlc.msg.info(LOG_TAG .. msg) end
end

local function warn(msg)
    if vlc and vlc.msg then vlc.msg.warn(LOG_TAG .. msg) end
end

-- 75.04 -> "01:15.040", 3725.5 -> "1:02:05.500"
local function fmt_time(sec)
    if not sec or sec < 0 then sec = 0 end
    local ms = math.floor(sec * 1000 + 0.5)
    local h  = math.floor(ms / 3600000)
    local m  = math.floor(ms / 60000) % 60
    local s  = math.floor(ms / 1000) % 60
    ms = ms % 1000
    if h > 0 then
        return string.format("%d:%02d:%02d.%03d", h, m, s, ms)
    end
    return string.format("%02d:%02d.%03d", m, s, ms)
end

local function fmt_mark(sec)
    return (fmt_time(sec):gsub("%.%d+$", ""))
end

-- Wall clock in microseconds. vlc.misc.mdate exists in intf and extension
-- states on 3.x; os.time() is a coarse fallback.
local function now_us()
    if vlc.misc and vlc.misc.mdate then return vlc.misc.mdate() end
    return os.time() * 1000000
end

-- OSD on the default OSD channel: no channel handle to go stale when the
-- video output is recreated, and VLC's own play icon replaces the text when
-- Space is pressed.
local function osd(text)
    if not CONFIG.osd or not (vlc.osd and vlc.osd.message) then return end
    pcall(vlc.osd.message, text, nil, CONFIG.osd_position,
          math.floor(CONFIG.osd_duration_sec * 1000000))
end

local function apply_overrides(tbl)
    if type(tbl) ~= "table" then return end
    for k, v in pairs(tbl) do
        if CONFIG[k] ~= nil and type(v) == type(CONFIG[k]) then
            CONFIG[k] = v
        end
    end
    if CONFIG.interval_sec <= 0 then CONFIG.interval_sec = 60 end
end

-- ============================================================================
-- SHARED STATE BETWEEN ENGINE (intf) AND SWITCH (extension)
-- Both run in the same VLC process; a variable on the libvlc object is the
-- one place both Lua states can see.
-- ============================================================================
local function libvlc_obj()
    if not (vlc.object and vlc.object.libvlc) then return nil end
    local ok, obj = pcall(vlc.object.libvlc)
    if ok then return obj end
    return nil
end

local function shared_get(name)
    local obj = libvlc_obj()
    if not obj then return nil end
    local ok, v = pcall(vlc.var.get, obj, name)
    if ok then return v end
    return nil
end

local function shared_set(name, value)
    local obj = libvlc_obj()
    if not obj then return false end
    if shared_get(name) == nil then
        pcall(vlc.var.create, obj, name, value)
    end
    local ok, ret = pcall(vlc.var.set, obj, name, value)
    return ok and (ret == nil or ret == 0)
end

local function engine_running()
    return shared_get(VAR_ENGINE) == true
end

-- ============================================================================
-- PLAYBACK TRACKER (shared by both roles)
-- ============================================================================
local T = {}

local function tracker_reset()
    T.item        = nil   -- identity of the current input
    T.last_t      = nil   -- media time at the previous sample (s)
    T.last_wall   = nil   -- wall clock at the previous sample (us)
    T.last_status = nil
    T.target      = nil   -- media time of the next auto-pause (s)
    T.guard_until = 0     -- wall clock before which no pause is issued (us)
    T.raw_t       = nil   -- last distinct value of the input "time" variable (s)
    T.raw_wall    = nil   -- wall clock when that value was first seen (us)
    T.base        = 0     -- split start (s): the item's start-time option, else 0
end
tracker_reset()

-- Marks are counted from the split start, so a split made at 12:30 (Video
-- Splits extension, or any playlist entry with :start-time=750) pauses at
-- 13:30, 14:30 ... A position before the split start counts as the start:
-- VLC's first reading of a split is often a few ms early (19.99 for 20.00).
local function next_target(t)
    local n, base = CONFIG.interval_sec, T.base
    local from = math.max(t, base)
    if CONFIG.align_to_grid then
        return base + (math.floor((from - base) / n) + 1) * n
    end
    return from + n
end

local function split_start(input)
    local ok, v = pcall(vlc.var.get, input, "start-time")
    if ok and type(v) == "number" and v > 0 then return v end
    return 0
end

-- "13:30.150" for a whole video, "13:30.150 (split +01:00.150)" in a split.
local function where(t)
    if T.base > 0 then
        return string.format("%s (split +%s)", fmt_time(t), fmt_time(t - T.base))
    end
    return fmt_time(t)
end

local function where_mark(m)
    if T.base > 0 then
        return string.format("%s (split +%s)", fmt_mark(m), fmt_mark(m - T.base))
    end
    return fmt_mark(m)
end

-- VLC 3.x: "time" is an integer in microseconds.
local function media_time(input)
    local ok, us = pcall(vlc.var.get, input, "time")
    if ok and type(us) == "number" and us >= 0 then return us / 1000000 end
    return nil
end

local function media_rate(input)
    local ok, r = pcall(vlc.var.get, input, "rate")
    if ok and type(r) == "number" and r > 0 then return r end
    return 1.0
end

local function current_item_key()
    local key = ""
    local ok, id = pcall(vlc.playlist.current)
    if ok and id then key = tostring(id) end
    local ok2, item = pcall(vlc.input.item)
    if ok2 and item then
        local ok3, uri = pcall(item.uri, item)
        if ok3 and uri then key = key .. "|" .. uri end
    end
    return key
end

local function playlist_status()
    local ok, s = pcall(vlc.playlist.status)
    if ok then return s end
    return nil
end

-- One sample of playback state. Returns the suggested delay (us) before the
-- next sample; the extension ignores it.
local function tick()
    local idle_us = CONFIG.poll_idle_ms * 1000
    local input = vlc.object.input()
    if not input then
        tracker_reset()
        return idle_us
    end

    local raw = media_time(input)
    local status = playlist_status()
    if not raw or not status then return idle_us end

    local now  = now_us()
    local rate = media_rate(input)
    local base = split_start(input)
    local item = current_item_key() .. "|" .. base

    -- VLC 3.x refreshes "time" only about every 250 ms and NOT when playback
    -- pauses. Pausing on an extrapolated estimate would leave VLC's own time
    -- display (and our log) showing a stale value, e.g. 00:59 for the 01:00
    -- pause. So the decision uses the real value: pause on the first refresh
    -- at/after the mark, which makes the logged time the exact frame VLC
    -- shows. The estimate is used only to poll fast around the mark.
    local t = raw
    if raw ~= T.raw_t or (status == "playing" and T.last_status ~= "playing") then
        T.raw_t, T.raw_wall = raw, now   -- a changed value, or playback just resumed
    end

    -- New input, first sample, or just switched on: arm without pausing.
    if T.last_t == nil or item ~= T.item then
        T.item        = item
        T.base        = base
        T.target      = next_target(t)
        T.last_t, T.last_wall, T.last_status = t, now, status
        if base > 0 then
            log(string.format("split starting at %s: counting from there", fmt_time(base)))
        end
        log(string.format("armed at %s, next pause %s", where(t), where_mark(T.target)))
        return idle_us
    end

    -- Seek detection: compare the media-time step with what playback alone
    -- could have produced since the last sample.
    local delta    = t - T.last_t
    local dt       = (now - T.last_wall) / 1000000
    local could    = 0
    if status == "playing" or T.last_status == "playing" then
        could = dt * rate
    end
    local tol    = CONFIG.seek_tolerance_sec + 0.25 * could
    local jumped = (delta < -CONFIG.seek_tolerance_sec) or (delta > could + tol)

    if jumped then
        T.target = next_target(t)
        log(string.format("seek %s -> %s, next pause %s",
            fmt_time(T.last_t), where(t), where_mark(T.target)))

    elseif status ~= "playing" then
        -- Frame-stepping (E) across a mark while paused must not cause a
        -- pause the moment playback resumes.
        if t >= T.target then
            T.target = next_target(t)
        end

    elseif t >= T.target and now >= T.guard_until then
        -- vlc.playlist.pause() TOGGLES on 3.x: re-check right before calling.
        if playlist_status() == "playing" then
            vlc.playlist.pause()
            T.guard_until = now + math.floor(CONFIG.resume_guard_sec * 1000000)
            local mark = T.target
            T.target = next_target(t)
            if T.base > 0 then
                osd(string.format("Auto-pause  %s into split  -  Space to resume", fmt_time(t - T.base)))
            else
                osd(string.format("Auto-pause  %s  -  Space to resume", fmt_time(t)))
            end
            log(string.format("paused at %s (mark %s), next pause %s",
                where(t), where_mark(mark), where_mark(T.target)))
            status = "paused"
        end
    end

    T.last_t, T.last_wall, T.last_status = t, now, status

    if status ~= "playing" then return idle_us end
    -- Estimated position = last refresh + time since it, capped at one
    -- refresh period in case playback stalls. Sleep until the estimate
    -- reaches the mark, then poll every 20 ms for the refresh that crosses it.
    local est = T.raw_t + math.min((now - T.raw_wall) / 1000000 * rate, 0.3 * rate)
    local until_mark = (T.target - est) / rate * 1000000
    local sleep = math.min(CONFIG.poll_playing_ms * 1000, until_mark)
    return math.max(20000, math.floor(sleep))
end

-- ============================================================================
-- ROLE 2: EXTENSION (lua/extensions) - View-menu switch + fallback checks
-- ============================================================================
local EXT = { active = false, fallback = false }

local function fallback_tick()
    if EXT.active and EXT.fallback then pcall(tick) end
end

function descriptor()
    return {
        title        = "Auto-Pause Analyzer (60s)",
        version      = "2.1.0",
        shortdesc    = "Auto-Pause Analyzer (60s)",
        description  = "Pauses playback every 60 seconds of media time for frame "
                    .. "analysis. Space resumes. Needs the companion lua/intf engine "
                    .. "for exact timing; without it, checks run on player events only.",
        capabilities = { "input-listener", "playing-listener", "meta-listener" },
    }
end

function activate()
    EXT.active = true
    if engine_running() and shared_set(VAR_ENABLED, true) then
        EXT.fallback = false
        osd(string.format("Auto-pause ON  (every %d s)", CONFIG.interval_sec))
        log("enabled from View menu (engine)")
    else
        EXT.fallback = true
        tracker_reset()
        fallback_tick()
        osd(string.format("Auto-pause ON  (every %d s, limited mode)", CONFIG.interval_sec))
        warn("engine not loaded; using event-driven fallback (pauses may be late)")
    end
end

function deactivate()
    if EXT.active and not EXT.fallback then
        shared_set(VAR_ENABLED, false)
    end
    EXT.active, EXT.fallback = false, false
    tracker_reset()
    osd("Auto-pause OFF")
    log("disabled from View menu")
end

function close()
    vlc.deactivate()
end

function input_changed()
    if EXT.active and EXT.fallback then
        tracker_reset()
        fallback_tick()
    end
end

function playing_changed()
    fallback_tick()
end

function meta_changed()
    fallback_tick()
end

-- ============================================================================
-- ROLE 1: ENGINE (lua/intf) - background polling loop
-- ============================================================================
-- VLC also executes this file's top level when it scans and activates the
-- extension, and vlc.misc.mwait exists there too on 3.x. Entering the loop
-- in that context would hang the extension, so the engine runs only when
-- the API shape AND the file location both say "interface script".
local function is_intf_context()
    if vlc == nil or vlc.deactivate ~= nil or vlc.dialog ~= nil then return false end
    if not (vlc.misc and vlc.misc.mwait and vlc.misc.mdate) then return false end
    -- Called directly: pcall(debug.getinfo, 1) would describe pcall itself.
    local info = debug and debug.getinfo and debug.getinfo(1, "S")
    local src = (info and info.source) or ""
    if src:sub(1, 1) ~= "@" then return true end   -- not loaded from a file path
    src = src:lower():gsub("\\", "/")
    return src:find("/intf/", 1, true) ~= nil
end

local function run_engine()
    apply_overrides(rawget(_G, "config"))

    if shared_get(VAR_ENABLED) == nil then
        shared_set(VAR_ENABLED, CONFIG.start_enabled)
    end
    shared_set(VAR_ENGINE, true)
    log(string.format("engine started (interval %d s, grid %s, enabled %s)",
        CONFIG.interval_sec, tostring(CONFIG.align_to_grid),
        tostring(shared_get(VAR_ENABLED))))

    -- VLC 3.0 has no vlc.misc.should_die(): on shutdown it interrupts the
    -- interface thread and mwait() raises "Interrupted.", ending the loop.
    local was_enabled = nil
    local ok, err = pcall(function()
        while true do
            local enabled = shared_get(VAR_ENABLED) == true
            if enabled ~= was_enabled then
                tracker_reset()          -- re-arm from the current position
                was_enabled = enabled
            end
            local delay = CONFIG.poll_idle_ms * 1000
            if enabled then delay = tick() end
            vlc.misc.mwait(vlc.misc.mdate() + delay)
        end
    end)

    shared_set(VAR_ENGINE, false)
    if not ok and not tostring(err):find("Interrupted", 1, true) then
        warn("engine stopped: " .. tostring(err))
    else
        log("engine stopped")
    end
end

if is_intf_context() then
    run_engine()
end
