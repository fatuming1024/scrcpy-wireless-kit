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
