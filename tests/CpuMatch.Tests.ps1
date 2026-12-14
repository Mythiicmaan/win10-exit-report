#Requires -Version 5.1
# CPU snapshot loading and name matching (series-level and legacy per-model lists).

BeforeAll {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'Win10ExitReport.ps1')
    $script:Fixture = Join-Path $PSScriptRoot 'fixtures\win11-cpus.fixture.csv'
    $script:Legacy = Join-Path $PSScriptRoot 'fixtures\win11-cpus.legacy.csv'
    $script:List = Import-W10CpuList -Path $Fixture
}

Describe 'Import-W10CpuList' {
    It 'reads header metadata and rows' {
        $List.Exists | Should -BeTrue
        $List.IsSample | Should -BeFalse
        $List.AsOf | Should -Be ([datetime]'2026-02-11')
        $List.Rows.Count | Should -Be 31
        $List.Rules.Count | Should -Be 31
    }

    It 'reads a file marked as sample data' {
        $sample = Import-W10CpuList -Path (Join-Path $PSScriptRoot 'fixtures\win11-cpus.sample.csv')
        $sample.IsSample | Should -BeTrue
        $sample.Rows.Count | Should -Be 3
    }

    It 'the shipped data file is either the marked sample or a dated, usable snapshot' {
        # Passes before and after tools\Update-CpuList.ps1 replaces the fake sample.
        $shipped = Import-W10CpuList -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'data\win11-cpus.csv')
        $shipped.Exists | Should -BeTrue
        $shipped.AsOf | Should -Not -BeNullOrEmpty
        if (-not $shipped.IsSample) {
            @($shipped.Rules).Count | Should -BeGreaterThan 39
            @($shipped.Rules).Count | Should -BeGreaterOrEqual ([math]::Floor(@($shipped.Rows).Count * 0.9)) -Because 'nearly every row of a real snapshot should compile into a matching rule (a drop means Microsoft changed its naming)'
        }
    }

    It 'reports a missing file without throwing' {
        $missing = Import-W10CpuList -Path (Join-Path $TestDrive 'nope.csv')
        $missing.Exists | Should -BeFalse
        $missing.Rules.Count | Should -Be 0
    }
}

Describe 'ConvertTo-W10CpuRule' {
    It 'compiles an Intel generation row' {
        $r = ConvertTo-W10CpuRule ([pscustomobject]@{ Manufacturer = 'Intel'; ProductName = 'Intel Core'; Series = 'Core i7 processors (14th Generation)'; Exception = '' })
        $r.Kind | Should -Be 'IntelCoreGen'
        $r.Tier | Should -Be 'i7'
        $r.Gen | Should -Be 14
    }

    It 'strips trademark symbols from product names' {
        $prod = 'Intel' + [char]0x00AE + ' Core' + [char]0x2122
        $r = ConvertTo-W10CpuRule ([pscustomobject]@{ Manufacturer = 'Intel'; ProductName = $prod; Series = '9th Generation Core i3 Processors'; Exception = '' })
        $r.Required | Should -Be @('core')
        $r.Label | Should -Not -Match ([string][char]0x00AE)
    }

    It 'turns zeros in a series number into wildcards' {
        $r = ConvertTo-W10CpuRule ([pscustomobject]@{ Manufacturer = 'Intel'; ProductName = 'Intel Xeon'; Series = 'Xeon W-2400 Series'; Exception = '' })
        $r.Kind | Should -Be 'Series'
        'w-2445' | Should -Match $r.Pattern
        'w-2545' | Should -Not -Match $r.Pattern
    }

    It 'reads "All except U Series" as an allow-list' {
        $r = ConvertTo-W10CpuRule ([pscustomobject]@{ Manufacturer = 'AMD'; ProductName = 'Athlon'; Series = '7000 Series'; Exception = 'All except U Series' })
        $r.AllowedSuffixes | Should -Be @('u')
    }

    It 'reads "G & GE" as excluded suffixes' {
        $r = ConvertTo-W10CpuRule ([pscustomobject]@{ Manufacturer = 'AMD'; ProductName = 'Ryzen'; Series = '3000 Series'; Exception = 'G & GE' })
        $r.ExcludedSuffixes | Should -Be @('g', 'ge')
    }

    It 'ignores rows from unknown manufacturers' {
        ConvertTo-W10CpuRule ([pscustomobject]@{ Manufacturer = 'VIA'; ProductName = 'Nano'; Series = 'X Series'; Exception = '' }) | Should -BeNullOrEmpty
    }
}

