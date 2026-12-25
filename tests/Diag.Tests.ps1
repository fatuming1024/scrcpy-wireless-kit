# Pester 5 tests for app/kit-diag.ps1 (specs: docs/specs/).
#   Invoke-Pester tests
# No adb, device or WPF needed.

BeforeAll {
    . (Join-Path $PSScriptRoot '../app/kit-diag.ps1')

    function New-Diag {
        param([hashtable]$Set = @{})
        $d = [pscustomobject]@{
            AdbStarted = $true; ServiceCount = 0; Restart = 'not-needed'; Connects = @()
            States = @(); FoundCount = 0; HasHistory = $false; PingOk = $null }
        foreach ($k in $Set.Keys) { $d.$k = $Set[$k] }
        $d
    }
    function C([string]$Addr, [string]$Result) { [pscustomobject]@{ Addr = $Addr; Result = $Result } }
    function S([string]$Addr, [string]$State)  { [pscustomobject]@{ Addr = $Addr; State = $State } }
}

Describe 'ConvertFrom-AdbDevices' {
    It 'reads device, unauthorized and offline lines and skips the header' {
        $r = @(ConvertFrom-AdbDevices @(
            'List of devices attached',
            "192.168.0.20:41234`tdevice",
            "adb-R5CT123-abc._adb-tls-connect._tcp`tunauthorized",
            "192.168.0.31:37000`toffline",
            ''))
        $r.Count | Should -Be 3
        $r[0].Addr  | Should -Be '192.168.0.20:41234'
        $r[0].State | Should -Be 'device'
        $r[1].State | Should -Be 'unauthorized'
        $r[2].State | Should -Be 'offline'
    }
    It 'returns nothing for empty output' {
        @(ConvertFrom-AdbDevices @()).Count | Should -Be 0
    }
    It 'ignores daemon start-up messages' {
        @(ConvertFrom-AdbDevices @('* daemon not running; starting now at tcp:5037', '* daemon started successfully')).Count | Should -Be 0
    }
}

Describe 'Get-ConnectResult' {
    It 'connected to -> ok' {
        Get-ConnectResult 'connected to 192.168.0.20:41234' | Should -Be 'ok'
    }
    It 'already connected to -> already' {
        Get-ConnectResult 'already connected to 192.168.0.20:41234' | Should -Be 'already'
    }
    It 'failed to authenticate -> auth' {
        Get-ConnectResult 'failed to authenticate to 192.168.0.20:41234' | Should -Be 'auth'
    }
    It 'connection refused -> refused' {
        Get-ConnectResult "failed to connect to '192.168.0.20:41234': Connection refused" | Should -Be 'refused'
    }
    It 'no route to host -> refused' {
        Get-ConnectResult 'cannot connect to 192.168.0.20:41234: No route to host (113)' | Should -Be 'refused'
    }
    It 'unknown text -> other' {
        Get-ConnectResult 'something else' | Should -Be 'other'
    }
}

