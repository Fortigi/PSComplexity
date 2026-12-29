<#
.SYNOPSIS
    Report where tools/shared differs from the same folder in PSMutant.

.DESCRIPTION
    Both repositories hold the same files there, and nothing else keeps them the same: each one's own
    checks pass on its own copy. Reports rather than throws, because which of the two is right is a
    decision. The weekly workflow turns the output into an issue.

.PARAMETER OtherRoot
    A checkout of Fortigi/PSMutant.

.OUTPUTS
    [string[]] one sentence per difference. Empty means the folders are the same.
#>
[CmdletBinding()]
[OutputType([string[]])]
param([Parameter(Mandatory)] [string]$OtherRoot)

$ErrorActionPreference = 'Stop'
. (Join-Path -Path $PSScriptRoot -ChildPath 'ReleaseDecisions.ps1')
if (-not (Test-Path -LiteralPath $OtherRoot -PathType Container)) { throw "There is no checkout of PSMutant at '$OtherRoot'." }

function Read-SharedFolder {
    # File name, relative and with forward slashes, to text. Empty when the folder is not there.
    [OutputType([System.Collections.IDictionary])]
    param([string]$Root)
    # Two names that differ only in case are two files on Linux, where the workflows run.
    $text = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    $folder = Join-Path -Path $Root -ChildPath 'tools/shared'
    if (Test-Path -LiteralPath $folder) {
        $folder = (Resolve-Path -LiteralPath $folder).ProviderPath
        foreach ($file in Get-ChildItem -LiteralPath $folder -Recurse -File -Force) {
            $name = [System.IO.Path]::GetRelativePath($folder, $file.FullName).Replace('\', '/')
            $text[$name] = [System.IO.File]::ReadAllText($file.FullName)
        }
    }
    return $text
}

$ours = Read-SharedFolder -Root (Split-Path -Parent $PSScriptRoot)
$theirs = Read-SharedFolder -Root $OtherRoot
return Get-PSCxSharedToolFault -Ours $ours -Theirs $theirs
