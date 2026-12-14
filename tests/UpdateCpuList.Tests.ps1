#Requires -Version 5.1
# tools\Update-CpuList.ps1: parsing (fake HTML fixtures) and the update flow with web requests mocked.
# The tool is dot-sourced, which defines its functions without downloading anything.

BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    . (Join-Path $Repo 'tools\Update-CpuList.ps1')
    . (Join-Path $Repo 'Win10ExitReport.ps1')
    $script:Fx = Join-Path $PSScriptRoot 'fixtures'
    function Get-Fixture([string]$Name) { Get-Content -LiteralPath (Join-Path $script:Fx $Name) -Raw }
}

Describe 'ConvertFrom-W10CpuListHtml' {
    It 'reads a series-level table, ignoring other tables and empty rows' {
        $rows = ConvertFrom-W10CpuListHtml -Html (Get-Fixture 'cpu-list-intel.html')
        $rows.Count | Should -Be 5
        $rows[0].Manufacturer | Should -Be 'Intel'
        $rows[0].ProductName | Should -Be 'Intel Core'
        $rows[0].Series | Should -Be '8th Generation Core i7 Processors'
        $rows[1].ProductName | Should -Be 'Intel Core Ultra'
    }
    It 'decodes entities, strips trademark symbols and joins wrapped text' {
        $rows = ConvertFrom-W10CpuListHtml -Html (Get-Fixture 'cpu-list-intel.html')
        ($rows | Where-Object Series -like 'Celeron*').Series | Should -Be 'Celeron G4000 Series'
        ($rows.ProductName -join ' ') | Should -Not -Match ('[' + [char]0x00AE + [char]0x2122 + ']')
    }
    It 'reads the AMD Exception column' {
        $rows = ConvertFrom-W10CpuListHtml -Html (Get-Fixture 'cpu-list-amd.html')
        $rows.Count | Should -Be 4
        ($rows | Where-Object Series -eq '3000 Series').Exception | Should -Be 'G & GE'
        ($rows | Where-Object ProductName -like '*Threadripper*').ProductName | Should -Be 'Ryzen Threadripper PRO'
    }
    It 'maps the legacy Brand/Model layout' {
        $rows = ConvertFrom-W10CpuListHtml -Html (Get-Fixture 'cpu-list-legacy.html')
        $rows.Count | Should -Be 2
        $rows[0].ProductName | Should -Be 'Core i7'
        $rows[0].Series | Should -Be 'i7-8700'
        $rows[1].Manufacturer | Should -Be 'AMD'
    }
    It 'returns nothing for a page without a processor table' {
        @(ConvertFrom-W10CpuListHtml -Html '<html><body><table><tr><th>Name</th></tr><tr><td>x</td></tr></table></body></html>').Count | Should -Be 0
    }
}

Describe 'ConvertTo-W10CpuCsvText' {
    It 'writes metadata headers that the main script reads, and round-trips' {
        $rows = @(ConvertFrom-W10CpuListHtml -Html (Get-Fixture 'cpu-list-intel.html')) + @(ConvertFrom-W10CpuListHtml -Html (Get-Fixture 'cpu-list-amd.html'))
        $text = ConvertTo-W10CpuCsvText -Rows $rows -AsOf ([datetime]'2026-12-14') -Sources @('https://example.com/x') -Version '99H9'
        $text | Should -Match '# as_of: 2026-12-14'
        $text | Should -Match '# sample: false'
        $path = Join-Path $TestDrive 'roundtrip.csv'
        [IO.File]::WriteAllText($path, $text)
        $list = Import-W10CpuList -Path $path
        $list.IsSample | Should -BeFalse
        $list.AsOf | Should -Be ([datetime]'2026-12-14')
        @($list.Rows).Count | Should -Be 9
        @($list.Rules).Count | Should -Be 9
        (Find-W10CpuMatch -Name 'AMD Ryzen 5 3400G with Radeon Vega Graphics' -Manufacturer 'AuthenticAMD' -Rules $list.Rules).Status | Should -Be 'Excluded'
        (Find-W10CpuMatch -Name 'Intel(R) Core(TM) i7-8700 CPU @ 3.20GHz' -Manufacturer 'GenuineIntel' -Rules $list.Rules).Status | Should -Be 'Supported'
    }
    It 'removes duplicate rows' {
        $r = [pscustomobject]@{ Manufacturer = 'Intel'; ProductName = 'Intel Core'; Series = 'X Series'; Exception = '' }
        $text = ConvertTo-W10CpuCsvText -Rows @($r, $r) -AsOf ([datetime]'2026-12-14')
        @($text -split "`r`n" | Where-Object { $_ -match 'X Series' }).Count | Should -Be 1
    }
}

