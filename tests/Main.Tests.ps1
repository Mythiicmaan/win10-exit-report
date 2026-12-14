#Requires -Version 5.1
# Entry-point wiring (Invoke-W10Main) and the double-click launcher. Assessment and file output
# are mocked; Start-Process is mocked so no browser is ever opened.

BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    . (Join-Path $Repo 'Win10ExitReport.ps1')
}

Describe 'Invoke-W10Main' {
    BeforeEach {
        Mock Invoke-W10Assessment { [ordered]@{ verdict = @{ code = 'Upgrade' } } }
        Mock Resolve-W10OutputFolder { $Path }
        # String paths: PowerShell 5.1's Join-Path rejects drives that do not exist (X:).
        Mock Save-W10Report { [pscustomobject]@{ HtmlPath = "$Folder\r.html"; JsonPath = "$Folder\r.json" } }
        Mock Write-W10Console { }
        Mock Start-Process { }
        Mock Write-Host { }
    }
    It 'saves to -OutputPath and does not open a browser by default' {
        Invoke-W10Main -Bound @{ OutputPath = 'X:\out' } | Should -Be 0
        Should -Invoke Save-W10Report -Exactly -Times 1 -ParameterFilter { $Folder -eq 'X:\out' }
        Should -Invoke Invoke-W10Assessment -Exactly -Times 1
        Should -Invoke Start-Process -Exactly -Times 0
    }
    It 'passes -CpuListPath and -LifecyclePath through' {
        [void](Invoke-W10Main -Bound @{ OutputPath = 'X:\out'; CpuListPath = 'X:\c.csv'; LifecyclePath = 'X:\l.json' })
        Should -Invoke Invoke-W10Assessment -Exactly -Times 1 -ParameterFilter { $CpuListPath -eq 'X:\c.csv' -and $LifecyclePath -eq 'X:\l.json' }
    }
    It '-Open opens the HTML report' {
        Invoke-W10Main -Bound @{ OutputPath = 'X:\out'; Open = [switch]$true } | Should -Be 0
        Should -Invoke Start-Process -Exactly -Times 1 -ParameterFilter { $FilePath -eq 'X:\out\r.html' }
    }
    It '-Open failing is not an error' {
        Mock Start-Process { throw 'No browser' }
        Invoke-W10Main -Bound @{ OutputPath = 'X:\out'; Open = [switch]$true } | Should -Be 0
    }
}

Describe 'Script parameters' {
    It 'offers only the click-and-report parameters' {
        $params = (Get-Command (Join-Path $Repo 'Win10ExitReport.ps1')).Parameters.Keys |
            Where-Object { $_ -notin [System.Management.Automation.PSCmdlet]::CommonParameters }
        @($params | Sort-Object) | Should -Be @('CpuListPath', 'LifecyclePath', 'Open', 'OutputPath')
    }
}

Describe 'Run-Win10ExitReport.cmd launcher' {
    BeforeAll {
        $script:Path = Join-Path $Repo 'Run-Win10ExitReport.cmd'
        $script:Bytes = [IO.File]::ReadAllBytes($Path)
        $script:Text = [Text.Encoding]::ASCII.GetString($Bytes)
    }
    It 'is plain ASCII with CRLF line endings' {
        @($Bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
        ([regex]::Matches($Text, "(?<!`r)`n")).Count | Should -Be 0
    }
    It 'runs the script next to it with Windows PowerShell, opening the report' {
        $Text | Should -Match '\\WindowsPowerShell\\v1\.0\\powershell\.exe'
        $Text | Should -Match '-NoProfile -ExecutionPolicy Bypass -File "%~dp0Win10ExitReport\.ps1" -Open %\*'
    }
    It 'never elevates and keeps the window open' {
        $Text | Should -Not -Match 'RunAs|-Verb'
        $Text | Should -Match '(?m)^pause\r?$'
    }
}
