#Requires -Version 5.1
<#
.SYNOPSIS
    Regenerates docs\sample-report*.html/.json from a made-up PC. No real system data is read.

.DESCRIPTION
    Loads Win10ExitReport.ps1, then replaces every command that reads the system (CIM, registry,
    COM, Secure Boot, elevation) with a fake that returns the values below. The real check,
    verdict and report functions then run unchanged, so the samples look exactly like real
    reports. The time stamp is fixed and has no time zone, so re-running gives identical files.

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\New-SampleReport.ps1
#>
[CmdletBinding()]
param(
    [string]$OutFolder
)

$repo = Split-Path -Parent $PSScriptRoot
if (-not $OutFolder) { $OutFolder = Join-Path $repo 'docs' }
. (Join-Path $repo 'Win10ExitReport.ps1')

# Two made-up PCs. Every value is invented.
$script:Scenarios = [ordered]@{
    'sample-report' = @{   # 7th-gen Intel, Home: not upgradable -> Extended Security Updates
        Os             = [pscustomobject]@{ Caption = 'Microsoft Windows 10 Home'; Version = '10.0.19045'; BuildNumber = '19045'; OSArchitecture = '64-bit'; ProductType = 1 }
        CurrentVersion = [pscustomobject]@{ DisplayVersion = '22H2'; ReleaseId = '2009'; EditionID = 'Core'; UBR = 6691 }
        ComputerSystem = [pscustomobject]@{ PartOfDomain = $false; TotalPhysicalMemory = 8459000000 }
        Processor      = [pscustomobject]@{ Name = 'Intel(R) Core(TM) i5-7500 CPU @ 3.40GHz'; Manufacturer = 'GenuineIntel'; NumberOfCores = 4; AddressWidth = 64; MaxClockSpeed = 3401 }
        Memory         = @([pscustomobject]@{ Capacity = 4GB }, [pscustomobject]@{ Capacity = 4GB })
        Disk           = [pscustomobject]@{ DeviceID = 'C:'; Size = 238GB; FreeSpace = 41GB }
        Qfe            = @([pscustomobject]@{ HotFixID = 'KB0000001'; InstalledOn = '11/20/2026' })
        RebootKeys     = @()
        Defender       = [pscustomobject]@{ AMServiceEnabled = $true; AntivirusEnabled = $true; RealTimeProtectionEnabled = $true; AntivirusSignatureAge = 0 }
        SecurityCenter = @([pscustomobject]@{ displayName = 'Windows Defender'; productState = 397568 })
        ShellBitLocker = $null
        EncryptableVolume = $null
        Tpm            = [pscustomobject]@{ SpecVersion = '2.0, 0, 1.16'; IsEnabled_InitialValue = $true }
        SecureBoot     = $true
        Esu            = [pscustomobject]@{ ESUEligibility = 2; ESUEligibilityResult = 1 }
    }
    'sample-report-upgrade' = @{   # 8th-gen Intel, Pro: upgradable once Secure Boot is turned on
        Os             = [pscustomobject]@{ Caption = 'Microsoft Windows 10 Pro'; Version = '10.0.19045'; BuildNumber = '19045'; OSArchitecture = '64-bit'; ProductType = 1 }
        CurrentVersion = [pscustomobject]@{ DisplayVersion = '22H2'; ReleaseId = '2009'; EditionID = 'Professional'; UBR = 6691 }
        ComputerSystem = [pscustomobject]@{ PartOfDomain = $false; TotalPhysicalMemory = 17000000000 }
        Processor      = [pscustomobject]@{ Name = 'Intel(R) Core(TM) i5-8500 CPU @ 3.00GHz'; Manufacturer = 'GenuineIntel'; NumberOfCores = 6; AddressWidth = 64; MaxClockSpeed = 3000 }
        Memory         = @([pscustomobject]@{ Capacity = 8GB }, [pscustomobject]@{ Capacity = 8GB })
        Disk           = [pscustomobject]@{ DeviceID = 'C:'; Size = 476GB; FreeSpace = 22GB }
        Qfe            = @([pscustomobject]@{ HotFixID = 'KB0000002'; InstalledOn = '9/30/2026' })
        RebootKeys     = @('RebootRequired')
        Defender       = [pscustomobject]@{ AMServiceEnabled = $true; AntivirusEnabled = $true; RealTimeProtectionEnabled = $true; AntivirusSignatureAge = 2 }
        SecurityCenter = @([pscustomobject]@{ displayName = 'Windows Defender'; productState = 397568 })
        ShellBitLocker = 1
        EncryptableVolume = [pscustomobject]@{ DriveLetter = 'C:'; ProtectionStatus = 1; ConversionStatus = 1 }
        Tpm            = [pscustomobject]@{ SpecVersion = '2.0, 0, 1.38'; IsEnabled_InitialValue = $true }
        SecureBoot     = $false
        Esu            = [pscustomobject]@{ ESUEligibility = 2; ESUEligibilityResult = 1 }
    }
}
$script:Fake = $null

