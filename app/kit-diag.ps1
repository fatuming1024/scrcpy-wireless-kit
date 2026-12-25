# Pure helpers for scrcpy-gui.ps1 and send-to-device.ps1: connection
# diagnosis (spec: docs/specs/diag-step1.md), send-to file names
# (docs/specs/s3-no-overwrite.md), mirror-window placement and mDNS packets
# (docs/specs/mdns-direct.md).
# Pure functions only - no adb, no WPF, no file or network access - so tests\Diag.Tests.ps1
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

# Offline "ip:port" transports left behind when Wireless debugging was turned
# off and on: the device now answers on a new port of the same IP. These are
# dead entries, not a device problem; the launcher disconnects them.
# $States: {Addr, State} from ConvertFrom-AdbDevices.
function Get-StaleTransports {
    param($States)
    $re = '^(\d{1,3}(?:\.\d{1,3}){3}):\d+$'
    $live = @{}
    foreach ($s in @($States)) {
        if ($s -and $s.State -eq 'device' -and "$($s.Addr)" -match $re) { $live[$Matches[1]] = $true }
    }
    @(foreach ($s in @($States)) {
        if ($s -and $s.State -eq 'offline' -and "$($s.Addr)" -match $re -and $live.ContainsKey($Matches[1])) { "$($s.Addr)" }
    })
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

# ---------------------------------------------------------------- mDNS
# The launcher's own mDNS query (spec: docs/specs/mdns-direct.md). Used when
# adb's "mdns services" list is empty: a long-running adb server stops seeing
# multicast announcements, but a unicast reply to our own query gets through.

# One-question DNS query. -Unicast sets the QU bit (class 0x8001), asking the
# device to answer straight back to our socket.
function New-MdnsQuery {
    param([string]$Name, [int]$Type = 12, [switch]$Unicast)
    $q = New-Object 'Collections.Generic.List[byte]'
    $q.AddRange([byte[]](0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0))
    foreach ($label in $Name.TrimEnd('.').Split('.')) {
        $b = [Text.Encoding]::UTF8.GetBytes($label)
        $q.Add([byte]$b.Length)
        $q.AddRange($b)
    }
    $q.Add([byte]0)
    $class = if ($Unicast) { 0x8001 } else { 1 }
    $q.AddRange([byte[]](($Type -shr 8), ($Type -band 0xFF), ($class -shr 8), ($class -band 0xFF)))
    , $q.ToArray()
}

# Name at $Index, following compression pointers -> {Name, Next}. Next is the
# index just after the name as written at $Index. Throws on a bad packet.
function Read-DnsName {
    param([byte[]]$Bytes, [int]$Index)
    $labels = New-Object System.Collections.ArrayList
    $i = $Index; $next = -1; $hops = 0
    while ($true) {
        if ($i -ge $Bytes.Length) { throw 'truncated name' }
        $len = [int]$Bytes[$i]
        if ($len -eq 0) { $i++; break }
        if (($len -band 0xC0) -eq 0xC0) {
            if ($i + 1 -ge $Bytes.Length) { throw 'truncated pointer' }
            if ($next -lt 0) { $next = $i + 2 }
            if (++$hops -gt 32) { throw 'pointer loop' }
            $i = ($len -band 0x3F) * 256 + [int]$Bytes[$i + 1]
            continue
        }
        if ($i + 1 + $len -gt $Bytes.Length) { throw 'truncated label' }
        [void]$labels.Add([Text.Encoding]::UTF8.GetString($Bytes, $i + 1, $len))
        $i += 1 + $len
    }
    if ($next -lt 0) { $next = $i }
    [pscustomobject]@{ Name = ($labels -join '.'); Next = $next }
}

# Resource records of a DNS reply -> {Name, Type, Port, Target}. PTR: Target
# is the instance name. SRV: Port and Target (host) are set. A malformed tail
# is ignored; the records read before it are still returned.
function ConvertFrom-MdnsReply {
    param([byte[]]$Bytes)
    if (-not $Bytes -or $Bytes.Length -lt 12) { return }
    $b = $Bytes
    $u16 = { param($at) [int]$b[$at] * 256 + [int]$b[$at + 1] }
    try {
        $i = 12
        for ($k = 0; $k -lt (& $u16 4); $k++) { $i = (Read-DnsName $b $i).Next + 4 }
        $count = (& $u16 6) + (& $u16 8) + (& $u16 10)
        for ($k = 0; $k -lt $count; $k++) {
            $n = Read-DnsName $b $i
            $i = $n.Next
            if ($i + 10 -gt $b.Length) { break }
            $type = & $u16 $i
            $len  = & $u16 ($i + 8)
            $d    = $i + 10
            if ($d + $len -gt $b.Length) { break }
            $rr = [pscustomobject]@{ Name = $n.Name; Type = $type; Port = 0; Target = '' }
            if ($type -eq 12) {
                $rr.Target = (Read-DnsName $b $d).Name
            } elseif ($type -eq 33 -and $len -ge 7) {
                $rr.Port   = & $u16 ($d + 4)
                $rr.Target = (Read-DnsName $b ($d + 6)).Name
            }
            $rr
            $i = $d + $len
        }
    } catch { }
}

# Replies ({Source = sender IP; Bytes}) -> {Addrs, Pending}.
#   Addrs:   "ip:port" of each wireless-debugging service with an SRV record.
#            The IP is the sender's: it is the address that answered us.
#   Pending: instance names seen only in a PTR record (no SRV yet), to ask
#            for with an SRV query.
function Get-MdnsConnectAddrs {
    param($Replies)
    $svc   = '_adb-tls-connect._tcp.local'
    $addrs = New-Object System.Collections.ArrayList
    $done  = @{}
    $ptrs  = New-Object System.Collections.ArrayList
    foreach ($rep in @($Replies)) {
        if (-not $rep -or "$($rep.Source)" -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { continue }
        foreach ($rr in @(ConvertFrom-MdnsReply $rep.Bytes)) {
            if ($rr.Type -eq 33 -and $rr.Port -gt 0 -and $rr.Name.EndsWith(".$svc", 'OrdinalIgnoreCase')) {
                $done[$rr.Name.ToLowerInvariant()] = $true
                $a = '{0}:{1}' -f $rep.Source, $rr.Port
                if (-not $addrs.Contains($a)) { [void]$addrs.Add($a) }
            } elseif ($rr.Type -eq 12 -and $rr.Name -eq $svc -and $rr.Target) {
                [void]$ptrs.Add($rr.Target)
            }
        }
    }
    $pending = @($ptrs | Where-Object { -not $done.ContainsKey($_.ToLowerInvariant()) } | Select-Object -Unique)
    [pscustomobject]@{ Addrs = @($addrs.ToArray()); Pending = $pending }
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
