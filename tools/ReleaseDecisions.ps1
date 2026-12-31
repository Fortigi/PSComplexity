# The pass/fail decisions behind the release gate, as pure functions over text.
#
# They live apart from the script that reads the files because a gate that quietly stops
# being able to fail looks exactly like a green build, and these are the checks standing
# between a hand-edited manifest and a gallery version that cannot be withdrawn. String
# comparison is free to test; it is also where an inversion hides.
#
# The decisions that are the same in Fortigi/PSMutant are in tools/shared, which is the same folder in
# both repositories. Loading this file loads those as well.
. (Join-Path -Path $PSScriptRoot -ChildPath 'shared/Versions.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'shared/Release.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'shared/Workflow.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'shared/GatePlan.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'shared/CiJobs.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'shared/ProcessState.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'shared/OlderHost.ps1')

function Get-PSCxSharedToolFault {
    # Every way the shared files here and in PSMutant are not the same. Each side is file name -> text, by
    # the name from the top of the repository.
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.IDictionary]$Ours,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.IDictionary]$Theirs
    )
    # Without this, two empty folders, or two that were not found, would count as the same.
    if ($Ours.Count -eq 0) { return [string[]]@('There are no shared files in PSComplexity, so nothing was compared.') }
    if ($Theirs.Count -eq 0) { return [string[]]@('There are no shared files in PSMutant, so nothing was compared.') }
    return [string[]]@(foreach ($name in @($Ours.Keys) + @($Theirs.Keys) | Sort-Object -Unique -CaseSensitive) {
            if ($name -cnotin $Theirs.Keys) { "$name is only in PSComplexity." }
            elseif ($name -cnotin $Ours.Keys) { "$name is only in PSMutant." }
            # Case counts, and line endings do not: those are the checkout's business.
            elseif (($Ours[$name] -replace "`r`n", "`n") -cne ($Theirs[$name] -replace "`r`n", "`n")) { "$name differs." }
        })
}

function Get-PSCxNewestVersion {
    # The newest released version in the changelog: the first `## [x.y.z]` heading, skipping
    # `## [Unreleased]`, which is not a version and must never be mistaken for one.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Lines)
    foreach ($line in $Lines) {
        if ($line -match '^##\s+\[(\d+\.\d+\.\d+)\]') { return $Matches[1] }
    }
    return $null
}

function Get-PSCxReleaseFault {
    # Every disagreement between the three sources, as sentences. Empty means consistent.
    #
    # All of them are collected rather than thrown one at a time, because a release is
    # prepared by hand and finding the second fault only after fixing the first costs
    # another full run.
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$ModuleVersion,
        [AllowNull()] [string]$ChangelogVersion,
        [AllowNull()] [string]$ConsumerNotes,
        [AllowNull()] [string]$ActualNotes,
        [AllowEmptyString()] [string]$ReleaseUrl
    )
    $faults = [System.Collections.Generic.List[string]]::new()

    if ([string]::IsNullOrWhiteSpace($ChangelogVersion)) {
        $faults.Add('CHANGELOG.md has no released version heading. Expected a line like "## [1.2.3] - date".')
        return $faults.ToArray()
    }
    if ($ModuleVersion -ne $ChangelogVersion) {
        $faults.Add("ModuleVersion is $ModuleVersion but the newest CHANGELOG heading is $ChangelogVersion. " +
            'Publishing would ship one version described by another.')
    }
    if ([string]::IsNullOrWhiteSpace($ConsumerNotes)) {
        $faults.Add("CHANGELOG.md has no '### For consumers' block under [$ChangelogVersion]. " +
            'That block is the source of the published release notes, so without it the gallery ' +
            'entry would say nothing about what changed.')
        return $faults.ToArray()
    }

    # The gallery list is built from the entries' headlines, so an opening paragraph without one
    # would be left out of it silently.
    if (-not $ConsumerNotes.TrimStart().StartsWith('**')) {
        $faults.Add("The '### For consumers' block under [$ChangelogVersion] does not open with a bold sentence. " +
            'Each entry opens with one, saying what changed: the gallery lists those sentences and nothing else.')
        return $faults.ToArray()
    }

    $expected = Get-GateGalleryNotes -Module PSComplexity -Version $ChangelogVersion -Notes $ConsumerNotes -ReleaseUrl $ReleaseUrl
    # Line endings normalised: the value spans lines now, and how git checks it out is not the
    # release's business. .gitattributes pins eol=lf as well.
    if (($ActualNotes -replace "`r`n", "`n") -ne $expected) {
        $faults.Add('The manifest ReleaseNotes do not match the CHANGELOG. Run ' +
            './tools/Test-PSCxRelease.ps1 -Apply to regenerate them from the changelog, which is the source.')
    }
    return $faults.ToArray()
}

