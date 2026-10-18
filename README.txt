VLC AUTO-PAUSE ANALYZER
=======================

Pauses a video in VLC every 60 seconds (at 01:00, 02:00, 03:00 ...) so you
can look at the frame and take notes. Press SPACE to carry on.

Needs: Windows and VLC media player 3.x (Help > About in VLC shows the
version). It does not work with VLC 4.


INSTALL (once)
--------------
1. Right-click the zip > "Extract All...".
2. Close VLC.
3. Open the extracted folder and double-click  Install.cmd
   (If Windows asks "Do you want to run this file?", click Run.
    If a blue "Windows protected your PC" box appears, click
    "More info" > "Run anyway".)
4. When it says "Done!", press a key to close the window.


USE
---
1. Open VLC and play a video.
2. Click  View > Auto-Pause Analyzer (60s)   - a tick means it is ON.
3. It pauses at every full minute of the video. Press SPACE to continue.

- Click the same menu item again to turn it off. It is always OFF when VLC
  starts, so normal viewing is never interrupted.
- Jumping around the timeline is fine: it pauses at the next full minute
  after where you land.
- Exact pause times: Tools > Messages (Ctrl+M), lines starting
  with [auto-pause].
- If the menu item says "limited mode", run Install.cmd again with VLC
  closed.


CHANGE THE INTERVAL
-------------------
Open  files\vlc_auto_pause.lua  in Notepad, change  interval_sec = 60  near
the top (for example to 30), save, then run Install.cmd again.


UNINSTALL
---------
Close VLC and double-click  Uninstall.cmd.
The installer also keeps a backup of your VLC settings next to them:
%APPDATA%\vlc\vlcrc.bak-autopause


MAC / LINUX (manual)
--------------------
Copy files/vlc_auto_pause.lua into BOTH folders:
  Mac:   ~/Library/Application Support/org.videolan.vlc/lua/intf/
         ~/Library/Application Support/org.videolan.vlc/lua/extensions/
  Linux: ~/.local/share/vlc/lua/intf/  and  ~/.local/share/vlc/lua/extensions/
Then in VLC: Preferences > Show settings: All > Interface > Main interfaces >
tick "Lua interpreter"; under Main interfaces > Lua set "Lua interface" to
vlc_auto_pause; Save and restart VLC.


LICENSE
-------
MIT - free to use, copy, modify and share. See LICENSE.
https://github.com/Baraa-Melhem/vlc-auto-pause
