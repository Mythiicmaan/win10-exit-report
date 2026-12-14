#Requires -Version 5.1
# The sample reports in docs\ are built by tools\New-SampleReport.ps1 from a made-up PC.
# This test regenerates them into TestDrive, checks they contain only fake data, and compares
# them with the committed copies ("approved" files). On a mismatch the new ("received") files are
# left in %TEMP%\Win10ExitReport-received-samples for review; copy them to docs\ to accept.

BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Generated = Join-Path $TestDrive 'samples'
    $script:Received = Join-Path ([IO.Path]::GetTempPath()) 'Win10ExitReport-received-samples'
    $job = Start-Job -ScriptBlock {
        param($tool, $out)
        & $tool -OutFolder $out 6>&1 | Out-String
    } -ArgumentList (Join-Path $Repo 'tools\New-SampleReport.ps1'), $Generated
    $null = Wait-Job $job -Timeout 120
    $script:GenOutput = Receive-Job $job -ErrorVariable genErrors 2>&1 | Out-String
    $script:GenErrors = $genErrors
    Remove-Job $job -Force
    function Get-Normalized([string]$Path) { (Get-Content -LiteralPath $Path -Raw) -replace "`r`n", "`n" }
}

Describe 'Sample reports (fake data)' {
    It 'the generator runs cleanly in its own process' {
        $GenErrors | Should -BeNullOrEmpty
        $GenOutput | Should -Match 'sample-report\s+Esu'
        $GenOutput | Should -Match 'sample-report-upgrade\s+Upgrade'
    }

    It '<Name> is a marked sample with fake data only' -ForEach @(
        @{ Name = 'sample-report'; Code = 'Esu' }
        @{ Name = 'sample-report-upgrade'; Code = 'Upgrade' }
    ) {
        $json = Get-Content -LiteralPath (Join-Path $Generated "$Name.json") -Raw | ConvertFrom-Json
        $json.mode | Should -Be 'Sample'
        $json.verdict.code | Should -Be $Code
        $json.generated | Should -Be '2026-12-14T09:30:00+00:00'
        @($json.checks).Count | Should -Be 11
        $html = Get-Content -LiteralPath (Join-Path $Generated "$Name.html") -Raw
        $html | Should -Match 'SAMPLE REPORT \(fake data\)'
        foreach ($text in @($html, (Get-Content -LiteralPath (Join-Path $Generated "$Name.json") -Raw))) {
            foreach ($v in @($env:USERNAME, $env:COMPUTERNAME, $env:USERPROFILE)) {
                if ($v -and $v.Length -ge 3) { $text | Should -Not -Match ([regex]::Escape($v)) }
            }
        }
    }

    It 'docs\<Name> matches the generator output' -ForEach @(
        @{ Name = 'sample-report.html' }, @{ Name = 'sample-report.json' }
        @{ Name = 'sample-report-upgrade.html' }, @{ Name = 'sample-report-upgrade.json' }
    ) {
        $approved = Join-Path $Repo "docs\$Name"
        $new = Join-Path $Generated $Name
        $same = (Test-Path -LiteralPath $approved) -and ((Get-Normalized $approved) -ceq (Get-Normalized $new))
        if (-not $same) {
            [void](New-Item -ItemType Directory -Path $Received -Force)
            Copy-Item -LiteralPath $new -Destination (Join-Path $Received $Name) -Force
        }
        $same | Should -BeTrue -Because "docs\$Name is out of date; the new version is in $Received (review, then copy it to docs\ or run tools\New-SampleReport.ps1)"
    }
}
