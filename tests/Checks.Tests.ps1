#Requires -Version 5.1
# Every check runs against mocked CIM / registry / COM data. A catch-all mock makes any
# unexpected real system read throw, so results never depend on the machine running the tests.

BeforeAll {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'Win10ExitReport.ps1')
    $script:Now = [datetime]'2026-12-14'
    $script:CpuList = Import-W10CpuList -Path (Join-Path $PSScriptRoot 'fixtures\win11-cpus.fixture.csv')
    $script:Lifecycle = Get-W10Lifecycle -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'data\lifecycle.json')

    # A healthy, upgradable Windows 10 22H2 Pro desktop. Values marked SECRET must never reach output.
    function Reset-FakePc {
        $script:Fake = @{
            Os         = [pscustomobject]@{ Caption = 'Microsoft Windows 10 Pro'; Version = '10.0.19045'; BuildNumber = '19045'; OSArchitecture = '64-bit'; ProductType = 1; SerialNumber = 'SECRET-OS-SERIAL'; RegisteredUser = 'SECRET-OWNER' }
            CurrentVersion = [pscustomobject]@{ DisplayVersion = '22H2'; ReleaseId = '2009'; EditionID = 'Professional'; UBR = 6456; RegisteredOwner = 'SECRET-OWNER'; ProductId = 'SECRET-PRODUCT-ID' }
            ComputerSystem = [pscustomobject]@{ PartOfDomain = $false; TotalPhysicalMemory = 17000000000; Name = 'SECRET-PC'; UserName = 'SECRET\person'; Domain = 'SECRET-DOMAIN' }
            Processor  = [pscustomobject]@{ Name = 'Intel(R) Core(TM) i7-8700 CPU @ 3.20GHz'; Manufacturer = 'GenuineIntel'; NumberOfCores = 6; AddressWidth = 64; MaxClockSpeed = 3192; ProcessorId = 'SECRET-CPU-ID'; SystemName = 'SECRET-PC' }
            Memory     = @([pscustomobject]@{ Capacity = 8GB; SerialNumber = 'SECRET-RAM-SERIAL' }, [pscustomobject]@{ Capacity = 8GB; SerialNumber = 'SECRET-RAM-SERIAL2' })
            Disk       = [pscustomobject]@{ DeviceID = 'C:'; Size = 512GB; FreeSpace = 200GB; VolumeSerialNumber = 'SECRET-VOL'; VolumeName = 'SECRET-LABEL' }
            Qfe        = @([pscustomobject]@{ HotFixID = 'KB5000001'; InstalledOn = '11/12/2026'; InstalledBy = 'SECRET\person' }, [pscustomobject]@{ HotFixID = 'KB5000002'; InstalledOn = '10/1/2026' })
            HistoryDate = $null
            RebootKeys = @()
            PendingFileRename = $null
            Defender   = [pscustomobject]@{ AMServiceEnabled = $true; AntivirusEnabled = $true; RealTimeProtectionEnabled = $true; AntivirusSignatureAge = 1; ComputerID = 'SECRET-DEFENDER-ID' }
            SecurityCenter = @([pscustomobject]@{ displayName = 'Windows Defender'; productState = 397568 })
            ShellBitLocker = 1
            EncryptableVolume = [pscustomobject]@{ DriveLetter = 'C:'; ProtectionStatus = 1; ConversionStatus = 1; PersistentVolumeID = 'SECRET-VOLUME-ID' }
            Tpm        = [pscustomobject]@{ SpecVersion = '2.0, 0, 1.38'; IsEnabled_InitialValue = $true; ManufacturerIdTxt = 'SECRET' }
            SecureBoot = $true
            Esu        = [pscustomobject]@{ ESUEligibility = 3; ESUEligibilityResult = 1 }
        }
    }
    function Get-FakeValue([string]$Key) {
        $v = $script:Fake[$Key]
        if ($v -is [string] -and $v -eq '__throw__') { throw "Access denied (simulated) for $Key" }
        $v
    }
}

