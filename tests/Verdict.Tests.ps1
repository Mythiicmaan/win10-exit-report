#Requires -Version 5.1
# Verdict logic: scenario matrix built from fake check results (no system access at all).

BeforeAll {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'Win10ExitReport.ps1')
    $script:Lifecycle = Get-W10Lifecycle -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'data\lifecycle.json')
    $script:Now = [datetime]'2026-12-14'

    # Builds a full set of checks for an upgradable, elevated Windows 10 22H2 Pro PC; pass
    # overrides like @{ cpu = 'Fail'; tpm = 'Unknown' } for the Win11 state of hardware checks.
    function New-FakeChecks {
        param(
            [hashtable]$Win11 = @{},
            [string]$Family = 'Windows 10',
            [string]$Category = 'Consumer',
            [string]$Edition = 'Pro',
            [bool]$Is22H2 = $true,
            [bool]$Domain = $false,
            [bool]$Workstation = $true,
            [string]$EsuCategory = 'Eligible',
            $EsuResult = 1,
            [bool]$Pending = $false,
            [string]$UpdatesStatus = 'Green',
            [string]$AvStatus = 'Green',
            [bool]$BitLockerOn = $false,
            [string]$CpuMatch = 'Supported',
            [string]$SecureBootState = 'On'
        )
        $s = @{ os = 'Pass'; cpu = 'Pass'; ram = 'Pass'; disk = 'Pass'; tpm = 'Pass'; secureboot = 'Pass' }
        foreach ($k in $Win11.Keys) { $s[$k] = $Win11[$k] }
        $light = { param($st) switch ($st) { 'Pass' { 'Green' } 'Fixable' { 'Amber' } 'Fail' { 'Red' } default { 'Grey' } } }
        @(
            New-W10Check -Id os -Name 'Windows version' -Status Green -Summary 'x' -Data ([ordered]@{ Family = $Family; Edition = $Edition; EditionCategory = $Category; Is22H2 = $Is22H2; DomainJoined = $Domain; IsWorkstation = $Workstation; Win11 = $s.os })
            New-W10Check -Id cpu -Name 'Processor (CPU)' -Status (& $light $s.cpu) -Summary 'x' -Data ([ordered]@{ Match = $CpuMatch; Win11 = $s.cpu })
            New-W10Check -Id ram -Name 'Memory (RAM)' -Status (& $light $s.ram) -Summary 'x' -Data ([ordered]@{ TotalGB = 8; Win11 = $s.ram })
            New-W10Check -Id disk -Name 'System disk' -Status (& $light $s.disk) -Summary 'x' -Data ([ordered]@{ Drive = 'C:'; Win11 = $s.disk })
            New-W10Check -Id tpm -Name 'TPM security chip' -Status (& $light $s.tpm) -Summary 'x' -NeedsAdmin:($s.tpm -eq 'Unknown') -Data ([ordered]@{ Win11 = $s.tpm })
            New-W10Check -Id secureboot -Name 'Secure Boot' -Status (& $light $s.secureboot) -Summary 'x' -NeedsAdmin:($s.secureboot -eq 'Unknown') -Data ([ordered]@{ State = $SecureBootState; Win11 = $s.secureboot })
            New-W10Check -Id esu -Name 'ESU' -Status Grey -Summary 'x' -Data ([ordered]@{ Category = $EsuCategory; Result = $EsuResult; Enrolled = ($EsuCategory -in 'Enrolled', 'EnrolledWarning') })
            New-W10Check -Id updates -Name 'Windows Update' -Status $UpdatesStatus -Summary 'x'
            New-W10Check -Id reboot -Name 'Pending restart' -Status Green -Summary 'x' -Data ([ordered]@{ Pending = $Pending })
            New-W10Check -Id antivirus -Name 'Antivirus' -Status $AvStatus -Summary 'x'
            New-W10Check -Id bitlocker -Name 'BitLocker' -Status Grey -Summary 'x' -Data ([ordered]@{ SaveRecoveryKey = $BitLockerOn })
        )
    }
    function Get-Verdict { param([hashtable]$Splat = @{}, [datetime]$At = $script:Now) Get-W10Verdict -Checks (New-FakeChecks @Splat) -Lifecycle $script:Lifecycle -Now $At }
}