Describe 'Find-W10CpuMatch (series-level list)' {
    It '<Name> -> <Expected>' -ForEach @(
        @{ Name = 'Intel(R) Core(TM) i7-8700 CPU @ 3.20GHz'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Core(TM) i5-8250U CPU @ 1.60GHz'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Core(TM) m3-8100Y CPU @ 1.10GHz'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Core(TM) i5-1135G7 @ 2.40GHz'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Core(TM) i9-14900K'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Core(TM) i7-7700 CPU @ 3.60GHz'; Mfr = 'GenuineIntel'; Expected = 'NotListed' }
        @{ Name = 'Intel(R) Core(TM) i7-920 CPU @ 2.67GHz'; Mfr = 'GenuineIntel'; Expected = 'NotListed' }
        @{ Name = 'Intel(R) Core(TM) i7-15700K'; Mfr = 'GenuineIntel'; Expected = 'LikelySupported' }
        @{ Name = 'Intel(R) Core(TM) i3-N305'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Core(TM) 7 150U'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Core(TM) Ultra 7 155H'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Core(TM) Ultra 9 285K'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Core(TM) Ultra 7 365'; Mfr = 'GenuineIntel'; Expected = 'LikelySupported' }
        @{ Name = 'Intel(R) Celeron(R) CPU G4900 @ 3.10GHz'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Celeron(R) CPU N3060 @ 1.60GHz'; Mfr = 'GenuineIntel'; Expected = 'NotListed' }
        @{ Name = 'Intel(R) Celeron(R) 3867U CPU @ 1.80GHz'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Pentium(R) Gold 4415U CPU @ 2.30GHz'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Pentium(R) Gold 4425Y CPU @ 1.70GHz'; Mfr = 'GenuineIntel'; Expected = 'NotListed' }
        @{ Name = 'Intel(R) Pentium(R) 6805 @ 1.10GHz'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) N100'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Xeon(R) W-2445'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Xeon(R) W-2145 CPU @ 3.70GHz'; Mfr = 'GenuineIntel'; Expected = 'NotListed' }
        @{ Name = 'Intel(R) Xeon(R) W-10855M CPU @ 2.80GHz'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Xeon(R) Gold 6248R CPU @ 3.00GHz'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Xeon(R) Gold 6148 CPU @ 2.40GHz'; Mfr = 'GenuineIntel'; Expected = 'NotListed' }
        @{ Name = 'Intel(R) Atom(TM) x7425E'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Atom(TM) x5-Z8350 CPU @ 1.44GHz'; Mfr = 'GenuineIntel'; Expected = 'NotListed' }
        @{ Name = 'AMD Ryzen 5 3600 6-Core Processor'; Mfr = 'AuthenticAMD'; Expected = 'Supported' }
        @{ Name = 'AMD Ryzen 5 3400G with Radeon Vega Graphics'; Mfr = 'AuthenticAMD'; Expected = 'Excluded' }
        @{ Name = 'AMD Ryzen 5 1600 Six-Core Processor'; Mfr = 'AuthenticAMD'; Expected = 'NotListed' }
        @{ Name = 'AMD Ryzen 7 5800H with Radeon Graphics'; Mfr = 'AuthenticAMD'; Expected = 'Supported' }
        @{ Name = 'AMD Ryzen 7 PRO 4750U with Radeon Graphics'; Mfr = 'AuthenticAMD'; Expected = 'Supported' }
        @{ Name = 'AMD Ryzen 5 4600H with Radeon Graphics'; Mfr = 'AuthenticAMD'; Expected = 'NotListed' }
        @{ Name = 'AMD Ryzen AI 9 HX 370 w/ Radeon 890M'; Mfr = 'AuthenticAMD'; Expected = 'Supported' }
        @{ Name = 'AMD Ryzen Threadripper PRO 3995WX 64-Cores'; Mfr = 'AuthenticAMD'; Expected = 'Supported' }
        @{ Name = 'AMD Athlon Silver 7120U'; Mfr = 'AuthenticAMD'; Expected = 'Supported' }
        @{ Name = 'AMD Ryzen Z1 Extreme'; Mfr = 'AuthenticAMD'; Expected = 'Supported' }
        @{ Name = 'AMD Ryzen AI Z2 Extreme'; Mfr = 'AuthenticAMD'; Expected = 'Supported' }
        @{ Name = 'AMD Ryzen 9 9950X 16-Core Processor'; Mfr = 'AuthenticAMD'; Expected = 'Supported' }
        @{ Name = 'Snapdragon(R) X Elite - X1E78100 - Qualcomm(R) Oryon(TM) CPU'; Mfr = 'Qualcomm Technologies Inc'; Expected = 'Supported' }
        @{ Name = 'Snapdragon (TM) 7c @ 2.40 GHz'; Mfr = 'Qualcomm Technologies Inc'; Expected = 'NotListed' }
        @{ Name = 'VIA Nano X2 L4350'; Mfr = 'CentaurHauls'; Expected = 'Unknown' }
    ) {
        (Find-W10CpuMatch -Name $Name -Manufacturer $Mfr -Rules $List.Rules).Status | Should -Be $Expected
    }

    It 'reports a Ryzen newer than the newest listed family as likely supported' {
        $rules = @(ConvertTo-W10CpuRule ([pscustomobject]@{ Manufacturer = 'AMD'; ProductName = 'Ryzen'; Series = '5000 Series'; Exception = '' }))
        (Find-W10CpuMatch -Name 'AMD Ryzen 5 7600X 6-Core Processor' -Manufacturer 'AuthenticAMD' -Rules $rules).Status | Should -Be 'LikelySupported'
    }

    It 'names the matching series' {
        (Find-W10CpuMatch -Name 'Intel(R) Core(TM) i7-8700 CPU @ 3.20GHz' -Manufacturer 'GenuineIntel' -Rules $List.Rules).Rule | Should -Be 'Intel Core 8th Generation Core i7 Processors'
    }
}

Describe 'Find-W10CpuMatch (legacy per-model list)' {
    BeforeAll { $script:LegacyList = Import-W10CpuList -Path $Legacy }

    It '<Name> -> <Expected>' -ForEach @(
        @{ Name = 'Intel(R) Core(TM) i7-8700 CPU @ 3.20GHz'; Mfr = 'GenuineIntel'; Expected = 'Supported' }
        @{ Name = 'Intel(R) Core(TM) i7-8700K CPU @ 3.70GHz'; Mfr = 'GenuineIntel'; Expected = 'NotListed' }
        @{ Name = 'AMD Ryzen 5 3600 6-Core Processor'; Mfr = 'AuthenticAMD'; Expected = 'Supported' }
        @{ Name = 'AMD Ryzen 5 3600X 6-Core Processor'; Mfr = 'AuthenticAMD'; Expected = 'NotListed' }
    ) {
        (Find-W10CpuMatch -Name $Name -Manufacturer $Mfr -Rules $LegacyList.Rules).Status | Should -Be $Expected
    }
}
