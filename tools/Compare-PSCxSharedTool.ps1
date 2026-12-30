<#
.SYNOPSIS
    Report where the files that are shared with PSMutant differ from the ones there.

.DESCRIPTION
    Both repositories hold the same files in tools/shared and in src/shared, and the same test file for
    each file in src/shared. Nothing else keeps them the same: each one's own checks pass on its own
    copy. Reports rather than throws, because which of the two is right is a decision. The weekly
    workflow turns the output into an issue.

.PARAMETER OtherRoot
    A checkout of Fortigi/PSMutant.

.OUTPUTS
    [string[]] one sentence per difference. Empty means the files are the same.
#>
[CmdletBinding()]
[OutputType([string[]])]
param([Parameter(Mandatory)] [string]$OtherRoot)

$ErrorActionPreference = 'Stop'
. (Join-Path -Path $PSScriptRoot -ChildPath 'ReleaseDecisions.ps1')
if (-not (Test-Path -LiteralPath $OtherRoot -PathType Container)) { throw "There is no checkout of PSMutant at '$OtherRoot'." }

function Read-SharedFile {
    # File name from the top of the repository, with forward slashes, to text. Empty when there are none.
    [OutputType([System.Collections.IDictionary])]
    param([string]$Root)
    $Root = (Resolve-Path -LiteralPath $Root).ProviderPath
    # Two names that differ only in case are two files on Linux, where the workflows run.
    $text = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    $files = foreach ($folder in 'tools/shared', 'src/shared') {
        $full = Join-Path -Path $Root -ChildPath $folder
        if (-not (Test-Path -LiteralPath $full)) { continue }
        foreach ($file in Get-ChildItem -LiteralPath $full -Recurse -File -Force) {
            $file.FullName
            $test = Join-Path -Path $Root -ChildPath "tests/$($file.BaseName).Tests.ps1"
            # A missing test file has no name here, and so shows as one that only the other side has.
            if ($folder -eq 'src/shared' -and (Test-Path -LiteralPath $test)) { $test }
        }
    }
    foreach ($file in $files) {
        $text[[System.IO.Path]::GetRelativePath($Root, $file).Replace('\', '/')] = [System.IO.File]::ReadAllText($file)
    }
    return $text
}

$ours = Read-SharedFile -Root (Split-Path -Parent $PSScriptRoot)
$theirs = Read-SharedFile -Root $OtherRoot
return Get-PSCxSharedToolFault -Ours $ours -Theirs $theirs
