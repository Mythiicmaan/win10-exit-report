#Requires -Version 5.1
# Smoke test: runs the real script on this PC in a child Windows PowerShell process, not
# elevated, with a timeout, into a Pester TestDrive folder (deleted afterwards). The process is
# killed if it overruns, so nothing is left running.

BeforeAll {
    $script:ScriptPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Win10ExitReport.ps1'
    $script:OutDir = Join-Path $TestDrive 'smoke-out'
    $script:TimeoutMs = 180000
    $script:Elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$ScriptPath`" -OutputPath `"$OutDir`""
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()
    $script:Finished = $proc.WaitForExit($TimeoutMs)
    if (-not $Finished) {
        try { $proc.Kill() } catch { }
        [void]$proc.WaitForExit(10000)
    }
    $script:ExitCode = if ($Finished) { $proc.ExitCode } else { -1 }
    $script:StdOut = $outTask.Result
    $script:StdErr = $errTask.Result
    $script:HasExited = $proc.HasExited
    $proc.Dispose()

    $script:HtmlFile = Get-ChildItem -LiteralPath $OutDir -Filter 'Win10ExitReport-*.html' -ErrorAction SilentlyContinue | Select-Object -First 1
    $script:JsonFile = Get-ChildItem -LiteralPath $OutDir -Filter 'Win10ExitReport-*.json' -ErrorAction SilentlyContinue | Select-Object -First 1
    $script:Html = if ($HtmlFile) { Get-Content -LiteralPath $HtmlFile.FullName -Raw -Encoding UTF8 } else { '' }
    $script:JsonText = if ($JsonFile) { Get-Content -LiteralPath $JsonFile.FullName -Raw -Encoding UTF8 } else { '' }
}

Describe 'Smoke: real non-elevated run' {
    It 'finishes within the timeout and leaves no process running' {
        $Finished | Should -BeTrue
        $HasExited | Should -BeTrue
    }
    It 'exits with code 0 and no error output' {
        $ExitCode | Should -Be 0
        $StdErr | Should -BeNullOrEmpty
        $StdOut | Should -Match 'Recommendation:'
    }
    It 'writes exactly one HTML and one JSON file' {
        @(Get-ChildItem -LiteralPath $OutDir -File).Count | Should -Be 2
        $HtmlFile | Should -Not -BeNullOrEmpty
        $JsonFile | Should -Not -BeNullOrEmpty
    }
    It 'writes valid JSON with a known verdict and all checks' {
        $j = $JsonText | ConvertFrom-Json
        $j.schemaVersion | Should -Be 1
        $j.verdict.code | Should -BeIn @('Upgrade', 'UpgradeLikely', 'Esu', 'Replace', 'AlreadyWindows11', 'NotApplicable')
        $j.verdict.title | Should -Not -BeNullOrEmpty
        @($j.checks).Count | Should -Be 11
        foreach ($c in $j.checks) { $c.status | Should -BeIn @('Green', 'Amber', 'Red', 'Grey') }
        $j.elevated | Should -Be $Elevated
    }
    It 'reports TPM and Secure Boot as needing admin when not elevated' -Skip:$Elevated {
        $j = $JsonText | ConvertFrom-Json
        ($j.checks | Where-Object id -eq 'tpm').needsAdmin | Should -BeTrue
        ($j.checks | Where-Object id -eq 'secureboot').needsAdmin | Should -BeTrue
    }
    It 'writes a self-contained HTML report' {
        $Html | Should -Match '^<!DOCTYPE html>'
        $Html | Should -Match 'What was checked'
        $Html | Should -Not -Match '<script'
        $Html | Should -Not -Match '(src|href)\s*=\s*"?https?:'
    }
    It 'contains no user name, computer name or profile path' {
        foreach ($text in @($Html, $JsonText)) {
            foreach ($secret in @($env:USERNAME, $env:COMPUTERNAME) | Where-Object { $_ -and $_.Length -ge 3 }) {
                $text | Should -Not -Match ('\b' + [regex]::Escape($secret) + '\b')
            }
            $text | Should -Not -Match ([regex]::Escape($env:USERPROFILE))
        }
    }
    It 'contains no MAC-address-like values' {
        ($Html + $JsonText) | Should -Not -Match '\b([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b'
    }
}
