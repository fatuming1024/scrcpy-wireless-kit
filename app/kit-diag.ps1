# Pure helpers for scrcpy-gui.ps1 and send-to-device.ps1: connection
# diagnosis (spec: docs/specs/diag-step1.md), send-to file names
# (docs/specs/s3-no-overwrite.md) and mirror-window placement.
# Pure functions only - no adb, no WPF, no file access - so tests\Diag.Tests.ps1
# can load this file directly on any machine.
# Saved as UTF-8 with BOM like the other kit scripts.

# "adb devices" output lines -> {Addr, State} for the states the launcher cares
# about. The "List of devices attached" header and daemon messages are skipped.
function ConvertFrom-AdbDevices {
    param([string[]]$Lines)
    foreach ($l in @($Lines)) {
        if ("$l" -match '^(\S+)\s+(device|unauthorized|offline)\s*$') {
            [pscustomobject]@{ Addr = $Matches[1]; State = $Matches[2] }
        }
    }
}

# "adb connect" output -> ok | already | auth | refused | other.
# Order matters: "already connected to" and "failed to authenticate to" must be
# checked before the plain "connected to".
function Get-ConnectResult {
    param([string]$Text)
    $t = "$Text"
    if ($t -match 'already connected to')                 { return 'already' }
    if ($t -match 'failed to authenticate|unauthorized')  { return 'auth' }
    if ($t -match 'connected to')                         { return 'ok' }
    if ($t -match 'refused|No route|timed out|unreachable|cannot connect|failed to connect') { return 'refused' }
    'other'
}

# One cause for the whole refresh. Device-specific causes come first, so a
# device that lost its pairing is reported even when other devices were found.
#   $Diag fields: AdbStarted, ServiceCount, Restart, Connects (Addr, Result),
#                 States (Addr, State), FoundCount, HasHistory, PingOk
# Returns {Cause, Arg}; Arg is the address the message names (or '').
function Resolve-DiagCause {
    param($Diag)
    $r = { param($c, $a = '') [pscustomobject]@{ Cause = $c; Arg = "$a" } }

    if (-not $Diag.AdbStarted) { return (& $r 'AdbBroken') }

    $auth = @($Diag.Connects | Where-Object { $_.Result -eq 'auth' }) +
            @($Diag.States   | Where-Object { $_.State  -eq 'unauthorized' })
    if ($auth.Count -gt 0) { return (& $r 'Unpaired' $auth[0].Addr) }

    $off = @($Diag.States | Where-Object { $_.State -eq 'offline' })
    if ($off.Count -gt 0) { return (& $r 'Offline' $off[0].Addr) }

    if ($Diag.FoundCount -gt 0) { return (& $r 'None') }

    if ($Diag.ServiceCount -gt 0) {
        $bad = @($Diag.Connects | Where-Object { $_.Result -notin 'ok', 'already' })
        $addr = if ($bad.Count -gt 0) { $bad[0].Addr } elseif (@($Diag.Connects).Count -gt 0) { @($Diag.Connects)[0].Addr } else { '' }
        return (& $r 'Unreachable' $addr)
    }

    if ($Diag.Restart -eq 'skipped-scrcpy') { return (& $r 'RestartSkipped') }
    if (-not $Diag.HasHistory)              { return (& $r 'NoHistory') }
    if ($Diag.PingOk)                       { return (& $r 'DebugOff') }
    & $r 'NotOnNetwork'
}

# ---------------------------------------------------------------- send to

# The name to try when $Name already exists on the device: "photo.jpg" ->
# "photo (2).jpg", "README" -> "README (2)", folder "Photos" -> "Photos (2)".
# The number goes before the last extension, like Windows Explorer; a name
# that only starts with a dot (".nomedia") has no extension.
function Get-AlternateName {
    param([string]$Name, [int]$Number, [switch]$Folder)
    $dot = $Name.LastIndexOf('.')
    if ($Folder -or $dot -le 0) { return "$Name ($Number)" }
    '{0} ({1}){2}' -f $Name.Substring(0, $dot), $Number, $Name.Substring($dot)
}

# ---------------------------------------------------------------- launching

# Cascade slot for a new mirror window: after the $Running windows already
# open, wrapping every $Wrap so windows never march off the screen.
function Get-MirrorSlot {
    param([int]$Running, [int]$Index, [int]$Wrap = 10)
    if ($Wrap -lt 1) { $Wrap = 1 }
    ([Math]::Max(0, $Running) + [Math]::Max(0, $Index)) % $Wrap
}

# ---------------------------------------------------------------- last.json
# Last IP seen per hardware serial. The port is not kept: it changes every
# time Wireless debugging is turned on.

# ConvertFrom-Json on PowerShell 7 turns ISO dates into [datetime]; keep one
# sortable text form everywhere.
function ConvertTo-SortableTime {
    param($Value)
    if ($Value -is [datetime]) { $Value.ToString('s') } else { "$Value" }
}

# $Existing: the object ConvertFrom-Json returned for last.json (or $null).
# $Devices:  device objects from Get-DeviceList (Addr, Serial, Model).
# Returns an ordered table serial -> {ip, model, seenAt}.
function Merge-LastSeen {
    param($Existing, $Devices, [datetime]$Now)
    $table = [ordered]@{}
    if ($Existing -is [pscustomobject]) {
        foreach ($p in $Existing.PSObject.Properties) {
            $v = $p.Value
            if ($v -and "$($v.ip)" -match '^\d{1,3}(\.\d{1,3}){3}$') {
                $table[$p.Name] = [pscustomobject]@{
                    ip = "$($v.ip)"; model = "$($v.model)"; seenAt = (ConvertTo-SortableTime $v.seenAt) }
            }
        }
    }
    foreach ($d in @($Devices)) {
        if ($d -and "$($d.Addr)" -match '^(\d{1,3}(?:\.\d{1,3}){3}):\d+$' -and $d.Serial) {
            $table["$($d.Serial)"] = [pscustomobject]@{
                ip = $Matches[1]; model = "$($d.Model)"; seenAt = $Now.ToString('s') }
        }
    }
    $table
}

# Most recently seen IPs first, without duplicates.
function Get-RecentIps {
    param($Table, [int]$Max = 3)
    if (-not $Table -or $Table.Count -eq 0) { return @() }
    @($Table.Values |
        Sort-Object { ConvertTo-SortableTime $_.seenAt } -Descending |
        ForEach-Object { $_.ip } |
        Select-Object -Unique |
        Select-Object -First $Max)
}
