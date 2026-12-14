#Requires -Version 5.1
<#
.SYNOPSIS
    Read-only Windows 10 exit assessment: upgrade to Windows 11, enroll in consumer ESU, or replace.

.DESCRIPTION
    Checks a Windows 10 PC and writes a plain-English, self-contained HTML report plus a JSON
    file. Nothing is installed or changed on the PC. No usernames, computer names, file names,
    serial numbers, MAC addresses or other personal data are collected.

    Runs without admin rights. When run elevated it also checks TPM 2.0 and Secure Boot and
    reads BitLocker status through WMI; otherwise those show "Needs admin to check".

.PARAMETER OutputPath
    Folder for the HTML and JSON report. Created if missing. Default: a "reports" folder next
    to this script (falls back to the temp folder if that is not writable).

.PARAMETER Open
    Open the HTML report in the default browser when done (used by Run-Win10ExitReport.cmd).

.PARAMETER CpuListPath
    Override the CPU snapshot (default: data\win11-cpus.csv next to this script).

.PARAMETER LifecyclePath
    Override the lifecycle dates file (default: data\lifecycle.json next to this script).

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Win10ExitReport.ps1

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Win10ExitReport.ps1 -OutputPath E:\Reports -Open
#>
[CmdletBinding()]
param(
    [string]$OutputPath,

    [switch]$Open,

    [string]$CpuListPath,

    [string]$LifecyclePath
)

# ---------------------------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------------------------

$script:W10ER = @{
    Name       = 'Win10ExitReport'
    Version    = '1.0.0'
    SchemaVersion = 1
    ScriptRoot = $PSScriptRoot
}

# Text helpers. Script files stay pure ASCII (Windows PowerShell 5.1 reads BOM-less files as
# ANSI), so non-ASCII characters are built from code points.
$script:Dash = [string][char]0x2014

# ---------------------------------------------------------------------------------------------
# Generic helpers
# ---------------------------------------------------------------------------------------------

function New-W10Check {
    <# Builds one check result. Status: Green (good), Amber (attention), Red (problem), Grey (not checked / info). #>
    param(
        [Parameter(Mandatory)] [string]$Id,
        [Parameter(Mandatory)] [string]$Name,
        [Parameter(Mandatory)] [ValidateSet('Green', 'Amber', 'Red', 'Grey')] [string]$Status,
        [Parameter(Mandatory)] [string]$Summary,
        [string]$Detail = '',
        [System.Collections.IDictionary]$Data = ([ordered]@{}),
        [switch]$NeedsAdmin
    )
    [pscustomobject][ordered]@{
        Id         = $Id
        Name       = $Name
        Status     = $Status
        Summary    = $Summary
        Detail     = $Detail
        NeedsAdmin = [bool]$NeedsAdmin
        Data       = $Data
    }
}