function Get-PSCxTestRunError {
    # Everything that went wrong in a Pester run, one line each: failed tests, and errors on a block or
    # a file, which no test reports. For the scripts that run Pester silently, whose log would otherwise
    # name neither the test nor its error.
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Result)
    return [string[]]@(foreach ($part in @($Result.Failed) + @($Result.FailedBlocks) + @($Result.FailedContainers)) {
            if ($null -eq $part) { continue }
            $name = $part.ExpandedPath ? $part.ExpandedPath : [string]$part.Item
            # A test whose BeforeAll threw has no error of its own; its block has.
            $said = @($part.ErrorRecord | Where-Object { $_ } | ForEach-Object { (([string]$_.Exception.Message) -split '\r?\n' | Where-Object { $_.Trim() }) -join ' | ' })
            "[-] $name :: $($said ? ($said -join ' || ') : 'no error of its own')"
        })
}

function Get-PSCxSuiteLegFault {
    # Why this project's own suite does not count as passed on one PowerShell, or $null when it does.
    # The exit codes are the child's own: 1 is a failed test, 2 a Pester that did not work there.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Version,
        [Parameter(Mandatory)] [int]$ExitCode,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowNull()] [AllowEmptyString()] [object[]]$Output
    )
    $start = Get-GateHostStartFault -Version $Version -ExitCode $ExitCode -Output $Output
    if ($start) { return "PowerShell ${Version}: $start" }
    if ($ExitCode -eq 0) {
        # A test that ends the process also gives exit code 0. The child writes this line after the last test.
        if (@($Output | Where-Object { [string]$_ -match '^  PowerShell \S+: \d+ tests passed' }).Count -gt 0) { return $null }
        return "PowerShell ${Version}: the suite stopped before its end, although the exit code is 0. A test may have ended the process."
    }
    if ($ExitCode -eq 1) { return "PowerShell ${Version}: this project's own tests fail on it. They are named above." }
    return "PowerShell ${Version}: Pester could not run the suite on it (exit code $ExitCode), so nothing was proven. Not a module failure."
}

# The tests that cannot pass before PowerShell 7.4, each because of a tool and not because of the module.
$script:PSCxOlderHostGap = @(
    # Test-Json skips `const` and `if` there.
    'the published config schema.agrees with the module on {"schemaVersion": 2}'
    'the published report schema.refuses a measurement report that carries a verdict'
    # The pinned PSScriptAnalyzer does not load there.
    'the PSScriptAnalyzer rule module.warns once, on the unit over the ceiling, under its own rule name'
)

