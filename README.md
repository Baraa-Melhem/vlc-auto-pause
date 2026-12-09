# VLC Auto-Pause Analyzer

A VLC 3.x Lua add-on that **pauses the video every 60 seconds** (at 01:00,
02:00, 03:00 ...) so you can inspect the frame and take notes. Press **Space**
to carry on. Built for video analysis: counting, annotating or reviewing long
recordings minute by minute.

- No pop-up windows: feedback is an on-screen message, so the Space hotkey
  always keeps working.
- Seeking is handled: jump anywhere and it pauses at the next full minute
  after where you land.
- Works at any playback speed (2x, 4x ...).
- Off by default every time VLC starts, switched on from the **View** menu,
  so normal viewing is never interrupted.
- Every pause is logged with a millisecond timestamp (Tools > Messages).

## Requirements

- VLC media player **3.x** (Help > About). VLC 4 is not supported.
- Windows for the one-click installer; macOS/Linux work with a manual install.

## Install (Windows)

1. Download **VLC-Auto-Pause.zip** from the
   [latest release](../../releases/latest).
2. Right-click the zip > **Extract All...**
3. Close VLC, then double-click **Install.cmd** in the extracted folder.
   If Windows asks whether to run it, click **Run** (or **More info > Run anyway**).

The installer copies `vlc_auto_pause.lua` into
`%APPDATA%\vlc\lua\intf` and `%APPDATA%\vlc\lua\extensions`, copies
`vlc_splits.lua` into `%APPDATA%\vlc\lua\extensions`, and enables
VLC's Lua interface in `%APPDATA%\vlc\vlcrc`. Your original settings file is
backed up to `vlcrc.bak-autopause` first.

## Use

1. Open VLC and play a video.
2. Click **View > Auto-Pause Analyzer (60s)** - a tick means it is on.
3. Playback pauses at every full minute. Press **Space** to continue.

Click the menu item again to turn it off.

## Video splits

A **split** is a part of a video that plays as its own playlist entry, like a
separate shorter video. The original file is not copied or changed. While a
split plays, **auto-pause counts from the split's start**: a split from 12:30
pauses at 13:30, 14:30 ...

Click **View > Video Splits** once to switch it on; from then on that entry is
a sub-menu:

| Menu item | What it does |
|---|---|
| Mark split START here | Remembers the current position |
| Mark split END here + open it | Creates the split from the mark to here and plays it |
| New split from times... | Type a start and end, e.g. `12:30` and `25:00` |
| Cut whole video into parts... | e.g. 15-minute parts; part 1 plays, the rest follow in order |
| Save splits as playlist | Writes `<video> - splits.xspf` next to the video. Double-click it later to get the splits back |
| Deactivate | Switches Video Splits off |

The splits playlist refers to the video by file name, so keep the two files in
the same folder (you can move or share the folder).

## Settings

Edit the `CONFIG` block at the top of `files/vlc_auto_pause.lua`, then run
**Install.cmd** again:

| Setting | Default | Meaning |
|---|---|---|
| `interval_sec` | `60` | Pause every N seconds of video time |
| `align_to_grid` | `true` | Pause on N, 2N, 3N ...; `false` = N seconds after you resume |
| `start_enabled` | `false` | Start switched on, without using the View menu |
| `osd` | `true` | Show on-screen messages |

## Uninstall

Close VLC and double-click **Uninstall.cmd**. It removes the script and puts
the two VLC settings back the way they were.

## Manual install (macOS / Linux)

Copy `files/vlc_auto_pause.lua` into both folders below, and
`files/vlc_splits.lua` into the `extensions` folder:

| OS | Folders |
|---|---|
| macOS | `~/Library/Application Support/org.videolan.vlc/lua/intf/` and `.../lua/extensions/` |
| Linux | `~/.local/share/vlc/lua/intf/` and `~/.local/share/vlc/lua/extensions/` |

Then in VLC: **Preferences > Show settings: All > Interface > Main
interfaces**, tick **Lua interpreter**; under **Main interfaces > Lua** set
**Lua interface** to `vlc_auto_pause`. Save and restart VLC.

## How it works

One Lua file plays two roles:

- **Engine** (`lua/intf`): a background interface thread that polls playback
  with `vlc.misc.mwait()` and calls `vlc.playlist.pause()` at each mark. VLC 3
  extensions have no timer, so only an interface script can pause on time.
- **Switch** (`lua/extensions`): the View-menu item. It turns the engine on and
  off through a shared variable on the libvlc object. If the engine is not
  loaded, it falls back to VLC's player events (less precise, shown as
  "limited mode").

VLC 3 refreshes the playback time only about four times a second, so a pause
lands 0-0.25 s after the mark (e.g. `01:00.150`). In return, the time VLC
displays while paused is exactly the frame on screen.

## License

[MIT](LICENSE) - free to use, copy, modify and share, including commercially.