function Test-W10Elevated {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-W10SystemDrive {
    if ($env:SystemDrive -match '^[A-Za-z]:$') { return $env:SystemDrive.ToUpperInvariant() }
    'C:'
}

function Protect-W10Text {
    <# Defence in depth: scrubs the profile path, user name and computer name from free text
       (for example exception messages) before it can reach a report or log. #>
    param([AllowNull()] [string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $out = $Text
    if ($env:USERPROFILE -and $env:USERPROFILE.Length -ge 4) {
        $out = [regex]::Replace($out, [regex]::Escape($env:USERPROFILE), '%USERPROFILE%', 'IgnoreCase')
    }
    foreach ($pair in @(@($env:USERNAME, '<user>'), @($env:COMPUTERNAME, '<computer>'))) {
        if ($pair[0] -and $pair[0].Length -ge 3) {
            $out = [regex]::Replace($out, '\b' + [regex]::Escape($pair[0]) + '\b', $pair[1], 'IgnoreCase')
        }
    }
    $out
}

function ConvertFrom-W10IsoDate {
    param([AllowNull()] [string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $d = [datetime]::MinValue
    if ([datetime]::TryParseExact($Value.Trim(), 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None, [ref]$d)) { return $d }
    $null
}

function Format-W10Date {
    param([AllowNull()] $Date)
    if ($null -eq $Date) { return 'unknown' }
    ([datetime]$Date).ToString('MMMM d, yyyy', [Globalization.CultureInfo]::InvariantCulture)
}

# ---------------------------------------------------------------------------------------------
# Data files: lifecycle dates and CPU snapshot
# ---------------------------------------------------------------------------------------------

function Get-W10Lifecycle {
    <# Lifecycle dates from data\lifecycle.json, with built-in defaults if missing or invalid. #>
    param([string]$Path)
    $result = [ordered]@{
        AsOf             = ConvertFrom-W10IsoDate '2026-12-14'
        Win10EndOfSupport = ConvertFrom-W10IsoDate '2025-10-14'
        ConsumerEsuEnd   = ConvertFrom-W10IsoDate '2027-10-12'
        CommercialEsuEnd = ConvertFrom-W10IsoDate '2028-10-10'
        Source           = 'built-in defaults'
    }
    if ($Path -and (Test-Path -LiteralPath $Path -PathType Leaf)) {
        try {
            $json = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            $map = @{ as_of = 'AsOf'; win10_end_of_support = 'Win10EndOfSupport'; consumer_esu_end = 'ConsumerEsuEnd'; commercial_esu_year3_end = 'CommercialEsuEnd' }
            foreach ($k in $map.Keys) {
                if ($json.PSObject.Properties[$k]) {
                    $d = ConvertFrom-W10IsoDate ([string]$json.$k)
                    if ($d) { $result[$map[$k]] = $d }
                }
            }
            $result.Source = 'data\lifecycle.json'
        } catch {
            $result.Source = 'built-in defaults (lifecycle.json unreadable)'
        }
    }
    [pscustomobject]$result
}

function Import-W10CpuList {
    <# Reads the CPU snapshot CSV. Header comment lines: "# as_of: yyyy-MM-dd", "# sample: true|false", "# source: ...". #>
    param([string]$Path)
    $list = [ordered]@{
        Path     = $Path
        Exists   = $false
        AsOf     = $null
        IsSample = $true
        Source   = ''
        Rows     = @()
        Rules    = @()
    }
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return [pscustomobject]$list }
    $lines = @(Get-Content -LiteralPath $Path -Encoding UTF8 -ErrorAction Stop)
    $list.Exists = $true
    $csvLines = New-Object System.Collections.Generic.List[string]
    foreach ($line in $lines) {
        if ($line -match '^\s*#\s*([A-Za-z_]+)\s*:\s*(.*?)\s*$') {
            switch ($Matches[1].ToLowerInvariant()) {
                'as_of' { $list.AsOf = ConvertFrom-W10IsoDate $Matches[2] }
                'sample' { $list.IsSample = ($Matches[2] -match '^(true|yes|1)$') }
                'source' { $list.Source = $Matches[2] }
            }
        } elseif ($line -match '^\s*#') {
            continue
        } elseif ($line.Trim()) {
            $csvLines.Add($line)
        }
    }
    if ($csvLines.Count -gt 1) {
        $list.Rows = @($csvLines | ConvertFrom-Csv)
        $list.Rules = @($list.Rows | ForEach-Object { ConvertTo-W10CpuRule -Row $_ } | Where-Object { $_ })
    }
    [pscustomobject]$list
}

# ---------------------------------------------------------------------------------------------
# CPU matching
#   Microsoft's 24H2+ lists are series-level ("8th Generation Core i7 Processors",
#   "Celeron G4000 Series", "Ryzen 3000 Series" with exception "G & GE", Qualcomm "X1E").
#   Older lists are per model ("i7-8700"). Both are handled.
# ---------------------------------------------------------------------------------------------

$script:CpuStopWords = @('intel', 'amd', 'qualcomm', 'series', 'processor', 'processors', 'for', 'desktop',
    'workstation', 'generation', 'the', 'and', 'technologies', 'inc')
$script:IntelFamilyWords = @('core', 'celeron', 'pentium', 'xeon', 'atom')

function ConvertTo-W10CpuText {
    <# Lower-case, strip trademark marks and noise words; returns a clean string. #>
    param([AllowNull()] [string]$Text)
    if (-not $Text) { return '' }
    $s = $Text.ToLowerInvariant()
    $s = $s -replace '\((r|tm|c)\)', ' '
    $s = $s -replace ('[' + [char]0x00AE + [char]0x2122 + [char]0x00A9 + ']'), ' '
    $s = $s -replace '@\s*[\d.]+\s*[gm]hz', ' '
    $s = $s -replace '\b[\d.]+\s*[gm]hz\b', ' '
    $s = $s -replace '\s(with|w/)\s+radeon.*$', ' '
    $s = $s -replace '\b(\d+|dual|quad|six|eight|twelve|sixteen)-cores?\b', ' '
    $s = $s -replace '\b(cpu|apu|mobile)\b', ' '
    $s = $s -replace '\s+-\s+', ' '
    $s = $s -replace '[,;]', ' '
    ($s -replace '\s+', ' ').Trim()
}

function Get-W10CpuTokens {
    <# Tokens of a normalized CPU name. "i7-8700" also yields "8700"-style parts for series rules. #>
    param([string]$Name)
    $text = ConvertTo-W10CpuText $Name
    $text = $text -replace '\b(processor)\b', ' '
    $tokens = New-Object System.Collections.Generic.List[string]
    foreach ($t in ($text -split '\s+')) {
        if (-not $t) { continue }
        $tokens.Add($t)
        if ($t -match '^(i[3579]|m[357]?)-(.+)$') { $tokens.Add($Matches[2]) }
    }
    , $tokens.ToArray()
}

function Split-W10CpuModel {
    <# "g4900" -> pre g, num 4900; "w-10855m" -> w, 10855, m; "3400ge" -> '', 3400, ge. $null if not a model token. #>
    param([string]$Token)
    if ($Token -match '^(?<pre>[a-z]{0,2})-?(?<num>\d{1,5})(?<suf>(?:[a-z]{1,3}\d?)?)$') {
        return [pscustomobject]@{ Pre = $Matches['pre']; Num = $Matches['num']; Suf = $Matches['suf'] }
    }
    $null
}

function Get-W10IntelCoreGeneration {
    <# Intel Core i-series generation from the model number: 920 -> 1, 8700 -> 8, 1165 -> 11, 10400 -> 10, 14700 -> 14. #>
    param([string]$Number)
    switch ($Number.Length) {
        3 { return 1 }
        4 { if ($Number[0] -eq '1') { return [int]$Number.Substring(0, 2) } else { return [int]$Number.Substring(0, 1) } }
        5 { return [int]$Number.Substring(0, 2) }
    }
    $null
}

function Get-W10WordSet {
    param([string]$Text)
    @((ConvertTo-W10CpuText $Text) -split '[\s/()]+' | Where-Object { $_ -and $_ -match '^[a-z]+$' -and $script:CpuStopWords -notcontains $_ })
}

function ConvertTo-W10CpuRule {
    <# Compiles one CSV row (Manufacturer, ProductName, Series, Exception) into a matching rule. #>
    param([Parameter(Mandatory)] $Row)
    $mfrText = [string]$Row.Manufacturer
    $mfr = switch -regex ($mfrText) { 'intel' { 'Intel' } 'amd' { 'AMD' } 'qualcomm' { 'Qualcomm' } default { $null } }
    if (-not $mfr) { return $null }
    $productText = if ($Row.PSObject.Properties['ProductName']) { [string]$Row.ProductName } elseif ($Row.PSObject.Properties['Brand']) { [string]$Row.Brand } else { '' }
    $seriesText = if ($Row.PSObject.Properties['Series']) { [string]$Row.Series } elseif ($Row.PSObject.Properties['Model']) { [string]$Row.Model } else { '' }
    $exceptionText = if ($Row.PSObject.Properties['Exception']) { [string]$Row.Exception } else { '' }
    $series = ConvertTo-W10CpuText $seriesText
    if (-not $series) { return $null }

    $rule = [ordered]@{
        Manufacturer = $mfr
        Label        = ($productText + ' ' + $seriesText).Trim() -replace ('[' + [char]0x00AE + [char]0x2122 + ']'), ''
        Kind         = $null
        Required     = @(Get-W10WordSet $productText)
        Tier         = $null
        Gen          = $null
        Pattern      = $null
        Tokens       = @()
        Code         = $null
        AllowedSuffixes  = @()
        ExcludedSuffixes = @()
    }

    if ($series -match '^(\d+)(?:st|nd|rd|th) generation core (i[3579]|m)\b') {
        $rule.Kind = 'IntelCoreGen'; $rule.Gen = [int]$Matches[1]; $rule.Tier = $Matches[2]
    } elseif ($series -match '^core (i[3579]|m) processors? \((\d+)(?:st|nd|rd|th) generation\)') {
        $rule.Kind = 'IntelCoreGen'; $rule.Gen = [int]$Matches[2]; $rule.Tier = $Matches[1]
    } elseif ($series -match '^core ultra processors? \(series (\d+)\)') {
        $rule.Kind = 'IntelCoreUltra'; $rule.Gen = [int]$Matches[1]
    } elseif ($series -match '^core processors? \(series (\d+)\)') {
        $rule.Kind = 'IntelCoreSeries'; $rule.Gen = [int]$Matches[1]
    } elseif ($series -match '^(?:(\d+)(?:st|nd|rd|th) generation )?xeon scalable processors?') {
        $rule.Kind = 'XeonScalable'; $rule.Gen = if ($Matches[1]) { [int]$Matches[1] } else { 1 }
    } elseif ($mfr -eq 'Qualcomm' -and $series -match '^[a-z]\d[a-z]?$') {
        $rule.Kind = 'Prefix'; $rule.Code = $series
    } elseif ($series -match '(-?series|processors? for (desktop|workstation))$') {
        $body = ($series -replace '(-?series|processors? for (desktop|workstation))$', '').Trim()
        $words = @($body -split '\s+' | Where-Object { $_ })
        $idx = -1
        for ($i = $words.Count - 1; $i -ge 0; $i--) { if ($words[$i] -match '\d') { $idx = $i; break } }
        if ($idx -lt 0) { return $null }
        $model = Split-W10CpuModel $words[$idx]
        if (-not $model) { return $null }
        $suffix = $model.Suf
        if (-not $suffix -and ($idx + 1) -lt $words.Count -and $words[$idx + 1] -match '^[a-z]{1,3}-?$') { $suffix = $words[$idx + 1].TrimEnd('-') }
        $digits = -join ($model.Num.ToCharArray() | ForEach-Object { if ($_ -eq '0') { '\d' } else { $_ } })
        # No suffix in the series name: any model suffix is allowed ("k", "u", "g7"), but a suffix must
        # start with a letter so "1600" can never match a "100 Series" pattern.
        $sufPattern = if ($suffix) { [regex]::Escape($suffix) } else { '(?:[a-z]{1,3}\d?)?' }
        $rule.Kind = 'Series'
        $rule.Pattern = '^' + [regex]::Escape($model.Pre) + '-?' + $digits + $sufPattern + '$'
        $req = New-Object System.Collections.Generic.List[string]
        foreach ($w in @($rule.Required)) { if ($w -and -not $req.Contains($w)) { $req.Add($w) } }
        for ($i = 0; $i -lt $idx; $i++) {
            $w = $words[$i]
            if ($w -match '^[a-z]+$' -and $script:CpuStopWords -notcontains $w -and -not $req.Contains($w)) { $req.Add($w) }
        }
        $rule.Required = $req.ToArray()
    } else {
        # Legacy per-model row ("i7-8700", "3600", "8cx (gen 2)") or a named model ("AI Z2 Extreme").
        $rule.Kind = 'Model'
        $rule.Tokens = @($series -split '[\s()]+' | Where-Object { $_ -and $script:CpuStopWords -notcontains $_ })
        # For legacy rows only family words count as required, not tier words like "i7" or "5".
        $rule.Required = @($rule.Required | Where-Object { $_ -notmatch '\d' })
    }

    if ($exceptionText.Trim()) {
        $exc = (ConvertTo-W10CpuText $exceptionText)
        if ($exc -match '^all except (.+)$') {
            $rule.AllowedSuffixes = @(($Matches[1] -replace '-?series', '') -split '\s*(?:&|,|\band\b)\s*' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        } else {
            $rule.ExcludedSuffixes = @($exc -split '\s*(?:&|,|\band\b)\s*' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
    }
    $rule.Required = @($rule.Required | Where-Object { $_ })
    [pscustomobject]$rule
}

function Get-W10CpuFacts {
    <# Extracts what the rules need from a CPU name. #>
    param([string]$Name)
    $tokens = Get-W10CpuTokens $Name
    $facts = [ordered]@{
        Tokens       = $tokens
        Tier         = $null
        CoreGen      = $null
        UltraSeries  = $null
        CoreSeries   = $null
        XeonGen      = $null
        RyzenThousands = $null
        Models       = @($tokens | ForEach-Object { Split-W10CpuModel $_ } | Where-Object { $_ })
    }
    foreach ($t in $tokens) {
        if ($t -match '^(i[3579]|m[357]?)-(\d{3,5})[a-z0-9]*$') {
            $facts.Tier = $Matches[1].Substring(0, [Math]::Min(2, $Matches[1].Length))
            if ($facts.Tier -like 'm*') { $facts.Tier = 'm' }
            $facts.CoreGen = Get-W10IntelCoreGeneration $Matches[2]
        }
    }
    $hasCore = $tokens -contains 'core'
    if ($hasCore -and $tokens -contains 'ultra') {
        $n = $tokens | Where-Object { $_ -match '^\d{3}[a-z]*$' } | Select-Object -First 1
        if ($n) { $facts.UltraSeries = [int]$n.Substring(0, 1) }
    } elseif ($hasCore -and -not $facts.Tier) {
        $idx = [array]::IndexOf($tokens, 'core')
        if ($idx -ge 0 -and ($idx + 2) -lt $tokens.Count -and $tokens[$idx + 1] -match '^[3579]$' -and $tokens[$idx + 2] -match '^\d{3}[a-z]*$') {
            $facts.CoreSeries = [int]$tokens[$idx + 2].Substring(0, 1)
        }
    }
    if ($tokens -contains 'xeon' -and @($tokens | Where-Object { $_ -in 'platinum', 'gold', 'silver', 'bronze' }).Count) {
        $n = $tokens | Where-Object { $_ -match '^\d{4}[a-z]*$' } | Select-Object -First 1
        if ($n) { $facts.XeonGen = [int]$n.Substring(1, 1) }
    }
    if ($tokens -contains 'ryzen') {
        $n = $tokens | Where-Object { $_ -match '^\d{4}[a-z]*$' } | Select-Object -First 1
        if ($n) { $facts.RyzenThousands = [int]$n.Substring(0, 1) }
    }
    [pscustomobject]$facts
}

function Test-W10CpuRule {
    <# Returns 'Match', 'Excluded' or $null for one rule. #>
    param([Parameter(Mandatory)] $Rule, [Parameter(Mandatory)] $Facts)
    $tokens = $Facts.Tokens
    foreach ($w in $Rule.Required) { if ($tokens -notcontains $w) { return $null } }
    if (@($Rule.Required).Count -eq 0 -and $Rule.Manufacturer -eq 'Intel') {
        # Rows such as "Intel Processor N100 Series" must not match a Core/Celeron/... name.
        foreach ($w in $script:IntelFamilyWords) { if ($tokens -contains $w) { return $null } }
    }
    switch ($Rule.Kind) {
        'IntelCoreGen' { if ($Facts.Tier -eq $Rule.Tier -and $Facts.CoreGen -eq $Rule.Gen) { return 'Match' } }
        'IntelCoreUltra' { if ($Facts.UltraSeries -eq $Rule.Gen) { return 'Match' } }
        'IntelCoreSeries' { if ($Facts.CoreSeries -eq $Rule.Gen) { return 'Match' } }
        'XeonScalable' { if ($Facts.XeonGen -eq $Rule.Gen) { return 'Match' } }
        'Prefix' { foreach ($t in $tokens) { if ($t.StartsWith($Rule.Code)) { return 'Match' } } }
        'Model' {
            foreach ($t in $Rule.Tokens) { if ($tokens -notcontains $t) { return $null } }
            return 'Match'
        }
        'Series' {
            foreach ($t in $tokens) {
                if ($t -match $Rule.Pattern) {
                    $m = Split-W10CpuModel $t
                    $suf = if ($m) { $m.Suf } else { '' }
                    if (@($Rule.AllowedSuffixes).Count -and $Rule.AllowedSuffixes -notcontains $suf) { return 'Excluded' }
                    if ($suf -and $Rule.ExcludedSuffixes -contains $suf) { return 'Excluded' }
                    return 'Match'
                }
            }
        }
    }
    $null
}

function Find-W10CpuMatch {
    <#
      Matches a CPU name against compiled rules.
      Status: Supported | LikelySupported (newer than anything listed in its family) | Excluded | NotListed | Unknown
    #>
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Name,
        [AllowEmptyString()] [string]$Manufacturer,
        [AllowEmptyCollection()] [object[]]$Rules = @()
    )
    $mfr = switch -regex ("$Manufacturer $Name") { 'intel' { 'Intel' } 'amd' { 'AMD' } 'qualcomm|snapdragon' { 'Qualcomm' } default { $null } }
    if (-not $Name -or -not $mfr) {
        return [pscustomobject]@{ Status = 'Unknown'; Rule = $null; Reason = 'Unrecognized processor maker' }
    }
    $facts = Get-W10CpuFacts $Name
    $mine = @($Rules | Where-Object { $_.Manufacturer -eq $mfr })
    $excluded = $null
    foreach ($r in $mine) {
        $res = Test-W10CpuRule -Rule $r -Facts $facts
        if ($res -eq 'Match') { return [pscustomobject]@{ Status = 'Supported'; Rule = $r.Label; Reason = "Listed: $($r.Label)" } }
        if ($res -eq 'Excluded' -and -not $excluded) { $excluded = $r }
    }
    if ($excluded) {
        return [pscustomobject]@{ Status = 'Excluded'; Rule = $excluded.Label; Reason = "Excluded by an exception on: $($excluded.Label)" }
    }
    # Newer than the list? Microsoft treats later generations that follow the same design as supported.
    $newer = $false
    if ($facts.CoreGen) {
        $gens = @($mine | Where-Object { $_.Kind -eq 'IntelCoreGen' -and $_.Tier -eq $facts.Tier } | ForEach-Object { $_.Gen })
        if ($gens.Count -and $facts.CoreGen -gt ($gens | Measure-Object -Maximum).Maximum) { $newer = $true }
    }
    if ($facts.UltraSeries) {
        $s = @($mine | Where-Object { $_.Kind -eq 'IntelCoreUltra' } | ForEach-Object { $_.Gen })
        if ($s.Count -and $facts.UltraSeries -gt ($s | Measure-Object -Maximum).Maximum) { $newer = $true }
    }
    if ($facts.CoreSeries) {
        $s = @($mine | Where-Object { $_.Kind -eq 'IntelCoreSeries' } | ForEach-Object { $_.Gen })
        if ($s.Count -and $facts.CoreSeries -gt ($s | Measure-Object -Maximum).Maximum) { $newer = $true }
    }
    if ($facts.RyzenThousands) {
        $s = @($mine | Where-Object { $_.Kind -eq 'Series' -and $_.Required -contains 'ryzen' -and $_.Pattern -match '^\^-\?\d(\\d){3}' } |
                ForEach-Object { [int]($_.Pattern.Substring(3, 1)) })
        if ($s.Count -and $facts.RyzenThousands -gt ($s | Measure-Object -Maximum).Maximum) { $newer = $true }
    }
    if ($newer) {
        return [pscustomobject]@{ Status = 'LikelySupported'; Rule = $null; Reason = 'Newer than the newest listed processor in its family' }
    }
    [pscustomobject]@{ Status = 'NotListed'; Rule = $null; Reason = 'Not on the list' }
}

# ---------------------------------------------------------------------------------------------
# Checks. Each returns one New-W10Check object and never throws for expected failures.
# Data.Win11 on hardware checks: Pass | Fixable | Fail | Unknown (used by the verdict).
# ---------------------------------------------------------------------------------------------

$script:EditionNames = @{
    Core = 'Home'; CoreN = 'Home N'; CoreSingleLanguage = 'Home Single Language'; CoreCountrySpecific = 'Home (China)'
    Professional = 'Pro'; ProfessionalN = 'Pro N'; ProfessionalEducation = 'Pro Education'; ProfessionalEducationN = 'Pro Education N'
    ProfessionalWorkstation = 'Pro for Workstations'; ProfessionalWorkstationN = 'Pro for Workstations N'
    Enterprise = 'Enterprise'; EnterpriseN = 'Enterprise N'; Education = 'Education'; EducationN = 'Education N'
    EnterpriseS = 'Enterprise LTSC'; EnterpriseSN = 'Enterprise N LTSC'; IoTEnterpriseS = 'IoT Enterprise LTSC'; IoTEnterprise = 'IoT Enterprise'
}

function Get-W10EditionCategory {
    param([string]$EditionId)
    if ($EditionId -match '^(Core|CoreN|CoreSingleLanguage|CoreCountrySpecific|Professional|ProfessionalN|ProfessionalEducation|ProfessionalEducationN|ProfessionalWorkstation|ProfessionalWorkstationN)$') { return 'Consumer' }
    if ($EditionId -match '^(EnterpriseS|EnterpriseSN|IoTEnterpriseS)$') { return 'LTSC' }
    if ($EditionId -match '^(Enterprise|EnterpriseN|Education|EducationN|IoTEnterprise|EnterpriseG|EnterpriseGN)$') { return 'Commercial' }
    'Other'
}

function Get-W10OsCheck {
    $name = 'Windows version'
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -Property Caption, Version, BuildNumber, OSArchitecture, ProductType -ErrorAction Stop
    $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem -Property PartOfDomain -ErrorAction SilentlyContinue

    $build = [int]$os.BuildNumber
    $ubr = if ($cv -and $cv.PSObject.Properties['UBR']) { [int]$cv.UBR } else { $null }
    $displayVersion = if ($cv -and $cv.PSObject.Properties['DisplayVersion'] -and $cv.DisplayVersion) { [string]$cv.DisplayVersion }
                      elseif ($cv -and $cv.PSObject.Properties['ReleaseId']) { [string]$cv.ReleaseId } else { '' }
    $editionId = if ($cv -and $cv.PSObject.Properties['EditionID']) { [string]$cv.EditionID } else { '' }
    $edition = if ($script:EditionNames.ContainsKey($editionId)) { $script:EditionNames[$editionId] } else { ([string]$os.Caption -replace '^Microsoft\s+', '' -replace '^Windows\s+1[01]\s*', '').Trim() }
    $is64 = [string]$os.OSArchitecture -match '64'
    $isWorkstation = ([int]$os.ProductType -eq 1)
    $family = if ($build -ge 22000) { 'Windows 11' } elseif ($build -ge 10240) { 'Windows 10' } else { 'Older Windows' }
    $category = Get-W10EditionCategory $editionId
    $domain = [bool]($cs -and $cs.PartOfDomain)
    $buildText = if ($null -ne $ubr) { "$build.$ubr" } else { "$build" }

    $data = [ordered]@{
        Family          = $family
        Edition         = $edition
        EditionId       = $editionId
        EditionCategory = $category
        DisplayVersion  = $displayVersion
        Build           = $build
        BuildRevision   = $ubr
        Is22H2          = ($build -eq 19045)
        Is64BitOS       = $is64
        IsWorkstation   = $isWorkstation
        DomainJoined    = $domain
        Win11           = if ($is64) { 'Pass' } else { 'Fixable' }
    }
    $label = "$family $edition $displayVersion (build $buildText)" -replace '\s+', ' '

    if (-not $isWorkstation) {
        return New-W10Check -Id 'os' -Name $name -Status Grey -Summary "$label $($script:Dash) this is a server edition, not a Windows 10 desktop." -Data $data
    }
    if ($family -eq 'Windows 11') {
        return New-W10Check -Id 'os' -Name $name -Status Green -Summary "$label. This PC already runs Windows 11." -Data $data
    }
    if ($family -ne 'Windows 10') {
        return New-W10Check -Id 'os' -Name $name -Status Red -Summary "$label. This is older than Windows 10." -Data $data
    }
    $bits = if ($is64) { '' } else { ' It is 32-bit; Windows 11 is 64-bit only, so moving to it needs a clean install.' }
    if ($build -eq 19045) {
        $status = if ($is64) { 'Green' } else { 'Amber' }
        return New-W10Check -Id 'os' -Name $name -Status $status -Summary "$label. This is the final Windows 10 version, as required for Extended Security Updates.$bits" -Data $data
    }
    if ($build -ge 19041) {
        return New-W10Check -Id 'os' -Name $name -Status Amber -Summary "$label. Update to Windows 10 22H2 (free, through Windows Update); it is required for Extended Security Updates.$bits" -Data $data
    }
    New-W10Check -Id 'os' -Name $name -Status Red -Summary "$label. This version no longer gets any security fixes. Update to 22H2 or move off Windows 10.$bits" -Data $data
}

function Get-W10CpuCheck {
    param([Parameter(Mandatory)] $CpuList)
    $name = 'Processor (CPU)'
    $p = Get-CimInstance -ClassName Win32_Processor -Property Name, Manufacturer, NumberOfCores, AddressWidth, MaxClockSpeed -ErrorAction Stop | Select-Object -First 1
    $cpuName = ([string]$p.Name -replace '\s+', ' ').Trim()
    $cores = [int]$p.NumberOfCores
    $is64 = ([int]$p.AddressWidth -eq 64)
    $mhz = [int]$p.MaxClockSpeed
    $mfr = switch -regex ("$($p.Manufacturer) $cpuName") { 'intel' { 'Intel' } 'amd' { 'AMD' } 'qualcomm|snapdragon' { 'Qualcomm' } default { [string]$p.Manufacturer } }
    $asOf = Format-W10Date $CpuList.AsOf

    $data = [ordered]@{
        Name         = $cpuName
        Manufacturer = $mfr
        Cores        = $cores
        Is64Bit      = $is64
        MaxClockMHz  = $mhz
        ListAsOf     = if ($CpuList.AsOf) { $CpuList.AsOf.ToString('yyyy-MM-dd') } else { $null }
        ListIsSample = [bool]$CpuList.IsSample
        Match        = 'Unknown'
        MatchedSeries = $null
        Win11        = 'Unknown'
    }

    # Basic Windows 11 floor: 64-bit, 2+ cores, 1 GHz+. These hold regardless of the list.
    $basic = @()
    if ($null -ne $p.AddressWidth -and -not $is64) { $basic += 'it is not 64-bit' }
    if ($cores -gt 0 -and $cores -lt 2) { $basic += 'it has only one core' }
    if ($mhz -gt 0 -and $mhz -lt 1000) { $basic += 'it runs below 1 GHz' }
    if ($basic.Count) {
        $data.Match = 'NotListed'; $data.Win11 = 'Fail'
        return New-W10Check -Id 'cpu' -Name $name -Status Red -Summary "$cpuName does not meet Windows 11's basic processor needs: $($basic -join ', ')." -Data $data
    }
    if (-not $CpuList.Exists -or $CpuList.IsSample -or @($CpuList.Rules).Count -eq 0) {
        $why = if (-not $CpuList.Exists) { 'the CPU list file is missing' } else { 'the CPU list is only sample data' }
        return New-W10Check -Id 'cpu' -Name $name -Status Grey -Summary "$cpuName. Not checked against Microsoft's list because $why." `
            -Detail 'Run tools\Update-CpuList.ps1 to download the current list, or use Microsoft''s PC Health Check app.' -Data $data
    }

    $m = Find-W10CpuMatch -Name $cpuName -Manufacturer $mfr -Rules $CpuList.Rules
    $data.Match = $m.Status
    $data.MatchedSeries = $m.Rule
    switch ($m.Status) {
        'Supported' {
            $data.Win11 = 'Pass'
            New-W10Check -Id 'cpu' -Name $name -Status Green -Summary "$cpuName is on Microsoft's Windows 11 supported list (list as of $asOf)." -Detail "Matched: $($m.Rule)" -Data $data
        }
        'LikelySupported' {
            $data.Win11 = 'Unknown'
            New-W10Check -Id 'cpu' -Name $name -Status Amber -Summary "$cpuName is newer than every processor in its family on the list (as of $asOf), so it is very likely supported." -Detail 'Confirm with Microsoft''s PC Health Check app or refresh the CPU list.' -Data $data
        }
        'Excluded' {
            $data.Win11 = 'Fail'
            New-W10Check -Id 'cpu' -Name $name -Status Red -Summary "$cpuName is specifically excluded from Microsoft's Windows 11 list (list as of $asOf)." -Detail $m.Reason -Data $data
        }
        'NotListed' {
            $data.Win11 = 'Fail'
            New-W10Check -Id 'cpu' -Name $name -Status Red -Summary "$cpuName is not on Microsoft's Windows 11 supported list (list as of $asOf)." -Detail 'Microsoft''s PC Health Check app gives the final answer.' -Data $data
        }
        default {
            New-W10Check -Id 'cpu' -Name $name -Status Grey -Summary "$cpuName. Couldn't match this processor maker against the list." -Data $data
        }
    }
}

function Get-W10MemoryCheck {
    $name = 'Memory (RAM)'
    $bytes = [double]0
    $approx = $false
    $mods = @(Get-CimInstance -ClassName Win32_PhysicalMemory -Property Capacity -ErrorAction SilentlyContinue)
    foreach ($m in $mods) { if ($m.Capacity) { $bytes += [double]$m.Capacity } }
    if ($bytes -le 0) {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -Property TotalPhysicalMemory -ErrorAction Stop
        $bytes = [double]$cs.TotalPhysicalMemory
        $approx = $true
    }
    $gb = [Math]::Round($bytes / 1GB, 1)
    # Reported totals (approximate path) lose some memory to hardware reservations.
    $minimum = if ($approx) { 3.5 } else { 4 }
    $data = [ordered]@{ TotalGB = $gb; Approximate = $approx; Win11 = 'Pass' }
    if ($gb -ge 8) {
        return New-W10Check -Id 'ram' -Name $name -Status Green -Summary "$gb GB installed. Windows 11 needs at least 4 GB." -Data $data
    }
    if ($gb -ge $minimum) {
        return New-W10Check -Id 'ram' -Name $name -Status Amber -Summary "$gb GB installed. That meets Windows 11's 4 GB minimum, but 8 GB or more makes it comfortable." -Data $data
    }
    $data.Win11 = 'Fail'
    New-W10Check -Id 'ram' -Name $name -Status Red -Summary "$gb GB installed. Windows 11 needs at least 4 GB." -Data $data
}

function Get-W10DiskCheck {
    $name = 'System disk'
    $drive = Get-W10SystemDrive
    $d = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$drive'" -Property DeviceID, Size, FreeSpace -ErrorAction Stop | Select-Object -First 1
    if (-not $d -or -not $d.Size) {
        return New-W10Check -Id 'disk' -Name $name -Status Grey -Summary "Couldn't read the size of drive $drive." -Data ([ordered]@{ Drive = $drive; Win11 = 'Unknown' })
    }
    $sizeGb = [Math]::Round([double]$d.Size / 1GB, 0)
    $freeGb = [Math]::Round([double]$d.FreeSpace / 1GB, 1)
    $data = [ordered]@{ Drive = $drive; SizeGB = $sizeGb; FreeGB = $freeGb; Win11 = 'Pass'; LowFreeSpace = $false }
    if ($sizeGb -lt 64) {
        $data.Win11 = 'Fail'
        return New-W10Check -Id 'disk' -Name $name -Status Red -Summary "Drive $drive is $sizeGb GB. Windows 11 needs at least 64 GB of storage." -Data $data
    }
    if ($freeGb -lt 10) {
        $data.LowFreeSpace = $true; $data.Win11 = 'Fixable'
        return New-W10Check -Id 'disk' -Name $name -Status Red -Summary "Only $freeGb GB free on $drive ($sizeGb GB drive). Updates and upgrades will fail; free up space (aim for 25 GB)." -Data $data
    }
    if ($freeGb -lt 25) {
        $data.LowFreeSpace = $true; $data.Win11 = 'Fixable'
        return New-W10Check -Id 'disk' -Name $name -Status Amber -Summary "$freeGb GB free on $drive ($sizeGb GB drive). Free up space before upgrading (aim for 25 GB)." -Data $data
    }
    New-W10Check -Id 'disk' -Name $name -Status Green -Summary "$freeGb GB free on $drive ($sizeGb GB drive)." -Data $data
}

function ConvertFrom-W10QfeDate {
    <# Win32_QuickFixEngineering.InstalledOn is usually "M/d/yyyy" (not localized), sometimes a hex FILETIME. #>
    param([AllowNull()] $Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return $Value }
    $s = ([string]$Value).Trim()
    if (-not $s) { return $null }
    if ($s -match '^[0-9A-Fa-f]{15,16}$') {
        try { return [datetime]::FromFileTimeUtc([Convert]::ToInt64($s, 16)).ToLocalTime() } catch { return $null }
    }
    $d = [datetime]::MinValue
    $formats = [string[]]@('M/d/yyyy', 'MM/dd/yyyy', 'M/d/yyyy h:mm:ss tt', 'yyyyMMdd', 'yyyy-MM-dd')
    if ([datetime]::TryParseExact($s, $formats, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AllowWhiteSpaces, [ref]$d)) { return $d }
    if ([datetime]::TryParse($s, [ref]$d)) { return $d }
    $null
}

function Get-W10UpdateHistoryDate {
    <# Fallback: newest successful install in the Windows Update history (COM, no admin needed). #>
    try {
        $session = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        $count = $searcher.GetTotalHistoryCount()
        if ($count -le 0) { return $null }
        $history = $searcher.QueryHistory(0, [Math]::Min($count, 100))
        $dates = foreach ($h in $history) { if ($h.ResultCode -eq 2 -and $h.Operation -eq 1) { [datetime]$h.Date } }
        $dates | Sort-Object -Descending | Select-Object -First 1
    } catch { $null }
}

function Get-W10UpdateCheck {
    param([datetime]$Now = (Get-Date))
    $name = 'Windows Update'
    $qfe = @(Get-CimInstance -ClassName Win32_QuickFixEngineering -Property HotFixID, InstalledOn -ErrorAction SilentlyContinue)
    $dates = @($qfe | ForEach-Object { ConvertFrom-W10QfeDate $_.InstalledOn } | Where-Object { $_ -and $_ -le $Now.AddDays(1) })
    $source = 'installed updates list'
    $last = if ($dates.Count) { $dates | Sort-Object -Descending | Select-Object -First 1 } else { $null }
    if (-not $last) {
        $last = Get-W10UpdateHistoryDate
        $source = 'Windows Update history'
    }
    if (-not $last) {
        return New-W10Check -Id 'updates' -Name $name -Status Grey -Summary "Couldn't find when updates were last installed." -Data ([ordered]@{ LastInstall = $null; DaysAgo = $null })
    }
    $days = [int][Math]::Floor(($Now - [datetime]$last).TotalDays)
    if ($days -lt 0) { $days = 0 }
    $data = [ordered]@{ LastInstall = ([datetime]$last).ToString('yyyy-MM-dd'); DaysAgo = $days; Source = $source }
    $when = Format-W10Date $last
    $ago = switch ($days) { 0 { 'today' } 1 { 'yesterday' } default { "$days days ago" } }
    if ($days -le 45) {
        return New-W10Check -Id 'updates' -Name $name -Status Green -Summary "Last update installed $when ($ago)." -Data $data
    }
    if ($days -le 90) {
        return New-W10Check -Id 'updates' -Name $name -Status Amber -Summary "Last update installed $when ($ago). Run Windows Update." -Data $data
    }
    New-W10Check -Id 'updates' -Name $name -Status Red -Summary "Last update installed $when ($ago). This PC is missing security fixes; run Windows Update." -Data $data
}

function Get-W10PendingRebootCheck {
    $name = 'Pending restart'
    $reasons = @()
    if (Test-Path -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $reasons += 'Windows component servicing' }
    if (Test-Path -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $reasons += 'Windows Update' }
    # Only the presence of this value is used; its contents (file paths) are never read into the report.
    $sm = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue
    if ($sm -and $sm.PSObject.Properties['PendingFileRenameOperations'] -and $sm.PendingFileRenameOperations) { $reasons += 'pending file changes' }
    $data = [ordered]@{ Pending = [bool]$reasons.Count; Sources = @($reasons) }
    if ($reasons.Count) {
        return New-W10Check -Id 'reboot' -Name $name -Status Amber -Summary "A restart is waiting ($($reasons -join ', ')). Restart before updating or upgrading." -Data $data
    }
    New-W10Check -Id 'reboot' -Name $name -Status Green -Summary 'No restart is waiting.' -Data $data
}

function Get-W10DefenderCheck {
    $name = 'Antivirus'
    $mp = $null; $av = @()
    try { $mp = Get-CimInstance -Namespace 'root/Microsoft/Windows/Defender' -ClassName MSFT_MpComputerStatus -ErrorAction Stop | Select-Object -First 1 } catch { $mp = $null }
    try { $av = @(Get-CimInstance -Namespace 'root/SecurityCenter2' -ClassName AntiVirusProduct -ErrorAction Stop) } catch { $av = @() }

    $others = @($av | Where-Object { $_.displayName -and $_.displayName -notmatch 'Defender' -and (([int64]$_.productState -band 0x1000) -ne 0) })
    $data = [ordered]@{
        DefenderRealTime  = $null
        DefenderSignatureAgeDays = $null
        OtherAntivirus    = @($others | ForEach-Object { [string]$_.displayName })
    }
    if ($mp) {
        $data.DefenderRealTime = [bool]($mp.AntivirusEnabled -and $mp.RealTimeProtectionEnabled)
        if ($null -ne $mp.AntivirusSignatureAge) { $data.DefenderSignatureAgeDays = [int]$mp.AntivirusSignatureAge }
    }
    if ($data.DefenderRealTime) {
        $age = $data.DefenderSignatureAgeDays
        if ($null -ne $age -and $age -gt 7) {
            return New-W10Check -Id 'antivirus' -Name $name -Status Amber -Summary "Microsoft Defender is on, but its virus definitions are $age days old. Run Windows Update." -Data $data
        }
        return New-W10Check -Id 'antivirus' -Name $name -Status Green -Summary 'Microsoft Defender real-time protection is on.' -Data $data
    }
    if ($others.Count) {
        return New-W10Check -Id 'antivirus' -Name $name -Status Green -Summary "Protected by $($data.OtherAntivirus -join ', ')." -Data $data
    }
    if ($mp -or $av.Count) {
        return New-W10Check -Id 'antivirus' -Name $name -Status Red -Summary 'No active real-time antivirus protection was found. Turn on Microsoft Defender in Windows Security.' -Data $data
    }
    New-W10Check -Id 'antivirus' -Name $name -Status Grey -Summary "Couldn't read antivirus status." -Data $data
}

function Get-W10ShellBitLockerValue {
    <# Undocumented shell property, readable without admin: 1 on, 2 off, 3 encrypting, 4 decrypting, 5 suspended, 6 on (locked), 8 waiting for activation. #>
    param([string]$Drive)
    $shell = New-Object -ComObject Shell.Application
    $shell.NameSpace("$Drive\").Self.ExtendedProperty('System.Volume.BitLockerProtection')
}

function Get-W10BitLockerCheck {
    param([bool]$Elevated, [string]$EditionCategory = '', [string]$Edition = '')
    $name = 'Drive encryption (BitLocker)'
    $drive = Get-W10SystemDrive
    $state = 'Unknown'
    $method = $null
    if ($Elevated) {
        $method = 'WMI'
        try {
            $v = Get-CimInstance -Namespace 'root/CIMV2/Security/MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -Filter "DriveLetter='$drive'" -ErrorAction Stop | Select-Object -First 1
            if (-not $v) { $state = 'Off' }
            elseif ([int]$v.ProtectionStatus -eq 1) { $state = 'On' }
            elseif ([int]$v.ProtectionStatus -eq 0 -and [int]$v.ConversionStatus -eq 0) { $state = 'Off' }
            elseif ([int]$v.ProtectionStatus -eq 0) { $state = 'Suspended' }
        } catch { $state = 'Unknown' }
    } else {
        $method = 'Shell property'
        try { $raw = Get-W10ShellBitLockerValue -Drive $drive } catch { $raw = $null }
        $state = switch ("$raw") { '1' { 'On' } '6' { 'On' } '3' { 'Encrypting' } '5' { 'Suspended' } '2' { 'Off' } '4' { 'Decrypting' } '8' { 'WaitingForActivation' } default { 'Unknown' } }
    }
    $data = [ordered]@{ Drive = $drive; State = $state; Method = $method; SaveRecoveryKey = ($state -in 'On', 'Encrypting', 'Suspended') }
    switch ($state) {
        'On' { New-W10Check -Id 'bitlocker' -Name $name -Status Green -Summary "Drive $drive is encrypted. Make sure you have the recovery key saved before upgrading or replacing this PC." -Data $data }
        'Encrypting' { New-W10Check -Id 'bitlocker' -Name $name -Status Green -Summary "Drive $drive is being encrypted. Save the recovery key before upgrading or replacing this PC." -Data $data }
        'Suspended' { New-W10Check -Id 'bitlocker' -Name $name -Status Amber -Summary "Drive $drive is encrypted but protection is paused. Save the recovery key; Windows normally resumes protection after a restart." -Data $data }
        'Off' { New-W10Check -Id 'bitlocker' -Name $name -Status Grey -Summary "Drive $drive is not encrypted." -Data $data }
        'Decrypting' { New-W10Check -Id 'bitlocker' -Name $name -Status Grey -Summary "Drive $drive is being decrypted." -Data $data }
        'WaitingForActivation' { New-W10Check -Id 'bitlocker' -Name $name -Status Grey -Summary "Drive $drive is prepared for encryption but protection was never turned on." -Data $data }
        default {
            $why = if ($EditionCategory -eq 'Consumer' -and $Edition -like 'Home*') { ' BitLocker is not part of Windows 10 Home (device encryption may still be on).' } elseif (-not $Elevated) { ' Running as administrator gives a definite answer.' } else { '' }
            New-W10Check -Id 'bitlocker' -Name $name -Status Grey -Summary "Couldn't read the encryption status of drive $drive.$why" -Data $data
        }
    }
}

function Get-W10TpmCheck {
    param([bool]$Elevated)
    $name = 'TPM security chip'
    if (-not $Elevated) {
        return New-W10Check -Id 'tpm' -Name $name -Status Grey -Summary 'Needs admin to check. Re-run as administrator to see whether TPM 2.0 is present.' -NeedsAdmin -Data ([ordered]@{ Checked = $false; Win11 = 'Unknown' })
    }
    try {
        $t = Get-CimInstance -Namespace 'root/CIMV2/Security/MicrosoftTpm' -ClassName Win32_Tpm -ErrorAction Stop | Select-Object -First 1
    } catch {
        return New-W10Check -Id 'tpm' -Name $name -Status Grey -Summary "Couldn't read the TPM status." -Data ([ordered]@{ Checked = $false; Win11 = 'Unknown' })
    }
    if (-not $t) {
        return New-W10Check -Id 'tpm' -Name $name -Status Amber -Summary 'No TPM was found. Most PCs from 2017 on have one built into the processor that is simply switched off in the firmware (BIOS/UEFI) settings, often called PTT (Intel) or fTPM (AMD).' -Data ([ordered]@{ Checked = $true; Present = $false; Version = $null; Win11 = 'Fixable' })
    }
    $version = (([string]$t.SpecVersion) -split ',')[0].Trim()
    $enabled = if ($t.PSObject.Properties['IsEnabled_InitialValue'] -and $null -ne $t.IsEnabled_InitialValue) { [bool]$t.IsEnabled_InitialValue } else { $true }
    $data = [ordered]@{ Checked = $true; Present = $true; Version = $version; Enabled = $enabled; Win11 = 'Pass' }
    if ($version -notlike '2.*') {
        $data.Win11 = 'Fail'
        return New-W10Check -Id 'tpm' -Name $name -Status Red -Summary "TPM version $version found. Windows 11 needs TPM 2.0." -Data $data
    }
    if (-not $enabled) {
        $data.Win11 = 'Fixable'
        return New-W10Check -Id 'tpm' -Name $name -Status Amber -Summary 'TPM 2.0 is present but turned off. Turn it on in the firmware (BIOS/UEFI) settings.' -Data $data
    }
    New-W10Check -Id 'tpm' -Name $name -Status Green -Summary 'TPM 2.0 is present and on.' -Data $data
}

function Get-W10SecureBootCheck {
    param([bool]$Elevated)
    $name = 'Secure Boot'
    if (-not $Elevated) {
        return New-W10Check -Id 'secureboot' -Name $name -Status Grey -Summary 'Needs admin to check. Re-run as administrator to see whether Secure Boot is available.' -NeedsAdmin -Data ([ordered]@{ Checked = $false; State = 'Unknown'; Win11 = 'Unknown' })
    }
    try {
        $on = Confirm-SecureBootUEFI -ErrorAction Stop
        if ($on) {
            return New-W10Check -Id 'secureboot' -Name $name -Status Green -Summary 'The PC starts in UEFI mode and Secure Boot is on.' -Data ([ordered]@{ Checked = $true; State = 'On'; Win11 = 'Pass' })
        }
        return New-W10Check -Id 'secureboot' -Name $name -Status Amber -Summary 'The PC starts in UEFI mode but Secure Boot is off. It can usually be turned on in the firmware (BIOS/UEFI) settings.' -Data ([ordered]@{ Checked = $true; State = 'Off'; Win11 = 'Fixable' })
    } catch {
        $msg = [string]$_.Exception.Message
        if ($_.Exception -is [System.PlatformNotSupportedException] -or $msg -match 'not supported on this platform') {
            return New-W10Check -Id 'secureboot' -Name $name -Status Amber -Summary 'The PC starts in legacy BIOS mode. Windows 11 needs UEFI mode; switching needs a disk conversion (MBR2GPT) first, a job for a technician.' -Data ([ordered]@{ Checked = $true; State = 'LegacyBios'; Win11 = 'Fixable' })
        }
        New-W10Check -Id 'secureboot' -Name $name -Status Grey -Summary "Couldn't read the Secure Boot status." -Data ([ordered]@{ Checked = $false; State = 'Unknown'; Win11 = 'Unknown' })
    }
}

$script:EsuStates = @{
    0 = @('Unknown', 'Unknown'); 1 = @('Ineligible', 'NotEligible'); 2 = @('Eligible', 'Eligible'); 3 = @('DeviceEnrolled', 'Enrolled')
    4 = @('ReEnrollReq', 'ActionNeeded'); 5 = @('MSAEnrolled', 'Enrolled'); 6 = @('ConsumerESUInactive', 'NotOffered')
    7 = @('CommercialMigratedDevice', 'NotEligible'); 8 = @('LoginWithPrimaryAccountToEnroll', 'ActionNeeded')
    9 = @('LoginWithPrimaryAccountToCompletePreOrder', 'ActionNeeded'); 10 = @('ComingSoon', 'NotOffered')
    11 = @('EEAFreeMSAEnrolled', 'Enrolled'); 12 = @('EEAPaidMSAEnrolled', 'Enrolled'); 13 = @('WarnInactiveMSA', 'EnrolledWarning')
    14 = @('ReEnrollReqInactiveMSA', 'ActionNeeded')
}
$script:EsuResults = @{
    1 = 'SUCCESS'; 2 = 'CONSUMER_ESU_PROGRAM_NOT_ACTIVE'; 3 = 'NON_CONSUMER_DEVICE'; 4 = 'COMMERCIAL_DEVICE'; 5 = 'NON_ADMIN'
    6 = 'CHILD_ACCOUNT'; 7 = 'REGION_IN_EMBARGOED_COUNTRY'; 8 = 'AZURE_DEVICE'; 9 = 'COMMERCIAL_MIGRATED_DEVICE'
    10 = 'LOGIN_WITH_PRIMARY_ACCOUNT_TO_COMPLETE_PREORDER'; 11 = 'CONSUMER_ESU_FEATURE_DISABLED'; 12 = 'KEY_BASED_ESU'
    13 = 'EEA_REGION_POLICY_ENABLED'; 14 = 'WARN_INACTIVE_MSA'; 15 = 'REENROLL_REQ_INACTIVE_MSA'
}
$script:EsuResultText = @{
    3 = 'this edition of Windows is not a consumer edition'; 4 = 'the PC is managed by an organization'; 5 = 'enrollment needs an administrator account'
    6 = 'a child account cannot enroll'; 7 = 'the program is not offered in this region'; 8 = 'the PC is joined to a work or school (Entra) directory'
    9 = 'the PC was moved from commercial ESU'; 11 = 'the ESU feature is not turned on yet on this PC'; 12 = 'the PC uses a commercial ESU key'
}

function Get-W10EsuCheck {
    <# Reads the per-user consumer ESU state (HKCU, no admin needed). Value meanings are community-documented; see DECISIONS.md F1. #>
    param([Parameter(Mandatory)] $Lifecycle, [datetime]$Now = (Get-Date))
    $name = 'Extended Security Updates (ESU)'
    $endText = Format-W10Date $Lifecycle.ConsumerEsuEnd
    $ended = ($Lifecycle.ConsumerEsuEnd -and $Now.Date -gt $Lifecycle.ConsumerEsuEnd)
    $props = $null
    try { $props = Get-ItemProperty -Path 'HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows\ConsumerESU' -ErrorAction Stop } catch { $props = $null }
    $state = $null; $result = $null
    if ($props -and $props.PSObject.Properties['ESUEligibility']) { $state = [int]$props.ESUEligibility }
    if ($props -and $props.PSObject.Properties['ESUEligibilityResult']) { $result = [int]$props.ESUEligibilityResult }

    $stateName = $null; $category = 'Unknown'
    if ($null -ne $state -and $script:EsuStates.ContainsKey($state)) { $stateName = $script:EsuStates[$state][0]; $category = $script:EsuStates[$state][1] }
    $resultName = if ($null -ne $result -and $script:EsuResults.ContainsKey($result)) { $script:EsuResults[$result] } elseif ($null -ne $result) { 'UNKNOWN_RESULT' } else { $null }

    $data = [ordered]@{
        State      = $state
        StateName  = $stateName
        Result     = $result
        ResultName = $resultName
        Category   = $category
        Enrolled   = ($category -in 'Enrolled', 'EnrolledWarning')
        EndDate    = if ($Lifecycle.ConsumerEsuEnd) { $Lifecycle.ConsumerEsuEnd.ToString('yyyy-MM-dd') } else { $null }
        ProgramEnded = [bool]$ended
    }
    if ($ended) {
        return New-W10Check -Id 'esu' -Name $name -Status Grey -Summary "The consumer ESU program ended on $endText. No more Windows 10 security updates are available for home users." -Data $data
    }
    $how = 'Settings > Update & Security > Windows Update'
    switch ($category) {
        'Enrolled' { New-W10Check -Id 'esu' -Name $name -Status Green -Summary "Enrolled. This PC gets Windows 10 security updates until $endText." -Data $data }
        'EnrolledWarning' { New-W10Check -Id 'esu' -Name $name -Status Amber -Summary "Enrolled, but Windows warns the Microsoft account has not been used recently. Sign in with it to keep updates coming until $endText." -Data $data }
        'Eligible' { New-W10Check -Id 'esu' -Name $name -Status Amber -Summary "Eligible but not enrolled. Enroll in $how to get security updates until $endText." -Data $data }
        'ActionNeeded' { New-W10Check -Id 'esu' -Name $name -Status Amber -Summary "Windows needs you to act: open $how and follow the Extended Security Updates prompt (usually: sign in with the Microsoft account used to enroll)." -Data $data }
        'NotEligible' {
            $why = if ($null -ne $result -and $script:EsuResultText.ContainsKey($result)) { " ($($script:EsuResultText[$result]))" } else { '' }
            New-W10Check -Id 'esu' -Name $name -Status Grey -Summary "Windows reports this PC is not eligible for consumer ESU$why." -Data $data
        }
        'NotOffered' { New-W10Check -Id 'esu' -Name $name -Status Grey -Summary "Windows has not offered ESU enrollment on this PC yet. Install all updates, then look in $how." -Data $data }
        default { New-W10Check -Id 'esu' -Name $name -Status Grey -Summary "Couldn't tell whether this PC is enrolled. Look for 'Extended Security Updates' in $how." -Data $data }
    }
}

function Invoke-W10Check {
    <# Runs one check; any unexpected error becomes a grey "couldn't check" result (message scrubbed). #>
    param([Parameter(Mandatory)] [string]$Id, [Parameter(Mandatory)] [string]$Name, [Parameter(Mandatory)] [scriptblock]$Script)
    try {
        $r = & $Script
        if ($r) { return $r }
        New-W10Check -Id $Id -Name $Name -Status Grey -Summary "Couldn't check."
    } catch {
        $msg = Protect-W10Text ([string]$_.Exception.Message)
        if ($msg.Length -gt 160) { $msg = $msg.Substring(0, 160) + '...' }
        New-W10Check -Id $Id -Name $Name -Status Grey -Summary "Couldn't check." -Detail $msg
    }
}

function Get-W10Checks {
    <# Runs every check in report order. #>
    param(
        [Parameter(Mandatory)] [bool]$Elevated,
        [Parameter(Mandatory)] $CpuList,
        [Parameter(Mandatory)] $Lifecycle,
        [datetime]$Now = (Get-Date)
    )
    $os = Invoke-W10Check -Id 'os' -Name 'Windows version' -Script { Get-W10OsCheck }
    $cat = if ($os.Data -and $os.Data.Contains('EditionCategory')) { $os.Data.EditionCategory } else { '' }
    $ed = if ($os.Data -and $os.Data.Contains('Edition')) { $os.Data.Edition } else { '' }
    @(
        $os
        Invoke-W10Check -Id 'cpu' -Name 'Processor (CPU)' -Script { Get-W10CpuCheck -CpuList $CpuList }
        Invoke-W10Check -Id 'ram' -Name 'Memory (RAM)' -Script { Get-W10MemoryCheck }
        Invoke-W10Check -Id 'disk' -Name 'System disk' -Script { Get-W10DiskCheck }
        Invoke-W10Check -Id 'tpm' -Name 'TPM security chip' -Script { Get-W10TpmCheck -Elevated $Elevated }
        Invoke-W10Check -Id 'secureboot' -Name 'Secure Boot' -Script { Get-W10SecureBootCheck -Elevated $Elevated }
        Invoke-W10Check -Id 'esu' -Name 'Extended Security Updates (ESU)' -Script { Get-W10EsuCheck -Lifecycle $Lifecycle -Now $Now }
        Invoke-W10Check -Id 'updates' -Name 'Windows Update' -Script { Get-W10UpdateCheck -Now $Now }
        Invoke-W10Check -Id 'reboot' -Name 'Pending restart' -Script { Get-W10PendingRebootCheck }
        Invoke-W10Check -Id 'antivirus' -Name 'Antivirus' -Script { Get-W10DefenderCheck }
        Invoke-W10Check -Id 'bitlocker' -Name 'Drive encryption (BitLocker)' -Script { Get-W10BitLockerCheck -Elevated $Elevated -EditionCategory $cat -Edition $ed }
    )
}

# ---------------------------------------------------------------------------------------------
# Verdict: Upgrade | UpgradeLikely | Esu | Replace | AlreadyWindows11 | NotApplicable
# ---------------------------------------------------------------------------------------------

$script:BlockerText = @{
    os         = 'its Windows is 32-bit'
    cpu        = 'its processor is not supported'
    ram        = 'it has less than 4 GB of memory'
    disk       = 'its system drive is smaller than 64 GB'
    tpm        = 'its TPM security chip is too old (Windows 11 needs TPM 2.0)'
    secureboot = 'its firmware cannot use Secure Boot'
}
$script:UnknownText = @{
    cpu        = 'processor support'
    tpm        = 'the TPM security chip'
    secureboot = 'Secure Boot'
    ram        = 'memory'
    disk       = 'the system drive'
    os         = 'the Windows version'
}

function Get-W10CheckById {
    param([object[]]$Checks, [string]$Id)
    $Checks | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
}

function Get-W10Value {
    param($Check, [string]$Key)
    if ($null -eq $Check -or $null -eq $Check.Data) { return $null }
    if ($Check.Data -is [System.Collections.IDictionary]) { if ($Check.Data.Contains($Key)) { return $Check.Data[$Key] } else { return $null } }
    if ($Check.Data.PSObject.Properties[$Key]) { return $Check.Data.$Key }
    $null
}

function Join-W10Words {
    <# "a", "a and b", "a, b and c" #>
    param([string[]]$Items)
    $Items = @($Items | Where-Object { $_ })
    switch ($Items.Count) {
        0 { return '' }
        1 { return $Items[0] }
        default { return (($Items[0..($Items.Count - 2)]) -join ', ') + ' and ' + $Items[-1] }
    }
}

function Get-W10Verdict {
    param(
        [Parameter(Mandatory)] [object[]]$Checks,
        [Parameter(Mandatory)] $Lifecycle,
        [datetime]$Now = (Get-Date)
    )
    $os = Get-W10CheckById $Checks 'os'
    $esu = Get-W10CheckById $Checks 'esu'
    $family = Get-W10Value $os 'Family'
    $category = Get-W10Value $os 'EditionCategory'
    $end = $Lifecycle.ConsumerEsuEnd
    $endText = Format-W10Date $end
    $daysLeft = if ($end) { [int]($end - $Now.Date).TotalDays } else { $null }

    $v = [ordered]@{
        Code       = $null
        Light      = $null
        Title      = $null
        Summary    = $null
        Reasons    = New-Object System.Collections.Generic.List[string]
        NextSteps  = New-Object System.Collections.Generic.List[string]
        Blockers   = @()
        Fixable    = @()
        Unknown    = @()
        EsuAvailable = $false
        EsuEnrolled  = [bool](Get-W10Value $esu 'Enrolled')
        EsuEnd       = if ($end) { $end.ToString('yyyy-MM-dd') } else { $null }
        DaysUntilEsuEnd = $daysLeft
    }

    # --- Maintenance steps that apply whatever the verdict -----------------------------------
    $maint = New-Object System.Collections.Generic.List[string]
    if (Get-W10Value (Get-W10CheckById $Checks 'reboot') 'Pending') { $maint.Add('Restart the PC to finish the updates that are waiting.') }
    $upd = Get-W10CheckById $Checks 'updates'
    if ($upd -and $upd.Status -in 'Amber', 'Red') { $maint.Add('Open Settings > Update & Security > Windows Update and install everything offered.') }
    $av = Get-W10CheckById $Checks 'antivirus'
    if ($av -and $av.Status -eq 'Red') { $maint.Add('Turn antivirus protection back on: Windows Security > Virus & threat protection.') }
    elseif ($av -and $av.Status -eq 'Amber') { $maint.Add('Update the antivirus definitions: Windows Security > Virus & threat protection > Check for updates.') }

    $backup = 'Back up your personal files (documents, photos, saved passwords) to OneDrive or an external drive.'
    $recovery = if (Get-W10Value (Get-W10CheckById $Checks 'bitlocker') 'SaveRecoveryKey') {
        'Save your drive-encryption (BitLocker) recovery key before changing anything: sign in at https://aka.ms/myrecoverykey, or use Control Panel > BitLocker Drive Encryption > Back up your recovery key.'
    } else { $null }

    # --- Not a Windows 10 desktop -------------------------------------------------------------
    if ($family -eq 'Windows 11') {
        $v.Code = 'AlreadyWindows11'; $v.Light = 'Green'
        $v.Title = 'Already on Windows 11'
        $v.Summary = 'This PC already runs Windows 11, so the Windows 10 end of support does not affect it.'
        foreach ($s in $maint) { $v.NextSteps.Add($s) }
        $v.NextSteps.Add('Nothing else to do. Keep Windows Update turned on.')
        return Complete-W10Verdict $v
    }
    if ($family -ne 'Windows 10' -or -not (Get-W10Value $os 'IsWorkstation')) {
        $v.Code = 'NotApplicable'; $v.Light = 'Grey'
        $v.Title = 'This report is for Windows 10 PCs'
        $v.Summary = if ($family) { "This PC runs $family ($(Get-W10Value $os 'Edition')), so the Windows 10 checks do not apply." } else { "Couldn't read the Windows version, so no recommendation can be made." }
        foreach ($s in $maint) { $v.NextSteps.Add($s) }
        return Complete-W10Verdict $v
    }

    # --- Windows 11 hardware requirements -----------------------------------------------------
    $fails = @(); $fixes = @(); $unknowns = @()
    foreach ($id in 'os', 'cpu', 'ram', 'disk', 'tpm', 'secureboot') {
        $c = Get-W10CheckById $Checks $id
        $state = Get-W10Value $c 'Win11'
        if (-not $state) { $state = 'Unknown' }
        switch ($state) {
            'Fail' { $fails += $id }
            'Fixable' { $fixes += $id }
            'Unknown' { $unknowns += $id }
        }
    }
    $v.Blockers = $fails; $v.Fixable = $fixes; $v.Unknown = $unknowns

    # --- Consumer ESU availability ------------------------------------------------------------
    $esuWhyNot = $null
    $esuResult = Get-W10Value $esu 'Result'
    if ($end -and $Now.Date -gt $end) { $esuWhyNot = "the consumer Extended Security Updates program ended on $endText" }
    elseif ($category -eq 'Commercial') { $esuWhyNot = 'Enterprise and Education editions cannot use the consumer Extended Security Updates program (organizations can buy commercial ESU through their licensing partner)' }
    elseif ($category -eq 'LTSC') { $esuWhyNot = 'LTSC editions follow their own support dates instead of the consumer Extended Security Updates program' }
    elseif ($category -ne 'Consumer') { $esuWhyNot = 'this edition of Windows is not covered by the consumer Extended Security Updates program' }
    elseif (Get-W10Value $os 'DomainJoined') { $esuWhyNot = 'it is joined to a work domain, which the consumer Extended Security Updates program excludes' }
    elseif ((Get-W10Value $esu 'Category') -eq 'NotEligible' -and $esuResult -in 3, 4, 7, 8, 9, 12) {
        $esuWhyNot = "Windows reports this PC is not eligible for consumer Extended Security Updates ($($script:EsuResultText[[int]$esuResult]))"
    }
    $v.EsuAvailable = -not $esuWhyNot

    $cpuCheck = Get-W10CheckById $Checks 'cpu'
    $needsAdmin = @($unknowns | Where-Object { $_ -in 'tpm', 'secureboot' } | Where-Object { (Get-W10CheckById $Checks $_).NeedsAdmin })

    # Fixable-item steps (used by both upgrade verdicts).
    $fixSteps = New-Object System.Collections.Generic.List[string]
    if ('disk' -in $fixes) { $fixSteps.Add("Free up space on drive $(Get-W10Value (Get-W10CheckById $Checks 'disk') 'Drive') (Settings > System > Storage > Temporary files). Aim for at least 25 GB free.") }
    if ('tpm' -in $fixes) { $fixSteps.Add('Turn on the TPM in the firmware (BIOS/UEFI) settings. It may be called Intel PTT, AMD fTPM or Security Device; the PC maker''s support site has the steps.') }
    $sbState = Get-W10Value (Get-W10CheckById $Checks 'secureboot') 'State'
    if ('secureboot' -in $fixes -and $sbState -eq 'LegacyBios') { $fixSteps.Add('Switch the PC from legacy BIOS to UEFI mode. The system disk must first be converted with MBR2GPT; ask a technician if you are unsure.') }
    elseif ('secureboot' -in $fixes) { $fixSteps.Add('Turn on Secure Boot in the firmware (BIOS/UEFI) settings.') }
    if ('os' -in $fixes) { $fixSteps.Add('Windows 11 is 64-bit only, so an in-place upgrade is not possible: back up, then do a clean install of Windows 11.') }
    $upgradeStep = 'Upgrade: Settings > Update & Security > Windows Update > "Download and install" Windows 11 (free). If it is not offered, use Microsoft''s Windows 11 Installation Assistant.'

    if ($fails.Count -eq 0) {
        if ($category -eq 'LTSC') { $v.Reasons.Add('LTSC editions move to Windows 11 with LTSC installation media; check with whoever manages this PC.') }
        if ($unknowns.Count -and $v.EsuAvailable) {
            if ($v.EsuEnrolled) { $v.Reasons.Add("Fallback: this PC is already enrolled in Extended Security Updates, which cover Windows 10 until $endText.") }
            else { $v.Reasons.Add("Fallback: if Windows 11 turns out not to be possible, Extended Security Updates can cover Windows 10 until $endText.") }
        }
        if ($unknowns.Count -eq 0) {
            $v.Code = 'Upgrade'; $v.Light = 'Green'
            $v.Title = 'Upgrade to Windows 11'
            $v.Summary = 'This PC meets the Windows 11 requirements. The upgrade is free and keeps your files and apps.'
            if ($fixes.Count) { $v.Summary += ' Fix the items in the next steps first.' }
            foreach ($s in $maint) { $v.NextSteps.Add($s) }
            $v.NextSteps.Add($backup)
            if ($recovery) { $v.NextSteps.Add($recovery) }
            foreach ($s in $fixSteps) { $v.NextSteps.Add($s) }
            $v.NextSteps.Add($upgradeStep)
        } else {
            $v.Code = 'UpgradeLikely'; $v.Light = 'Amber'
            $v.Title = 'Probably ready for Windows 11: confirm first'
            $v.Summary = "Nothing found rules out Windows 11, but $(Join-W10Words @($unknowns | ForEach-Object { $script:UnknownText[$_] })) could not be confirmed."
            foreach ($s in $maint) { $v.NextSteps.Add($s) }
            if ($needsAdmin.Count) { $v.NextSteps.Add('Confirm the TPM and Secure Boot: right-click Start > Windows PowerShell (Admin), then run this report again.') }
            if ('cpu' -in $unknowns) {
                if ((Get-W10Value $cpuCheck 'Match') -eq 'LikelySupported') { $v.NextSteps.Add('Confirm processor support with Microsoft''s PC Health Check app.') }
                else { $v.NextSteps.Add('Check processor support: run tools\Update-CpuList.ps1 to refresh the processor list and run this report again, or use Microsoft''s PC Health Check app.') }
            }
            $v.NextSteps.Add($backup)
            if ($recovery) { $v.NextSteps.Add($recovery) }
            foreach ($s in $fixSteps) { $v.NextSteps.Add($s) }
            $v.NextSteps.Add('Once confirmed, ' + $upgradeStep.Substring(0, 1).ToLowerInvariant() + $upgradeStep.Substring(1))
        }
        return Complete-W10Verdict $v
    }

    $blockText = Join-W10Words @($fails | ForEach-Object { $script:BlockerText[$_] })
    $v.Reasons.Add("Windows 11 is not possible because $blockText.")
    if ($unknowns.Count) { $v.Reasons.Add("Also not confirmed: $(Join-W10Words @($unknowns | ForEach-Object { $script:UnknownText[$_] })).") }
    $cpuOnly = ($fails.Count -eq 1 -and $fails[0] -eq 'cpu')

    if ($v.EsuAvailable) {
        $v.Code = 'Esu'; $v.Light = 'Amber'
        $dayText = if ($null -ne $daysLeft) { " ($daysLeft days from now)" } else { '' }
        if ($v.EsuEnrolled) {
            $v.Title = "Covered by Extended Security Updates until $endText; plan to replace"
            $v.Summary = "This PC cannot run Windows 11 because $blockText. It is enrolled in Extended Security Updates, so it keeps getting Windows 10 security fixes until $endText$dayText. Replace it before then."
        } else {
            $v.Title = "Enroll in Extended Security Updates, then plan to replace by $endText"
            $v.Summary = "This PC cannot run Windows 11 because $blockText. Extended Security Updates keep Windows 10 safe until $endText$dayText; replace the PC before then."
        }
        foreach ($s in $maint) { $v.NextSteps.Add($s) }
        if (-not (Get-W10Value $os 'Is22H2')) { $v.NextSteps.Add('Install the Windows 10 22H2 update first (Settings > Update & Security > Windows Update); Extended Security Updates require it.') }
        switch (Get-W10Value $esu 'Category') {
            { $_ -in 'Enrolled' } { $v.NextSteps.Add('You are enrolled. Keep Windows Update on and sign in with your Microsoft account now and then so the enrollment stays active.') }
            'EnrolledWarning' { $v.NextSteps.Add('You are enrolled, but sign in to Windows with your Microsoft account soon; Windows warns the enrollment may lapse.') }
            'ActionNeeded' { $v.NextSteps.Add('Open Settings > Update & Security > Windows Update and follow the Extended Security Updates prompt (usually: sign in with the Microsoft account used to enroll).') }
            default { $v.NextSteps.Add('Enroll: Settings > Update & Security > Windows Update > "Enroll now" under Extended Security Updates. You sign in with a Microsoft account; the screen shows the free and paid options.') }
        }
        if ($cpuOnly) { $v.NextSteps.Add('Before buying anything, double-check with Microsoft''s PC Health Check app; it has the final word on processor support.') }
        $v.NextSteps.Add("Plan and budget for a replacement PC before $endText. New PCs come with Windows 11.")
        $v.NextSteps.Add($backup)
        if ($recovery) { $v.NextSteps.Add($recovery) }
        return Complete-W10Verdict $v
    }

    $v.Code = 'Replace'; $v.Light = 'Red'
    $v.Title = 'Plan to replace this PC'
    $v.Summary = "This PC cannot run Windows 11 because $blockText, and Extended Security Updates are not an option because $esuWhyNot."
    $v.Reasons.Add("No Extended Security Updates: $esuWhyNot.")
    foreach ($s in $maint) { $v.NextSteps.Add($s) }
    $v.NextSteps.Add($backup)
    if ($recovery) { $v.NextSteps.Add($recovery) }
    if ($cpuOnly) { $v.NextSteps.Add('Before buying anything, double-check with Microsoft''s PC Health Check app; it has the final word on processor support.') }
    if ($category -eq 'Commercial' -or (Get-W10Value $os 'DomainJoined')) { $v.NextSteps.Add('If this PC belongs to an organization, ask its IT team about commercial Extended Security Updates.') }
    $v.NextSteps.Add('Replace this PC with one that runs Windows 11. Until then, avoid using it for banking or shopping.')
    $v.NextSteps.Add('When you retire it, wipe it first: Settings > Update & Security > Recovery > Reset this PC > Remove everything (turn on "Clean data").')
    Complete-W10Verdict $v
}

function Complete-W10Verdict {
    param([Parameter(Mandatory)] [System.Collections.IDictionary]$V)
    $V.Reasons = @($V.Reasons)
    $V.NextSteps = @($V.NextSteps)
    [pscustomobject]$V
}

# ---------------------------------------------------------------------------------------------
# Report object, JSON and HTML
# ---------------------------------------------------------------------------------------------

function New-W10Report {
    param(
        [Parameter(Mandatory)] [object[]]$Checks,
        [Parameter(Mandatory)] $Verdict,
        [Parameter(Mandatory)] $CpuList,
        [Parameter(Mandatory)] $Lifecycle,
        [bool]$Elevated,
        [ValidateSet('Report', 'Sample')] [string]$Mode = 'Report',
        [datetime]$Now = (Get-Date)
    )
    $isoDate = { param($d) if ($d) { ([datetime]$d).ToString('yyyy-MM-dd') } else { $null } }
    [ordered]@{
        schemaVersion = $script:W10ER.SchemaVersion
        tool          = [ordered]@{ name = $script:W10ER.Name; version = $script:W10ER.Version }
        generated     = $Now.ToString('yyyy-MM-ddTHH:mm:sszzz', [Globalization.CultureInfo]::InvariantCulture)
        mode          = $Mode
        elevated      = [bool]$Elevated
        verdict       = [ordered]@{
            code            = $Verdict.Code
            light           = $Verdict.Light
            title           = $Verdict.Title
            summary         = $Verdict.Summary
            reasons         = @($Verdict.Reasons)
            nextSteps       = @($Verdict.NextSteps)
            blockers        = @($Verdict.Blockers)
            fixable         = @($Verdict.Fixable)
            unknown         = @($Verdict.Unknown)
            esuAvailable    = [bool]$Verdict.EsuAvailable
            esuEnrolled     = [bool]$Verdict.EsuEnrolled
            esuEnd          = $Verdict.EsuEnd
            daysUntilEsuEnd = $Verdict.DaysUntilEsuEnd
        }
        checks        = @(foreach ($c in $Checks) {
                [ordered]@{
                    id         = $c.Id
                    name       = $c.Name
                    status     = $c.Status
                    summary    = Protect-W10Text $c.Summary
                    detail     = Protect-W10Text $c.Detail
                    needsAdmin = [bool]$c.NeedsAdmin
                    data       = $c.Data
                }
            })
        references    = [ordered]@{
            cpuListAsOf       = & $isoDate $CpuList.AsOf
            cpuListIsSample   = [bool]$CpuList.IsSample
            cpuListFound      = [bool]$CpuList.Exists
            lifecycleAsOf     = & $isoDate $Lifecycle.AsOf
            lifecycleSource   = $Lifecycle.Source
            win10EndOfSupport = & $isoDate $Lifecycle.Win10EndOfSupport
            consumerEsuEnd    = & $isoDate $Lifecycle.ConsumerEsuEnd
        }
    }
}

function ConvertTo-W10Json {
    param([Parameter(Mandatory)] $Report)
    $Report | ConvertTo-Json -Depth 8
}

$script:LightLabel = @{ Green = 'OK'; Amber = 'Attention'; Red = 'Problem'; Grey = 'Info' }
$script:VerdictLabel = @{ Green = 'Recommendation'; Amber = 'Recommendation'; Red = 'Recommendation'; Grey = 'Result' }

$script:ReportCss = @'
:root{--bg:#f6f7f9;--card:#fff;--text:#1f2328;--muted:#59636e;--border:#d8dee4;--green:#1a7f37;--amber:#9a6700;--red:#cf222e;--grey:#6e7781}
@media (prefers-color-scheme:dark){:root{--bg:#0d1117;--card:#161b22;--text:#e6edf3;--muted:#9198a1;--border:#30363d;--green:#3fb950;--amber:#d29922;--red:#f85149;--grey:#9198a1}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--text);font:16px/1.55 "Segoe UI",system-ui,-apple-system,sans-serif}
main{max-width:880px;margin:0 auto;padding:32px 20px 48px}
.eyebrow{text-transform:uppercase;letter-spacing:.08em;font-size:12px;font-weight:600;color:var(--muted);margin:0}
h1{font-size:26px;line-height:1.25;margin:4px 0}
.meta{color:var(--muted);margin:0 0 24px;font-size:14px}
section{background:var(--card);border:1px solid var(--border);border-radius:10px;padding:20px 24px;margin:0 0 20px}
h2{font-size:18px;margin:0 0 12px}
.verdict{border-left:8px solid var(--grey)}
.v-Green{border-left-color:var(--green)}.v-Amber{border-left-color:var(--amber)}.v-Red{border-left-color:var(--red)}
.verdict .eyebrow{color:var(--grey)}
.v-Green .eyebrow{color:var(--green)}.v-Amber .eyebrow{color:var(--amber)}.v-Red .eyebrow{color:var(--red)}
.verdict h2{font-size:24px;line-height:1.3;margin:4px 0 8px}
.verdict p{margin:0 0 8px}
.reasons{margin:8px 0 0;padding-left:20px;color:var(--muted)}
ol.steps{padding-left:24px;margin:0}
ol.steps li{margin:0 0 10px;padding-left:4px}
ul.checks{list-style:none;padding:0;margin:0}
.check{display:flex;gap:14px;padding:12px 0;border-top:1px solid var(--border)}
.check:first-child{border-top:0;padding-top:0}
.light{flex:0 0 14px;width:14px;height:14px;border-radius:50%;margin-top:6px;background:var(--grey)}
.s-Green .light{background:var(--green)}.s-Amber .light{background:var(--amber)}.s-Red .light{background:var(--red)}
.check p{margin:2px 0}
.badge{display:inline-block;font-size:12px;font-weight:600;line-height:18px;padding:0 8px;border-radius:999px;border:1px solid currentColor;margin-left:8px;color:var(--grey);vertical-align:1px}
.s-Green .badge{color:var(--green)}.s-Amber .badge{color:var(--amber)}.s-Red .badge{color:var(--red)}
.detail{color:var(--muted);font-size:14px}
.legend{color:var(--muted);font-size:13px;margin:14px 0 0}
dl{display:grid;grid-template-columns:max-content 1fr;gap:6px 18px;margin:0 0 14px}
dt{color:var(--muted)}dd{margin:0}
.privacy{font-size:14px;color:var(--muted);margin:0}
@media (max-width:560px){dl{grid-template-columns:1fr}dt{margin-top:6px}}
@media print{body{background:#fff;color:#000}section{break-inside:avoid;border-color:#999}main{padding:0}}
'@

function ConvertTo-W10Html {
    param([Parameter(Mandatory)] $Report)
    $e = { param($s) [System.Net.WebUtility]::HtmlEncode([string]$s) }
    $v = $Report.verdict
    $os = $Report.checks | Where-Object { $_.id -eq 'os' } | Select-Object -First 1
    $osText = if ($os) { $os.summary -replace '\.\s.*$', '' -replace '\.$', '' } else { '' }
    $when = try {
        [datetimeoffset]::Parse([string]$Report.generated, [Globalization.CultureInfo]::InvariantCulture).ToString('MMMM d, yyyy h:mm tt', [Globalization.CultureInfo]::InvariantCulture)
    } catch { [string]$Report.generated }
    $refs = $Report.references
    $sb = New-Object System.Text.StringBuilder
    $add = { param([string]$s) [void]$sb.AppendLine($s) }

    & $add '<!DOCTYPE html>'
    & $add '<html lang="en">'
    & $add '<head>'
    & $add '<meta charset="utf-8">'
    & $add '<meta name="viewport" content="width=device-width, initial-scale=1">'
    & $add '<meta name="generator" content="Win10ExitReport">'
    & $add ('<title>Windows 10 exit report &mdash; ' + (& $e $v.title) + '</title>')
    & $add ('<style>' + $script:ReportCss + '</style>')
    & $add '</head>'
    & $add '<body>'
    & $add '<main>'
    & $add '<header>'
    & $add '<p class="eyebrow">Windows 10 exit report</p>'
    & $add '<h1>Upgrade, extend, or replace?</h1>'
    $metaBits = @("Created $(& $e $when)")
    if ($osText) { $metaBits += (& $e $osText) }
    $metaBits += if ($Report.elevated) { 'Run as administrator' } else { 'Run without admin rights' }
    if ($Report.mode -eq 'Sample') { $metaBits += 'SAMPLE REPORT (fake data)' }
    & $add ('<p class="meta">' + ($metaBits -join ' &middot; ') + '</p>')
    & $add '</header>'

    & $add ('<section class="verdict v-' + (& $e $v.light) + '" aria-labelledby="verdict-title">')
    & $add ('<p class="eyebrow">' + $script:VerdictLabel[[string]$v.light] + '</p>')
    & $add ('<h2 id="verdict-title">' + (& $e $v.title) + '</h2>')
    & $add ('<p>' + (& $e $v.summary) + '</p>')
    # The summary already says why; show only the extra notes.
    $reasons = @($v.reasons | Where-Object { $_ -and $_ -notmatch '^(Windows 11 is not possible|No Extended Security Updates:)' })
    if ($reasons.Count) {
        & $add '<ul class="reasons">'
        foreach ($r in $reasons) { & $add ('<li>' + (& $e $r) + '</li>') }
        & $add '</ul>'
    }
    & $add '</section>'

    if (@($v.nextSteps).Count) {
        & $add '<section aria-labelledby="steps-title">'
        & $add '<h2 id="steps-title">What to do next</h2>'
        & $add '<ol class="steps">'
        foreach ($s in $v.nextSteps) { & $add ('<li>' + (& $e $s) + '</li>') }
        & $add '</ol>'
        & $add '</section>'
    }

    & $add '<section aria-labelledby="checks-title">'
    & $add '<h2 id="checks-title">What was checked</h2>'
    & $add '<ul class="checks">'
    foreach ($c in $Report.checks) {
        $label = $script:LightLabel[[string]$c.status]
        & $add ('<li class="check s-' + (& $e $c.status) + '"><span class="light" aria-hidden="true"></span><div>')
        & $add ('<p><strong>' + (& $e $c.name) + '</strong><span class="badge">' + $label + '</span></p>')
        & $add ('<p>' + (& $e $c.summary) + '</p>')
        if ($c.detail) { & $add ('<p class="detail">' + (& $e $c.detail) + '</p>') }
        & $add '</div></li>'
    }
    & $add '</ul>'
    & $add '<p class="legend">OK = fine &middot; Attention = worth a look or fixable &middot; Problem = blocks Windows 11 or needs action &middot; Info = for your information, or could not be checked</p>'
    & $add '</section>'

    & $add '<section aria-labelledby="about-title">'
    & $add '<h2 id="about-title">About this report</h2>'
    & $add '<dl>'
    $admin = if ($Report.elevated) { 'Yes' } else { 'No. The TPM and Secure Boot checks need an administrator run.' }
    $cpuRef = if (-not $refs.cpuListFound) { 'Not found' } elseif ($refs.cpuListIsSample) { 'Sample data only (not checked)' } else { "Microsoft's supported-processor list as of $(Format-W10Date (ConvertFrom-W10IsoDate $refs.cpuListAsOf))" }
    $rows = [ordered]@{
        'Windows 10 support ended'          = Format-W10Date (ConvertFrom-W10IsoDate $refs.win10EndOfSupport)
        'Extended Security Updates end'     = Format-W10Date (ConvertFrom-W10IsoDate $refs.consumerEsuEnd)
        'Run as administrator'              = $admin
        'Processor list'                    = $cpuRef
        'Tool'                              = "$($Report.tool.name) $($Report.tool.version)"
    }
    foreach ($k in $rows.Keys) { & $add ('<dt>' + (& $e $k) + '</dt><dd>' + (& $e $rows[$k]) + '</dd>') }
    & $add '</dl>'
    & $add '<p class="privacy"><strong>Privacy:</strong> this report was made on this PC by a read-only script. It changes nothing and installs nothing. It does not record user names, the computer name, file names, serial numbers, network addresses or any personal data, and it sends nothing anywhere. Microsoft product names are used only to describe compatibility.</p>'
    & $add '</section>'
    & $add '</main>'
    & $add '</body>'
    & $add '</html>'
    $sb.ToString()
}

function Write-W10TextFile {
    <# UTF-8 without BOM. #>
    param([Parameter(Mandatory)] [string]$Path, [Parameter(Mandatory)] [AllowEmptyString()] [string]$Text)
    [IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Resolve-W10OutputFolder {
    <# Creates the folder and checks it is writable. With no path: "reports" next to the script, else the temp folder. #>
    param([string]$Path)
    $candidates = if ($Path) { @($Path) } else { @((Join-Path $script:W10ER.ScriptRoot 'reports'), (Join-Path ([IO.Path]::GetTempPath()) 'Win10ExitReport')) }
    $lastError = $null
    foreach ($c in $candidates) {
        try {
            $dir = New-Item -ItemType Directory -Path $c -Force -ErrorAction Stop
            $probe = Join-Path $dir.FullName ('.write-test-' + [guid]::NewGuid().ToString('N'))
            [IO.File]::WriteAllText($probe, '')
            Remove-Item -LiteralPath $probe -Force
            return $dir.FullName
        } catch { $lastError = $_ }
    }
    throw "Cannot write to the output folder: $(Protect-W10Text $lastError.Exception.Message)"
}

function Save-W10Report {
    param([Parameter(Mandatory)] $Report, [Parameter(Mandatory)] [string]$Folder, [datetime]$Now = (Get-Date))
    $base = 'Win10ExitReport-' + $Now.ToString('yyyyMMdd-HHmmss')
    $html = Join-Path $Folder "$base.html"
    $json = Join-Path $Folder "$base.json"
    Write-W10TextFile -Path $json -Text (ConvertTo-W10Json $Report)
    Write-W10TextFile -Path $html -Text (ConvertTo-W10Html $Report)
    [pscustomobject]@{ HtmlPath = $html; JsonPath = $json }
}

function Invoke-W10Assessment {
    <# Runs every check and builds the report object (no files written). #>
    param([string]$CpuListPath, [string]$LifecyclePath, [datetime]$Now = (Get-Date))
    $root = $script:W10ER.ScriptRoot
    if (-not $CpuListPath) { $CpuListPath = Join-Path $root 'data\win11-cpus.csv' }
    if (-not $LifecyclePath) { $LifecyclePath = Join-Path $root 'data\lifecycle.json' }
    $elevated = [bool](Test-W10Elevated)
    $lifecycle = Get-W10Lifecycle -Path $LifecyclePath
    try { $cpuList = Import-W10CpuList -Path $CpuListPath } catch { $cpuList = Import-W10CpuList -Path '' }
    $checks = Get-W10Checks -Elevated $elevated -CpuList $cpuList -Lifecycle $lifecycle -Now $Now
    $verdict = Get-W10Verdict -Checks $checks -Lifecycle $lifecycle -Now $Now
    New-W10Report -Checks $checks -Verdict $verdict -CpuList $cpuList -Lifecycle $lifecycle -Elevated $elevated -Mode 'Report' -Now $Now
}

function Write-W10Console {
    param([Parameter(Mandatory)] $Report, $Files)
    Write-Host ''
    Write-Host "$($script:W10ER.Name) $($script:W10ER.Version)"
    Write-Host ("Recommendation: " + $Report.verdict.title)
    Write-Host ''
    foreach ($c in $Report.checks) { Write-Host ('  [{0,-9}] {1}' -f $script:LightLabel[[string]$c.status], $c.name) }
    if ($Files) {
        Write-Host ''
        Write-Host "HTML report: $($Files.HtmlPath)"
        Write-Host "JSON data:   $($Files.JsonPath)"
    }
}

function Invoke-W10Main {
    <# Runs the assessment, saves the HTML and JSON, prints the summary; returns the exit code. #>
    param([System.Collections.IDictionary]$Bound)
    $now = Get-Date
    $report = Invoke-W10Assessment -CpuListPath $Bound['CpuListPath'] -LifecyclePath $Bound['LifecyclePath'] -Now $now
    $folder = Resolve-W10OutputFolder -Path $Bound['OutputPath']
    $files = Save-W10Report -Report $report -Folder $folder -Now $now
    Write-W10Console -Report $report -Files $files
    if ($Bound['Open']) {
        try { Start-Process -FilePath $files.HtmlPath -ErrorAction Stop }
        catch { Write-Host 'Could not open the report automatically; open the HTML file above in a browser.' }
    }
    0
}

# ---------------------------------------------------------------------------------------------
# Entry point (skipped when the script is dot-sourced, e.g. by the Pester tests)
# ---------------------------------------------------------------------------------------------

if ($MyInvocation.InvocationName -ne '.') {
    try {
        $code = Invoke-W10Main -Bound $PSBoundParameters
        exit $code
    } catch {
        Write-Host ("Win10ExitReport failed: " + (Protect-W10Text $_.Exception.Message)) -ForegroundColor Red
        exit 1
    }
}