function Get-PSCxSuiteGapFault {
    # The tests that passed on this host and not on one other PowerShell, or $null when there is none
    # besides the listed ones. A leg without a failed test can still have skipped one, or never found it.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [version]$Version,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]]$HostPassed,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]]$LegPassed,
        [AllowEmptyCollection()] [string[]]$Gap = $script:PSCxOlderHostGap
    )
    if ($HostPassed.Count -eq 0) { return "PowerShell ${Version}: no test passed on this host, so there was nothing to compare with." }
    $known = $Version -lt [version]'7.4' ? $Gap : @()
    $lost = @($HostPassed | Where-Object { $_ -cnotin $LegPassed -and $_ -cnotin $known } | Select-Object -Unique)
    if ($lost) {
        return "PowerShell ${Version}: $($lost.Count) test(s) that pass on this host were skipped or not found: $($lost -join '; '). If the reason is a tool, list the test in `$script:PSCxOlderHostGap in tools/ReleaseDecisions.ps1."
    }
    $back = @($known | Where-Object { $_ -cin $LegPassed })
    if ($back) { return "PowerShell ${Version}: `$script:PSCxOlderHostGap lists test(s) that do pass on it: $($back -join '; '). Take them off the list." }
    return $null
}

# Paths NO expensive gate reads. A pull request made only of these cannot move a self-mutation
# verdict or a compatibility leg, so those gates can be skipped for it.
#
# An ALLOWLIST of what is safe, never a list of each gate's inputs. A forgotten input would then
# skip a gate that should have run -- a green build over something nothing checked -- where a
# forgotten safe path only costs a run nobody needed. Unknown means "runs".
$script:PSCxSkipSafePattern = @(
    '\.md$'
    '^examples/'
    '^LICENSE$'
    '^\.gitignore$'
    '^\.github/dependabot\.yml$'
    '^\.github/workflows/(code-scanning|pin-freshness|publish)\.yml$'
)

function Test-PSCxSkipSafePath {
    <#
    .SYNOPSIS
        Whether a changed path is one the named expensive gate cannot be affected by.
    .DESCRIPTION
        SelfMutation runs the module from its manifest against the covering suites the self config
        maps, so every OTHER test file is outside what it reads, and so is tools/ except the files
        that divide the run, judge it or decide whether it starts. Compatibility runs the whole
        suite on every other PowerShell, and the suite runs scripts from tools/, so only what no gate
        reads is outside it.

        Neither list mentions src/, schemas/, the manifest, the root module, pins.env or ci.yml,
        which is the point: those are not safe for either gate, so they run it.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [ValidateSet('SelfMutation', 'Compatibility')] [string]$Gate,
        [AllowEmptyCollection()] [string[]]$CoveringSuite = @()
    )
    # Forward slashes, because git reports them on both platforms and a covering suite in the
    # config is written that way; a backslash from a Windows caller would otherwise match nothing.
    $p = $Path -replace '\\', '/'
    foreach ($re in $script:PSCxSkipSafePattern) { if ($p -match $re) { return $true } }
    if ($Gate -eq 'SelfMutation') {
        if ($p -match '^tools/') { return $p -notmatch '^tools/(shared/|(MutationParts|Invoke-PSCxMutationPart|ReleaseDecisions|Get-PSCxGatePlan)\.ps1$)' }
        return ($p -match '^tests/') -and ($p -notin $CoveringSuite)
    }
    return $false
}

function Get-PSCxWorkflowKeyLine {
    # The lines of a workflow with everything blanked that cannot hold a key: comments, the text of
    # a `run: |` block, and the value of a one-line `run:` or `name:`. For the rules that refuse a
    # key by its word, because YAML can spell a key in more ways than a pattern can.
    #
    # In doubt a line is kept: a comment after a quote is not recognised as one. A word too many is
    # refused with a message; a key too few would pass in silence.
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Line)
    $block = -1
    return [string[]]@(foreach ($l in $Line) {
            $indent = $l.Length - $l.TrimStart().Length
            # The text of a block is indented deeper than the key that opened it.
            if ($block -ge 0 -and ($l.Trim() -eq '' -or $indent -gt $block)) { ''; continue }
            $block = -1
            $text = $l -replace '^([^"''#]*?)(^|\s)#.*$', '$1'
            if ($text -match '^( *(?:- +)?)[\w-]+:\s+[|>][-+\d]*\s*$') { $block = $Matches[1].Length }
            $text -replace '^( *(?:- +)?(?:run|name):\s).*$', '$1'
        })
}