Describe 'Checks with mocked system data' {
    BeforeEach {
        Reset-FakePc
        Mock Get-CimInstance { throw "Unexpected CIM query: $ClassName" }
        Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_OperatingSystem' } -MockWith { Get-FakeValue 'Os' }
        Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_ComputerSystem' } -MockWith { Get-FakeValue 'ComputerSystem' }
        Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_Processor' } -MockWith { Get-FakeValue 'Processor' }
        Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_PhysicalMemory' } -MockWith { Get-FakeValue 'Memory' }
        Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_LogicalDisk' } -MockWith { Get-FakeValue 'Disk' }
        Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_QuickFixEngineering' } -MockWith { Get-FakeValue 'Qfe' }
        Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'MSFT_MpComputerStatus' } -MockWith { Get-FakeValue 'Defender' }
        Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'AntiVirusProduct' } -MockWith { Get-FakeValue 'SecurityCenter' }
        Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_EncryptableVolume' } -MockWith { Get-FakeValue 'EncryptableVolume' }
        Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_Tpm' } -MockWith { Get-FakeValue 'Tpm' }
        Mock Get-ItemProperty { throw "Unexpected registry read: $Path" }
        Mock Get-ItemProperty -ParameterFilter { $Path -like '*\Windows NT\CurrentVersion' } -MockWith { Get-FakeValue 'CurrentVersion' }
        Mock Get-ItemProperty -ParameterFilter { $Path -like '*\ConsumerESU' } -MockWith { Get-FakeValue 'Esu' }
        Mock Get-ItemProperty -ParameterFilter { $Path -like '*\Session Manager' } -MockWith {
            if ($script:Fake.PendingFileRename) { [pscustomobject]@{ PendingFileRenameOperations = $script:Fake.PendingFileRename } }
        }
        Mock Test-Path -MockWith { Microsoft.PowerShell.Management\Test-Path @PesterBoundParameters }
        Mock Test-Path -ParameterFilter { $Path -like 'HK*:*' } -MockWith {
            foreach ($k in $script:Fake.RebootKeys) { if ($Path -like "*$k") { return $true } }
            $false
        }
        Mock Get-W10UpdateHistoryDate { $script:Fake.HistoryDate }
        Mock Get-W10ShellBitLockerValue { Get-FakeValue 'ShellBitLocker' }
        Mock Confirm-SecureBootUEFI { $v = Get-FakeValue 'SecureBoot'; if ($v -is [string] -and $v -eq '__bios__') { throw [System.PlatformNotSupportedException]::new('Cmdlet not supported on this platform: 0xC0000002') }; $v }
    }

    Context 'Windows version' {
        It 'Windows 10 22H2 Pro is green, consumer, 64-bit, not domain-joined' {
            $r = Get-W10OsCheck
            $r.Status | Should -Be 'Green'
            $r.Data.Family | Should -Be 'Windows 10'
            $r.Data.Edition | Should -Be 'Pro'
            $r.Data.EditionCategory | Should -Be 'Consumer'
            $r.Data.Is22H2 | Should -BeTrue
            $r.Data.DomainJoined | Should -BeFalse
            $r.Summary | Should -Match '19045\.6456'
        }
        It 'older Windows 10 builds are amber with an update hint' {
            $Fake.Os.BuildNumber = '19044'; $Fake.CurrentVersion.DisplayVersion = '21H2'
            $r = Get-W10OsCheck
            $r.Status | Should -Be 'Amber'
            $r.Summary | Should -Match '22H2'
        }
        It 'very old Windows 10 builds are red' {
            $Fake.Os.BuildNumber = '18363'
            (Get-W10OsCheck).Status | Should -Be 'Red'
        }
        It 'Windows 11 is recognized' {
            $Fake.Os.BuildNumber = '26100'; $Fake.Os.Caption = 'Microsoft Windows 11 Pro'
            (Get-W10OsCheck).Data.Family | Should -Be 'Windows 11'
        }
        It 'Home, LTSC and Enterprise editions are categorized' -ForEach @(
            @{ Id = 'Core'; Cat = 'Consumer'; Ed = 'Home' }
            @{ Id = 'EnterpriseS'; Cat = 'LTSC'; Ed = 'Enterprise LTSC' }
            @{ Id = 'Enterprise'; Cat = 'Commercial'; Ed = 'Enterprise' }
            @{ Id = 'Education'; Cat = 'Commercial'; Ed = 'Education' }
        ) {
            $Fake.CurrentVersion.EditionID = $Id
            $r = Get-W10OsCheck
            $r.Data.EditionCategory | Should -Be $Cat
            $r.Data.Edition | Should -Be $Ed
        }
        It '32-bit Windows needs a clean install for Windows 11' {
            $Fake.Os.OSArchitecture = '32-bit'
            $r = Get-W10OsCheck
            $r.Status | Should -Be 'Amber'
            $r.Data.Win11 | Should -Be 'Fixable'
        }
        It 'detects domain membership' {
            $Fake.ComputerSystem.PartOfDomain = $true
            (Get-W10OsCheck).Data.DomainJoined | Should -BeTrue
        }
        It 'server editions are grey' {
            $Fake.Os.ProductType = 3
            (Get-W10OsCheck).Status | Should -Be 'Grey'
        }
    }

    Context 'Processor' {
        It 'a listed CPU is green and passes' {
            $r = Get-W10CpuCheck -CpuList $CpuList
            $r.Status | Should -Be 'Green'
            $r.Data.Win11 | Should -Be 'Pass'
            $r.Data.MatchedSeries | Should -Match '8th Generation Core i7'
        }
        It 'an unlisted CPU is red and fails' {
            $Fake.Processor.Name = 'Intel(R) Core(TM) i7-7700 CPU @ 3.60GHz'
            $r = Get-W10CpuCheck -CpuList $CpuList
            $r.Status | Should -Be 'Red'
            $r.Data.Win11 | Should -Be 'Fail'
        }
        It 'a newer-than-list CPU is amber and unknown' {
            $Fake.Processor.Name = 'Intel(R) Core(TM) Ultra 7 365'
            $r = Get-W10CpuCheck -CpuList $CpuList
            $r.Status | Should -Be 'Amber'
            $r.Data.Win11 | Should -Be 'Unknown'
        }
        It 'a single-core CPU fails the basic floor even if listed' {
            $Fake.Processor.NumberOfCores = 1
            (Get-W10CpuCheck -CpuList $CpuList).Data.Win11 | Should -Be 'Fail'
        }
        It 'a sample CPU list gives grey, not a guess' {
            $sample = Import-W10CpuList -Path (Join-Path $PSScriptRoot 'fixtures\win11-cpus.sample.csv')
            $r = Get-W10CpuCheck -CpuList $sample
            $r.Status | Should -Be 'Grey'
            $r.Data.Win11 | Should -Be 'Unknown'
            $r.Summary | Should -Match 'sample'
        }
        It 'a missing CPU list gives grey' {
            $missing = Import-W10CpuList -Path (Join-Path $TestDrive 'missing.csv')
            (Get-W10CpuCheck -CpuList $missing).Summary | Should -Match 'missing'
        }
    }

    Context 'Memory' {
        It '<GB> GB -> <Status>' -ForEach @(
            @{ GB = 16; Status = 'Green'; Win11 = 'Pass' }
            @{ GB = 4; Status = 'Amber'; Win11 = 'Pass' }
            @{ GB = 2; Status = 'Red'; Win11 = 'Fail' }
        ) {
            $Fake.Memory = @([pscustomobject]@{ Capacity = [int64]$GB * 1GB })
            $r = Get-W10MemoryCheck
            $r.Status | Should -Be $Status
            $r.Data.Win11 | Should -Be $Win11
        }
        It 'falls back to the reported total when module sizes are unreadable' {
            $Fake.Memory = @()
            $Fake.ComputerSystem.TotalPhysicalMemory = [int64](3.8 * 1GB)
            $r = Get-W10MemoryCheck
            $r.Data.Approximate | Should -BeTrue
            $r.Data.Win11 | Should -Be 'Pass'
        }
    }

    Context 'System disk' {
        It 'plenty of space is green' { (Get-W10DiskCheck).Status | Should -Be 'Green' }
        It 'under 25 GB free is amber and fixable' {
            $Fake.Disk.FreeSpace = 20GB
            $r = Get-W10DiskCheck
            $r.Status | Should -Be 'Amber'
            $r.Data.Win11 | Should -Be 'Fixable'
        }
        It 'under 10 GB free is red' {
            $Fake.Disk.FreeSpace = 5GB
            (Get-W10DiskCheck).Status | Should -Be 'Red'
        }
        It 'a drive under 64 GB fails Windows 11' {
            $Fake.Disk.Size = 32GB; $Fake.Disk.FreeSpace = 20GB
            (Get-W10DiskCheck).Data.Win11 | Should -Be 'Fail'
        }
    }

    Context 'Windows Update' {
        It 'a recent update is green' {
            $r = Get-W10UpdateCheck -Now $Now
            $r.Status | Should -Be 'Green'
            $r.Data.LastInstall | Should -Be '2026-11-12'
        }
        It 'says "yesterday" instead of "1 days ago"' {
            $Fake.Qfe = @([pscustomobject]@{ HotFixID = 'KB1'; InstalledOn = '12/13/2026' })
            (Get-W10UpdateCheck -Now $Now).Summary | Should -Match '\(yesterday\)'
        }
        It 'an update 60 days ago is amber' {
            $Fake.Qfe = @([pscustomobject]@{ HotFixID = 'KB1'; InstalledOn = '10/15/2026' })
            (Get-W10UpdateCheck -Now $Now).Status | Should -Be 'Amber'
        }
        It 'an update 200 days ago is red' {
            $Fake.Qfe = @([pscustomobject]@{ HotFixID = 'KB1'; InstalledOn = '5/28/2026' })
            (Get-W10UpdateCheck -Now $Now).Status | Should -Be 'Red'
        }
        It 'falls back to update history when the list has no dates' {
            $Fake.Qfe = @([pscustomobject]@{ HotFixID = 'KB1'; InstalledOn = '' })
            $Fake.HistoryDate = [datetime]'2026-12-01'
            $r = Get-W10UpdateCheck -Now $Now
            $r.Data.LastInstall | Should -Be '2026-12-01'
            $r.Data.Source | Should -Be 'Windows Update history'
        }
        It 'no dates at all is grey' {
            $Fake.Qfe = @()
            (Get-W10UpdateCheck -Now $Now).Status | Should -Be 'Grey'
        }
        It 'parses hex FILETIME install dates' {
            # FILETIME is UTC; the parser converts it back to local time.
            $hex = '{0:X16}' -f ([datetime]'2026-12-01 12:00').ToFileTime()
            (ConvertFrom-W10QfeDate $hex) | Should -Be ([datetime]'2026-12-01 12:00')
        }
    }

    Context 'Pending restart' {
        It 'nothing pending is green' { (Get-W10PendingRebootCheck).Status | Should -Be 'Green' }
        It 'a Windows Update restart is amber' {
            $Fake.RebootKeys = @('RebootRequired')
            $r = Get-W10PendingRebootCheck
            $r.Status | Should -Be 'Amber'
            $r.Data.Sources | Should -Contain 'Windows Update'
        }
        It 'never copies pending file names into the result' {
            $Fake.PendingFileRename = @('\??\C:\SECRET\file.tmp', '')
            $r = Get-W10PendingRebootCheck
            $r.Data.Pending | Should -BeTrue
            ($r | ConvertTo-Json -Depth 6) | Should -Not -Match 'SECRET'
        }
    }

    Context 'Antivirus' {
        It 'Defender on and current is green' { (Get-W10DefenderCheck).Status | Should -Be 'Green' }
        It 'old Defender definitions are amber' {
            $Fake.Defender.AntivirusSignatureAge = 20
            (Get-W10DefenderCheck).Status | Should -Be 'Amber'
        }
        It 'another active antivirus is green when Defender is passive' {
            $Fake.Defender.RealTimeProtectionEnabled = $false
            $Fake.SecurityCenter = @([pscustomobject]@{ displayName = 'Example AV'; productState = 266240 })
            $r = Get-W10DefenderCheck
            $r.Status | Should -Be 'Green'
            $r.Summary | Should -Match 'Example AV'
        }
        It 'no active protection is red' {
            $Fake.Defender.RealTimeProtectionEnabled = $false
            $Fake.SecurityCenter = @([pscustomobject]@{ displayName = 'Windows Defender'; productState = 393472 })
            (Get-W10DefenderCheck).Status | Should -Be 'Red'
        }
        It 'unreadable status is grey' {
            $Fake.Defender = '__throw__'; $Fake.SecurityCenter = '__throw__'
            (Get-W10DefenderCheck).Status | Should -Be 'Grey'
        }
    }

    Context 'BitLocker' {
        It 'non-admin uses the shell property: <Raw> -> <State>' -ForEach @(
            @{ Raw = 1; State = 'On'; Status = 'Green' }
            @{ Raw = 2; State = 'Off'; Status = 'Grey' }
            @{ Raw = 3; State = 'Encrypting'; Status = 'Green' }
            @{ Raw = 5; State = 'Suspended'; Status = 'Amber' }
            @{ Raw = $null; State = 'Unknown'; Status = 'Grey' }
        ) {
            $Fake.ShellBitLocker = $Raw
            $r = Get-W10BitLockerCheck -Elevated $false
            $r.Data.State | Should -Be $State
            $r.Data.Method | Should -Be 'Shell property'
            $r.Status | Should -Be $Status
            Should -Invoke Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_EncryptableVolume' } -Exactly -Times 0
        }
        It 'admin uses WMI' {
            $r = Get-W10BitLockerCheck -Elevated $true
            $r.Data.State | Should -Be 'On'
            $r.Data.Method | Should -Be 'WMI'
            $r.Data.SaveRecoveryKey | Should -BeTrue
        }
        It 'WMI fully decrypted is off' {
            $Fake.EncryptableVolume.ProtectionStatus = 0; $Fake.EncryptableVolume.ConversionStatus = 0
            (Get-W10BitLockerCheck -Elevated $true).Data.State | Should -Be 'Off'
        }
        It 'Home edition explains why it cannot read status' {
            $Fake.ShellBitLocker = $null
            (Get-W10BitLockerCheck -Elevated $false -EditionCategory 'Consumer' -Edition 'Home').Summary | Should -Match 'Home'
        }
    }

    Context 'TPM' {
        It 'not elevated: needs admin and never queries' {
            $r = Get-W10TpmCheck -Elevated $false
            $r.Status | Should -Be 'Grey'
            $r.NeedsAdmin | Should -BeTrue
            $r.Data.Win11 | Should -Be 'Unknown'
            Should -Invoke Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_Tpm' } -Exactly -Times 0
        }
        It 'TPM 2.0 on is green' { (Get-W10TpmCheck -Elevated $true).Status | Should -Be 'Green' }
        It 'TPM 1.2 fails' {
            $Fake.Tpm.SpecVersion = '1.2, 2, 3'
            (Get-W10TpmCheck -Elevated $true).Data.Win11 | Should -Be 'Fail'
        }
        It 'TPM switched off is fixable' {
            $Fake.Tpm.IsEnabled_InitialValue = $false
            (Get-W10TpmCheck -Elevated $true).Data.Win11 | Should -Be 'Fixable'
        }
        It 'no TPM found is fixable (likely off in firmware)' {
            $Fake.Tpm = $null
            $r = Get-W10TpmCheck -Elevated $true
            $r.Status | Should -Be 'Amber'
            $r.Data.Win11 | Should -Be 'Fixable'
        }
        It 'an access error is grey' {
            $Fake.Tpm = '__throw__'
            (Get-W10TpmCheck -Elevated $true).Status | Should -Be 'Grey'
        }
    }

    Context 'Secure Boot' {
        It 'not elevated: needs admin and never calls the cmdlet' {
            $r = Get-W10SecureBootCheck -Elevated $false
            $r.NeedsAdmin | Should -BeTrue
            Should -Invoke Confirm-SecureBootUEFI -Exactly -Times 0
        }
        It 'on is green' { (Get-W10SecureBootCheck -Elevated $true).Status | Should -Be 'Green' }
        It 'off is fixable' {
            $Fake.SecureBoot = $false
            (Get-W10SecureBootCheck -Elevated $true).Data.State | Should -Be 'Off'
        }
        It 'legacy BIOS is fixable with a technician' {
            $Fake.SecureBoot = '__bios__'
            $r = Get-W10SecureBootCheck -Elevated $true
            $r.Data.State | Should -Be 'LegacyBios'
            $r.Data.Win11 | Should -Be 'Fixable'
        }
        It 'other errors are grey' {
            $Fake.SecureBoot = '__throw__'
            (Get-W10SecureBootCheck -Elevated $true).Status | Should -Be 'Grey'
        }
    }

    Context 'Consumer ESU' {
        It 'state <State> -> <Category>' -ForEach @(
            @{ State = 3; Result = 1; Category = 'Enrolled'; Status = 'Green' }
            @{ State = 5; Result = 1; Category = 'Enrolled'; Status = 'Green' }
            @{ State = 11; Result = 1; Category = 'Enrolled'; Status = 'Green' }
            @{ State = 13; Result = 14; Category = 'EnrolledWarning'; Status = 'Amber' }
            @{ State = 2; Result = 1; Category = 'Eligible'; Status = 'Amber' }
            @{ State = 8; Result = 1; Category = 'ActionNeeded'; Status = 'Amber' }
            @{ State = 1; Result = 8; Category = 'NotEligible'; Status = 'Grey' }
            @{ State = 0; Result = 100; Category = 'Unknown'; Status = 'Grey' }
            @{ State = 99; Result = 1; Category = 'Unknown'; Status = 'Grey' }
        ) {
            $Fake.Esu = [pscustomobject]@{ ESUEligibility = $State; ESUEligibilityResult = $Result }
            $r = Get-W10EsuCheck -Lifecycle $Lifecycle -Now $Now
            $r.Data.Category | Should -Be $Category
            $r.Status | Should -Be $Status
        }
        It 'explains a known ineligibility reason' {
            $Fake.Esu = [pscustomobject]@{ ESUEligibility = 1; ESUEligibilityResult = 8 }
            (Get-W10EsuCheck -Lifecycle $Lifecycle -Now $Now).Summary | Should -Match 'Entra'
        }
        It 'a missing key is unknown, not an error' {
            $Fake.Esu = '__throw__'
            $r = Get-W10EsuCheck -Lifecycle $Lifecycle -Now $Now
            $r.Data.Category | Should -Be 'Unknown'
            $r.Status | Should -Be 'Grey'
        }
        It 'after the program end date it says so' {
            $r = Get-W10EsuCheck -Lifecycle $Lifecycle -Now ([datetime]'2027-10-13')
            $r.Data.ProgramEnded | Should -BeTrue
            $r.Summary | Should -Match 'ended'
        }
    }

    Context 'Get-W10Checks' {
        It 'returns every check in order' {
            $all = Get-W10Checks -Elevated $false -CpuList $CpuList -Lifecycle $Lifecycle -Now $Now
            $all.Id | Should -Be @('os', 'cpu', 'ram', 'disk', 'tpm', 'secureboot', 'esu', 'updates', 'reboot', 'antivirus', 'bitlocker')
        }
        It 'turns an unexpected failure into a grey result instead of stopping' {
            $Fake.Processor = '__throw__'
            $all = Get-W10Checks -Elevated $false -CpuList $CpuList -Lifecycle $Lifecycle -Now $Now
            ($all | Where-Object Id -eq 'cpu').Status | Should -Be 'Grey'
            ($all | Where-Object Id -eq 'ram').Status | Should -Be 'Green'
        }
        It 'never leaks names, serials or IDs from the system data (admin run)' {
            $all = Get-W10Checks -Elevated $true -CpuList $CpuList -Lifecycle $Lifecycle -Now $Now
            ($all | ConvertTo-Json -Depth 8) | Should -Not -Match 'SECRET'
        }
    }
}