Describe 'Resolve-DiagCause' {
    It 'AdbBroken when adb did not start' {
        (Resolve-DiagCause (New-Diag @{ AdbStarted = $false })).Cause | Should -Be 'AdbBroken'
    }
    It 'Unpaired from a failed authentication' {
        $r = Resolve-DiagCause (New-Diag @{ ServiceCount = 1; Connects = @(C '10.0.0.5:4000' 'auth') })
        $r.Cause | Should -Be 'Unpaired'
        $r.Arg   | Should -Be '10.0.0.5:4000'
    }
    It 'Unpaired from an unauthorized device state' {
        (Resolve-DiagCause (New-Diag @{ States = @(S '10.0.0.5:4000' 'unauthorized') })).Cause | Should -Be 'Unpaired'
    }
    It 'Offline from an offline device state' {
        $r = Resolve-DiagCause (New-Diag @{ States = @(S '10.0.0.6:4000' 'offline') })
        $r.Cause | Should -Be 'Offline'
        $r.Arg   | Should -Be '10.0.0.6:4000'
    }
    It 'Unpaired wins over Offline' {
        (Resolve-DiagCause (New-Diag @{ States = @((S 'a:1' 'offline'), (S 'b:2' 'unauthorized')) })).Cause | Should -Be 'Unpaired'
    }
    It 'Unpaired is still reported when other devices were found' {
        (Resolve-DiagCause (New-Diag @{ FoundCount = 2; States = @(S 'b:2' 'unauthorized') })).Cause | Should -Be 'Unpaired'
    }
    It 'None when devices were found and nothing is wrong' {
        (Resolve-DiagCause (New-Diag @{ FoundCount = 1; ServiceCount = 1; Connects = @(C 'a:1' 'ok') })).Cause | Should -Be 'None'
    }
    It 'Unreachable names the address that failed' {
        $r = Resolve-DiagCause (New-Diag @{ ServiceCount = 2; Connects = @((C 'a:1' 'already'), (C 'b:2' 'refused')) })
        $r.Cause | Should -Be 'Unreachable'
        $r.Arg   | Should -Be 'b:2'
    }
    It 'RestartSkipped when scrcpy blocked the adb restart' {
        (Resolve-DiagCause (New-Diag @{ Restart = 'skipped-scrcpy'; HasHistory = $true; PingOk = $true })).Cause | Should -Be 'RestartSkipped'
    }
    It 'NoHistory when nothing was ever connected' {
        (Resolve-DiagCause (New-Diag @{ Restart = 'done' })).Cause | Should -Be 'NoHistory'
    }
    It 'DebugOff when the last IP answers ping' {
        (Resolve-DiagCause (New-Diag @{ Restart = 'done'; HasHistory = $true; PingOk = $true })).Cause | Should -Be 'DebugOff'
    }
    It 'NotOnNetwork when the last IP does not answer' {
        (Resolve-DiagCause (New-Diag @{ Restart = 'done'; HasHistory = $true; PingOk = $false })).Cause | Should -Be 'NotOnNetwork'
    }
}

Describe 'Get-StaleTransports' {
    It 'returns an offline ip:port whose IP is online on another port' {
        @(Get-StaleTransports @((S '192.168.1.110:35687' 'offline'), (S '192.168.1.110:44001' 'device'))) |
            Should -Be @('192.168.1.110:35687')
    }
    It 'keeps an offline device with no other live transport' {
        @(Get-StaleTransports @((S '192.168.1.110:35687' 'offline'), (S '192.168.1.20:41234' 'device'))).Count | Should -Be 0
    }
    It 'ignores mDNS-named transports and unauthorized entries' {
        @(Get-StaleTransports @(
            (S 'adb-R3CW-x._adb-tls-connect._tcp' 'offline'),
            (S '192.168.1.110:35687' 'unauthorized'),
            (S '192.168.1.110:44001' 'device'))).Count | Should -Be 0
    }
    It 'does not match an IP that only shares a prefix' {
        @(Get-StaleTransports @((S '192.168.1.11:35687' 'offline'), (S '192.168.1.110:44001' 'device'))).Count | Should -Be 0
    }
    It 'returns nothing for no input' {
        @(Get-StaleTransports @()).Count | Should -Be 0
    }
}

Describe 'Get-AlternateName' {
    It 'puts the number before the extension' {
        Get-AlternateName 'photo.jpg' 2 | Should -Be 'photo (2).jpg'
        Get-AlternateName 'photo.jpg' 3 | Should -Be 'photo (3).jpg'
    }
    It 'works with Korean names' {
        Get-AlternateName '사진.png' 2 | Should -Be '사진 (2).png'
    }
    It 'appends to a name without an extension' {
        Get-AlternateName 'README' 2 | Should -Be 'README (2)'
    }
    It 'treats a leading dot as part of the name' {
        Get-AlternateName '.nomedia' 2 | Should -Be '.nomedia (2)'
    }
    It 'uses only the last extension' {
        Get-AlternateName 'a.tar.gz' 2 | Should -Be 'a.tar (2).gz'
    }
    It 'never splits a folder name' {
        Get-AlternateName 'v1.2' 2 -Folder | Should -Be 'v1.2 (2)'
        Get-AlternateName 'Photos' 2 -Folder | Should -Be 'Photos (2)'
    }
}