Describe 'Invoke-W10CpuListUpdate (downloads mocked)' {
    BeforeEach {
        $script:Out = Join-Path $TestDrive ('out-' + [guid]::NewGuid().ToString('N') + '\win11-cpus.csv')
        Mock Write-Host { }
        Mock Get-W10WebText { throw "Unexpected URL $Uri" }
        Mock Get-W10WebText -ParameterFilter { $Uri -like '*-99h9-supported-intel-processors' } -MockWith { Get-Fixture 'cpu-list-intel.html' }
        Mock Get-W10WebText -ParameterFilter { $Uri -like '*-99h9-supported-amd-processors' } -MockWith { Get-Fixture 'cpu-list-amd.html' }
        Mock Get-W10WebText -ParameterFilter { $Uri -like '*-99h9-supported-qualcomm-processors' } -MockWith { Get-Fixture 'cpu-list-qualcomm.html' }
    }
    It 'downloads all three vendors and writes a usable snapshot' {
        $r = Invoke-W10CpuListUpdate -Version '99H9' -OutPath $Out -MinRows 5 -Now ([datetime]'2026-12-14')
        $r.Rows | Should -Be 10
        $r.Sources.Count | Should -Be 3
        $list = Import-W10CpuList -Path $Out
        $list.IsSample | Should -BeFalse
        @($list.Rules).Count | Should -Be 10
        (Get-Content -LiteralPath $Out -Raw) | Should -Match 'learn\.microsoft\.com/en-us/windows-hardware/design/minimum/supported/windows-11-99h9-supported-intel-processors'
    }
    It 'falls back to the unversioned Qualcomm page' {
        Mock Get-W10WebText -ParameterFilter { $Uri -like '*-99h9-supported-qualcomm-processors' } -MockWith { throw 'The remote server returned an error: (404) Not Found.' }
        Mock Get-W10WebText -ParameterFilter { $Uri -like '*/windows-11-supported-qualcomm-processors' } -MockWith { Get-Fixture 'cpu-list-qualcomm.html' }
        $r = Invoke-W10CpuListUpdate -Version '99H9' -OutPath $Out -MinRows 5
        $r.Sources[2] | Should -Match 'windows-11-supported-qualcomm-processors$'
    }
    It '-WhatIf writes nothing' {
        [void](Invoke-W10CpuListUpdate -Version '99H9' -OutPath $Out -MinRows 5 -WhatIf)
        Test-Path -LiteralPath $Out | Should -BeFalse
    }
    It 'refuses a suspiciously short list and leaves the old file alone' {
        [void](New-Item -ItemType Directory -Path (Split-Path -Parent $Out) -Force)
        Set-Content -LiteralPath $Out -Value 'OLD'
        { Invoke-W10CpuListUpdate -Version '99H9' -OutPath $Out -MinRows 500 } | Should -Throw '*Only 10 rows*'
        (Get-Content -LiteralPath $Out -Raw).Trim() | Should -Be 'OLD'
    }
    It 'fails clearly when a vendor page is unreachable' {
        Mock Get-W10WebText -ParameterFilter { $Uri -like '*-99h9-supported-amd-processors' } -MockWith { throw 'Unable to connect' }
        { Invoke-W10CpuListUpdate -Version '99H9' -OutPath $Out -MinRows 5 } | Should -Throw '*Could not read the amd list*'
        Test-Path -LiteralPath $Out | Should -BeFalse
    }
    It 'fails clearly when a page has no processor table' {
        Mock Get-W10WebText -ParameterFilter { $Uri -like '*-99h9-supported-intel-processors' } -MockWith { '<html><body>moved</body></html>' }
        { Invoke-W10CpuListUpdate -Version '99H9' -OutPath $Out -MinRows 5 } | Should -Throw '*no processor table found*'
    }
    It 'refuses a page decoded with the wrong character set and leaves the old file alone' {
        # "Ryzen" + the three characters a UTF-8 trademark sign becomes when read as ISO-8859-1.
        Mock Get-W10WebText -ParameterFilter { $Uri -like '*-99h9-supported-amd-processors' } -MockWith {
            (Get-Fixture 'cpu-list-amd.html') -replace 'Ryzen', ('Ryzen' + [char]0x00E2 + [char]0x0084 + [char]0x00A2)
        }
        [void](New-Item -ItemType Directory -Path (Split-Path -Parent $Out) -Force)
        Set-Content -LiteralPath $Out -Value 'OLD'
        { Invoke-W10CpuListUpdate -Version '99H9' -OutPath $Out -MinRows 5 } | Should -Throw '*wrong character set*'
        (Get-Content -LiteralPath $Out -Raw).Trim() | Should -Be 'OLD'
    }
}

