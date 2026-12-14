#Requires -Version 5.1
<#
.SYNOPSIS
    Rebuilds data\win11-cpus.csv from Microsoft's published Windows 11 supported-processor lists.

.DESCRIPTION
    Downloads the Intel, AMD and Qualcomm "Windows 11 version <Version> supported processors"
    pages from Microsoft Learn (HTML text only, no binaries), reads every processor table, and
    writes a CSV snapshot with an "as of" date for Win10ExitReport.ps1.

    Understands both table layouts Microsoft has used:
      - 24H2 and later:  Manufacturer | Product Name | Series [| Exception]
      - 21H2 to 23H2:    Manufacturer | Brand | Model

    The existing file is replaced only if the download and parse succeed and the new list
    looks complete (at least -MinRows rows). Supports -WhatIf.

.PARAMETER Version
    Windows 11 version whose lists to download, e.g. 25H2 (default) or 24H2.

.PARAMETER OutPath
    Where to write the CSV. Default: ..\data\win11-cpus.csv relative to this script.

.PARAMETER MinRows
    Refuse to write a list with fewer rows than this (protects against page layout changes).

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Update-CpuList.ps1

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Update-CpuList.ps1 -Version 24H2 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidatePattern('^\d{2}H\d$')]
    [string]$Version = '25H2',

    [string]$OutPath,

    [ValidateRange(1, 10000)]
    [int]$MinRows = 40
)

$script:LearnBase = 'https://learn.microsoft.com/en-us/windows-hardware/design/minimum/supported/'

function Get-W10CpuListSource {
    <# Candidate URLs per vendor, newest naming first. Qualcomm also had an unversioned page. #>
    param([Parameter(Mandatory)] [string]$Version)
    $v = $Version.ToLowerInvariant()
    foreach ($vendor in 'intel', 'amd', 'qualcomm') {
        $uris = @("$($script:LearnBase)windows-11-$v-supported-$vendor-processors")
        if ($vendor -eq 'qualcomm') { $uris += "$($script:LearnBase)windows-11-supported-qualcomm-processors" }
        [pscustomobject]@{ Vendor = $vendor; Uris = $uris }
    }
}

function ConvertFrom-W10HtmlFragment {
    <# Tag-stripped, entity-decoded, whitespace-collapsed text without trademark symbols. #>
    param([AllowNull()] [string]$Html)
    if (-not $Html) { return '' }
    $t = $Html -replace '(?is)<br\s*/?>', ' ' -replace '(?is)<[^>]+>', ' '
    $t = [System.Net.WebUtility]::HtmlDecode($t)
    $t = $t -replace ('[' + [char]0x00AE + [char]0x2122 + [char]0x00A9 + [char]0x00A0 + ']'), ' '
    ($t -replace '\s+', ' ').Trim()
}

function ConvertFrom-W10CpuListHtml {
    <# Returns rows (Manufacturer, ProductName, Series, Exception) from every processor table in the page. #>
    param([Parameter(Mandatory)] [AllowEmptyString()] [string]$Html)
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($table in [regex]::Matches($Html, '(?is)<table\b[^>]*>(.*?)</table>')) {
        $trs = @([regex]::Matches($table.Groups[1].Value, '(?is)<tr\b[^>]*>(.*?)</tr>'))
        if ($trs.Count -lt 2) { continue }
        $cells = { param($tr) @([regex]::Matches($tr, '(?is)<t[hd]\b[^>]*>(.*?)</t[hd]>') | ForEach-Object { ConvertFrom-W10HtmlFragment $_.Groups[1].Value }) }
        $header = & $cells $trs[0].Groups[1].Value
        $col = @{ Manufacturer = -1; ProductName = -1; Series = -1; Exception = -1 }
        for ($i = 0; $i -lt $header.Count; $i++) {
            switch -regex ($header[$i]) {
                '^manufacturer$' { $col.Manufacturer = $i }
                '^(product name|brand)$' { $col.ProductName = $i }
                '^(series|model)$' { $col.Series = $i }
                '^exception' { $col.Exception = $i }
            }
        }
        if ($col.Manufacturer -lt 0 -or $col.Series -lt 0) { continue }
        for ($r = 1; $r -lt $trs.Count; $r++) {
            $c = & $cells $trs[$r].Groups[1].Value
            if ($c.Count -le $col.Series) { continue }
            $series = $c[$col.Series]
            $mfr = $c[$col.Manufacturer]
            if (-not $series -or -not $mfr) { continue }
            $rows.Add([pscustomobject][ordered]@{
                    Manufacturer = $mfr
                    ProductName  = if ($col.ProductName -ge 0 -and $c.Count -gt $col.ProductName) { $c[$col.ProductName] } else { '' }
                    Series       = $series
                    Exception    = if ($col.Exception -ge 0 -and $c.Count -gt $col.Exception) { $c[$col.Exception] } else { '' }
                })
        }
    }
    $rows.ToArray()
}

function ConvertTo-W10CpuCsvText {
    param([Parameter(Mandatory)] [object[]]$Rows, [Parameter(Mandatory)] [datetime]$AsOf, [string[]]$Sources = @(), [string]$Version = '')
    $unique = @($Rows | Sort-Object Manufacturer, ProductName, Series, Exception -Unique)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# Win10ExitReport CPU snapshot, built by tools\Update-CpuList.ps1')
    $lines.Add('# as_of: ' + $AsOf.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture))
    $lines.Add('# sample: false')
    $lines.Add('# windows_version: ' + $Version)
    $lines.Add('# source: ' + ($Sources -join ' ; '))
    $lines.Add('# Microsoft updates these lists at each Windows release; processors newer than the list may be missing.')
    foreach ($l in ($unique | Select-Object Manufacturer, ProductName, Series, Exception | ConvertTo-Csv -NoTypeInformation)) { $lines.Add($l) }
    ($lines -join "`r`n") + "`r`n"
}

