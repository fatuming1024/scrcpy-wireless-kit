# Compiles launcher\Launcher.cs into scrcpy-wireless.exe with the C# compiler
# that ships with Windows (.NET Framework 4.x csc.exe). Used by build.ps1 and CI.
#
#   powershell -ExecutionPolicy Bypass -File launcher\compile-launcher.ps1 -Out <path\scrcpy-wireless.exe>

param([Parameter(Mandatory = $true)][string]$Out)
$ErrorActionPreference = 'Stop'

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
# The PowerShell engine the launcher hosts: the System.Management.Automation.dll
# this Windows PowerShell 5.1 runs on (in the GAC, so it is not copied).
$sma = [System.Management.Automation.PowerShell].Assembly.Location
& $csc /nologo /target:winexe /platform:anycpu /optimize+ `
    "/win32icon:$(Join-Path $PSScriptRoot 'app.ico')" "/out:$Out" `
    /r:System.Windows.Forms.dll "/r:$sma" (Join-Path $PSScriptRoot 'Launcher.cs')
if ($LASTEXITCODE -ne 0) { throw 'csc failed' }