Describe 'Get-MirrorSlot' {
    It 'first launch with nothing open starts at slot 0' {
        Get-MirrorSlot -Running 0 -Index 0 | Should -Be 0
    }
    It 'a second launch continues after the windows already open' {
        Get-MirrorSlot -Running 2 -Index 0 | Should -Be 2
        Get-MirrorSlot -Running 2 -Index 1 | Should -Be 3
    }
    It 'wraps so windows stay on screen' {
        Get-MirrorSlot -Running 9 -Index 1 | Should -Be 0
        Get-MirrorSlot -Running 25 -Index 0 -Wrap 10 | Should -Be 5
    }
    It 'treats negative input as zero' {
        Get-MirrorSlot -Running -3 -Index 1 | Should -Be 1
    }
}

Describe 'Merge-LastSeen and Get-RecentIps' {
    It 'adds ip:port devices and skips mDNS-name transports' {
        $devs = @(
            [pscustomobject]@{ Addr = '192.168.0.20:41234'; Serial = 'AAA'; Model = 'Tab' },
            [pscustomobject]@{ Addr = 'adb-BBB-x._adb-tls-connect._tcp'; Serial = 'BBB'; Model = 'Phone' })
        $t = Merge-LastSeen $null $devs ([datetime]'2026-12-16T10:00:00')
        $t.Count | Should -Be 1
        $t['AAA'].ip     | Should -Be '192.168.0.20'
        $t['AAA'].seenAt | Should -Be '2026-12-16T10:00:00'
    }
    It 'keeps old entries, updates a seen device, and drops broken ones' {
        $old = '{"AAA":{"ip":"192.168.0.20","model":"Tab","seenAt":"2026-12-01T09:00:00"},
                 "CCC":{"ip":"192.168.0.40","model":"Old","seenAt":"2026-12-10T09:00:00"},
                 "BAD":{"ip":"not-an-ip"}}' | ConvertFrom-Json
        $devs = @([pscustomobject]@{ Addr = '192.168.0.21:5555'; Serial = 'AAA'; Model = 'Tab' })
        $t = Merge-LastSeen $old $devs ([datetime]'2026-12-16T10:00:00')
        $t.Count | Should -Be 2
        $t['AAA'].ip | Should -Be '192.168.0.21'
        $t['CCC'].ip | Should -Be '192.168.0.40'
    }
    It 'lists the most recent IPs first, without duplicates' {
        $old = '{"A":{"ip":"10.0.0.1","seenAt":"2026-12-01T00:00:00"},
                 "B":{"ip":"10.0.0.2","seenAt":"2026-12-15T00:00:00"},
                 "C":{"ip":"10.0.0.2","seenAt":"2026-12-14T00:00:00"},
                 "D":{"ip":"10.0.0.3","seenAt":"2026-12-10T00:00:00"},
                 "E":{"ip":"10.0.0.4","seenAt":"2026-11-01T00:00:00"}}' | ConvertFrom-Json
        $ips = @(Get-RecentIps (Merge-LastSeen $old @() (Get-Date)))
        ($ips -join ',') | Should -Be '10.0.0.2,10.0.0.3,10.0.0.1'
    }
    It 'returns nothing for an empty table' {
        @(Get-RecentIps ([ordered]@{})).Count | Should -Be 0
    }
}