Describe 'Get-W10Verdict' {
    Context 'Upgrade' {
        It 'everything passes -> Upgrade (green)' {
            $v = Get-Verdict
            $v.Code | Should -Be 'Upgrade'
            $v.Light | Should -Be 'Green'
            $v.NextSteps[-1] | Should -Match 'Download and install'
            ($v.NextSteps -join ' ') | Should -Not -Match 'Enroll'
        }
        It 'fixable items keep the Upgrade verdict and add steps' {
            $v = Get-Verdict @{ Win11 = @{ tpm = 'Fixable'; disk = 'Fixable' } }
            $v.Code | Should -Be 'Upgrade'
            ($v.NextSteps -join ' ') | Should -Match 'PTT'
            ($v.NextSteps -join ' ') | Should -Match '25 GB'
            $v.Fixable | Should -Be @('disk', 'tpm')
        }
        It 'legacy BIOS gets the MBR2GPT step' {
            $v = Get-Verdict @{ Win11 = @{ secureboot = 'Fixable' }; SecureBootState = 'LegacyBios' }
            ($v.NextSteps -join ' ') | Should -Match 'MBR2GPT'
        }
        It '32-bit Windows gets the clean-install step' {
            ((Get-Verdict @{ Win11 = @{ os = 'Fixable' } }).NextSteps -join ' ') | Should -Match 'clean install'
        }
        It 'BitLocker on adds the recovery-key step before the upgrade' {
            $v = Get-Verdict @{ BitLockerOn = $true }
            $i = [array]::FindIndex([string[]]$v.NextSteps, [Predicate[string]] { param($s) $s -match 'recovery key' })
            $i | Should -BeGreaterOrEqual 0
            $i | Should -BeLessThan ($v.NextSteps.Count - 1)
        }
        It 'maintenance steps come first' {
            $v = Get-Verdict @{ Pending = $true; UpdatesStatus = 'Red'; AvStatus = 'Red' }
            $v.NextSteps[0] | Should -Match 'Restart'
            $v.NextSteps[1] | Should -Match 'Windows Update'
            $v.NextSteps[2] | Should -Match 'antivirus'
        }
    }

    Context 'UpgradeLikely' {
        It 'not elevated (TPM and Secure Boot unknown) -> confirm as admin' {
            $v = Get-Verdict @{ Win11 = @{ tpm = 'Unknown'; secureboot = 'Unknown' } }
            $v.Code | Should -Be 'UpgradeLikely'
            $v.Light | Should -Be 'Amber'
            $v.Summary | Should -Match 'TPM security chip and Secure Boot'
            ($v.NextSteps -join ' ') | Should -Match 'Admin'
        }
        It 'sample CPU list -> refresh the list' {
            $v = Get-Verdict @{ Win11 = @{ cpu = 'Unknown' }; CpuMatch = 'Unknown' }
            $v.Code | Should -Be 'UpgradeLikely'
            ($v.NextSteps -join ' ') | Should -Match 'Update-CpuList'
        }
        It 'mentions ESU as the fallback (enrolled or not)' {
            ((Get-Verdict @{ Win11 = @{ tpm = 'Unknown' }; EsuCategory = 'Enrolled' }).Reasons -join ' ') | Should -Match 'already enrolled'
            ((Get-Verdict @{ Win11 = @{ tpm = 'Unknown' } }).Reasons -join ' ') | Should -Match 'Fallback: if Windows 11'
            ((Get-Verdict @{ Win11 = @{ tpm = 'Unknown' }; Category = 'Commercial' }).Reasons -join ' ') | Should -Not -Match 'Fallback'
        }
        It 'newer-than-list CPU -> PC Health Check' {
            $v = Get-Verdict @{ Win11 = @{ cpu = 'Unknown' }; CpuMatch = 'LikelySupported' }
            ($v.NextSteps -join ' ') | Should -Match 'PC Health Check'
            ($v.NextSteps -join ' ') | Should -Not -Match 'Update-CpuList'
        }
    }

    Context 'Esu' {
        It 'unsupported CPU on a consumer PC -> enroll in ESU, replace by the end date' {
            $v = Get-Verdict @{ Win11 = @{ cpu = 'Fail' } }
            $v.Code | Should -Be 'Esu'
            $v.Light | Should -Be 'Amber'
            $v.Title | Should -Match 'October 12, 2027'
            $v.DaysUntilEsuEnd | Should -Be 302
            ($v.NextSteps -join ' ') | Should -Match 'Enroll now'
            ($v.NextSteps -join ' ') | Should -Match 'PC Health Check'
        }
        It 'already enrolled -> covered, no enroll step' {
            $v = Get-Verdict @{ Win11 = @{ cpu = 'Fail' }; EsuCategory = 'Enrolled' }
            $v.Code | Should -Be 'Esu'
            $v.EsuEnrolled | Should -BeTrue
            $v.Title | Should -Match 'Covered'
            ($v.NextSteps -join ' ') | Should -Not -Match 'Enroll now'
        }
        It 'not on 22H2 -> install 22H2 first' {
            $v = Get-Verdict @{ Win11 = @{ ram = 'Fail' }; Is22H2 = $false }
            ($v.NextSteps -join ' ') | Should -Match '22H2'
            $v.Summary | Should -Match 'less than 4 GB'
        }
        It 'action needed -> follow the prompt' {
            ((Get-Verdict @{ Win11 = @{ cpu = 'Fail' }; EsuCategory = 'ActionNeeded' }).NextSteps -join ' ') | Should -Match 'follow the Extended Security Updates prompt'
        }
        It 'failures win over unknowns' {
            $v = Get-Verdict @{ Win11 = @{ cpu = 'Fail'; tpm = 'Unknown'; secureboot = 'Unknown' } }
            $v.Code | Should -Be 'Esu'
            ($v.Reasons -join ' ') | Should -Match 'Also not confirmed'
        }
        It 'several blockers are listed in plain English' {
            (Get-Verdict @{ Win11 = @{ cpu = 'Fail'; ram = 'Fail'; tpm = 'Fail' } }).Summary | Should -Match 'processor is not supported, it has less than 4 GB of memory and its TPM'
        }
    }

    Context 'Replace' {
        It 'after the ESU end date -> Replace' {
            $v = Get-Verdict @{ Win11 = @{ cpu = 'Fail' } } -At ([datetime]'2027-10-13')
            $v.Code | Should -Be 'Replace'
            $v.Light | Should -Be 'Red'
            $v.Summary | Should -Match 'ended on October 12, 2027'
        }
        It 'on the last ESU day it is still ESU' {
            (Get-Verdict @{ Win11 = @{ cpu = 'Fail' } } -At ([datetime]'2027-10-12')).Code | Should -Be 'Esu'
        }
        It 'Enterprise edition -> Replace, mentions commercial ESU' {
            $v = Get-Verdict @{ Win11 = @{ cpu = 'Fail' }; Category = 'Commercial'; Edition = 'Enterprise' }
            $v.Code | Should -Be 'Replace'
            ($v.NextSteps -join ' ') | Should -Match 'commercial Extended Security Updates'
        }
        It 'domain-joined -> Replace' {
            (Get-Verdict @{ Win11 = @{ cpu = 'Fail' }; Domain = $true }).Code | Should -Be 'Replace'
        }
        It 'LTSC -> Replace with LTSC explanation' {
            (Get-Verdict @{ Win11 = @{ cpu = 'Fail' }; Category = 'LTSC' }).Summary | Should -Match 'LTSC'
        }
        It 'Windows says not eligible (Entra-joined) -> Replace' {
            $v = Get-Verdict @{ Win11 = @{ cpu = 'Fail' }; EsuCategory = 'NotEligible'; EsuResult = 8 }
            $v.Code | Should -Be 'Replace'
            $v.Summary | Should -Match 'Entra'
        }
        It 'a per-user reason (non-admin account) does not rule ESU out' {
            (Get-Verdict @{ Win11 = @{ cpu = 'Fail' }; EsuCategory = 'NotEligible'; EsuResult = 5 }).Code | Should -Be 'Esu'
        }
        It 'Replace steps include backup and a safe wipe' {
            $v = Get-Verdict @{ Win11 = @{ ram = 'Fail' }; Category = 'Commercial' }
            ($v.NextSteps -join ' ') | Should -Match 'Back up'
            ($v.NextSteps -join ' ') | Should -Match 'Reset this PC'
        }
    }

    Context 'Other' {
        It 'Windows 11 -> AlreadyWindows11' {
            $v = Get-Verdict @{ Family = 'Windows 11' }
            $v.Code | Should -Be 'AlreadyWindows11'
            $v.Light | Should -Be 'Green'
        }
        It 'server -> NotApplicable' {
            (Get-Verdict @{ Workstation = $false }).Code | Should -Be 'NotApplicable'
        }
        It 'unreadable OS -> NotApplicable, not a crash' {
            $checks = @(New-W10Check -Id os -Name 'Windows version' -Status Grey -Summary "Couldn't check.")
            (Get-W10Verdict -Checks $checks -Lifecycle $Lifecycle -Now $Now).Code | Should -Be 'NotApplicable'
        }
        It 'every verdict has a title, summary and at least one next step (except NotApplicable)' -ForEach @(
            @{ S = @{} }, @{ S = @{ Win11 = @{ tpm = 'Unknown' } } }, @{ S = @{ Win11 = @{ cpu = 'Fail' } } },
            @{ S = @{ Win11 = @{ cpu = 'Fail' }; Category = 'Commercial' } }, @{ S = @{ Family = 'Windows 11' } }
        ) {
            $v = Get-Verdict $S
            $v.Title | Should -Not -BeNullOrEmpty
            $v.Summary | Should -Not -BeNullOrEmpty
            $v.NextSteps.Count | Should -BeGreaterThan 0
        }
    }
}
