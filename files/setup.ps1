# VLC Auto-Pause Analyzer - installer / uninstaller (Windows PowerShell 5.1+)
# Started by Install.cmd / Uninstall.cmd; not meant to be run directly.
#
#   -Action Install    copy the script into %APPDATA%\vlc\lua\{intf,extensions}
#                      and turn on the background engine in vlcrc
#   -Action Uninstall  remove both copies and undo the vlcrc settings
#   -NoPrompt          never wait for a key press (fail instead) - for testing
#   -AppData <dir>     use another profile folder instead of %APPDATA% - for testing
#   -IgnoreRunningVlc  skip the "close VLC first" check - for testing a sandbox
param(
    [ValidateSet("Install", "Uninstall")] [string] $Action = "Install",
    [string] $PackageDir = $PSScriptRoot,
    [string] $AppData = $env:APPDATA,
    [switch] $NoPrompt,
    [switch] $IgnoreRunningVlc
)

$ErrorActionPreference = "Stop"
$ScriptName = "vlc_auto_pause.lua"
$SplitsName = "vlc_splits.lua"          # extension only (lua\extensions)
$VlcDir     = Join-Path $AppData "vlc"
$LuaDirs    = @((Join-Path $VlcDir "lua\intf"), (Join-Path $VlcDir "lua\extensions"))
$VlcRc      = Join-Path $VlcDir "vlcrc"

function Say($msg, $color = "Gray") { Write-Host $msg -ForegroundColor $color }
function Ok($msg)   { Say "  [OK]   $msg" "Green" }
function Warn($msg) { Say "  [!]    $msg" "Yellow" }
function Fail($msg) { Say "  [X]    $msg" "Red"; exit 1 }

function Ask-YesNo($question) {
    if ($NoPrompt) { return $false }
    $a = Read-Host "$question [y/N]"
    return $a -match '^(y|yes)$'
}

# ---------------------------------------------------------------- VLC checks
function Find-Vlc {
    $keys = @("HKLM:\SOFTWARE\VideoLAN\VLC", "HKLM:\SOFTWARE\WOW6432Node\VideoLAN\VLC")
    $candidates = @()
    foreach ($k in $keys) {
        try {
            $dir = (Get-ItemProperty $k -ErrorAction Stop).InstallDir
            if ($dir) { $candidates += (Join-Path $dir "vlc.exe") }
        } catch {}
    }
    $candidates += "$env:ProgramFiles\VideoLAN\VLC\vlc.exe"
    if (${env:ProgramFiles(x86)}) { $candidates += "${env:ProgramFiles(x86)}\VideoLAN\VLC\vlc.exe" }
    foreach ($c in $candidates) { if (Test-Path $c) { return $c } }
    return $null
}

function Wait-VlcClosed {
    if ($IgnoreRunningVlc) { return }
    while (Get-Process -Name vlc -ErrorAction SilentlyContinue) {
        if ($NoPrompt) { Fail "VLC is running. Close it and run this again." }
        Warn "VLC is running. Please close every VLC window, then press Enter."
        [void](Read-Host)
    }
}

# ------------------------------------------------------------- vlcrc editing
# vlcrc is an INI file. Options left at their default appear commented out
# ("#extraintf="). Only the two lines we need are touched; the BOM and each
# line's own ending (VLC's file mixes LF and CRLF) are preserved, so an
# uninstall gives back the original file byte for byte.
function New-RcDoc($bom) {
    return @{ Lines = (New-Object System.Collections.Generic.List[string]);
              Ends  = (New-Object System.Collections.Generic.List[string]); Bom = $bom }
}

function Read-VlcRc {
    $bytes = [IO.File]::ReadAllBytes($VlcRc)
    $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $text = (New-Object Text.UTF8Encoding($false)).GetString($bytes)
    if ($bom) { $text = $text.Substring(1) }
    $rc = New-RcDoc $bom
    $pos = 0
    foreach ($m in [regex]::Matches($text, '([^\r\n]*)(\r\n|\n|\r)')) {
        $rc.Lines.Add($m.Groups[1].Value); $rc.Ends.Add($m.Groups[2].Value)
        $pos = $m.Index + $m.Length
    }
    if ($pos -lt $text.Length) { $rc.Lines.Add($text.Substring($pos)); $rc.Ends.Add("") }
    return $rc
}

