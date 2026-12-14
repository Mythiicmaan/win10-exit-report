#Requires -Version 5.1
# Report object, JSON and HTML rendering, and file output (all from fake data).

BeforeAll {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'Win10ExitReport.ps1')
    $script:Lifecycle = Get-W10Lifecycle -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'data\lifecycle.json')
    $script:CpuList = Import-W10CpuList -Path (Join-Path $PSScriptRoot 'fixtures\win11-cpus.fixture.csv')
    $script:Now = [datetime]'2026-12-14 09:30'

    function New-FakeReport {
        param([string]$CpuName = 'Intel(R) Core(TM) i5-6500 CPU @ 3.20GHz', [string]$CpuDetail = '')
        $checks = @(
            New-W10Check -Id os -Name 'Windows version' -Status Green -Summary 'Windows 10 Pro 22H2 (build 19045.6456). This is the final Windows 10 version.' -Data ([ordered]@{ Family = 'Windows 10'; Edition = 'Pro'; EditionCategory = 'Consumer'; Is22H2 = $true; DomainJoined = $false; IsWorkstation = $true; Win11 = 'Pass' })
            New-W10Check -Id cpu -Name 'Processor (CPU)' -Status Red -Summary "$CpuName is not on the list." -Detail $CpuDetail -Data ([ordered]@{ Match = 'NotListed'; Win11 = 'Fail' })
            New-W10Check -Id ram -Name 'Memory (RAM)' -Status Green -Summary '16 GB installed.' -Data ([ordered]@{ Win11 = 'Pass' })
            New-W10Check -Id disk -Name 'System disk' -Status Green -Summary '200 GB free.' -Data ([ordered]@{ Drive = 'C:'; Win11 = 'Pass' })
            New-W10Check -Id tpm -Name 'TPM security chip' -Status Grey -Summary 'Needs admin to check.' -NeedsAdmin -Data ([ordered]@{ Win11 = 'Unknown' })
            New-W10Check -Id secureboot -Name 'Secure Boot' -Status Grey -Summary 'Needs admin to check.' -NeedsAdmin -Data ([ordered]@{ Win11 = 'Unknown' })
            New-W10Check -Id esu -Name 'Extended Security Updates (ESU)' -Status Amber -Summary 'Eligible but not enrolled.' -Data ([ordered]@{ Category = 'Eligible'; Enrolled = $false })
        )
        $verdict = Get-W10Verdict -Checks $checks -Lifecycle $script:Lifecycle -Now $script:Now
        New-W10Report -Checks $checks -Verdict $verdict -CpuList $script:CpuList -Lifecycle $script:Lifecycle -Elevated $false -Now $script:Now
    }
}

Describe 'New-W10Report / JSON' {
    BeforeAll {
        $script:Report = New-FakeReport
        $script:Json = ConvertTo-W10Json $Report | ConvertFrom-Json
    }
    It 'has the schema fields' {
        $Json.schemaVersion | Should -Be 1
        $Json.tool.name | Should -Be 'Win10ExitReport'
        $Json.mode | Should -Be 'Report'
        $Json.elevated | Should -BeFalse
        $Json.generated | Should -Match '^2026-12-14T09:30:00[+-]\d\d:\d\d$'
    }
    It 'carries the verdict' {
        $Json.verdict.code | Should -Be 'Esu'
        $Json.verdict.esuEnd | Should -Be '2027-10-12'
        @($Json.verdict.nextSteps).Count | Should -BeGreaterThan 2
        $Json.verdict.blockers | Should -Be @('cpu')
    }
    It 'carries every check with its data' {
        @($Json.checks).Count | Should -Be 7
        ($Json.checks | Where-Object id -eq 'cpu').data.Win11 | Should -Be 'Fail'
    }
    It 'records the reference dates' {
        $Json.references.consumerEsuEnd | Should -Be '2027-10-12'
        $Json.references.cpuListAsOf | Should -Be '2026-02-11'
        $Json.references.cpuListIsSample | Should -BeFalse
    }
}

