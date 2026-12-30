# Dividing the self-mutation run over two CI machines, as functions.
#
# The parts TOGETHER are the gate, so the one thing that must never happen is a source file in no
# part: every part would pass and nobody would have looked at it. Two choices prevent that:
#
#   * Only one part names its files. The other holds every file the first does not name, so a new
#     source file is mutated without anybody remembering this list.
#   * An equivalence declaration about a file that is not mutated is refused, because no part
#     would judge it.
#
# Files are never cut in pieces, so each mutant is judged by the same covering suite, against the
# same declarations, as in a whole run.

# The scan, the two public commands, and the files closest to them: about half of the mutants' time. Only the balance between the two machines depends on this list,
# never what is mutated.
$script:PSCxScanAndGateFile = @(
    'src/AnalyzerRule.ps1'
    'src/BaselineFile.ps1'
    'src/Change.ps1'
    'src/Measure-PSComplexity.ps1'
    'src/Scan.ps1'
)

function Get-PSCxMutationPart {
    # Every part of the self-mutation run: its Name and the File list it mutates.
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        # The self config's whole mutate list.
        [Parameter(Mandatory)] [string[]]$Mutate,
        [string[]]$NamedFile = $script:PSCxScanAndGateFile
    )
    foreach ($f in $NamedFile) {
        if ($f -notin $Mutate) { throw "tools/MutationParts.ps1 names '$f', which the self config does not mutate. Correct the name, or take it out." }
    }
    $rest = [string[]]@($Mutate | Where-Object { $_ -notin $NamedFile })
    [pscustomobject]@{ Name = 'scan-and-gate'; File = [string[]]$NamedFile }
    # A part with nothing in it has nothing to run, and a mutation config refuses an empty list.
    if ($rest.Count -gt 0) { [pscustomobject]@{ Name = 'other-files'; File = $rest } }
}

function Get-PSCxMutationPartConfig {
    # The self config narrowed to one part's files, with every other setting unchanged.
    #
    # Everything not narrowed is copied, rather than a list of keys worth copying: a setting added
    # to the self config later then applies to the parts too, instead of being dropped in silence.
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    [CmdletBinding()]
    param(
        # The self config, parsed from JSON.
        [Parameter(Mandatory)] $BaseConfig,
        # One object from Get-PSCxMutationPart.
        [Parameter(Mandatory)] $Part,
        [Parameter(Mandatory)] [string]$ReportPath
    )
    # A part runs only its own files' suites. Code that only another file's suite reaches would then
    # be uncovered here and covered in a whole run, and its mutants would vanish from both parts.
    if ($BaseConfig.coveredLinesOnly -ne $false) {
        throw 'The self config must set coveredLinesOnly to false. With it on, a part leaves out every mutant that only the other part''s suites reach, and still scores 100%.'
    }
    $equivalents = [ordered]@{}
    foreach ($d in $BaseConfig.equivalents.PSObject.Properties) {
        # The whole "file:" prefix, because the rest of a key may hold colons too.
        $owner = @($BaseConfig.mutate | Where-Object { $d.Name.StartsWith("${_}:") })
        if ($owner.Count -eq 0) { throw "The equivalence declaration '$($d.Name)' names no file in mutate, so no part of the run would judge it." }
        if ($owner[0] -in $Part.File) { $equivalents[$d.Name] = $d.Value }
    }
    # Left under `tests` and taken out of `mutate`, a file is in no part. A whole run refuses it too.
    $stray = @($BaseConfig.tests.PSObject.Properties.Name | Where-Object { $_ -notin $BaseConfig.mutate })
    if ($stray) { throw "The self config maps tests to files it does not mutate: $($stray -join ', '). No part of the run would mutate them." }
    $tests = [ordered]@{}
    foreach ($f in $Part.File) {
        $entry = $BaseConfig.tests.PSObject.Properties[$f]
        if ($null -eq $entry) { throw "The self config maps no covering suite to '$f'." }
        $tests[$f] = [string[]]@($entry.Value)
    }
    $out = [ordered]@{}
    foreach ($p in $BaseConfig.PSObject.Properties) {
        # Comments argue about the whole config, not about one part of it.
        if ($p.Name -notmatch '^_') { $out[$p.Name] = $p.Value }
    }
    $out['mutate'] = [string[]]$Part.File
    $out['tests'] = $tests
    $out['equivalents'] = $equivalents
    $out['reportPath'] = $ReportPath
    return $out
}
