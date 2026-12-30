# What the policy checks cost as a codebase grows: one timing test, in a file of its own.
#
# Apart from tests/Policy.Tests.ps1 because that is the covering suite of src/Policy.ps1, and every
# mutant of the file runs it again. This test took most of its time, and a timing test that fails on a
# busy machine reads as a killed mutant, which can hide a surviving one. The self config therefore does
# not list this file; the ordinary test run executes it.

BeforeAll {
    $script:PathCmp = $IsLinux ? [System.StringComparison]::Ordinal : [System.StringComparison]::OrdinalIgnoreCase
    $src = Join-Path (Split-Path -Parent $PSScriptRoot) 'src'
    foreach ($f in Get-ChildItem $src -Filter *.ps1 -Recurse) { . $f.FullName }

    function script:Unit {
        param([string]$File, [string]$Name)
        return [pscustomobject]@{ File = $File; Unit = $Name; Line = 1; Cyclomatic = 20; Cognitive = 30 }
    }
    function script:Entry {
        param([string]$File, [string]$Name)
        return [pscustomobject]@{ file = $File; unit = $Name; cyclomatic = 20; cognitive = 30 }
    }
}

Describe 'Policy checks over many entries' {
    It 'takes time that does not grow with the number of units per entry' {
        # A RATIO rather than a time limit, so the machine's speed cancels out, and a ratio of the
        # PER-ENTRY cost: ten times the units, the same entries. A per-entry search reads ~18x
        # (planted and measured); the lookup reads 1.0-1.3x. 3 sits between the two.
        #
        # It read 3.0 on a Linux CI runner for correct code, as the plain ratio of two run times,
        # and two things in the fixture were adding to it -- both easy to reintroduce:
        #  - The entries named units 0..1999, so at the small size nine in ten MISSED and returned
        #    early. Every entry now names a unit present at both sizes, so each does the same work.
        #  - The lookup is built once per call, which is linear in units and correct. Each size is
        #    also timed with no entries and that subtracted, leaving only what each entry costs.
        #
        # The FASTEST of three runs of each, interleaved. Noise on a shared runner only ever adds
        # time, so the minimum is the closest reading of what the code costs.
        $entries = foreach ($i in 0..1999) { $j = $i % 220; Entry -File "src/F$($j % 200).ps1" -Name "Invoke-U$j" }
        $accept = foreach ($i in 0..1999) { $j = $i % 220; @{ File = "src/F$($j % 200).ps1"; Unit = "Invoke-U$j"; Reason = 'r' } }
        $small = foreach ($i in 0..219) { Unit -File "src/F$($i % 200).ps1" -Name "Invoke-U$i" }
        # The extra units go IN FRONT of the named ones: appended, a search that stops at its
        # match never reaches them, and a planted per-entry search passed this test.
        $large = @(foreach ($i in 0..1979) { Unit -File "src/F$($i % 200).ps1" -Name "Invoke-X$i" }) + $small
        # A stopwatch rather than Measure-Command: the analyzer cannot see a parameter used
        # inside a nested script block, and reports it unused.
        $time = {
            param($Unit, $Entry, $Accepted)
            $clock = [System.Diagnostics.Stopwatch]::StartNew()
            $null = $Entry | Get-PSCxBaselineFault -PathComparison $script:PathCmp -Unit $Unit -Accept @() -MaxCyclomatic 15 -MaxCognitive 15
            $null = $Accepted | Get-PSCxAcceptanceFault -PathComparison $script:PathCmp -Unit $Unit -MaxCyclomatic 15 -MaxCognitive 15
            return $clock.Elapsed.TotalMilliseconds
        }
        $null = & $time $small $entries $accept  # warm-up, so neither side pays for compilation
        $ms = @{ LargeAll = [double]::MaxValue; LargeNone = [double]::MaxValue; SmallAll = [double]::MaxValue; SmallNone = [double]::MaxValue }
        foreach ($round in 1..3) {
            $ms.LargeAll = [Math]::Min($ms.LargeAll, (& $time $large $entries $accept))
            $ms.LargeNone = [Math]::Min($ms.LargeNone, (& $time $large @() @()))
            $ms.SmallAll = [Math]::Min($ms.SmallAll, (& $time $small $entries $accept))
            $ms.SmallNone = [Math]::Min($ms.SmallNone, (& $time $small @() @()))
        }
        ($ms.LargeAll - $ms.LargeNone) / ($ms.SmallAll - $ms.SmallNone) | Should-BeLessThan 3
    }
}
