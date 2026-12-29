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

function Resolve-PSCxBaselineEntry {
    # The baseline's entries named as this run's records are, in place, and the directory they were
    # written against -- nothing when no file they name is there.
    #
    # An entry's file is relative to the directory the gate ran in when the baseline was written. The
    # baseline can say that nowhere, so it is looked for: here first, then beside the baseline and up.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # The document, or $null for a baseline not written yet.
        [Parameter(Mandatory)] [AllowNull()] $Document,
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    $root = Get-PSCxWorkingRoot
    $start = Split-Path -Parent (Get-PSCxFullPath -Path $Path -Root $root)
    return Resolve-PSCxEntryFile -Entry @($Document.units) -Start $start -Root $root -PathComparison $PathComparison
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

    $base = Resolve-PSCxBaselineEntry -Document $document -Path $Path -PathComparison $PathComparison
    $entries = @(Select-PSCxScopedEntry -Entry @($document.units) -Unit $Unit -Filtered $Filtered -PathComparison $PathComparison)
    # Thrown, not returned as a failing gate. A baseline entry that no longer describes the run
    # is a fault in the policy rather than a complaint about the code, and reporting it as a
    # failure would send somebody to refactor a unit that is fine.
    $faults = @($entries | Get-PSCxBaselineFault -Unit $Unit -Accept $Accept `
            -MaxCyclomatic $MaxCyclomatic -MaxCognitive $MaxCognitive -PathComparison $PathComparison -FileCeiling $FileCeiling)
    if ($faults.Count -gt 0) {
        # No file of the baseline is there: the run is most likely in the wrong directory, and nobody
        # should go looking for a renamed function.
        $hint = $base ? '' : ("None of the files it names is there, seen from '$(Get-PSCxWorkingRoot)' or from the " +
            "baseline's own directory up. They are relative to the directory the gate ran in when it was written, so run it there. ")
        throw ("The baseline $Path does not describe this run: " + ($faults -join '; ') + '. ' + $hint +
            'A ratchet that has stopped matching is a suppression list, so it fails here rather than ageing quietly.')
    }
    return Get-PSCxBaselineMap -Entry $entries -PathComparison $PathComparison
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
    $root = Get-PSCxWorkingRoot
    $base = Resolve-PSCxBaselineEntry -Document $existing -Path $Path -PathComparison $PathComparison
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
    $document = Get-PSCxBaselineDocument -Unit $Unit -Accept $Accept `
        -MaxCyclomatic $MaxCyclomatic -MaxCognitive $MaxCognitive `
        -MetricVersion $MetricVersion -SchemaVersion (Get-PSCxBaselineSchemaVersion) `
        -GeneratedAt (Get-Date) -PathComparison $PathComparison -FileCeiling $FileCeiling
    # Written against the directory the file already uses, so an update from another directory changes
    # scores and not every name in it. Sorted again, because the names are what it is sorted by.
    foreach ($u in $document.units) {
        $u.file = Get-PSCxRelativePath -Path (Get-PSCxFullPath -Path $u.file -Root $root) -Root ($base ? $base : $root) -PathComparison $PathComparison
    }
    $document.units = @($document.units | Sort-Object file, unit)
    Save-PSCxDocument -Path $Path -Document $document
}