Describe 'ConvertFrom-W10WebBytes' {
    BeforeAll {
        $script:Tm = [string][char]0x2122
        $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    }
    It 'decodes UTF-8 when the server names no charset' {
        ConvertFrom-W10WebBytes -Bytes $Utf8.GetBytes("Athlon$Tm") -ContentType 'text/html' | Should -BeExactly "Athlon$Tm"
    }
    It 'uses the charset the server names' {
        ConvertFrom-W10WebBytes -Bytes ([byte[]](0x41, 0xAE)) -ContentType 'text/html; charset=ISO-8859-1' | Should -BeExactly ('A' + [char]0x00AE)
    }
    It 'falls back to UTF-8 for an unknown charset and drops a byte-order mark' {
        $bytes = [byte[]](@(0xEF, 0xBB, 0xBF) + $Utf8.GetBytes("x$Tm"))
        ConvertFrom-W10WebBytes -Bytes $bytes -ContentType 'text/html; charset=no-such-charset' | Should -BeExactly "x$Tm"
    }
    It 'returns an empty string for an empty body' {
        ConvertFrom-W10WebBytes -Bytes ([byte[]]@()) -ContentType $null | Should -BeExactly ''
    }
}

Describe 'Test-W10GarbledText' {
    It 'spots UTF-8 that was read as ISO-8859-1 or Windows-1252' {
        Test-W10GarbledText ('Athlon' + [char]0x00E2 + [char]0x0084 + [char]0x00A2) | Should -BeTrue
        Test-W10GarbledText ('Core' + [char]0x00C2 + [char]0x00AE) | Should -BeTrue
        Test-W10GarbledText ('it' + [char]0x00E2 + [char]0x20AC + [char]0x2122 + 's') | Should -BeTrue
    }
    It 'accepts clean text, real symbols included' {
        Test-W10GarbledText ('Athlon' + [char]0x2122 + ' Core' + [char]0x00AE + ' Caf' + [char]0x00E9) | Should -BeFalse
        Test-W10GarbledText '' | Should -BeFalse
    }
    It 'the shipped data file is not garbled' {
        $path = Join-Path $script:Repo 'data\win11-cpus.csv'
        Test-W10GarbledText ([IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)) | Should -BeFalse -Because 'a garbled trademark sign means the Microsoft page was decoded with the wrong character set'
    }
}

Describe 'Get-W10WebText' {
    BeforeAll {
        function New-FakeResponse([string]$Body, [string]$ContentType = 'text/html') {
            $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($Body)
            [pscustomobject]@{
                Content          = 'what Windows PowerShell decoded'
                RawContentStream = [IO.MemoryStream]::new($bytes)
                Headers          = @{ 'Content-Type' = $ContentType }
            }
        }
    }
    It 'forces TLS 1.2 during the request and restores the previous setting' {
        $before = [Net.ServicePointManager]::SecurityProtocol
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls11
            Mock Invoke-WebRequest { New-FakeResponse "proto=$([Net.ServicePointManager]::SecurityProtocol)" }
            Get-W10WebText -Uri 'https://example.com/' | Should -Be 'proto=Tls12'
            [Net.ServicePointManager]::SecurityProtocol | Should -Be ([Net.SecurityProtocolType]::Tls11)
            Should -Invoke Invoke-WebRequest -Exactly -Times 1 -ParameterFilter { $UseBasicParsing }
        } finally {
            [Net.ServicePointManager]::SecurityProtocol = $before
        }
    }
    It 'decodes the raw body itself instead of trusting Windows PowerShell' {
        Mock Invoke-WebRequest { New-FakeResponse ('<td>Athlon' + [char]0x2122 + '</td>') }
        Get-W10WebText -Uri 'https://example.com/' | Should -BeExactly ('<td>Athlon' + [char]0x2122 + '</td>')
    }
}

Describe 'Get-W10CpuListSource' {
    It 'builds Microsoft Learn URLs for the version' {
        $s = @(Get-W10CpuListSource -Version '25H2')
        $s.Vendor | Should -Be @('intel', 'amd', 'qualcomm')
        $s[0].Uris[0] | Should -Be 'https://learn.microsoft.com/en-us/windows-hardware/design/minimum/supported/windows-11-25h2-supported-intel-processors'
        $s[2].Uris.Count | Should -Be 2
    }
}