Describe 'Protect-W10Text' {
    It 'scrubs the profile path, user name and computer name' {
        $text = "Failed at $env:USERPROFILE\x on $env:COMPUTERNAME by $env:USERNAME"
        $out = Protect-W10Text $text
        $out | Should -Match '%USERPROFILE%'
        if ($env:COMPUTERNAME.Length -ge 3) { $out | Should -Not -Match ([regex]::Escape($env:COMPUTERNAME)) }
    }
}

Describe 'Get-W10Lifecycle' {
    It 'reads the shipped dates' {
        $l = Get-W10Lifecycle -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'data\lifecycle.json')
        $l.ConsumerEsuEnd | Should -Be ([datetime]'2027-10-12')
        $l.Source | Should -Be 'data\lifecycle.json'
    }
    It 'falls back to built-in defaults when the file is missing or broken' {
        (Get-W10Lifecycle -Path (Join-Path $TestDrive 'none.json')).Source | Should -Be 'built-in defaults'
        Set-Content -LiteralPath (Join-Path $TestDrive 'bad.json') -Value '{ not json'
        $l = Get-W10Lifecycle -Path (Join-Path $TestDrive 'bad.json')
        $l.ConsumerEsuEnd | Should -Be ([datetime]'2027-10-12')
        $l.Source | Should -Match 'unreadable'
    }
}