function Get-PSCxSwallowedFailureFault {
    <#
    .SYNOPSIS
        The places in a workflow where a failure is reported as success, or not at all.
    .DESCRIPTION
        Waiting for a job is not enough when that job cannot report a failure. These edits do that
        without touching `needs`:

        - `continue-on-error` on a job or a step, which then counts as success. No step here may
          fail unseen, so there is no list of exceptions.
        - `exclude` in a matrix. The leg it drops, such as all of Windows, never runs, and the rest
          of the matrix still counts as success.
        - A job with an `os` matrix that does not run on `matrix.os`. Every leg then runs on one
          system, under names that say otherwise.
        - An `os` matrix that does not name both systems, or an `os` key in a form or place these rules
          do not read, such as one in quotes or under `include`.
        - A `shell` other than plain `pwsh`. One with a command line of its own can end with exit 0.
        - No `if: always()` on the aggregate. A failed job then SKIPS it, and GitHub accepts a
          skipped required check as passed.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Line,
        [string]$Aggregate = 'test'
    )
    $faults = [System.Collections.Generic.List[string]]::new()
    $job = ''
    $always = $false
    $osOf = [ordered]@{}
    $inOs = $false
    $runsOnOs = [System.Collections.Generic.List[string]]::new()
    foreach ($l in Get-PSCxWorkflowKeyLine -Line $Line) {
        if ($l -match '^  ([\w-]+):') { $job = $Matches[1] }
        if ($job -eq $Aggregate -and $l -match '^    if:\s*(always\(\)|\$\{\{\s*always\(\)\s*\}\})\s*$') { $always = $true }
        # The list may go on over the next lines, as `- windows-latest` or inside the brackets.
        if ($l -match '^        os:(.*)$') { $osOf[$job] = $Matches[1].Trim(); $inOs = $true }
        elseif ($inOs -and $l -match '^(?: {9,}|        (?=[-\]]))(.*)$') { $osOf[$job] = "$($osOf[$job]) $($Matches[1].Trim())".Trim() }
        elseif ($l.Trim()) { $inOs = $false }
        if ($l -match '(^|[\s{,])["'']?os["'']?\s*:' -and $l -notmatch '^        os:|exclude') {
            $faults.Add("The job '$job' has an os matrix that cannot be read: '$($l.Trim())'. Write it under 'matrix:' as os: [ubuntu-latest, windows-latest].")
        }
        if ($l -match '\bshell["'']?\s*:(.*)$' -and (ConvertFrom-GateYamlScalar -Text $Matches[1]) -cne 'pwsh') {
            $faults.Add("The job '$job' has the shell '$($Matches[1].Trim())', which can end well after a command failed. Write shell: pwsh.")
        }
        if ($l -match '^    runs-on:\s*\$\{\{\s*matrix\.os\s*\}\}\s*$') { $runsOnOs.Add($job) }
        if ($l -match 'continue-on-error') {
            $faults.Add("The job '$job' has continue-on-error, so a failure in it counts as success.")
        }
        if ($l -cmatch '\bexclude\b') {
            $faults.Add("The job '$job' has 'exclude', so a leg of its matrix can disappear while the job still counts as success.")
        }
    }
    foreach ($o in $osOf.Keys) {
        $names = @([regex]::Matches($osOf[$o], '[\w.-]*\w[\w.-]*').Value | Sort-Object)
        if (($names -join ' ') -cne 'ubuntu-latest windows-latest') {
            $faults.Add("The job '$o' has the os matrix '$($osOf[$o])', so it does not run on both systems. Write os: [ubuntu-latest, windows-latest].")
        }
        if ($o -notin $runsOnOs) {
            $faults.Add("The job '$o' has an os matrix but does not say 'runs-on: `${{ matrix.os }}', so its legs do not run on the systems they are named after.")
        }
    }
    if (-not $always) {
        $faults.Add("'$Aggregate' has no 'if: always()'. A failed job then skips it, and GitHub accepts a skipped required check as passed.")
    }
    return $faults.ToArray()
}

