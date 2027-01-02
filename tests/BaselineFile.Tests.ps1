# Reading, refusing and writing the baseline file.
#
# The COVERING SUITE for src/BaselineFile.ps1, and cheap on purpose. Nothing here measures a
# script: a unit record is an ordinary object and a baseline is a small JSON file, so the whole
# file runs in about a second. That is the entire reason these two functions live apart from
# Measure-PSComplexity.ps1 -- against its 18-second measuring suite, their 28 mutants cost about
# eight minutes of every gate run to prove things that need no measurement at all.
#
# The end-to-end proofs are in tests/Measure.Tests.ps1, driving the same code through
# Test-PSComplexity -BaselineFile. Covering a function is not covering its application, and
# neither the coverage gate nor the mutation gate can tell the difference.

BeforeAll {
    # The comparison a real run makes on this platform's usual file system. Tests about case
    # pass both values explicitly instead (#151).
    $script:PathCmp = $IsLinux ? [System.StringComparison]::Ordinal : [System.StringComparison]::OrdinalIgnoreCase
    $src = Join-Path (Split-Path -Parent $PSScriptRoot) 'src'
    # Every src file, discovered rather than listed. A hand-kept list here is a second copy
    # of the one in PSComplexity.psm1, and this is the copy that goes stale -- a file
    # missing from it fails with 'term not recognized' in whichever test happens to call
    # into it, which reads as a broken test rather than an unloaded file. Order does not
    # matter: every cross-file reference sits in a function body and resolves at call time.
    foreach ($f in Get-ChildItem $src -Filter *.ps1 -Recurse) { . $f.FullName }

    $script:blWork = Join-Path ([System.IO.Path]::GetTempPath()) "cxblfile-$([System.Guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $script:blWork -Force | Out-Null

    function script:Unit {
        param([string]$File = 'src/A.ps1', [string]$Name = 'Invoke-Thing', [int]$Cyc = 20, [int]$Cog = 30)
        return [pscustomobject]@{ File = $File; Unit = $Name; Line = 1; Cyclomatic = $Cyc; Cognitive = $Cog }
    }
    function script:Baseline {
        param($Units = @(), [int]$Schema = 1, [int]$Metric = 1)
        $p = Join-Path $script:blWork "bl-$([System.Guid]::NewGuid().ToString('N')).json"
        [pscustomobject]@{ schemaVersion = $Schema; metricVersion = $Metric; generatedAt = '2026-01-01T00:00:00Z'; units = @($Units) } |
            ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $p -Encoding utf8
        return $p
    }
    function script:Entry {
        param([string]$File = 'src/A.ps1', [string]$Name = 'Invoke-Thing', [int]$Cyc = 20, [int]$Cog = 30)
        return [pscustomobject]@{ file = $File; unit = $Name; cyclomatic = $Cyc; cognitive = $Cog }
    }
    function script:NewPath { return Join-Path $script:blWork "out-$([System.Guid]::NewGuid().ToString('N')).json" }
}