function Write-VlcRc($rc) {
    $sb = New-Object Text.StringBuilder
    for ($i = 0; $i -lt $rc.Lines.Count; $i++) {
        [void]$sb.Append($rc.Lines[$i]).Append($rc.Ends[$i])
    }
    [IO.File]::WriteAllText($VlcRc, $sb.ToString(), (New-Object Text.UTF8Encoding($rc.Bom)))
}

function Add-Line($rc, $text, $at = -1) {
    if ($at -lt 0) {
        if ($rc.Ends.Count -gt 0 -and $rc.Ends[$rc.Ends.Count - 1] -eq "") { $rc.Ends[$rc.Ends.Count - 1] = "`r`n" }
        $rc.Lines.Add($text); $rc.Ends.Add("`r`n")
    } else {
        $end = "`r`n"; if ($at -gt 0) { $end = $rc.Ends[$at - 1] }
        $rc.Lines.Insert($at, $text); $rc.Ends.Insert($at, $end)
    }
}

# Returns @{ Index = line number or -1; Value = current value or $null (commented/absent) }
function Find-Option($rc, $section, $key) {
    $lines = $rc.Lines
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match "^\[$([regex]::Escape($section))\]") { $start = $i; break }
    }
    if ($start -lt 0) { return @{ Section = -1; Index = -1; Value = $null } }
    $commented = -1
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\[') { break }
        if ($lines[$i] -match "^$([regex]::Escape($key))=(.*)$") {
            return @{ Section = $start; Index = $i; Value = $Matches[1].Trim() }
        }
        if ($commented -lt 0 -and $lines[$i] -match "^#\s*$([regex]::Escape($key))=") { $commented = $i }
    }
    return @{ Section = $start; Index = $commented; Value = $null }
}

function Set-Option($rc, $section, $key, $value) {
    $o = Find-Option $rc $section $key
    $line = "$key=$value"
    if ($o.Index -ge 0) { $rc.Lines[$o.Index] = $line; return }
    if ($o.Section -ge 0) { Add-Line $rc $line ($o.Section + 1); return }
    Add-Line $rc ""; Add-Line $rc "[$section]"; Add-Line $rc $line
}

function Split-Modules($value) {
    if (-not $value) { return @() }
    return @($value -split '[:,\s]+' | Where-Object { $_ })
}

function Backup-VlcRc {
    # The first backup is the pre-install original; later runs never overwrite it.
    $bak = "$VlcRc.bak-autopause"
    $n = 1
    while (Test-Path $bak) { $bak = "$VlcRc.bak-autopause-$n"; $n++ }
    Copy-Item $VlcRc $bak
    Ok "Backed up your VLC settings to $(Split-Path $bak -Leaf)"
}