# The steps of ci.yml that may be skipped, and the exact condition each may have.
$script:PSCxStepCondition = @{
    'Cache downloaded PowerShell runtimes'                                     = "steps.plan.outputs.compatibility != 'false'"
    'PowerShell compatibility (every supported PowerShell, one leg per minor)' = "steps.plan.outputs.compatibility != 'false'"
    'Pester compatibility (every supported Pester, one leg per minor)'         = "steps.plan.outputs.compatibility != 'false'"
    'Self-assess (PSMutant mutation testing, one part)'                        = "steps.plan.outputs.selfmutation != 'false'"
}

# The steps each job of ci.yml must have. A step that is gone fails nothing.
$script:PSCxRequiredStep = @{
    gates      = @(
        'Gate plan (which expensive gates this change can affect)'
        'Module manifest is valid + imports'
        'CI parity (the capabilities both repos share)'
        'Release consistency (ModuleVersion, CHANGELOG, ReleaseNotes)'
        'Lint (PSScriptAnalyzer)'
        'Tests (reference scores + self-complexity gate)'
        'Order independence (the suite, reversed)'
        'Coverage gate (100%)'
        'Pester compatibility (every supported Pester, one leg per minor)'
    )
    mutation   = @(
        'Gate plan (which expensive gates this change can affect)'
        'Self-assess (PSMutant mutation testing, one part)'
    )
    powershell = @(
        'Gate plan (which expensive gates this change can affect)'
        'PowerShell compatibility (every supported PowerShell, one leg per minor)'
    )
    test       = @('Every job passed')
}

function Get-PSCxWorkflowStep {
    # Every step of a workflow: the Job it is in, its Name and Id, the Index of its first line, and
    # whether it Acts: it uses an action, or its command holds more than comments. An alias (`- *plan`)
    # has all but the first and the Index from the step its anchor marks.
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Line)
    $anchor = @{}
    $job = ''
    $step = $null
    $command = $false
    $steps = for ($i = 0; $i -lt $Line.Count; $i++) {
        $l = $Line[$i]
        if ($l -match '^  ([\w-]+):') { $job = $Matches[1]; $step = $null }
        if ($l -match '^      - \*([\w-]+)\s*(#.*)?$') {
            $of = $anchor[$Matches[1]]
            $step = $null
            [pscustomobject]@{ Job = $job; Name = $of.Name; Id = $of.Id; Acts = $of.Acts; Index = $i }
        }
        elseif ($l -match '^      - ') {
            $step = [pscustomobject]@{ Job = $job; Name = ''; Id = ''; Acts = $false; Index = $i }
            if ($l -match '^      - &([\w-]+)') { $anchor[$Matches[1]] = $step }
            $step
        }
        # The lines of a `run: |` are indented deeper than the key.
        if ($command -and $l -match '^\s*$|^ {9}') { if ($l -match '^\s*[^\s#]') { $step.Acts = $true }; continue }
        $command = $false
        if (-not $step -or $l -notmatch '^      (?:- |  )(name|id|run|uses):(.*)$') { continue }
        $key = $Matches[1]
        $value = ConvertFrom-GateYamlScalar -Text $Matches[2]
        if ($key -in 'name', 'id') { $step.$key = $value }
        elseif ($value -match '^[|>][-+\d]*$') { $command = $true }
        elseif ($value) { $step.Acts = $true }
    }
    return $steps
}