function ConvertFrom-W10WebBytes {
    <# Decodes a response body: the charset the server names in Content-Type, else UTF-8.
       (Windows PowerShell 5.1 falls back to ISO-8859-1, which turns a trademark sign into garbage.) #>
    param([AllowNull()] [byte[]]$Bytes, [AllowNull()] [string]$ContentType)
    if (-not $Bytes -or $Bytes.Length -eq 0) { return '' }
    $encoding = New-Object System.Text.UTF8Encoding($false)
    if ($ContentType -match '(?i)charset\s*=\s*"?([A-Za-z0-9._:-]+)') {
        try { $encoding = [Text.Encoding]::GetEncoding($Matches[1]) } catch { }
    }
    $encoding.GetString($Bytes).TrimStart([char]0xFEFF)
}

function Test-W10GarbledText {
    <# True when text looks like UTF-8 that was decoded as ISO-8859-1 or Windows-1252,
       e.g. "Athlon" followed by A-circumflex and two more characters instead of a trademark sign. #>
    param([AllowNull()] [string]$Text)
    if (-not $Text) { return $false }
    $lead = '[' + [char]0x00C2 + '-' + [char]0x00F4 + ']'
    $trail = '[' + [char]0x0080 + '-' + [char]0x00BF + [char]0x20AC + [char]0x201E + ']'
    $Text -match ($lead + $trail)
}

function Get-W10WebText {
    <# Downloads a page as text with TLS 1.2 forced; restores the previous protocol setting. #>
    param([Parameter(Mandatory)] [string]$Uri)
    $previous = [Net.ServicePointManager]::SecurityProtocol
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $response = Invoke-WebRequest -Uri $Uri -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
        ConvertFrom-W10WebBytes -Bytes $response.RawContentStream.ToArray() -ContentType ([string]$response.Headers['Content-Type'])
    } finally {
        [Net.ServicePointManager]::SecurityProtocol = $previous
    }
}

function Invoke-W10CpuListUpdate {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$Version = '25H2',
        [string]$OutPath,
        [int]$MinRows = 40,
        [datetime]$Now = (Get-Date)
    )
    if (-not $OutPath) { $OutPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'data\win11-cpus.csv' }
    $all = New-Object System.Collections.Generic.List[object]
    $used = New-Object System.Collections.Generic.List[string]
    foreach ($src in Get-W10CpuListSource -Version $Version) {
        $got = $false
        $errors = @()
        foreach ($u in $src.Uris) {
            try {
                $html = Get-W10WebText -Uri $u
            } catch {
                $errors += "$u : $($_.Exception.Message)"
                continue
            }
            $rows = @(ConvertFrom-W10CpuListHtml -Html $html)
            if ($rows.Count -eq 0) { $errors += "$u : no processor table found"; continue }
            foreach ($r in $rows) { $all.Add($r) }
            $used.Add($u)
            Write-Host ("{0,-8} {1,4} rows  {2}" -f $src.Vendor, $rows.Count, $u)
            $got = $true
            break
        }
        if (-not $got) { throw "Could not read the $($src.Vendor) list. $($errors -join ' | ')" }
    }
    if ($all.Count -lt $MinRows) {
        throw "Only $($all.Count) rows were found (expected at least $MinRows). The page layout may have changed; the existing list was not touched."
    }
    $text = ConvertTo-W10CpuCsvText -Rows $all.ToArray() -AsOf $Now -Sources $used.ToArray() -Version $Version
    if (Test-W10GarbledText $text) {
        throw 'The downloaded text looks garbled (decoded with the wrong character set); the existing list was not touched.'
    }

    # Check the new list loads and compiles with the main script before replacing anything.
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('win11-cpus-' + [guid]::NewGuid().ToString('N') + '.csv')
    [IO.File]::WriteAllText($tmp, $text, (New-Object System.Text.UTF8Encoding($false)))
    try {
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'Win10ExitReport.ps1')
        $check = Import-W10CpuList -Path $tmp
        $skipped = @($check.Rows).Count - @($check.Rules).Count
        if (@($check.Rules).Count -lt $MinRows) { throw "Only $(@($check.Rules).Count) rows could be used by the matcher; the existing list was not touched." }
        if ($skipped -gt 0) { Write-Warning "$skipped row(s) use a naming pattern the matcher does not understand and will be ignored." }
        if ($PSCmdlet.ShouldProcess($OutPath, "Write $(@($check.Rows).Count) processor rows (as of $($Now.ToString('yyyy-MM-dd')))")) {
            $dir = Split-Path -Parent $OutPath
            if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
            Copy-Item -LiteralPath $tmp -Destination $OutPath -Force
            Write-Host "Saved $OutPath"
        }
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
    [pscustomobject]@{ Rows = $all.Count; Sources = $used.ToArray(); OutPath = $OutPath }
}

if ($MyInvocation.InvocationName -ne '.') {
    try {
        [void](Invoke-W10CpuListUpdate -Version $Version -OutPath $OutPath -MinRows $MinRows -WhatIf:$WhatIfPreference)
        exit 0
    } catch {
        Write-Host ("Update-CpuList failed: " + $_.Exception.Message) -ForegroundColor Red
        exit 1
    }
}
