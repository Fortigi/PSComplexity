# The baseline FILE: reading it, refusing it, and writing it back.
#
# Apart from Policy.ps1, which decides what a baseline MEANS, because this half touches a disk
# and that half must stay pure. Apart from Measure-PSComplexity.ps1, which owns the scan and the
# two public commands, for a reason that is measured rather than aesthetic: a covering suite is
# re-run once per mutant of the file it covers, and Measure.Tests.ps1 takes 18 seconds because it
# measures real source. These two functions need no measurement at all -- unit records are
# ordinary objects and a baseline is a small JSON file -- so leaving their 28 mutants in that
# file cost about eight minutes of every gate run for nothing.
#
# MetricVersion arrives as a parameter rather than being read from Measure-PSComplexity.ps1's
# module state. A $script: variable is read only by the file that writes it, and reaching across
# would also make the dependency circular: the gate calls in here, so here cannot call back.

function Get-PSCxRecordedDirectory {
    # The directory a baseline says its names are relative to, as a full path. Nothing when it says none,
    # and more than one when nothing here tells which of them it is.
    #
    # Recorded from the REPOSITORY's root, not from the baseline: a baseline moved inside its repository
    # still names the same files. Relative to itself, one moved from the root into a package would name
    # the package's files, and excuse one it never held (#265).
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # The document, or $null for a baseline not written yet.
        [Parameter(Mandatory)] [AllowNull()] $Document,
        [Parameter(Mandatory)] [string]$Path,
        # The directory the baseline is in.
        [Parameter(Mandatory)] [string]$Start,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    if (-not $Document.directory) { return }
    if ($Document.directory -isnot [string]) {
        throw "Cannot use the baseline $Path : its directory has to be one path in quotes, relative to the root of the repository."
    }
    $repository = Get-PSCxRepositoryRoot -Directory $Start
    if ($repository) { return Get-PSCxWrittenFull -Path $Document.directory -Root $repository }
    # A copy without .git has no root to start from (#269). What can be meant are the directories that hold
    # a file the baseline names, and of those the ones whose path ends as recorded, when there are any.
    $holding = @(Get-PSCxHoldingDirectory -Name @($Document.units | ForEach-Object { [string]$_.file }) -Below $Document.directory `
            -Start $Start -Root $Root -PathComparison $PathComparison)
    $fitting = @($holding | Where-Object { $_.Replace([System.IO.Path]::DirectorySeparatorChar, '/').EndsWith("/$($Document.directory)", $PathComparison) })
    return $fitting ? $fitting : $holding
}

function Get-PSCxBaselinePlace {
    # Where a baseline's names are read from: the directory the run is in (Root), the one the baseline is
    # in (Start), the one it records (Recorded, empty when it records none), and why that cannot be used
    # (Fault, empty when it can).
    #
    # A fault is not something to work around by looking for the names elsewhere. That can end at a file
    # of the same name that the baseline never held, and excuse it (#267).
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        # The document, or $null for a baseline not written yet.
        [Parameter(Mandatory)] [AllowNull()] $Document,
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    $root = Get-PSCxWorkingRoot
    $start = Split-Path -Parent (Get-PSCxFullPath -Path $Path -Root $root)
    $recorded = @(Get-PSCxRecordedDirectory -Document $Document -Path $Path -Start $start -Root $root -PathComparison $PathComparison)
    # More than one only comes with a fault, so where this is used it is one path or none.
    $directory = [string]$recorded
    $fault = ''
    if ($recorded.Count -gt 1) {
        $fault = "Cannot use the baseline $Path : its directory '$($Document.directory)' is a path from the root of the repository, and there is no .git here " +
            "to find that root by. These all hold a file it names: '$($recorded -join "', '")'. Keep .git in this copy, or make an empty folder of that name in its root."
    }
    elseif ($directory -and -not [System.IO.Directory]::Exists($directory)) {
        $fault = "Cannot use the baseline $Path : the files it names are relative to '$directory', which is not there. If that folder was renamed, " +
            'correct "directory" in the baseline, a path from the root of the repository. If it was removed, delete the baseline and record a new one.'
    }
    return [pscustomobject]@{ Root = $root; Start = $start; Recorded = $directory; Fault = $fault }
}

function Resolve-PSCxBaselineEntry {
    # The baseline's entries named as this run's records are, in place, and the directory they were
    # written against -- nothing when no file they name is there.
    #
    # An entry's file is relative to the directory the gate ran in when the baseline was written, which
    # the baseline records. Looking for it instead can only guess: a package and the root of its
    # repository can both have a src/a.ps1, and a wrong guess lets one excuse the other's (#257). So the
    # guess, Get-PSCxNameBase, is only for a baseline that records none: one from before 0.8.1, or one
    # written outside a repository.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # The document, or $null for a baseline not written yet.
        [Parameter(Mandatory)] [AllowNull()] $Document,
        # As Get-PSCxBaselinePlace gives it, without a fault.
        [Parameter(Mandatory)] [pscustomobject]$Place,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    return Resolve-PSCxEntryFile -Entry @($Document.units) -Start $Place.Start -Root $Place.Root -PathComparison $PathComparison -Written $Place.Recorded
}

function Get-PSCxNameBaseHint {
    # Where a baseline's names were read from, for a refusal to say. Nobody should go looking for a
    # renamed function when the run is in the wrong directory, or when the names were taken for the
    # files of another one.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # What Resolve-PSCxBaselineEntry found: empty when no file of the baseline is there.
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Base
    )
    if ($Base) { return "The files it names were looked up from '$Base'. " }
    return "None of the files it names is there, seen from '$(Get-PSCxWorkingRoot)' or from the " +
        "baseline's own directory up. They are relative to the directory the gate ran in when it was written: run it there, " +
        'or, if those files are gone, update the baseline from there. '
}

function Get-PSCxBaselineState {
    # The recorded scores to hold units to, having refused every way the file could fail to
    # describe this run. An empty map when no baseline was asked for, which is what makes every
    # unit face the real ceilings.
    #
    # The I/O and the refusals live here rather than in the gate for the reason every decision in
    # this module does: Test-PSComplexity is a thin predicate, and a baseline that half-applies is
    # the failure mode worth keeping out of it.
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Path,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]]$Unit,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]]$Accept,
        [Parameter(Mandatory)] [int]$MaxCyclomatic,
        [Parameter(Mandatory)] [int]$MaxCognitive,
        [Parameter(Mandatory)] [int]$MetricVersion,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison,
        # File -> ceilings, for the files a per-path override reaches (#164). Empty: the run's ceilings.
        [AllowEmptyCollection()] [hashtable]$FileCeiling = @{},
        # A run filtered to changed files checks only the entries for files it read (#203).
        [bool]$Filtered = $false
    )
    if (-not $Path) { return @{} }
    $document = Read-PSCxDocument -Path $Path
    $documentFault = Get-PSCxBaselineDocumentFault -Document $document `
        -MetricVersion $MetricVersion -SchemaVersion (Get-PSCxBaselineSchemaVersion)
    if ($documentFault) { throw "Cannot use the baseline $Path : $documentFault." }

    $place = Get-PSCxBaselinePlace -Document $document -Path $Path -PathComparison $PathComparison
    if ($place.Fault) { throw $place.Fault }
    $base = Resolve-PSCxBaselineEntry -Document $document -Place $place -PathComparison $PathComparison
    $entries = @(Select-PSCxScopedEntry -Entry @($document.units) -Unit $Unit -Filtered $Filtered -PathComparison $PathComparison)
    # Thrown, not returned as a failing gate. A baseline entry that no longer describes the run
    # is a fault in the policy rather than a complaint about the code, and reporting it as a
    # failure would send somebody to refactor a unit that is fine.
    $faults = @($entries | Get-PSCxBaselineFault -Unit $Unit -Accept $Accept `
            -MaxCyclomatic $MaxCyclomatic -MaxCognitive $MaxCognitive -PathComparison $PathComparison -FileCeiling $FileCeiling)
    if ($faults.Count -gt 0) {
        throw ("The baseline $Path does not describe this run: " + ($faults -join '; ') + '. ' + (Get-PSCxNameBaseHint -Base $base) +
            'A ratchet that has stopped matching is a suppression list, so it fails here rather than ageing quietly.')
    }
    return Get-PSCxBaselineMap -Entry $entries -PathComparison $PathComparison
}

function Get-PSCxDirectoryFault {
    # Why a baseline's names seem to be read from the wrong directory, as text. Nothing when they do not.
    #
    # Only an update asks. The gate refuses an entry it cannot match, but to an update a file that is not
    # there is a deleted one, and read from the wrong directory every file is (#265).
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # As the baseline spells them.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Name,
        # The directory they were read from.
        [Parameter(Mandatory)] [string]$Base,
        # Whether the baseline named it. Otherwise it was guessed.
        [Parameter(Mandatory)] [bool]$Recorded,
        # The directory the baseline is in.
        [Parameter(Mandatory)] [string]$Start,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    $relative = @($Name | Where-Object { $_ -and -not [System.IO.Path]::IsPathRooted($_) } | Select-Object -Unique)
    $gone = @($relative | Where-Object { -not [System.IO.File]::Exists((Resolve-PSCxWrittenPath -Path $_ -Root $Base)) })
    # A recorded directory holding any of the files is right, and so, for a guess, is the baseline's
    # own: a package that keeps its baseline beside it can delete a file the root also has.
    if ($Recorded ? ($gone.Count -lt $relative.Count) : $Base.Equals($Start, $PathComparison)) { return }
    foreach ($directory in @($Root) + @(Get-PSCxDirectoryAbove -Directory $Start)) {
        $there = @($gone | Where-Object { [System.IO.File]::Exists((Resolve-PSCxWrittenPath -Path $_ -Root $directory)) })
        if ($there.Count -eq 0) { continue }
        return "its names are read from '$Base', which does not hold $($there -join '; '), but '$directory' does. " +
            'The update would take them as deleted and drop their entries. ' + ($Recorded ?
            'Correct "directory" in the baseline, a path from the root of the repository, or, if those files are gone, delete their entries.' :
            'Run it from the directory the baseline was written in, or, if those files are gone, delete their entries first.')
    }
}

function Get-PSCxUnreadFile {
    # The files a baseline has entries for that are not among the given ones, each once.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # Named as this run's records are.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowNull()] [object[]]$Entry,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Read,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    $known = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::FromComparison($PathComparison))
    foreach ($file in $Read) { [void]$known.Add($file) }
    $Entry | ForEach-Object { [string]$_.file } | Where-Object { $_ -and -not $known.Contains($_) } | Select-Object -Unique
}

function Get-PSCxBaselineLossFault {
    # Why an update would lose entries it has no answer for, as text. Nothing when it loses none (#232).
    #
    # An update writes what the run measured, so an entry for a file the run did not read is left out.
    # That is right for a file that is gone and for one the config excludes. For any other, a narrower
    # -Path or a forgotten -Recurse would drop it, and the next whole run would fail on code nobody
    # touched. Refused, not kept: the gate refuses the same entries when it is given the same paths, so
    # a kept entry would only move the failure to the next run.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # Named as this run's records are.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowNull()] [object[]]$Entry,
        # The measured units: every file read has at least its script body.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]]$Unit,
        # The files the config left out of this run.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Excluded,
        # The directory the entries were written against, or empty when none of their files is there.
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Base,
        # The directory the baseline is in.
        [Parameter(Mandatory)] [string]$Start,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    $unread = @(Get-PSCxUnreadFile -Entry $Entry -Read (@($Unit | ForEach-Object { [string]$_.File }) + $Excluded) -PathComparison $PathComparison)
    # When none of the files is there, they are gone, or the run is in the wrong directory. From the
    # baseline's own directory or one above it they are taken as gone, or an update could never follow
    # a renamed folder. From anywhere else nothing says which.
    $unsure = -not $Base -and -not (@(Get-PSCxDirectoryAbove -Directory $Start) | Where-Object { $_.Equals($Root, $PathComparison) })
    $lost = @($unread | Where-Object {
            ($unsure -and -not [System.IO.Path]::IsPathRooted($_)) -or
            [System.IO.File]::Exists((Get-PSCxFullPath -Path $_ -Root $Root))
        })
    if ($lost.Count -eq 0) { return }
    return ("this run did not read $($lost -join '; '), and the update would drop the entries the baseline has for them. " +
        (Get-PSCxNameBaseHint -Base $Base) +
        'Run the update over every path the baseline covers, with -Recurse for subdirectories. If a file is no longer gated, delete its entries first.')
}

function Get-PSCxDirectoryToRecord {
    # What an update writes as `directory`: the directory the names are relative to, seen from the root of
    # the repository.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Base,
        [Parameter(Mandatory)] [pscustomobject]$Place,
        # The document, or $null for a baseline not written yet.
        [Parameter(Mandatory)] [AllowNull()] $Document
    )
    $repository = Get-PSCxRepositoryRoot -Directory $Place.Start
    if ($repository) { return [System.IO.Path]::GetRelativePath($repository, $Base).Replace([System.IO.Path]::DirectorySeparatorChar, '/') }
    # Without a repository what was recorded still holds, because the names are read from there.
    return $Place.Recorded ? $Document.directory : ''
}

function Write-PSCxBaselineFile {
    # Record every breaching, unaccepted unit at the score it has now -- refusing, first, to
    # record any of them worse than the file already does.
    #
    # That refusal is the whole ratchet. Without it, re-running with -UpdateBaseline absorbs
    # whatever regression the gate had just caught, and the file becomes a suppression list that
    # updates itself.
    # No SupportsShouldProcess. Its only caller is Test-PSComplexity, which has no -WhatIf to
    # forward, so the guard could never return false -- a branch that cannot fire looks exactly
    # like one that keeps passing, and it would sit here at 100% coverage saying nothing.
    [OutputType([void])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [ValidateNotNullOrEmpty()] [string]$Path,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]]$Unit,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]]$Accept,
        [Parameter(Mandatory)] [int]$MaxCyclomatic,
        [Parameter(Mandatory)] [int]$MaxCognitive,
        [Parameter(Mandatory)] [int]$MetricVersion,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison,
        # File -> ceilings, for the files a per-path override reaches (#164). Empty: the run's ceilings.
        [AllowEmptyCollection()] [hashtable]$FileCeiling = @{},
        # The files the config left out of this run: their entries go.
        [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Excluded = @(),
        # Record units the existing file has never seen (#152). Never needed to SEED a baseline or
        # to regenerate one across a metric change: there is nothing to add to.
        [switch]$AllowNew
    )
    # Absent is the ordinary first run, not an error: seeding a baseline is the reason this
    # switch exists.
    $existing = (Test-Path -LiteralPath $Path -PathType Leaf) ? (Read-PSCxDocument -Path $Path) : $null
    # Only compare against a file whose numbers still mean the same thing. When the metric
    # version has moved, the recorded scores are not smaller or larger -- they are answers to a
    # different question, and a ratchet cannot be enforced across that. Regenerating wholesale is
    # the fix, and the diff is where it gets reviewed.
    $comparable = $null -ne $existing -and -not (Get-PSCxBaselineDocumentFault -Document $existing `
            -MetricVersion $MetricVersion -SchemaVersion (Get-PSCxBaselineSchemaVersion))
    $place = Get-PSCxBaselinePlace -Document $existing -Path $Path -PathComparison $PathComparison
    if ($place.Fault) { throw $place.Fault }
    $root = $place.Root
    $start = $place.Start
    # As the file spells them, which reading the entries replaces.
    $names = @($existing.units | ForEach-Object { [string]$_.file })
    $base = Resolve-PSCxBaselineEntry -Document $existing -Place $place -PathComparison $PathComparison
    # Written against the directory the file already uses, so an update from another directory changes
    # scores and not every name in it.
    $against = $base ? $base : $root
    $misread = Get-PSCxDirectoryFault -Name $names -Base $against -Recorded ([bool]$place.Recorded) -Start $start -Root $root -PathComparison $PathComparison
    if ($misread) { throw "Refusing to update $Path : $misread" }
    # Across a metric version change too: the old numbers mean nothing there, but the file would still
    # lose the units nobody measured.
    $loss = Get-PSCxBaselineLossFault -Entry @($existing.units) -Unit $Unit -Excluded $Excluded -Base $base -Start $start -Root $root -PathComparison $PathComparison
    # On every way to write one, a first baseline included, and before anything that advises -AllowNew:
    # the gate would refuse the file this wrote.
    $unnamed = Get-PSCxBaselineIdentityFault -Unit @(Get-PSCxUnacceptedUnit -Unit $Unit -Accept $Accept `
            -MaxCyclomatic $MaxCyclomatic -MaxCognitive $MaxCognitive -PathComparison $PathComparison -FileCeiling $FileCeiling)
    # Both at once, so the second does not take another run to find.
    $refused = [string[]]@($loss, $unnamed) -ne ''
    if ($refused) { throw "Refusing to update $Path : $($refused -join ' Also: ')" }
    if ($comparable) {
        $map = Get-PSCxBaselineMap -Entry @($existing.units) -PathComparison $PathComparison
        $added = @(Get-PSCxBaselineAddition -Unit $Unit -Accept $Accept -MaxCyclomatic $MaxCyclomatic `
                -MaxCognitive $MaxCognitive -Map $map -PathComparison $PathComparison -FileCeiling $FileCeiling)
        $fault = Get-PSCxBaselineUpdateFault -Raised @(Get-PSCxBaselineRaise -Unit $Unit -Map $map) `
            -Added $added -AllowNew:$AllowNew
        if ($fault) { throw "Refusing to update $Path : $fault" }
        # Recorded on purpose, and still SAID: the diff should not be the only place a reviewer
        # can find a unit that joined the baseline.
        foreach ($a in $added) {
            Write-Warning "Recording $($a.File) $($a.Unit) at cyclomatic $($a.Cyclomatic), cognitive $($a.Cognitive): new to the baseline."
        }
    }
    # Said for the reason an addition is: the diff should not be the only place it shows. With the
    # directory, because a file can be there and still not be the one the baseline names.
    $dropped = @(Get-PSCxUnreadFile -Entry @($existing.units) -Read @($Unit | ForEach-Object { [string]$_.File }) -PathComparison $PathComparison)
    if ($dropped.Count -gt 0) {
        Write-Warning "Dropping the entries of $($dropped -join '; '): not there, or excluded by the config. The files the baseline names were looked up from '$against'."
    }
    $directory = Get-PSCxDirectoryToRecord -Base $against -Place $place -Document $existing
    $document = Get-PSCxBaselineDocument -Unit $Unit -Accept $Accept `
        -MaxCyclomatic $MaxCyclomatic -MaxCognitive $MaxCognitive `
        -MetricVersion $MetricVersion -SchemaVersion (Get-PSCxBaselineSchemaVersion) `
        -GeneratedAt (Get-Date) -PathComparison $PathComparison -FileCeiling $FileCeiling `
        -Directory $directory
    # Sorted again, because the names are what it is sorted by.
    foreach ($u in $document.units) {
        $u.file = Get-PSCxRelativePath -Path (Get-PSCxFullPath -Path $u.file -Root $root) -Root $against -PathComparison $PathComparison
    }
    $document.units = @($document.units | Sort-Object file, unit)
    Save-SharedDocument -Path $Path -Document $document
}