# --- Fakes that shadow every system read (functions win over cmdlets of the same name) ---------
function Test-W10Elevated { $true }
function Get-W10SystemDrive { 'C:' }
function Get-W10UpdateHistoryDate { $null }
function Get-W10ShellBitLockerValue { param([string]$Drive) $script:Fake.ShellBitLocker }
function Confirm-SecureBootUEFI { [CmdletBinding()] param() $script:Fake.SecureBoot }
function Get-CimInstance {
    [CmdletBinding()]
    param([string]$ClassName, [string]$Namespace, [string[]]$Property, [string]$Filter)
    switch ($ClassName) {
        'Win32_OperatingSystem' { $script:Fake.Os }
        'Win32_ComputerSystem' { $script:Fake.ComputerSystem }
        'Win32_Processor' { $script:Fake.Processor }
        'Win32_PhysicalMemory' { $script:Fake.Memory }
        'Win32_LogicalDisk' { $script:Fake.Disk }
        'Win32_QuickFixEngineering' { $script:Fake.Qfe }
        'MSFT_MpComputerStatus' { $script:Fake.Defender }
        'AntiVirusProduct' { $script:Fake.SecurityCenter }
        'Win32_EncryptableVolume' { if ($script:Fake.EncryptableVolume) { $script:Fake.EncryptableVolume } else { throw 'Invalid namespace' } }
        'Win32_Tpm' { $script:Fake.Tpm }
        default { throw "Sample generator has no fake for $ClassName" }
    }
}
function Get-ItemProperty {
    [CmdletBinding()]
    param([Parameter(Position = 0)] [string]$Path, [string]$Name)
    if ($Path -like '*\Windows NT\CurrentVersion') { return $script:Fake.CurrentVersion }
    if ($Path -like '*\ConsumerESU') { return $script:Fake.Esu }
    if ($Path -like '*\Session Manager') { return $null }
    throw "Sample generator has no fake for $Path"
}
function Test-Path {
    [CmdletBinding()]
    param([Parameter(Position = 0)] [string]$Path, [string]$LiteralPath, [Microsoft.PowerShell.Commands.TestPathType]$PathType = 'Any')
    $p = if ($LiteralPath) { $LiteralPath } else { $Path }
    if ($p -like 'HK*:*') {
        foreach ($k in $script:Fake.RebootKeys) { if ($p -like "*$k") { return $true } }
        return $false
    }
    Microsoft.PowerShell.Management\Test-Path -LiteralPath $p -PathType $PathType
}

# --- Build ------------------------------------------------------------------------------------
$now = [datetime]'2026-12-14 09:30'
$lifecycle = Get-W10Lifecycle -Path (Join-Path $repo 'data\lifecycle.json')
# A realistic (but not complete) series list kept with the tests, so the sample shows a real match.
$cpuList = Import-W10CpuList -Path (Join-Path $repo 'tests\fixtures\win11-cpus.fixture.csv')
if (-not (Test-Path -LiteralPath $OutFolder)) { [void](New-Item -ItemType Directory -Path $OutFolder -Force) }

foreach ($name in $script:Scenarios.Keys) {
    $script:Fake = $script:Scenarios[$name]
    $checks = Get-W10Checks -Elevated $true -CpuList $cpuList -Lifecycle $lifecycle -Now $now
    $verdict = Get-W10Verdict -Checks $checks -Lifecycle $lifecycle -Now $now
    $report = New-W10Report -Checks $checks -Verdict $verdict -CpuList $cpuList -Lifecycle $lifecycle -Elevated $true -Mode 'Sample' -Now $now
    $report.generated = $now.ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture) + '+00:00'
    Write-W10TextFile -Path (Join-Path $OutFolder "$name.json") -Text (ConvertTo-W10Json $report)
    Write-W10TextFile -Path (Join-Path $OutFolder "$name.html") -Text (ConvertTo-W10Html $report)
    Write-Host ("{0,-22} {1}" -f $name, $report.verdict.code)
}
