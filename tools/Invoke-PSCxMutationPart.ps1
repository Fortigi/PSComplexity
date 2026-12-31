# One part of the self-mutation gate, as one CI machine runs it. Throws when the part does not hold.
# The gate has passed only when EVERY part has; one part alone says nothing about the module.
#
#   ./tools/Invoke-PSCxMutationPart.ps1 -Part scan-and-gate -Of 2
#
# To run the whole gate in one go, use the self config itself:
#   Invoke-PSMutation -ConfigFile ./psmutant.self.config.json -SourceRoot .
[CmdletBinding()]
param(
    # A name from Get-GateMutationPart.
    [Parameter(Mandatory)] [string]$Part,
    # How many parts the caller runs. Compared with how many there are, so a workflow that runs
    # fewer fails in every part instead of leaving one out unnoticed.
    [Parameter(Mandatory)] [int]$Of
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
. (Join-Path -Path $PSScriptRoot -ChildPath 'MutationParts.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'ReleaseDecisions.ps1')

foreach ($name in 'Pester', 'PSMutant') {
    $version = Get-GatePin -Name "$($name.ToUpperInvariant())_VERSION" -Path (Join-Path $repo '.github/pins.env')
    Import-Module $name -RequiredVersion $version -Force
}

$base = Get-Content -LiteralPath (Join-Path $repo 'psmutant.self.config.json') -Raw | ConvertFrom-Json
$fault = Get-PSCxCoveredLineFault -BaseConfig $base
if ($fault) { throw $fault }
$parts = @(Get-GateMutationPart -Mutate @($base.mutate) -NamedPart $script:PSCxMutationNamedPart)
$fault = Get-GateMutationPartFault -Requested $Part -Of $Of -Name @($parts.Name)
if ($fault) { throw $fault }
$mine = $parts | Where-Object { $_.Name -eq $Part }

$config = Get-GateMutationPartConfig -BaseConfig $base -Part $mine -ReportPath "reports/ps-mutation-self-$Part.json"
$configFile = Join-Path ([System.IO.Path]::GetTempPath()) "pscx-mutation-part-$([guid]::NewGuid().ToString('N')).json"
try {
    $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $configFile -Encoding utf8
    Write-Output "Part $Part, one of ${Of}: $($mine.File -join ', ')"
    $result = Invoke-PSMutation -ConfigFile $configFile -SourceRoot $repo -Quiet
}
finally { Remove-Item -LiteralPath $configFile -Force -ErrorAction SilentlyContinue }

Write-Output "Self mutation score, part ${Part}: $($result.Score)% ($($result.Killed)/$($result.Total))"
$fault = Get-GateSelfMutationFault -Result $result
if ($fault) { throw $fault }