# ------------------------------------------------------------------- actions
function Do-Install {
    Say ""
    Say "Installing VLC Auto-Pause Analyzer" "Cyan"
    Say ""

    $src = Join-Path $PackageDir "files\$ScriptName"
    if (-not (Test-Path $src)) { $src = Join-Path $PackageDir $ScriptName }
    if (-not (Test-Path $src)) { Fail "Cannot find $ScriptName next to the installer. Extract the whole zip first." }
    $splitsSrc = Join-Path (Split-Path $src) $SplitsName
    if (-not (Test-Path $splitsSrc)) { Fail "Cannot find $SplitsName next to the installer. Extract the whole zip first." }

    $exe = Find-Vlc
    if ($exe) {
        $ver = (Get-Item $exe).VersionInfo
        $major = $ver.FileMajorPart
        if ($major -eq 3) {
            Ok "Found VLC $($ver.FileMajorPart).$($ver.FileMinorPart).$($ver.FileBuildPart)"
        } else {
            Warn "Found VLC $($ver.ProductVersion). This tool is made for VLC 3.x and may not work."
            if (-not (Ask-YesNo "  Install anyway?")) { Fail "Cancelled." }
        }
    } else {
        Warn "VLC was not found in Program Files. Install VLC 3.x from https://www.videolan.org first."
        if (-not (Ask-YesNo "  Install anyway (e.g. VLC is in another folder)?")) { Fail "Cancelled." }
    }

    Wait-VlcClosed

    foreach ($d in $LuaDirs) {
        New-Item -ItemType Directory -Force -Path $d | Out-Null
        Copy-Item $src (Join-Path $d $ScriptName) -Force
    }
    Copy-Item $splitsSrc (Join-Path $VlcDir "lua\extensions\$SplitsName") -Force
    Ok "Copied the scripts into $VlcDir\lua\intf and \extensions"

    if (Test-Path $VlcRc) {
        Backup-VlcRc
        $rc = Read-VlcRc
    } else {
        # VLC has never saved settings on this PC: start a minimal file. VLC
        # fills in everything else with defaults and keeps these two lines.
        New-Item -ItemType Directory -Force -Path $VlcDir | Out-Null
        $rc = New-RcDoc $true
        Add-Line $rc "# VLC media player preferences (created by VLC Auto-Pause installer)"
    }

    $cur = (Find-Option $rc "core" "extraintf").Value
    $mods = @(Split-Modules $cur)   # @() - a one-item result would otherwise be a string
    if ($mods -notcontains "luaintf") { $mods += "luaintf" }
    Set-Option $rc "core" "extraintf" ($mods -join ":")

    $li = (Find-Option $rc "lua" "lua-intf").Value
    if ($li -and $li -ne "dummy" -and $li -ne "vlc_auto_pause") {
        Warn "lua-intf was set to '$li'; it is now 'vlc_auto_pause' (old value is in the backup)."
    }
    Set-Option $rc "lua" "lua-intf" "vlc_auto_pause"

    Write-VlcRc $rc
    Ok "Turned on the background engine in VLC's settings"

    Say ""
    Say "Done! How to use it:" "Cyan"
    Say "  1. Open VLC and play a video."
    Say "  2. Click  View > Auto-Pause Analyzer (60s)  (a tick means it is ON)."
    Say "  3. Playback pauses at 01:00, 02:00, 03:00 ... press SPACE to continue."
    Say "  Click the same menu item again to turn it off. It starts OFF each time VLC opens."
    Say "  Splits: View > Video Splits, then open View > Video Splits again for its menu."
    Say "  In a split, auto-pause counts from the split's start."
}

function Do-Uninstall {
    Say ""
    Say "Removing VLC Auto-Pause Analyzer" "Cyan"
    Say ""
    Wait-VlcClosed

    foreach ($d in $LuaDirs) {
        $f = Join-Path $d $ScriptName
        if (Test-Path $f) { Remove-Item $f -Force }
    }
    $f = Join-Path $VlcDir "lua\extensions\$SplitsName"
    if (Test-Path $f) { Remove-Item $f -Force }
    Ok "Removed the script files"

    if (Test-Path $VlcRc) {
        Backup-VlcRc
        $rc = Read-VlcRc

        $o = Find-Option $rc "core" "extraintf"
        if ($o.Value) {
            $mods = @(Split-Modules $o.Value | Where-Object { $_ -ne "luaintf" })
            if ($mods.Count -gt 0) { $rc.Lines[$o.Index] = "extraintf=" + ($mods -join ":") }
            else { $rc.Lines[$o.Index] = "#extraintf=" }
        }
        $o = Find-Option $rc "lua" "lua-intf"
        if ($o.Value -eq "vlc_auto_pause") { $rc.Lines[$o.Index] = "#lua-intf=dummy" }

        Write-VlcRc $rc
        Ok "Restored VLC's interface settings"
    }
    Say ""
    Say "Done. VLC is back to normal." "Cyan"
}

if ($Action -eq "Install") { Do-Install } else { Do-Uninstall }
exit 0