Describe 'mDNS helpers' {
    BeforeAll {
        $script:Svc = '_adb-tls-connect._tcp.local'
        # Reply to our PTR question: answer PTR -> instance, optional SRV
        # (port 35687) in the additional section. Names use compression.
        function New-Reply([switch]$NoSrv) {
            $q = New-MdnsQuery $script:Svc -Type 12 -Unicast
            $inst = [Text.Encoding]::ASCII.GetBytes('adb-R5CT-x')
            $r = New-Object 'Collections.Generic.List[byte]'
            $ar = if ($NoSrv) { 0 } else { 1 }
            $r.AddRange([byte[]](0, 0, 0x84, 0, 0, 1, 0, 1, 0, 0, 0, $ar))
            $r.AddRange([byte[]]$q[12..($q.Length - 1)])
            $rd = [byte[]](@($inst.Length) + $inst + @(0xC0, 12))
            $r.AddRange([byte[]](0xC0, 12, 0, 12, 0, 1, 0, 0, 0, 120, 0, $rd.Length))
            $r.AddRange($rd)
            $instAt = $r.Count - $rd.Length
            if (-not $NoSrv) {
                $srv = [byte[]](@(0, 0, 0, 0, 0x8B, 0x67, 4) + [Text.Encoding]::ASCII.GetBytes('host') + @(0xC0, 12))
                $r.AddRange([byte[]](0xC0, $instAt, 0, 33, 0x80, 1, 0, 0, 0, 120, 0, $srv.Length))
                $r.AddRange($srv)
            }
            , $r.ToArray()
        }
        function Rep([string]$Source, [byte[]]$Bytes) { [pscustomobject]@{ Source = $Source; Bytes = $Bytes } }
    }

    It 'builds a PTR query with the unicast-response bit' {
        $q = New-MdnsQuery $Svc -Type 12 -Unicast
        $q.Length | Should -Be 45
        ($q[-4..-1] -join ',') | Should -Be '0,12,128,1'
        (Read-DnsName $q 12).Name | Should -Be $Svc
    }
    It 'builds a plain query without the bit' {
        $q = New-MdnsQuery 'a.local' -Type 33
        ($q[-4..-1] -join ',') | Should -Be '0,33,0,1'
    }
    It 'reads PTR and SRV records through name compression' {
        $rr = @(ConvertFrom-MdnsReply (New-Reply))
        $rr.Count | Should -Be 2
        $rr[0].Type   | Should -Be 12
        $rr[0].Target | Should -Be "adb-R5CT-x.$Svc"
        $rr[1].Type   | Should -Be 33
        $rr[1].Name   | Should -Be "adb-R5CT-x.$Svc"
        $rr[1].Port   | Should -Be 35687
        $rr[1].Target | Should -Be "host.$Svc"
    }
    It 'turns an SRV reply into sender-ip:port' {
        $r = Get-MdnsConnectAddrs @(Rep '192.168.1.110' (New-Reply))
        @($r.Addrs) | Should -Be @('192.168.1.110:35687')
        @($r.Pending).Count | Should -Be 0
    }
    It 'lists a PTR-only instance as pending' {
        $r = Get-MdnsConnectAddrs @(Rep '192.168.1.110' (New-Reply -NoSrv))
        @($r.Addrs).Count | Should -Be 0
        @($r.Pending) | Should -Be @("adb-R5CT-x.$Svc")
    }
    It 'clears pending once a later reply has the SRV, without duplicates' {
        $r = Get-MdnsConnectAddrs @((Rep '192.168.1.110' (New-Reply -NoSrv)), (Rep '192.168.1.110' (New-Reply)), (Rep '192.168.1.110' (New-Reply)))
        @($r.Addrs) | Should -Be @('192.168.1.110:35687')
        @($r.Pending).Count | Should -Be 0
    }
    It 'ignores short, looping and truncated packets' {
        @(ConvertFrom-MdnsReply ([byte[]](1, 2, 3))).Count | Should -Be 0
        @(ConvertFrom-MdnsReply ([byte[]](0, 0, 0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 0xC0, 12))).Count | Should -Be 0
        $full = New-Reply
        @(ConvertFrom-MdnsReply ([byte[]]$full[0..($full.Length - 5)])).Count | Should -Be 1
    }
    It 'skips replies without an IPv4 sender' {
        @((Get-MdnsConnectAddrs @(Rep 'fe80::1' (New-Reply))).Addrs).Count | Should -Be 0
    }
}