function Get-PSCxStepFault {
    <#
    .SYNOPSIS
        The steps a workflow has lost: one a job must have, one that does nothing any more, one a
        condition reads from, or a whole list this file cannot read.
    .DESCRIPTION
        None fails by itself. A deleted or an emptied step leaves its job green. And `steps.plan.outputs.x` is
        empty, not an error, when no earlier step of the same job has the id `plan`, so the condition
        is decided without the plan's answer.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Line,
        [hashtable]$Required = $script:PSCxRequiredStep
    )
    $steps = @(Get-PSCxWorkflowStep -Line $Line)
    $faults = [System.Collections.Generic.List[string]]::new()
    foreach ($job in $Required.Keys | Sort-Object) {
        $has = @($steps | Where-Object { $_.Job -eq $job })
        foreach ($name in $Required[$job]) {
            if ($name -notin $has.Name) {
                $faults.Add("The job '$job' has no step '$name'. If it was renamed or removed on purpose, change `$script:PSCxRequiredStep in tools/ReleaseDecisions.ps1 too.")
            }
        }
    }
    foreach ($s in $steps) {
        if (-not $s.Acts) { $faults.Add("The step '$($s.Name)' of the job '$($s.Job)', on line $($s.Index + 1), has no command and uses no action, so it does nothing and passes.") }
    }
    $job = ''
    $first = $false
    for ($i = 0; $i -lt $Line.Count; $i++) {
        if ($Line[$i] -match '^\s*(#|$)') { continue }
        # Every rule about steps reads them at one depth, so a list at another would be checked by none.
        if ($first -and $Line[$i] -notmatch '^      - ') {
            $faults.Add("The steps of the job '$job' cannot be read, so nothing checks their conditions. Indent each with six spaces: '      - name: ...'.")
        }
        if ($Line[$i] -match '^  ([\w-]+):') { $job = $Matches[1] }
        $first = $Line[$i] -match '^    ["'']?steps["'']?\s*:'
        foreach ($m in [regex]::Matches($Line[$i], '\bsteps\.([\w-]+)\.')) {
            # The step this line is in does not count: its own outputs do not exist yet.
            $before = @($steps | Where-Object { $_.Job -eq $job -and $_.Index -le $i } | Select-Object -SkipLast 1)
            if ($m.Groups[1].Value -cnotin $before.Id) {
                $faults.Add("Line $($i + 1) reads steps.$($m.Groups[1].Value), but no earlier step of the job '$job' has that id. Its outputs are then empty, so the condition is decided without them.")
            }
        }
    }
    return $faults.ToArray()
}

function Get-PSCxHiddenFailureFault {
    # Every rule about what the last job of ci.yml could miss, as one list for the script and the tests.
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Line)
    return [string[]]@(
        Get-GateUngatedJobFault -Line $Line
        Get-PSCxSwallowedFailureFault -Line $Line
        Get-GateStepConditionFault -Line $Line -Allowed $script:PSCxStepCondition -ListName '$script:PSCxStepCondition in tools/ReleaseDecisions.ps1'
        Get-PSCxStepFault -Line $Line
    )
}

function Get-PSCxGatePlan {
    # Which expensive gates a change can affect, and why, so that a pull request with only documentation
    # does not pay for a self-mutation run it cannot move. Get-GateRunPlan decides from the files each reads.
    #
    # Out: SelfMutation and Compatibility booleans, and Reason: one line per decision, for the log.
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$EventName,
        [AllowNull()] [AllowEmptyCollection()] [string[]]$ChangedPath,
        [AllowEmptyCollection()] [string[]]$CoveringSuite = @()
    )
    $paths = @($ChangedPath | Where-Object { $_ })
    $read = [ordered]@{}
    foreach ($g in 'SelfMutation', 'Compatibility') {
        $read[$g] = @($paths | Where-Object { -not (Test-PSCxSkipSafePath -Path $_ -Gate $g -CoveringSuite $CoveringSuite) })
    }
    $plan = Get-GateRunPlan -EventName $EventName -ChangedPath $paths -Read $read
    return [pscustomobject]@{ SelfMutation = $plan.Run.SelfMutation; Compatibility = $plan.Run.Compatibility; Reason = $plan.Reason }
}