Describe 'ConvertTo-W10Html' {
    BeforeAll { $script:Html = ConvertTo-W10Html (New-FakeReport) }

    It 'is a complete HTML document' {
        $Html | Should -Match '^<!DOCTYPE html>'
        $Html | Should -Match '<meta charset="utf-8">'
        $Html | Should -Match '</html>\s*$'
    }
    It 'shows the verdict, next steps, every check and the privacy note' {
        $Html | Should -Match 'Enroll in Extended Security Updates'
        $Html | Should -Match 'What to do next'
        foreach ($n in 'Windows version', 'Processor \(CPU\)', 'Memory \(RAM\)', 'System disk', 'TPM security chip', 'Secure Boot', 'Extended Security Updates \(ESU\)') { $Html | Should -Match $n }
        $Html | Should -Match 'Privacy:'
        $Html | Should -Match 'Run without admin rights'
    }
    It 'uses text labels, not color alone' {
        $Html | Should -Match '<span class="badge">Problem</span>'
        $Html | Should -Match '<span class="badge">Info</span>'
        $Html | Should -Match '<span class="badge">OK</span>'
    }
    It 'is self-contained: no scripts, external styles, images or remote URLs in attributes' {
        $Html | Should -Not -Match '<script'
        $Html | Should -Not -Match '<link'
        $Html | Should -Not -Match '<img'
        $Html | Should -Not -Match '(src|href)\s*=\s*"?https?:'
        $Html | Should -Not -Match '@import|url\('
    }
    It 'HTML-encodes system text' {
        $evil = ConvertTo-W10Html (New-FakeReport -CpuName '<script>alert(1)</script> & "x"' -CpuDetail '<b>bold</b>')
        $evil | Should -Not -Match '<script>alert'
        $evil | Should -Match '&lt;script&gt;alert\(1\)&lt;/script&gt; &amp; &quot;x&quot;'
        $evil | Should -Match '&lt;b&gt;bold&lt;/b&gt;'
    }
    It 'does not repeat the summary sentence as a reason' {
        $Html | Should -Not -Match 'Windows 11 is not possible because'
    }
    It 'marks sample reports' {
        $r = New-FakeReport; $r.mode = 'Sample'
        ConvertTo-W10Html $r | Should -Match 'SAMPLE REPORT'
    }
    It 'is pure ASCII apart from encoded text (safe in any viewer)' {
        @([Text.Encoding]::UTF8.GetBytes($Html) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}

Describe 'Saving reports' {
    It 'writes UTF-8 HTML and JSON without a BOM into a new folder' {
        $dir = Resolve-W10OutputFolder -Path (Join-Path $TestDrive 'new\nested')
        Test-Path -LiteralPath $dir | Should -BeTrue
        $files = Save-W10Report -Report (New-FakeReport) -Folder $dir -Now $Now
        Split-Path -Leaf $files.HtmlPath | Should -Be 'Win10ExitReport-20261214-093000.html'
        $bytes = [IO.File]::ReadAllBytes($files.JsonPath)
        $bytes[0] | Should -Not -Be 0xEF
        { Get-Content -LiteralPath $files.JsonPath -Raw | ConvertFrom-Json } | Should -Not -Throw
        @(Get-ChildItem -LiteralPath $dir -Force).Count | Should -Be 2
    }
    It 'fails clearly when the folder cannot be created' {
        $file = Join-Path $TestDrive 'a-file.txt'
        Set-Content -LiteralPath $file -Value 'x'
        { Resolve-W10OutputFolder -Path (Join-Path $file 'sub') } | Should -Throw '*Cannot write to the output folder*'
    }
    It 'file names contain no computer or user name' {
        $files = Save-W10Report -Report (New-FakeReport) -Folder $TestDrive -Now $Now
        (Split-Path -Leaf $files.HtmlPath) | Should -Match '^Win10ExitReport-\d{8}-\d{6}\.html$'
    }
}

Describe 'Dot-sourcing' {
    It 'defines functions without running the report' {
        # Compare before/after: the reports folder may already hold real runs of the launcher.
        $repo = Split-Path -Parent $PSScriptRoot
        $reports = Join-Path $repo 'reports'
        $before = @(Get-ChildItem -LiteralPath $reports -ErrorAction SilentlyContinue).Count
        . (Join-Path $repo 'Win10ExitReport.ps1')
        Get-Command Invoke-W10Main -CommandType Function | Should -Not -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath $reports -ErrorAction SilentlyContinue).Count | Should -Be $before
    }
}
