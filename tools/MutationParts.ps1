# How the self-mutation run is divided over two CI machines, for shared/MutationDivision.ps1. The files
# that are not named here form a part of their own, so a new source file is mutated without anybody
# remembering this list.
. (Join-Path -Path $PSScriptRoot -ChildPath 'shared/MutationDivision.ps1')

# The scan, the two public commands, and the files closest to them: about half of the mutants' time. Only
# the balance between the two machines depends on this list, never what is mutated.
$script:PSCxMutationNamedPart = [ordered]@{
    'scan-and-gate' = @(
        'src/AnalyzerRule.ps1'
        'src/BaselineFile.ps1'
        'src/Change.ps1'
        'src/Measure-PSComplexity.ps1'
        'src/Scan.ps1'
    )
}

function Get-PSCxCoveredLineFault {
    # Why the self config cannot be divided, or $null when it can.
    #
    # A part runs only its own files' suites. Code that only another file's suite reaches would then be
    # uncovered there and covered in a whole run, and its mutants would vanish from both parts.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $BaseConfig)
    if ($BaseConfig.coveredLinesOnly -eq $false) { return $null }
    return 'The self config must set coveredLinesOnly to false. With it on, a part leaves out every mutant that only the other part''s suites reach, and still scores 100%.'
}
