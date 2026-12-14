#Requires -Version 5.1
# Repository hygiene: Pester version, .gitignore coverage, script syntax, ASCII-only
# scripts (PowerShell 5.1 reads BOM-less files as ANSI), and a privacy scan that mirrors
# the pre-publish git grep.

BeforeDiscovery {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $skip = '\\(\.git|\.claude|reports|logs|exports)\\'
    $script:ScriptCases = @(
        Get-ChildItem -Path $repoRoot -Recurse -File -Include *.ps1, *.psm1 |
            Where-Object { $_.FullName -notmatch $skip } |
            ForEach-Object { @{ Path = $_.FullName; Name = $_.FullName.Substring($repoRoot.Length + 1) } }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot

    function Get-RepoTextFiles {
        # Files git would publish: tracked + untracked-but-not-ignored. Falls back to a
        # filesystem walk if git is not on PATH.
        $files = $null
        if (Get-Command git -ErrorAction SilentlyContinue) {
            Push-Location $script:RepoRoot
            try { $files = @(git ls-files --cached --others --exclude-standard 2>$null) } finally { Pop-Location }
        }
        if (-not $files) {
            $files = Get-ChildItem -Path $script:RepoRoot -Recurse -File |
                Where-Object { $_.FullName -notmatch '\\(\.git|\.claude|reports|logs|exports)\\' -and $_.Name -ne 'PROMPT.md' } |
                ForEach-Object { $_.FullName.Substring($script:RepoRoot.Length + 1) }
        }
        $textExt = '.ps1', '.psm1', '.md', '.csv', '.json', '.html', '.txt', '.cmd', '.yml', '.gitignore'
        foreach ($f in $files) {
            $full = Join-Path $script:RepoRoot $f
            if ((Test-Path -LiteralPath $full) -and ($textExt -contains [IO.Path]::GetExtension($full) -or $f -eq '.gitignore')) { $full }
        }
    }
}

Describe 'Test environment' {
    It 'runs on Pester 5 or later' {
        (Get-Module Pester).Version.Major | Should -BeGreaterOrEqual 5
    }
}

Describe '.gitignore' {
    BeforeAll { $script:Ignore = Get-Content -LiteralPath (Join-Path $RepoRoot '.gitignore') }

    It 'ignores <_>' -ForEach @('reports/', 'logs/', 'exports/', '.env', 'config.json', 'config/', '.claude/settings.local.json', 'PROMPT.md') {
        $Ignore | Should -Contain $_
    }
}

Describe 'PowerShell sources' {
    It '<Name> parses without errors' -ForEach $ScriptCases {
        $tokens = $null; $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }

    It '<Name> is pure ASCII (safe for Windows PowerShell 5.1 without a BOM)' -ForEach $ScriptCases {
        $bytes = [IO.File]::ReadAllBytes($Path)
        $nonAscii = @($bytes | Where-Object { $_ -gt 127 }).Count
        $nonAscii | Should -Be 0
    }
}

Describe 'Privacy scan of publishable files' {
    BeforeAll {
        $script:Files = @(Get-RepoTextFiles)
        # Patterns mirror the pre-publish check. Written so this file does not match itself.
        $script:Patterns = [ordered]@{
            'user profile path'      = '[A-Za-z]:\\Users\\|/[a-z]/Users/'
            'private 192.168 IP'     = '192\.168\.\d'
            'tailnet name'           = '\.ts\.net'
            'tailnet CGNAT IP'       = '\b100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.\d'
            'personal gmail address' = '[A-Za-z0-9._%+-]+@gmail\.com'
        }
        $script:AllowedEmailDomains = 'example\.com|example\.org|example\.net|anthropic\.com'
    }

    It 'has files to scan' {
        $Files.Count | Should -BeGreaterThan 0
    }

    It 'contains no <_>' -ForEach @('user profile path', 'private 192.168 IP', 'tailnet name', 'tailnet CGNAT IP', 'personal gmail address') {
        $name = $_
        $hits = foreach ($f in $Files) {
            Select-String -LiteralPath $f -Pattern $Patterns[$name] -AllMatches | ForEach-Object { "$($_.Path):$($_.LineNumber)" }
        }
        $hits | Should -BeNullOrEmpty
    }

    It 'contains no email addresses except placeholder domains' {
        $hits = foreach ($f in $Files) {
            Select-String -LiteralPath $f -Pattern '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}' -AllMatches |
                ForEach-Object { $_.Matches } |
                Where-Object { $_.Value -notmatch "@($AllowedEmailDomains)$" } |
                ForEach-Object { "$f -> $($_.Value)" }
        }
        $hits | Should -BeNullOrEmpty
    }

    It 'does not contain this machine''s user or computer name' {
        $names = @($env:USERNAME, $env:COMPUTERNAME) | Where-Object { $_ -and $_.Length -ge 4 }
        $hits = foreach ($f in $Files) {
            foreach ($n in $names) {
                Select-String -LiteralPath $f -Pattern ([regex]::Escape($n)) -SimpleMatch:$false |
                    ForEach-Object { "$($_.Path):$($_.LineNumber)" }
            }
        }
        $hits | Should -BeNullOrEmpty
    }
}