AfterAll { Remove-Item $script:blWork -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Get-PSCxBaselineState' {
    It 'is an empty MAP when no baseline was asked for, not a null' {
        # The type is the claim, not just the count: $null.Count is also 0, so a count assertion
        # alone passes against a null return -- and that mutant survived until this line existed.
        # It matters because the result is handed to a [hashtable] parameter that rejects null,
        # so a null here fails the ordinary no-baseline run rather than this test.
        $m = Get-PSCxBaselineState -PathComparison $script:PathCmp -Path '' -Unit @(Unit) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1
        ($m -is [hashtable]) | Should-BeTrue
        $m.Count | Should-Be 0
    }

    It 'returns a lookup over a baseline that describes the run' {
        $p = Baseline -Units @(Entry)
        $m = Get-PSCxBaselineState -PathComparison $script:PathCmp -Path $p -Unit @(Unit) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1
        $m.Count | Should-Be 1
    }

    It 'names the file and the reason when the document cannot be compared' {
        # Asserted past the last concatenation. Break the `+` and PowerShell raises a conversion
        # error quoting its left operand, which contains every earlier phrase -- so an assertion
        # on one of those matches the very failure it exists to detect.
        $p = Baseline -Units @() -Metric 99
        { Get-PSCxBaselineState -PathComparison $script:PathCmp -Path $p -Unit @(Unit) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 } |
            Should-Throw -ExceptionMessage '*Cannot use the baseline*metric version 99*review the diff*'
    }

    It 'throws rather than failing the gate when an entry stops describing the run' {
        # A stale entry is a fault in the policy, not a complaint about the code. Returned as a
        # failing gate it would send somebody to refactor a unit that is fine.
        $p = Baseline -Units @(Entry -Name 'Ghost')
        { Get-PSCxBaselineState -PathComparison $script:PathCmp -Path $p -Unit @(Unit) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 } |
            Should-Throw -ExceptionMessage '*no such unit was measured*ageing quietly*'
    }

    It 'reports every fault at once, not just the first' {
        # Fixing a stale baseline should cost one round trip rather than one per entry.
        $p = Baseline -Units @((Entry -Name 'Ghost'), (Entry -Name 'Phantom'))
        { Get-PSCxBaselineState -PathComparison $script:PathCmp -Path $p -Unit @(Unit) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 } |
            Should-Throw -ExceptionMessage '*Ghost*Phantom*'
        # And one apart from the next: a separator is only observable with two of them.
        { Get-PSCxBaselineState -PathComparison $script:PathCmp -Path $p -Unit @(Unit) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 } |
            Should-Throw -ExceptionMessage '*Ghost is recorded*being gated; src/*Phantom is recorded*'
    }

    It 'checks only the entries for files a filtered run read, and every entry otherwise (#203)' {
        $p = Baseline -Units @((Entry), (Entry -File 'src/Unread.ps1' -Name 'Elsewhere'))
        $m = Get-PSCxBaselineState -PathComparison $script:PathCmp -Path $p -Unit @(Unit) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 -Filtered $true
        $m.Count | Should-Be 1
        { Get-PSCxBaselineState -PathComparison $script:PathCmp -Path $p -Unit @(Unit) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 } |
            Should-Throw -ExceptionMessage '*Elsewhere is recorded but no such unit was measured*'
        # A unit gone from a file it did read is still a fault.
        $q = Baseline -Units @((Entry), (Entry -Name 'Ghost'))
        { Get-PSCxBaselineState -PathComparison $script:PathCmp -Path $q -Unit @(Unit) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 -Filtered $true } |
            Should-Throw -ExceptionMessage '*Ghost is recorded but no such unit was measured*'
    }

    It 'accepts a baseline with no entries at all' {
        # Paired with the refusals above: an empty baseline is a legitimate state -- everything
        # was fixed -- and refusing it would make the last cleanup fail the build.
        (Get-PSCxBaselineState -PathComparison $script:PathCmp -Path (Baseline -Units @()) -Unit @(Unit) -Accept @() `
                -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1).Count | Should-Be 0
    }
}

Describe 'Write-PSCxBaselineFile' {
    It 'seeds a file that did not exist' {
        # The ordinary first run. Treating absence as an error would make the switch unusable for
        # the one job it exists to do.
        $p = NewPath
        Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @(Unit) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1
        $doc = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        @($doc.units).Count | Should-Be 1
        $doc.units[0].unit | Should-Be 'Invoke-Thing'
        $doc.metricVersion | Should-Be 1
    }

    It 'lowers an entry whose unit improved' {
        $p = Baseline -Units @(Entry -Cyc 40 -Cog 50)
        Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @(Unit -Cyc 20 -Cog 30) -Accept @() `
            -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1
        $doc = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        $doc.units[0].cyclomatic | Should-Be 20
        $doc.units[0].cognitive | Should-Be 30
    }

    It 'refuses to record a unit worse than the file already does' {
        # The whole ratchet, and the paired half of the case above: down is allowed, up is not.
        $p = Baseline -Units @(Entry -Cyc 20 -Cog 30)
        { Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @(Unit -Cyc 21 -Cog 30) -Accept @() `
                -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 } |
            Should-Throw -ExceptionMessage '*worse than recorded*only ever ratchets down*'
    }

    It 'leaves the existing file untouched when it refuses' {
        # A refusal that had already written half a document would leave the ratchet loosened by
        # the very call that declined to loosen it.
        $p = Baseline -Units @(Entry -Cyc 20 -Cog 30)
        $before = Get-Content -LiteralPath $p -Raw
        try {
            Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @(Unit -Cyc 21 -Cog 30) -Accept @() `
                -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1
        }
        catch { $null = $_ }
        (Get-Content -LiteralPath $p -Raw) | Should-Be $before
    }

    It 'regenerates wholesale across a metric version change' {
        # The one case where the ratchet cannot be enforced: the recorded numbers answer a
        # different question, so they are neither larger nor smaller. Refusing would leave no way
        # forward at all.
        $p = Baseline -Units @(Entry -Cyc 1 -Cog 1) -Metric 99
        Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @(Unit -Cyc 20 -Cog 30) -Accept @() `
            -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1
        $doc = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        $doc.metricVersion | Should-Be 1
        $doc.units[0].cyclomatic | Should-Be 20
    }

    It 'regenerates wholesale across a schema version change' {
        $p = Baseline -Units @(Entry -Cyc 1 -Cog 1) -Schema 99
        Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @(Unit -Cyc 20 -Cog 30) -Accept @() `
            -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1
        (Get-Content -LiteralPath $p -Raw | ConvertFrom-Json).schemaVersion | Should-Be 1
    }

    It 'leaves an accepted unit out of the file' {
        # An entry for an accepted unit permits nothing, and would fail the very next run.
        $p = NewPath
        $acc = @(@{ File = 'src/A.ps1'; Unit = 'Invoke-Thing'; Reason = 'r' })
        Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @(Unit) -Accept $acc -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1
        @((Get-Content -LiteralPath $p -Raw | ConvertFrom-Json).units).Count | Should-Be 0
    }

    It 'leaves a compliant unit out of the file' {
        $p = NewPath
        Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @(Unit -Cyc 1 -Cog 1) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1
        @((Get-Content -LiteralPath $p -Raw | ConvertFrom-Json).units).Count | Should-Be 0
    }

    It 'refuses to add a unit the baseline has never recorded, naming it (#152)' {
        # This test used to assert the opposite -- that an update records a new unit without being
        # asked. A new unit is new code or a renamed one, and a rename that also got worse is
        # the regression the ratchet exists to refuse; an unconditional update absorbed it.
        $p = Baseline -Units @(Entry -Name 'Other' -Cyc 20 -Cog 30)
        $before = Get-Content -LiteralPath $p -Raw
        { Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @((Unit -Name 'Other'), (Unit -Name 'Fresh')) -Accept @() `
                -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 } |
            Should-Throw -ExceptionMessage '*src/A.ps1 Fresh (cyclomatic 20, cognitive 30)*not in the baseline*-AllowNew*'
        (Get-Content -LiteralPath $p -Raw) | Should-Be $before
    }

    It 'records it with -AllowNew, and still says so' {
        $p = Baseline -Units @(Entry -Name 'Other' -Cyc 20 -Cog 30)
        Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @((Unit -Name 'Other'), (Unit -Name 'Fresh')) -Accept @() `
            -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 -AllowNew -WarningVariable warned 3>$null
        $doc = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        (($doc.units.unit | Sort-Object) -join ',') | Should-Be 'Fresh,Other'
        # One warning, for the ADDED unit only: the one already recorded is not news.
        @($warned).Count | Should-Be 1
        [string]$warned[0] | Should-BeLikeString '*src/A.ps1 Fresh at cyclomatic 20, cognitive 30*new to the baseline*'
    }

    It 'still refuses a unit worse than recorded, even with -AllowNew' {
        # -AllowNew is about units the file has never seen; it cannot make a recorded one worse.
        $p = Baseline -Units @(Entry -Cyc 20 -Cog 30)
        { Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @(Unit -Cyc 21 -Cog 30) -Accept @() `
                -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 -AllowNew } |
            Should-Throw -ExceptionMessage '*worse than recorded*'
    }

    It 'needs no -AllowNew to seed, or to regenerate across a metric change, and warns about neither' {
        # Nothing to add TO: every unit is new to an absent file, and an incomparable one is
        # regenerated wholesale and reviewed as a diff.
        $seed = NewPath
        Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $seed -Unit @(Unit -Name 'Fresh') -Accept @() `
            -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 -WarningVariable seedWarned 3>$null
        $regen = Baseline -Units @(Entry -Name 'Other') -Metric 99
        Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $regen -Unit @(Unit -Name 'Fresh') -Accept @() `
            -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 -WarningVariable regenWarned 3>$null
        (Get-Content -LiteralPath $seed -Raw | ConvertFrom-Json).units[0].unit | Should-Be 'Fresh'
        (Get-Content -LiteralPath $regen -Raw | ConvertFrom-Json).units[0].unit | Should-Be 'Fresh'
        @($seedWarned).Count + @($regenWarned).Count | Should-Be 0
    }
}

Describe 'a baseline with a unit the gate cannot use (#292)' {
    It 'is not written <Case>' -ForEach @(
        @{ Case = 'as a first baseline'; Existing = $null }
        @{ Case = 'with -AllowNew'; Existing = 'Fine'; New = $true }
        @{ Case = 'without -AllowNew, which would not help'; Existing = 'Fine' }
        @{ Case = 'across a metric version change'; Existing = 'Fine'; Metric = 99 }
        @{ Case = 'over one that holds such an entry'; Existing = 'C.M#1' }
    ) {
        $path = $Existing ? (Baseline -Units @(Entry -Name $Existing) -Metric ($_['Metric'] ?? 1)) : (NewPath)
        $before = $Existing ? (Get-Content -LiteralPath $path -Raw) : ''
        # Only the first overload is over the ceiling: one is enough.
        $units = @((Unit -Name 'C.M#1'), (Unit -Name 'C.M#2' -Cyc 1 -Cog 1), (Unit -Name 'Fine'))
        { Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $path -Unit $units -Accept @() `
                -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 -AllowNew:([bool]$_['New']) } |
            Should-Throw -ExceptionMessage 'Refusing to update * : src/A.ps1:1 C.M#1 -- over a ceiling*PSCx-Accept*'
        $after = (Test-Path -LiteralPath $path) ? (Get-Content -LiteralPath $path -Raw) : ''
        $after | Should-Be $before
    }

    It 'is written once the overload is accepted or within its ceilings, also one from a per-path override' {
        $write = {
            param($Accept, $FileCeiling)
            $path = NewPath
            Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $path -Unit @((Unit -Name 'C.M#1'), (Unit -File 'src/B.ps1' -Name 'Fine')) `
                -Accept $Accept -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 -FileCeiling $FileCeiling
            return @((Get-Content -LiteralPath $path -Raw | ConvertFrom-Json).units.unit) -join ','
        }
        & $write @(@{ File = 'src/A.ps1'; Unit = 'C.M#1'; Reason = 'r' }) @{} | Should-Be 'Fine'
        & $write @() @{ 'src/A.ps1' = [pscustomobject]@{ Cyclomatic = 50; Cognitive = 50 } } | Should-Be 'Fine'
    }

    It 'says so together with entries the update would lose' {
        $file = Join-Path $script:blWork "kept-$([System.Guid]::NewGuid().ToString('N')).ps1"
        Set-Content -LiteralPath $file -Value '1'
        $path = Baseline -Units @(Entry -File $file)
        { Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $path -Unit @(Unit -Name 'C.M#1') -Accept @() `
                -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 } |
            Should-Throw -ExceptionMessage 'Refusing to update * : this run did not read * delete its entries first. Also: src/A.ps1:1 C.M#1 -- *'
    }
}

Describe 'a baseline used from another directory, or spelt another way (#231)' {
    BeforeAll {
        $script:blRepo = [System.IO.Path]::GetFullPath((Join-Path $script:blWork 'repo'))
        New-Item -ItemType Directory -Path (Join-Path $script:blRepo '.git'), (Join-Path $script:blRepo 'src'), (Join-Path $script:blRepo 'ci') -Force | Out-Null
        foreach ($f in 'src/A.ps1', 'src/B.ps1', 'z.ps1') { Set-Content -LiteralPath (Join-Path $script:blRepo $f) -Value '1' }
        $script:gateArgs = @{ PathComparison = $script:PathCmp; Accept = @(); MaxCyclomatic = 15; MaxCognitive = 15; MetricVersion = 1 }
        function script:RepoBaseline {
            param($Units, [int]$Metric = 1)
            $p = Join-Path $script:blRepo "ci/bl-$([System.Guid]::NewGuid().ToString('N')).json"
            Move-Item -LiteralPath (Baseline -Units $Units -Metric $Metric) -Destination $p
            return $p
        }
        function script:InRepo { param([string]$Directory, [scriptblock]$Do)
            Push-Location (Join-Path $script:blRepo $Directory)
            try { & $Do } finally { Pop-Location }
        }
        function script:Directed { param([string]$Path, $Directory)
            $doc = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
            $doc | Add-Member -NotePropertyName directory -NotePropertyValue $Directory
            $doc | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $Path
            return $Path
        }
        function script:FilesIn { param([string]$Path) return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json).units.file -join '|' }
    }

    It 'holds the unit it names, written <File>' -ForEach @(@{ File = './src/A.ps1' }, @{ File = 'src\A.ps1' }, @{ File = '.\src\A.ps1' }) {
        $p = RepoBaseline @(Entry -File $File)
        $m = InRepo '.' { Get-PSCxBaselineState @script:gateArgs -Path $p -Unit @(Unit) }
        Test-PSCxWithinBaseline -Unit (Unit) -Map $m | Should-BeTrue
        Test-PSCxWithinBaseline -Unit (Unit -Cyc 21) -Map $m | Should-BeFalse
    }

    It 'holds it from a subdirectory, where the records have other names' {
        $p = RepoBaseline @(Entry)
        $m = InRepo 'src' { Get-PSCxBaselineState @script:gateArgs -Path $p -Unit @(Unit -File 'A.ps1') }
        Test-PSCxWithinBaseline -Unit (Unit -File 'A.ps1') -Map $m | Should-BeTrue
        # The baseline itself named relative to that directory.
        $m = InRepo 'src' { Get-PSCxBaselineState @script:gateArgs -Path "../ci/$(Split-Path -Leaf $p)" -Unit @(Unit -File 'A.ps1') }
        $m.Count | Should-Be 1
    }

    It 'still refuses a unit that is gone, without blaming the directory' {
        $p = RepoBaseline @((Entry), (Entry -Name 'Ghost'))
        { InRepo 'src' { Get-PSCxBaselineState @script:gateArgs -Path $p -Unit @(Unit -File 'A.ps1') } } |
            Should-Throw -ExceptionMessage "The baseline * does not describe this run: A.ps1 Ghost is recorded but no such unit was measured*being gated. The files it names were looked up from '*repo'. A ratchet that has*"
    }

    It 'says where it looked when none of the files is there' {
        $p = RepoBaseline @(Entry -File 'gone/A.ps1')
        { InRepo 'src' { Get-PSCxBaselineState @script:gateArgs -Path $p -Unit @(Unit -File 'A.ps1') } } |
            Should-Throw -ExceptionMessage "*gone/A.ps1 Invoke-Thing is recorded*being gated. None of the files it names is there, seen from '*src' or from the baseline's own directory up. They are relative to * was written: run it there, or, if those files are gone, update the baseline from there. A ratchet that has*"
    }

    It 'is updated from a subdirectory without renaming what is in it' {
        # Sorted by the names in the file: from src, z.ps1 has a full path, which sorts elsewhere.
        $p = RepoBaseline @((Entry -Cyc 40), (Entry -File 'src/B.ps1' -Cyc 40), (Entry -File 'z.ps1' -Cyc 40))
        $z = (Join-Path $script:blRepo 'z.ps1').Replace([System.IO.Path]::DirectorySeparatorChar, '/')
        InRepo 'src' { Write-PSCxBaselineFile @script:gateArgs -Path $p -Unit @((Unit -File $z), (Unit -File 'B.ps1'), (Unit -File 'A.ps1')) }
        FilesIn $p | Should-Be 'src/A.ps1|src/B.ps1|z.ps1'
        (Get-Content -LiteralPath $p -Raw | ConvertFrom-Json).units[0].cyclomatic | Should-Be 20
    }

    It 'still ratchets from a subdirectory' {
        $p = RepoBaseline @(Entry)
        { InRepo 'src' { Write-PSCxBaselineFile @script:gateArgs -Path $p -Unit @(Unit -File 'A.ps1' -Cyc 21) } } |
            Should-Throw -ExceptionMessage '*A.ps1 Invoke-Thing is now cyclomatic 21*worse than recorded*'
    }

    It 'keeps the names over a metric version change too, and starts from the working directory when new' {
        $p = RepoBaseline @(Entry) -Metric 99
        InRepo 'src' { Write-PSCxBaselineFile @script:gateArgs -Path $p -Unit @(Unit -File 'A.ps1') }
        FilesIn $p | Should-Be 'src/A.ps1'
        $new = Join-Path $script:blRepo 'ci/new.json'
        InRepo 'src' { Write-PSCxBaselineFile @script:gateArgs -Path $new -Unit @(Unit -File 'A.ps1') }
        FilesIn $new | Should-Be 'A.ps1'
    }

    It 'records the directory its names are relative to, and keeps to it (#257)' {
        # Seeded in src, one directory beside the baseline.
        $p = Join-Path $script:blRepo 'ci/dir.json'
        InRepo 'src' { Write-PSCxBaselineFile @script:gateArgs -Path $p -Unit @(Unit -File 'A.ps1') }
        (Get-Content -LiteralPath $p -Raw | ConvertFrom-Json).directory | Should-Be 'src'
        # The root and the baseline's folder now have an A.ps1 too, which must not matter.
        $other = (Join-Path $script:blRepo 'A.ps1'), (Join-Path $script:blRepo 'ci/A.ps1')
        foreach ($o in $other) { Set-Content -LiteralPath $o -Value '1' }
        try {
            $m = InRepo '.' { Get-PSCxBaselineState @script:gateArgs -Path $p -Unit @(Unit) }
            Test-PSCxWithinBaseline -Unit (Unit) -Map $m | Should-BeTrue
            { InRepo '.' { Get-PSCxBaselineState @script:gateArgs -Path $p -Unit @(Unit -File 'A.ps1') } } |
                Should-Throw -ExceptionMessage "*src/A.ps1 Invoke-Thing is recorded but no such unit*looked up from '*src'. *"
            InRepo '.' { Write-PSCxBaselineFile @script:gateArgs -Path $p -Unit @(Unit) }
            $doc = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
            "$($doc.directory) $($doc.units.file)" | Should-Be 'src A.ps1'
        }
        finally { Remove-Item -LiteralPath $other }
    }

    It 'refuses a directory that is not there, in the gate and in an update, although the root has the file (#267)' {
        # Looked for elsewhere, the names would excuse the root's src/A.ps1, which was never recorded.
        $p = Directed (RepoBaseline @(Entry)) 'nowhere'
        $before = Get-Content -LiteralPath $p -Raw
        $refusal = "Cannot use the baseline $p : the files it names are relative to '*nowhere', which is not there.*correct `"directory`" in the baseline, a path*record a new one."
        { InRepo '.' { Get-PSCxBaselineState @script:gateArgs -Path $p -Unit @(Unit) } } | Should-Throw -ExceptionMessage $refusal
        { InRepo '.' { Write-PSCxBaselineFile @script:gateArgs -Path $p -Unit @(Unit) } } | Should-Throw -ExceptionMessage $refusal
        Get-Content -LiteralPath $p -Raw | Should-Be $before
        # The same baseline with the directory corrected.
        $p = Directed (RepoBaseline @(Entry)) '.'
        (InRepo '.' { Get-PSCxBaselineState @script:gateArgs -Path $p -Unit @(Unit) }).Count | Should-Be 1
    }

    It 'refuses a directory that is not one path, in the gate and in an update' {
        $p = Directed (RepoBaseline @(Entry)) @('src', 'ci')
        { InRepo '.' { Get-PSCxBaselineState @script:gateArgs -Path $p -Unit @(Unit) } } | Should-Throw -ExceptionMessage "Cannot use the baseline $p : its directory has to be one path*"
        { InRepo '.' { Write-PSCxBaselineFile @script:gateArgs -Path $p -Unit @(Unit) } } | Should-Throw -ExceptionMessage "Cannot use the baseline $p : its directory has to be one path*"
    }

    It 'refuses a directory that is there but wrong, in the gate and in an update (#265)' {
        # ci holds none of the files. Read from there, src/A.ps1 would pass for deleted.
        $p = Directed (RepoBaseline @(Entry)) 'ci'
        $before = Get-Content -LiteralPath $p -Raw
        { InRepo '.' { Get-PSCxBaselineState @script:gateArgs -Path $p -Unit @(Unit) } } |
            Should-Throw -ExceptionMessage "*ci/src/A.ps1 Invoke-Thing is recorded but no such unit*looked up from '*ci'. *"
        { InRepo '.' { Write-PSCxBaselineFile @script:gateArgs -Path $p -Unit @(Unit -Cyc 1 -Cog 1) } } |
            Should-Throw -ExceptionMessage "Refusing to update $p : its names are read from '*ci', which does not hold src/A.ps1, but '*repo' does. The update would*Correct `"directory`" in the baseline, a path*delete their entries."
        Get-Content -LiteralPath $p -Raw | Should-Be $before
    }

    It 'trusts a directory that holds one of the files, so another one can be deleted' {
        # The root has a z.ps1, and src has none any more.
        $p = Directed (RepoBaseline @((Entry -File 'A.ps1'), (Entry -File 'z.ps1'))) 'src'
        InRepo '.' { Write-PSCxBaselineFile @script:gateArgs -Path $p -Unit @(Unit) -WarningVariable warned 3>$null; $script:said = $warned }
        FilesIn $p | Should-Be 'A.ps1'
        [string]$script:said | Should-BeLikeString "Dropping the entries of src/z.ps1: not there, or excluded by the config. The files the baseline names were looked up from '*src'."
    }

    It 'records nothing outside a repository' {
        $p = Baseline -Units @(Entry)
        Push-Location $script:blWork
        try { Write-PSCxBaselineFile @script:gateArgs -Path $p -Unit @(Unit) -WarningVariable warned 3>$null }
        finally { Pop-Location }
        $doc = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        "[$($doc.directory)] $($doc.units.file)" | Should-Be '[] src/A.ps1'
        @($warned).Count | Should-Be 0
    }
}

Describe 'a baseline with a directory, in a copy without .git (#269)' {
    BeforeAll {
        function script:Copied {
            # A copy with the given files, and a baseline at -At that records -Directory.
            param([string[]]$File, [string]$At, [string]$Directory, [object[]]$Units = @(Entry))
            $script:copy = Join-Path ([System.IO.Path]::GetFullPath($script:blWork)) "copy-$([System.Guid]::NewGuid().ToString('N'))"
            foreach ($f in $File + $At) {
                New-Item -ItemType Directory -Path (Split-Path -Parent (Join-Path $script:copy $f)) -Force | Out-Null
                Set-Content -LiteralPath (Join-Path $script:copy $f) -Value '1'
            }
            $script:copied = Join-Path $script:copy $At
            [ordered]@{ schemaVersion = 1; metricVersion = 1; generatedAt = '2026-01-01T00:00:00Z'; directory = $Directory; units = $Units } |
                ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $script:copied
        }
        function script:RunFrom {
            param([string]$Directory, [object[]]$Unit, [switch]$Update)
            $run = @{ Path = $script:copied; Unit = $Unit; Accept = @(); MaxCyclomatic = 15; MaxCognitive = 15; MetricVersion = 1; PathComparison = $script:PathCmp }
            Push-Location (Join-Path $script:copy $Directory)
            try { if ($Update) { Write-PSCxBaselineFile @run } else { Get-PSCxBaselineState @run } } finally { Pop-Location }
        }
        $script:both = 'src/A.ps1', 'pkg/src/A.ps1'
    }

    It 'holds the package it was written in, and not the root, by the end of the path' {
        Copied $script:both 'pkg/base.json' 'pkg'
        (RunFrom '.' @(Unit -File 'pkg/src/A.ps1')).Count | Should-Be 1
        (RunFrom 'pkg' @(Unit)).Count | Should-Be 1
        { RunFrom '.' @(Unit) } | Should-Throw -ExceptionMessage "*pkg/src/A.ps1 Invoke-Thing is recorded but no such unit*looked up from '*pkg'. *"
    }

    It 'finds the package from the root when the baseline is kept outside it: <At>' -ForEach @(@{ At = 'base.json' }, @{ At = 'baselines/base.json' }) {
        Copied $script:both $At 'pkg'
        (RunFrom '.' @(Unit -File 'pkg/src/A.ps1')).Count | Should-Be 1
        (RunFrom 'pkg' @(Unit)).Count | Should-Be 1
        { RunFrom '.' @(Unit) } | Should-Throw -ExceptionMessage "*pkg/src/A.ps1 Invoke-Thing is recorded but no such unit*looked up from '*pkg'. *"
        # The root need not hold the name at all.
        Copied 'pkg/src/A.ps1' $At 'pkg'
        (RunFrom '.' @(Unit -File 'pkg/src/A.ps1')).Count | Should-Be 1
    }

    It 'refuses two copies of the package, also when the baseline is in one of them: <At> (#273)' -ForEach @(
        @{ At = 'copy/pkg/own.json'; File = 'copy/pkg/src/A.ps1', 'pkg/src/A.ps1'; Root = 'copy' }
        @{ At = 'copy/base.json'; File = 'copy/pkg/src/A.ps1', 'pkg/src/A.ps1'; Root = 'copy' }
        # Where it is does not say which it holds: kept in the outer one, or in another package of the same
        # name, it can be the baseline of the other file.
        @{ At = 'pkg/own.json'; File = 'pkg/pkg/src/A.ps1', 'pkg/src/A.ps1'; Root = 'pkg' }
        @{ At = 'services/pkg/b.json'; File = 'pkg/src/A.ps1', 'services/pkg/src/A.ps1'; Root = '.' }
    ) {
        Copied $File $At 'pkg'
        foreach ($f in $File) {
            { RunFrom '.' @(Unit -File $f) } | Should-Throw -ExceptionMessage "*These all hold a file it names: '*pkg', '*pkg'. Keep .git in this copy, or make an empty folder of that name in its root."
        }
        # As the message says to. Then it holds the one it was written for, and not the other.
        New-Item -ItemType Directory -Path (Join-Path $script:copy "$Root/.git") | Out-Null
        (RunFrom '.' @(Unit -File $File[0])).Count | Should-Be 1
        { RunFrom '.' @(Unit -File $File[1]) } | Should-Throw -ExceptionMessage "*$($File[0]) Invoke-Thing is recorded but no such unit*"
    }

    It 'takes a folder of the recorded name inside a package copied under another name, unless told (#273)' {
        # The limit the README describes, and the way out that it gives.
        $files = 'app/src/A.ps1', 'app/pkg/src/A.ps1'
        Copied $files 'app/own.json' 'pkg'
        (RunFrom 'app' @(Unit -File 'pkg/src/A.ps1')).Count | Should-Be 1
        Copied $files 'app/own.json' 'app'
        (RunFrom 'app' @(Unit)).Count | Should-Be 1
        { RunFrom 'app' @(Unit -File 'pkg/src/A.ps1') } | Should-Throw -ExceptionMessage '*src/A.ps1 Invoke-Thing is recorded but no such unit*'
    }

    It 'refuses when two directories can be meant, in the gate and in an update' {
        # Written in the root and kept in the package. Nothing says which of the two src/A.ps1 it holds.
        Copied $script:both 'pkg/base.json' '.'
        $before = Get-Content -LiteralPath $script:copied -Raw
        $refusal = { param($First, $Second) "Cannot use the baseline *base.json : its directory '.' is a path from the root of the repository, and there is no .git here*These all hold a file it names: '$First', '$Second'. Keep .git in this copy, or*" }
        $pkg = Join-Path $script:copy 'pkg'
        foreach ($case in @('pkg', (& $refusal $pkg $script:copy)), @('.', (& $refusal $script:copy $pkg))) {
            { RunFrom $case[0] @(Unit) } | Should-Throw -ExceptionMessage $case[1]
            { RunFrom $case[0] @(Unit) -Update } | Should-Throw -ExceptionMessage $case[1]
        }
        Get-Content -LiteralPath $script:copied -Raw | Should-Be $before
        # As the message says to: with an empty .git the root is known.
        New-Item -ItemType Directory -Path (Join-Path $script:copy '.git') | Out-Null
        (RunFrom '.' @(Unit)).Count | Should-Be 1
        { RunFrom 'pkg' @(Unit) } | Should-Throw -ExceptionMessage '*/src/A.ps1 Invoke-Thing is recorded but no such unit*'
    }

    It 'refuses when the folder was renamed and the root has the file too' {
        Copied $script:both 'pkg/base.json' 'old'
        { RunFrom '.' @(Unit) } | Should-Throw -ExceptionMessage "*its directory 'old' is a path*"
    }

    It 'works when only one directory holds the files, wherever it ended up' {
        # A package copied on its own: no path ends in pkg any more.
        Copied 'src/A.ps1' 'ci/base.json' 'pkg'
        (RunFrom '.' @(Unit)).Count | Should-Be 1
        (RunFrom 'ci' @(Unit -File ((Join-Path $script:copy 'src/A.ps1').Replace([System.IO.Path]::DirectorySeparatorChar, '/')))).Count | Should-Be 1
    }

    It 'keeps the recorded directory in an update, and records none when no file is found' {
        Copied $script:both 'pkg/base.json' 'pkg'
        RunFrom '.' @(Unit -File 'pkg/src/A.ps1' -Cyc 19) -Update
        $doc = Get-Content -LiteralPath $script:copied -Raw | ConvertFrom-Json
        "$($doc.directory) $($doc.units.file) $($doc.units.cyclomatic)" | Should-Be 'pkg src/A.ps1 19'
        Copied 'src/A.ps1' 'base.json' 'pkg' @()
        RunFrom '.' @(Unit -Cyc 1 -Cog 1) -Update
        (Get-Content -LiteralPath $script:copied -Raw | ConvertFrom-Json).directory | Should-Be ''
    }

    It 'compares the end of the path as the comparison it is given does' {
        Copied $script:both 'pkg/base.json' 'PKG'
        # The two directories as given, because whether PKG is there depends on the disk.
        Mock Get-PSCxHoldingDirectory { $script:copy; Join-Path $script:copy 'pkg' }
        $ask = @{ Document = (Get-Content -LiteralPath $script:copied -Raw | ConvertFrom-Json); Path = $script:copied; Start = (Join-Path $script:copy 'pkg'); Root = $script:copy }
        @(Get-PSCxRecordedDirectory @ask -PathComparison OrdinalIgnoreCase) | Should-BeCollection @(Join-Path $script:copy 'pkg')
        @(Get-PSCxRecordedDirectory @ask -PathComparison Ordinal).Count | Should-Be 2
    }
}

Describe 'an update that did not read every file of the baseline (#232)' {
    BeforeAll {
        $script:lossRepo = [System.IO.Path]::GetFullPath((Join-Path $script:blWork 'loss'))
        New-Item -ItemType Directory -Path (Join-Path $script:lossRepo '.git'), (Join-Path $script:lossRepo 'src'), (Join-Path $script:lossRepo 'tests') -Force | Out-Null
        foreach ($f in 'src/A.ps1', 'tests/T.ps1', 'tests/U.ps1') { Set-Content -LiteralPath (Join-Path $script:lossRepo $f) -Value '1' }
        function script:Update {
            # The baseline after an update from the repository's root that read src/A.ps1 only.
            param($Units, [string[]]$Excluded = @(), [int]$Metric = 1, [string]$From = '.')
            $script:lossFile = Join-Path $script:lossRepo "bl-$([System.Guid]::NewGuid().ToString('N')).json"
            Move-Item -LiteralPath (Baseline -Units $Units -Metric $Metric) -Destination $script:lossFile
            $script:lossBefore = Get-Content -LiteralPath $script:lossFile -Raw
            Push-Location (Join-Path $script:lossRepo $From)
            try {
                Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $script:lossFile -Unit @(Unit) -Accept @() `
                    -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 -Excluded $Excluded
            }
            finally { Pop-Location }
            return (Get-Content -LiteralPath $script:lossFile -Raw | ConvertFrom-Json).units.file -join '|'
        }
    }

    It 'is refused, naming each file once and leaving the baseline as it was' {
        { Update @((Entry), (Entry -File 'tests/T.ps1'), (Entry -File 'tests/T.ps1' -Name 'Other'), (Entry -File 'tests/U.ps1')) } |
            Should-Throw -ExceptionMessage "Refusing to update *: this run did not read tests/T.ps1; tests/U.ps1, and the update would drop*for them. The files it names were looked up from '*loss'. Run the update over every path*delete its entries first."
        Get-Content -LiteralPath $script:lossFile -Raw | Should-Be $script:lossBefore
    }

    It 'is refused across a metric version change too' {
        { Update @((Entry), (Entry -File 'tests/T.ps1')) -Metric 99 } | Should-Throw -ExceptionMessage '*did not read tests/T.ps1, and*'
        Get-Content -LiteralPath $script:lossFile -Raw | Should-Be $script:lossBefore
    }

    It 'drops the entries of a file that is gone, and of one the config excludes' {
        Update @((Entry), (Entry -File 'src/Gone.ps1'), (Entry -File 'tests/T.ps1')) -Excluded 'tests/T.ps1' | Should-Be 'src/A.ps1'
    }

    It 'drops the entry of a file that is gone when it is named by its full path' {
        # Outside the working directory, where a record keeps its full path.
        $gone = (Join-Path $script:blWork 'gone.ps1').Replace([System.IO.Path]::DirectorySeparatorChar, '/')
        Update @(Entry -File $gone) -Metric 99 | Should-Be 'src/A.ps1'
    }

    It 'drops them all when every file is gone, from the directory of the baseline' {
        # A whole folder renamed: an update has to be able to follow it.
        Update @((Entry -File 'lib/X.ps1'), (Entry -File 'lib/Y.ps1')) -Metric 99 | Should-Be 'src/A.ps1'
    }

    It 'is refused when none of the files is found from elsewhere, because it may be the wrong place' {
        { Update @(Entry -File 'lib/X.ps1') -From 'tests' } |
            Should-Throw -ExceptionMessage "*did not read lib/X.ps1, and*None of the files it names is there*update the baseline from there. Run the update over*"
        Get-Content -LiteralPath $script:lossFile -Raw | Should-Be $script:lossBefore
    }

    It 'takes a missing file as gone from a directory above the baseline too, in the casing of the file system' {
        $gone = @{ Entry = @(Entry -File 'lib/X.ps1'); Unit = @(Unit); Excluded = @(); Base = ''; Start = (Join-Path $script:lossRepo 'tests') }
        Get-PSCxBaselineLossFault @gone -Root $script:lossRepo -PathComparison Ordinal | Should-BeNull
        Get-PSCxBaselineLossFault @gone -Root $script:lossRepo.ToUpperInvariant() -PathComparison OrdinalIgnoreCase | Should-BeNull
        Get-PSCxBaselineLossFault @gone -Root $script:lossRepo.ToUpperInvariant() -PathComparison Ordinal | Should-BeLikeString '*lib/X.ps1*'
    }

    It 'drops nothing silently for a file renamed only in case' -Skip:(-not $IsLinux) {
        # Read by this run: its unit is one the baseline has never recorded.
        { Update @(Entry -File 'src/a.ps1') } | Should-Throw -ExceptionMessage '*src/A.ps1 Invoke-Thing*not in the baseline*'
    }

    It 'is refused from a package that has one of the files, for a baseline that names no directory (#265)' {
        # Read from the package, tests/T.ps1 would pass for deleted.
        $pkg = Join-Path $script:lossRepo 'pkg'
        New-Item -ItemType Directory -Path (Join-Path $pkg 'src') | Out-Null
        Set-Content -LiteralPath (Join-Path $pkg 'src/A.ps1') -Value '1'
        try {
            { Update @((Entry), (Entry -File 'tests/T.ps1')) -From 'pkg' } |
                Should-Throw -ExceptionMessage "*its names are read from '*pkg', which does not hold tests/T.ps1, but '*loss' does. The update*Run it from the directory the baseline was written in, or,*first."
            Get-Content -LiteralPath $script:lossFile -Raw | Should-Be $script:lossBefore
        }
        finally { Remove-Item -LiteralPath $pkg -Recurse }
    }

    It 'lets a baseline that names no directory lose a deleted file its own directory had' {
        # The same shape the other way round: the baseline is where the run is. A baseline names a file once
        # for each unit in it, and the message once.
        $away = @{ Name = @('src/A.ps1', 'src/A.ps1', 'src/T.ps1'); Recorded = $false; PathComparison = $script:PathCmp }
        $inner = Join-Path $script:lossRepo 'tests'
        Get-PSCxDirectoryFault @away -Base $inner -Start $inner -Root $inner | Should-BeNull
        Get-PSCxDirectoryFault @away -Base $inner -Start $script:lossRepo -Root $inner | Should-BeLikeString '*does not hold src/A.ps1, but*'
        # A full path says nothing about a directory, and neither does a name that is nowhere.
        $away.Name = @((Join-Path $script:lossRepo 'src/A.ps1'), 'src/T.ps1', '')
        Get-PSCxDirectoryFault @away -Base $inner -Start $script:lossRepo -Root $inner | Should-BeNull
    }

    It 'compares the names as the file system does' {
        $read = @{ Unit = @(Unit); Excluded = @(); Base = ''; Start = (Join-Path $script:lossRepo 'src'); Root = (Join-Path $script:lossRepo 'tests') }
        Get-PSCxBaselineLossFault @read -Entry @(Entry -File 'SRC/a.ps1') -PathComparison OrdinalIgnoreCase | Should-BeNull
        Get-PSCxBaselineLossFault @read -Entry @(Entry -File 'SRC/a.ps1') -PathComparison Ordinal | Should-BeLikeString '*SRC/a.ps1*'
    }
}

Describe 'per-path ceilings in the baseline file (#164)' {

    BeforeAll {
        $script:Loose = @{ 'src/A.ps1' = [pscustomobject]@{ Cyclomatic = 25; Cognitive = 35 } }
    }

    It 'refuses an entry for a unit its override already permits' {
        $p = Baseline -Units @(Entry)
        { Get-PSCxBaselineState -PathComparison $script:PathCmp -Path $p -Unit @(Unit) -Accept @() -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 -FileCeiling $script:Loose } |
            Should-Throw -ExceptionMessage '*now within both ceilings*'
    }

    It 'does not record, or count as new, a unit its override permits' {
        $p = Baseline -Units @(Entry -File 'src/B.ps1')
        Write-PSCxBaselineFile -PathComparison $script:PathCmp -Path $p -Unit @((Unit), (Unit -File 'src/B.ps1')) -Accept @() `
            -MaxCyclomatic 15 -MaxCognitive 15 -MetricVersion 1 -FileCeiling $script:Loose
        $doc = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        @($doc.units).Count | Should-Be 1
        $doc.units[0].file | Should-Be 'src/B.ps1'
    }
}
