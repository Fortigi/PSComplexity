# The pass/fail decisions behind the release gate, as pure functions over text.
#
# They live apart from the script that reads the files because a gate that quietly stops
# being able to fail looks exactly like a green build, and these are the checks standing
# between a hand-edited manifest and a gallery version that cannot be withdrawn. String
# comparison is free to test; it is also where an inversion hides.

function Get-PSCxNewestVersion {
    # The newest released version in the changelog: the first `## [x.y.z]` heading, skipping
    # `## [Unreleased]`, which is not a version and must never be mistaken for one.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Lines)
    foreach ($line in $Lines) {
        if ($line -match '^##\s*\[(\d+\.\d+\.\d+)\]') { return $Matches[1] }
    }
    return $null
}

function Get-PSCxConsumerNotes {
    # The `### For consumers` block under a given version heading, its paragraphs intact.
    #
    # Returns $null when the version has no such block, so the caller can refuse rather than
    # publish an empty field. A gate that treats "absent" as "nothing to check" is the shape
    # this whole script exists to remove.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '',
        Justification = 'Notes is a mass noun and names the manifest field these become. A singular "ConsumerNote" would name something that does not exist.')]
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Lines,
        [Parameter(Mandatory)] [string]$Version
    )
    $inVersion = $false
    $inBlock = $false
    $body = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $Lines) {
        if ($line -match '^##\s*\[') {
            # A new version heading ends the previous one. Reached while collecting, it
            # means the block ran to the end of its section.
            if ($inBlock) { break }
            $inVersion = $line -match ('^##\s*\[' + [regex]::Escape($Version) + '\]')
            continue
        }
        if (-not $inVersion) { continue }
        if ($line -match '^###\s') {
            if ($inBlock) { break }
            $inBlock = $line -match '^###\s+For consumers\s*$'
            continue
        }
        if ($inBlock) { $body.Add($line) }
    }
    if (-not $inBlock -and $body.Count -eq 0) { return $null }

    # Kept as lines, not collapsed to one: the blank line between two entries is what
    # Get-PSCxReleaseHeadline splits on, and a single line has no entries left to find.
    return ($body -join "`n").Trim()
}

function Get-PSCxReleaseHeadline {
    # Pure: the bold opening sentence of each entry in a consumer block, as plain text.
    #
    # The gallery prints ReleaseNotes as text -- it keeps line breaks and renders no Markdown --
    # so the whole block arrived there as literal ** and backticks, broken mid-sentence where the
    # changelog wraps. Every entry opens with one bold sentence saying what changed, which is the
    # list a reader deciding whether to upgrade wants; the rest is on the GitHub release.
    #
    # An entry is a paragraph that OPENS bold. A paragraph that does not is the previous entry
    # continuing, and bold text later in a paragraph is emphasis, not a headline.
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string]$Notes)
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($paragraph in (($Notes -replace "`r`n", "`n") -split '\n[ \t]*\n')) {
        $flat = ($paragraph -replace '\s+', ' ').Trim()
        if ($flat -notmatch '^\*\*(.+?)\*\*') { continue }
        # Plain text: a link keeps its words, code loses its backticks.
        $out.Add(($Matches[1] -replace '\[([^\]]+)\]\([^)]*\)', '$1' -replace '`', '').Trim())
    }
    return $out.ToArray()
}

function Get-PSCxReleaseSection {
    # Pure: everything under one version's heading, up to the next version heading, as Markdown.
    # The GitHub release carries it, where it renders; $null when there is no such heading.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Lines,
        [Parameter(Mandatory)] [string]$Version
    )
    $body = $null
    foreach ($line in $Lines) {
        if ($line -match '^##\s*\[') {
            if ($null -ne $body) { break }
            if ($line -match ('^##\s*\[' + [regex]::Escape($Version) + '\]')) {
                $body = [System.Collections.Generic.List[string]]::new()
            }
            continue
        }
        if ($null -ne $body) { $body.Add($line) }
    }
    if ($null -eq $body) { return $null }
    return ($body -join "`n").Trim()
}

function Get-PSCxExpectedReleaseNotes {
    # What the manifest's ReleaseNotes must contain, derived from the changelog: the module and
    # version, so a reader of the gallery page knows which release they are looking at, then one
    # line per entry -- its headline -- and a link to the GitHub release, which has the rest.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '',
        Justification = 'ReleaseNotes is the name of the manifest field this produces. A singular "ReleaseNote" would name something that does not exist.')]
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Version,
        [Parameter(Mandatory)] [string]$Notes,
        [AllowEmptyString()] [string]$ReleaseUrl
    )
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.AddRange([string[]]@("PSComplexity $Version", ''))
    foreach ($headline in (Get-PSCxReleaseHeadline -Notes $Notes)) { $lines.Add("- $headline") }

    # A link, because this field is read where a browser may not be -- `Find-Module | Select
    # ReleaseNotes` in a console -- and the summary has to stand alone there while still
    # leading somewhere complete. Appended rather than substituted for that reason.
    if (-not [string]::IsNullOrWhiteSpace($ReleaseUrl)) { $lines.AddRange([string[]]@('', "Full release notes: $ReleaseUrl")) }
    return $lines -join "`n"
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

    $expected = Get-PSCxExpectedReleaseNotes -Version $ChangelogVersion -Notes $ConsumerNotes -ReleaseUrl $ReleaseUrl
    # Line endings normalised: the value spans lines now, and how git checks it out is not the
    # release's business. .gitattributes pins eol=lf as well.
    if (($ActualNotes -replace "`r`n", "`n") -ne $expected) {
        $faults.Add('The manifest ReleaseNotes do not match the CHANGELOG. Run ' +
            './tools/Test-PSCxRelease.ps1 -Apply to regenerate them from the changelog, which is the source.')
    }
    return $faults.ToArray()
}

function Get-PSCxStaleVersionFault {
    <#
    .SYNOPSIS
        The fault, if any, when main claims a version that has already shipped.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$ModuleVersion,
        [Parameter(Mandatory)] [bool]$IsPublished,
        [Parameter(Mandatory)] [bool]$HasUnreleasedContent
    )
    # The question that stays open after ModuleVersion, the newest heading and ReleaseNotes
    # all agree: HAS the version they agree on already shipped? It once had -- main stood at
    # 0.2.0 with 0.2.0 on the gallery and merged work sitting under [Unreleased], and every
    # gate passed. Two people installing "0.2.0", one from the gallery and one from a clone,
    # got different code with nothing in the repo able to tell them apart.
    #
    # BOTH conditions, because either alone is a normal state. Sitting on a published version
    # with nothing unreleased is exactly where a repo rests between releases; unreleased work
    # under a version not yet shipped is a release being prepared. Only the pair is wrong.
    if (-not $IsPublished) { return $null }
    if (-not $HasUnreleasedContent) { return $null }
    return ("ModuleVersion $ModuleVersion is already on the gallery, and CHANGELOG.md has " +
        "unreleased entries above it. Anyone installing $ModuleVersion gets different code " +
        "depending on whether they took it from the gallery or from this repository. Bump " +
        "ModuleVersion and give the entries their own heading.")
}

function Get-PSCxVersionMinor {
    # 'MAJOR.MINOR' for a version string, or $null when it is not one.
    #
    # Its own function because every tier below groups by it, and because a gallery feed answers
    # with prerelease strings like '6.2.0-beta1' that [version] refuses outright -- taking the part
    # before the dash keeps one bad entry from failing the whole check.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string]$Version)
    if ($Version.Split('-')[0] -match '^(\d+)\.(\d+)') { return "$($Matches[1]).$($Matches[2])" }
    return $null
}

function Get-PSCxVersionListFault {
    <#
    .SYNOPSIS
        Every way a per-minor compatibility list has fallen behind what has been released.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Name,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]]$Ours,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]]$Available,
        # Minors deliberately not covered, each of which must still exist and still be uncovered.
        [AllowEmptyCollection()] [string[]]$ExemptMinor = @()
    )
    # A single pin is stale when something newer exists. A LIST is stale in three ways, and they are
    # three different decisions -- bumping a patch is mechanical, adding a minor is a small choice,
    # and a whole new major may not run at all. Flattening them into "something is newer" would put
    # the same weight on all three, and the one that matters would be read as noise.
    $faults = [System.Collections.Generic.List[string]]::new()
    if (-not $Ours) { return [string[]]@("$Name has no compatibility versions pinned.") }
    # "Could not look" is not "nothing newer", for the same reason it is not in Get-PSCxStalePinFault:
    # a checker that reads an unreachable feed as good news stops being able to fail.
    if (-not $Available) {
        return [string[]]@("$Name compatibility versions could not be checked; the feed did not answer, so freshness is unknown.")
    }

    $ourMinors = @($Ours | ForEach-Object { Get-PSCxVersionMinor -Version $_ } | Where-Object { $_ })

    # The promise is open-ended UPWARD and bounded downward, so everything below the floor is out of
    # scope rather than uncovered. Without this the first run reported Pester 3.0 through 4.10 and
    # two whole majors as gaps -- versions the module never claimed and which predate the assertion
    # style the suite is written in.
    #
    # The floor is the lowest leg rather than a separate pin, because the list IS the compatibility
    # claim everywhere else in this repo, and a second source for the same number is a second thing
    # to keep in step. It cannot drift silently: tests/Release.Tests.ps1 asserts the floor's minor is
    # present, and for PowerShell ties it to the manifest's own PowerShellVersion.
    $floor = @($ourMinors | Sort-Object { [version]$_ })[0]
    $availMinors = @($Available | ForEach-Object { Get-PSCxVersionMinor -Version $_ } |
            Where-Object { $_ -and [version]$_ -ge [version]$floor } | Sort-Object -Unique)

    # Tier 1 -- a leg that is no longer the newest patch of its own minor. The rule for these lists
    # is the newest patch of every minor, with no exception, so this needs no judgement to act on.
    foreach ($leg in $Ours) {
        $minor = Get-PSCxVersionMinor -Version $leg
        $newest = @($Available | Where-Object { (Get-PSCxVersionMinor -Version $_) -eq $minor } |
                Sort-Object { [version]($_.Split('-')[0]) })[-1]
        if ($newest -and [version]($newest.Split('-')[0]) -gt [version]($leg.Split('-')[0])) {
            $faults.Add("PATCH: $Name leg $leg is superseded by $newest.")
        }
    }
    # Tier 2 -- a released minor no leg covers. The promise has no upper bound, so this is a version
    # already claimed and not proven.
    foreach ($m in $availMinors) {
        if ($m -in $ourMinors -or $m -in $ExemptMinor) { continue }
        $faults.Add("MINOR: $Name $m has been released and no leg covers it.")
    }
    # Tier 3 -- a whole major nobody covers. Stated separately because it is the one that may not be
    # a bump at all: a major is where a construct disappears rather than appears.
    $ourMajors = @($ourMinors | ForEach-Object { $_.Split('.')[0] } | Sort-Object -Unique)
    foreach ($maj in @($availMinors | ForEach-Object { $_.Split('.')[0] } | Sort-Object -Unique)) {
        if ($maj -in $ourMajors) { continue }
        $faults.Add("MAJOR: $Name $maj.x exists and nothing tests it. Decide whether the supported range still means what it says.")
    }
    # An exemption is a claim, and a claim that stopped describing anything is how a list quietly
    # widens. Same rule as a stale equivalence declaration: it fails rather than being ignored.
    foreach ($ex in $ExemptMinor) {
        if ($ex -notin $availMinors) { $faults.Add("EXEMPTION: $Name $ex is exempted but has never been released.") }
        elseif ($ex -in $ourMinors) { $faults.Add("EXEMPTION: $Name $ex is exempted and also covered by a leg; one of the two is wrong.") }
    }
    return $faults.ToArray()
}

function Test-PSCxHasUnreleasedContent {
    <#
    .SYNOPSIS
        Whether the [Unreleased] heading has anything under it.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Lines)
    # Scanned in one pass, in the same style as Get-PSCxConsumerNotes: enter at the
    # [Unreleased] heading, leave at the next `## [` heading of any kind.
    $inside = $false
    foreach ($line in $Lines) {
        if ($line -match '^##\s*\[Unreleased\]') { $inside = $true; continue }
        if ($inside -and $line -match '^##\s*\[') { return $false }
        # Any non-blank line counts. A section holding only whitespace is the resting state
        # between releases and must not read as pending work.
        if ($inside -and -not [string]::IsNullOrWhiteSpace($line)) { return $true }
    }
    return $false
}

function Get-PSCxExemptHostFault {
    <#
    .SYNOPSIS
        The faults, if any, when an exempted PowerShell minor is not the one this host runs.
    .DESCRIPTION
        PS_COMPAT_EXEMPT_MINORS gives a minor no downloaded compatibility leg, on the argument
        that it is the runners' own PowerShell and the ordinary suite already runs under it. The
        freshness watcher checks that an exemption was released and is not also a leg; neither
        check sees the runner image move on. When it does, the new minor is reported as uncovered
        -- and the OLD one silently loses all coverage, with its exemption keeping everything quiet.

        So the reason itself is checked, against the host the suite is running on. A pure function
        of the two values so both arms are pinned by tests; the live comparison is one call.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]]$ExemptMinor,
        [Parameter(Mandatory)] [version]$HostVersion
    )
    $hostMinor = "$($HostVersion.Major).$($HostVersion.Minor)"
    $faults = [System.Collections.Generic.List[string]]::new()
    foreach ($ex in $ExemptMinor) {
        if ($ex -eq $hostMinor) { continue }
        $faults.Add("EXEMPTION: PowerShell $ex is exempted as the runner's own PowerShell, but this host runs $HostVersion. " +
            "Move $ex into PS_COMPAT_VERSIONS as a downloaded leg, and exempt $hostMinor instead.")
    }
    return $faults.ToArray()
}

function Get-PSCxStalePinFault {
    <#
    .SYNOPSIS
        The fault, if any, when a pinned module has a newer release available.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Name,
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Pinned,
        [Parameter(Mandatory)] [AllowEmptyString()] [AllowNull()] [string]$Latest
    )
    # A pin is a decision that was correct on the day it was made. Without a watcher it decays
    # into a decision nobody is making, and the failure is asymmetric: a stale pin never breaks
    # the build, it just quietly stops protecting you. The PSMutant pin sat at 0.1.0 across two
    # majors -- one of which fixed a bug that scored EVERY mutant killed -- and CI was green
    # throughout.
    if ([string]::IsNullOrWhiteSpace($Pinned)) { return "$Name has no pinned version in .github/pins.env." }
    # "Could not look" is not "nothing newer". Reported as its own fault, because a checker
    # that treats an unreachable gallery as good news stops being able to fail at all.
    if ([string]::IsNullOrWhiteSpace($Latest)) {
        return "$Name is pinned at $Pinned and the gallery did not answer, so freshness is unknown."
    }
    $p = [version]$Pinned
    $l = [version]$Latest
    if ($l -le $p) { return $null }
    return "$Name is pinned at $Pinned; $Latest is available."
}

function Get-PSCxRewrittenManifest {
    # The manifest TEXT with only its ReleaseNotes value replaced. Returns a string and writes
    # nothing -- the caller decides whether to save it.
    #
    # Not Update-ModuleManifest: that regenerates the whole file from the data it parsed, so
    # the hand-written layout goes, a "Generated on <today>" stamp appears that churns on
    # every run, and any comment explaining WHY a setting is what it is -- the kind a manifest
    # most needs -- is gone. A release note is one string; changing it should touch one string.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$ManifestText,
        [Parameter(Mandatory)] [string]$Notes
    )
    # PowerShell escapes a literal quote inside a single-quoted string by doubling it.
    $literal = "'" + ($Notes -replace "'", "''") + "'"
    $pattern = "(?s)(ReleaseNotes\s*=\s*)'.*?'(?=\s*(
?
|\}))"
    if ($ManifestText -notmatch $pattern) {
        throw 'Manifest has no single-quoted ReleaseNotes value to replace.'
    }
    return [regex]::Replace($ManifestText, $pattern, { param($m) $m.Groups[1].Value + $literal }, 1)
}


function Get-PSCxPinValue {
    # The value of one key in .github/pins.env, or $null when it is not there.
    #
    # A decision rather than plumbing, and the reason it is tested: the analyzer gate derives
    # the paths it scans from PSSA_PATHS. A parser that quietly returns nothing makes that
    # gate scan NOTHING and pass -- green, fast, and blind.
    #
    # Split on the FIRST '=' only. Values legitimately contain both '=' and spaces, since
    # PSSA_PATHS is a space-separated list. Comment and blank lines are ignored, and the key
    # must match in full so PSSA_VERSION does not answer for PSSA_VERSION_EXTRA.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # AllowEmptyString as well as AllowEmptyCollection: pins.env has blank lines, and a
        # Mandatory [string[]] otherwise refuses the whole file over one of them.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Line,
        [Parameter(Mandatory)] [string]$Name
    )
    foreach ($l in $Line) {
        $trimmed = $l.Trim()
        if ($trimmed.StartsWith('#')) { continue }
        $split = $trimmed.IndexOf('=')
        if ($split -lt 1) { continue }
        if ($trimmed.Substring(0, $split) -ne $Name) { continue }
        return $trimmed.Substring($split + 1).Trim()
    }
    return $null
}

function Get-PSCxLintFault {
    <#
    .SYNOPSIS
        Why the lint gate should fail, or $null if it should pass.
    .DESCRIPTION
        One finding is enough. No -Severity filter reaches the analyzer: rules are excluded by
        NAME in PSScriptAnalyzerSettings.psd1, each with a reason, so anything still reported is
        a rule somebody decided to keep. A gate needing two would let every lone
        Information-severity finding through.

        A count rather than the findings themselves, because the decision is arithmetic and the
        rendering is the caller's business.
    .OUTPUTS
        [string] the reason, or $null.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [int]$FindingCount)
    if ($FindingCount -gt 0) {
        return "$FindingCount PSScriptAnalyzer finding(s) - lint gate failed"
    }
    return $null
}

function Get-PSCxTestRunFault {
    # Why a Pester run must not be treated as green, or $null when it may be.
    #
    # FailedCount alone is not enough, and that is the whole reason this exists. A test file
    # that fails to PARSE contributes zero tests and zero failures: the run reports
    # "passed=87 failed=0" while an entire file never executed, and every gate that asks
    # only about FailedCount says yes. Observed, not theorised -- one dropped brace in a
    # merge resolution hid 42 tests behind a green result.
    #
    # Pure so it can be tested without running Pester, because a gate that quietly stops
    # being able to fail looks exactly like a gate with nothing to report.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [int]$FailedCount,
        # Container results, one string each: 'Passed', 'Failed', 'Skipped'...
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$ContainerResult,
        # Names for the message, aligned with $ContainerResult.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$ContainerName
    )
    # Failures first: when a test genuinely fails its container is 'Failed' too, and
    # "3 tests failed" is a better answer than "a file did not run".
    if ($FailedCount -gt 0) { return "$FailedCount test(s) failed." }

    $unrun = @()
    for ($i = 0; $i -lt $ContainerResult.Count; $i++) {
        # Skipped is legitimate -- a container can be filtered out deliberately. Anything
        # else with no failures behind it means the file did not run at all.
        if ($ContainerResult[$i] -ne 'Passed' -and $ContainerResult[$i] -ne 'Skipped') {
            $unrun += $(if ($i -lt $ContainerName.Count) { $ContainerName[$i] } else { "container $i" })
        }
    }
    if ($unrun.Count -gt 0) {
        return ("$($unrun.Count) test file(s) failed without a failing test: " + ($unrun -join ', ') +
            '. Either the file did not load, for example because of a parse error, or something outside its tests failed, such as an AfterAll.')
    }
    return $null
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

function Test-PSCxChildStarted {
    # Whether a compatibility leg's child process got as far as running our code, by the line it prints
    # first. Without that line the host crashed, and nothing is known about this module.
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [AllowNull()] [AllowEmptyString()] [object[]]$Output)
    return @($Output | Where-Object { [string]$_ -match '^STARTED ' }).Count -gt 0
}

function Get-PSCxPesterLegFault {
    # Why one leg of the Pester compatibility gate failed, or $null when it passed. The exit codes are
    # the child's own, and only one of the causes is about this module.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Version,
        [Parameter(Mandatory)] [int]$ExitCode,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowNull()] [AllowEmptyString()] [object[]]$Output
    )
    if ($ExitCode -eq 0) { return $null }
    if (-not (Test-PSCxChildStarted -Output $Output)) {
        return "Pester ${Version}: PowerShell ended with exit code $ExitCode before it ran a line, so nothing was proven. Not a module failure."
    }
    switch ($ExitCode) {
        2 { return "Pester ${Version}: unusable on this PowerShell; the gate could not run." }
        3 { return "Pester ${Version}: not installed; the gate could not run." }
        4 { return "Pester ${Version}: the gate's own consumer fixture did not run, so nothing was proven. Not a module failure." }
    }
    return "Pester ${Version}: PSComplexity does not work correctly under it (exit code $ExitCode)."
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
    if (-not (Test-PSCxChildStarted -Output $Output)) {
        return "PowerShell ${Version}: it ended with exit code $ExitCode before it ran a line of the suite, so nothing was proven. Not a module failure."
    }
    # The folder a runtime is in says which version it should be, not which one it is.
    if (@($Output | Where-Object { [string]$_ -ceq "STARTED $Version" }).Count -eq 0) {
        return "PowerShell ${Version}: the PowerShell that ran is another version ($(@($Output | Where-Object { [string]$_ -match '^STARTED ' })[0])), so nothing was proven. Delete the downloaded runtimes and run again."
    }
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

function Get-PSCxProcessStateFault {
    # Why a suite run must be treated as having leaked, or $null when it has not.
    #
    # A test file can only change how a LATER file behaves if what it changed outlives it. So
    # comparing the process before and against after asks the question that matters: did the
    # suite leave anything behind. That is the precondition for order-dependence, and it is
    # direction-blind -- it fires on the file that leaks rather than on the file that happens
    # to read, which is the half a reversed run can miss.
    #
    # Keys are named and values are NEVER printed. An environment variable holds tokens as
    # often as it holds flags, and a gate that quotes one into a public build log has turned a
    # tidiness check into a disclosure.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # Process state as key -> value, keyed by the path you would type: environment variables
        # arrive as 'env:NAME'. One map rather than a parameter per kind of state, so a new kind
        # is a new key at the call site and not a new comparison here to keep in step.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [hashtable]$Before,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [hashtable]$After
    )
    $added = @($After.Keys | Where-Object { -not $Before.ContainsKey($_) } | Sort-Object)
    $removed = @($Before.Keys | Where-Object { -not $After.ContainsKey($_) } | Sort-Object)
    # Compare with -cne: on Linux two variables differing only in case are two variables, and a
    # case-insensitive compare would call a genuine change no change at all.
    $changed = @($Before.Keys |
            Where-Object { $After.ContainsKey($_) -and [string]$Before[$_] -cne [string]$After[$_] } |
            Sort-Object)

    $parts = @()
    foreach ($set in @(@{ N = 'added'; V = $added }, @{ N = 'removed'; V = $removed },
            @{ N = 'changed'; V = $changed })) {
        if ($set.V.Count -gt 0) { $parts += "$($set.N): $($set.V -join ', ')" }
    }
    if ($parts.Count -eq 0) { return $null }

    return ('The suite changed process state it did not create -- ' + ($parts -join '; ') +
        '. A test file that leaves the process different from how it found it decides what every ' +
        'file after it sees, so the answer starts depending on the order. Restore it where you ' +
        'change it. (Values are withheld: an environment variable can hold a token.)')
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
        if ($p -match '^tools/') { return $p -notmatch '^tools/(MutationParts|Invoke-PSCxMutationPart|ReleaseDecisions|Get-PSCxGatePlan)\.ps1$' }
        return ($p -match '^tests/') -and ($p -notin $CoveringSuite)
    }
    return $false
}

function Get-PSCxGatePlan {
    <#
    .SYNOPSIS
        Which expensive gates a change can affect, and why -- so a pull request touching only
        documentation does not pay a quarter of an hour for a self-mutation run it cannot move.
    .DESCRIPTION
        Only a PULL REQUEST is ever planned. A push to main, a tag and a manual run get every gate,
        so what main is green at stays fully proven and publish.yml's "CI passed for this commit"
        still means everything ran.

        No change list means everything runs. `git diff` that fails prints nothing and exits 0, and
        read as "nothing changed" that would skip every gate on exactly the run where the tooling
        broke.

        Cheap gates are not planned at all: the unit tests read the README and the pins, coverage
        reads every test file, and both cost a minute. Only what costs many minutes is worth a
        decision that can be wrong.
    .OUTPUTS
        SelfMutation and Compatibility booleans, and Reason: one line per gate, for the log.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$EventName,
        [AllowNull()] [AllowEmptyCollection()] [string[]]$ChangedPath,
        [AllowEmptyCollection()] [string[]]$CoveringSuite = @()
    )
    $gates = 'SelfMutation', 'Compatibility'
    $paths = @($ChangedPath | Where-Object { $_ })
    $plan = [ordered]@{}
    $reason = [System.Collections.Generic.List[string]]::new()
    if ($EventName -ne 'pull_request' -or $paths.Count -eq 0) {
        $why = $EventName -ne 'pull_request' ? "a $EventName run checks everything" : 'no changed files could be read'
        foreach ($g in $gates) { $plan[$g] = $true; $reason.Add("${g}: runs -- $why.") }
        return [pscustomobject]@{ SelfMutation = $true; Compatibility = $true; Reason = $reason.ToArray() }
    }
    foreach ($g in $gates) {
        $reads = @($paths | Where-Object { -not (Test-PSCxSkipSafePath -Path $_ -Gate $g -CoveringSuite $CoveringSuite) })
        $plan[$g] = $reads.Count -gt 0
        if ($plan[$g]) {
            $more = $reads.Count -gt 3 ? " and $($reads.Count - 3) more" : ''
            $reason.Add("${g}: runs -- it reads $(@($reads | Select-Object -First 3) -join ', ')$more.")
        }
        else {
            $reason.Add("${g}: skipped -- none of the $($paths.Count) changed file(s) is something it reads.")
        }
    }
    return [pscustomobject]@{ SelfMutation = $plan.SelfMutation; Compatibility = $plan.Compatibility; Reason = $reason.ToArray() }
}

function Get-PSCxJobResultFault {
    # The jobs that did not succeed. Anything but `success` is a fault: skipped and cancelled prove
    # nothing either, and an empty list is a check that waited for nobody.
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$Result)
    if ($Result.Count -eq 0) { return [string[]]@('No job results were given, so nothing was checked.') }
    return [string[]]@(foreach ($job in $Result.Keys | Sort-Object) {
            if ($Result[$job] -ne 'success') { "The job '$job' did not succeed: its result is '$($Result[$job])'." }
        })
}

function Get-PSCxUngatedJobFault {
    <#
    .SYNOPSIS
        The jobs in a workflow that its aggregate check does not wait for.
    .DESCRIPTION
        Branch protection and publish.yml read only the aggregate, so a job missing from its `needs`
        can fail while the merge and the release go through: the workflow is valid and the check is
        green.

        A workflow without the aggregate, or without any other job, is a fault as well. Either way
        there was nothing to compare, and an empty comparison passes. So is a job line this cannot
        read, such as a quoted name: a job it does not see is a job it does not miss.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Line,
        [string]$Aggregate = 'test'
    )
    $needs = @{}
    $unread = [System.Collections.Generic.List[string]]::new()
    $job = $null
    $inJobs = $false
    $inNeeds = $false
    foreach ($l in $Line) {
        if ($l -match '^\s*(#.*)?$') { continue }
        # A list may go on over the next lines: deeper, or with its dashes under the key itself.
        $inNeeds = $inNeeds -and $l -match '^    (- | )'
        if ($l -match '^\S') { $inJobs = $l -match '^jobs:'; $job = $null }
        elseif ($inJobs -and $l -match '^  ([\w-]+):\s*(#.*)?$') { $job = $Matches[1]; $needs[$job] = @() }
        elseif ($inJobs -and $l -match '^ {1,3}\S') {
            $unread.Add("The line '$($l.Trim())' stands where a job's name does and cannot be read as one, so nothing can say whether '$Aggregate' waits for it. Write it as '  name:'.")
        }
        elseif ($job -and $l -match '^    needs:') { $inNeeds = $true }
        if ($inNeeds) {
            $value = $l -replace '^    needs:', '' -replace '\s#.*$', ''
            $needs[$job] += @([regex]::Matches($value, '[A-Za-z_][\w-]*').Value | Where-Object { $_ })
        }
    }
    if (-not $needs.ContainsKey($Aggregate)) {
        return [string[]]@("No job named '$Aggregate' was found. Branch protection and publish.yml wait for that check, so without it nothing merges and nothing ships.")
    }
    if ($unread.Count -gt 0) { return $unread.ToArray() }
    $others = @($needs.Keys | Where-Object { $_ -ne $Aggregate } | Sort-Object)
    if ($others.Count -eq 0) { return [string[]]@("'$Aggregate' is the only job found, so there was nothing for it to wait for.") }
    return [string[]]@(foreach ($o in $others) {
            if ($o -notin $needs[$Aggregate]) {
                "'$Aggregate' does not wait for the job '$o', so '$o' can fail while the merge and the release go through. Add it to needs."
            }
        })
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
        if ($l -match '\bshell["'']?\s*:(.*)$' -and (ConvertFrom-PSCxYamlScalar -Text $Matches[1]) -cne 'pwsh') {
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

function ConvertFrom-PSCxYamlScalar {
    # The value of one key on one line, as YAML reads it: without the comment behind it, and without
    # quotes around it. Text after a closing quote that is no comment is not YAML, and is left as it is.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string]$Text)
    $value = $Text.Trim()
    if ($value -match "^'((?:[^']|'')*)'(?:\s+#.*)?$") { return $Matches[1].Replace("''", "'") }
    if ($value -match '^"([^"\\]*)"(?:\s+#.*)?$') { return $Matches[1] }
    return ($value -replace '(^|\s+)#.*$', '')
}

function Get-PSCxStepConditionFault {
    # The steps that carry a condition nobody decided on. A skipped step leaves its job green, so a
    # misspelled plan output, or an `if:` that keeps the tests off one operating system, shows nowhere.
    #
    # A condition on a JOB needs no rule: skipped, the job is not `success`, and the last job says so.
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Line,
        [hashtable]$Allowed = $script:PSCxStepCondition
    )
    $step = ''
    return [string[]]@(foreach ($l in $Line) {
            # A new step forgets the last one's name, so an unnamed step cannot borrow its condition.
            if ($l -match '^      - ') { $step = '' }
            if ($l -match '^      (?:- |  )name:(.*)$') { $step = ConvertFrom-PSCxYamlScalar -Text $Matches[1] }
            # Any spelling of the key at a step's own depth, or inside `- { ... }`.
            if ($l -match '^      (?:- |  )\s*(?:\{.*)?["'']?\bif\b["'']?\s*:\s*(.*?)\s*$') {
                $condition = (ConvertFrom-PSCxYamlScalar -Text $Matches[1]) -replace '^\$\{\{\s*(.*?)\s*\}\}$', '$1'
                if ($step -eq '' -or $Allowed[$step] -cne $condition) {
                    "The step '$step' has the condition '$condition', which is not the one listed for it. A skipped step leaves its job green. If the condition is right, put it in `$script:PSCxStepCondition in tools/ReleaseDecisions.ps1, under the step's name."
                }
            }
        })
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
        $value = ConvertFrom-PSCxYamlScalar -Text $Matches[2]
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
        Get-PSCxUngatedJobFault -Line $Line
        Get-PSCxSwallowedFailureFault -Line $Line
        Get-PSCxStepConditionFault -Line $Line
        Get-PSCxStepFault -Line $Line
    )
}

function Get-PSCxMutationPartFault {
    # Why one part of the self-mutation run may not start, or $null when it may.
    #
    # A workflow that runs fewer parts than there are would pass with source nobody mutated. No part
    # can see that from its own work, so each compares the counts.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Requested,
        [Parameter(Mandatory)] [int]$Of,
        [Parameter(Mandatory)] [string[]]$Name
    )
    if ($Of -ne $Name.Count) {
        return "The workflow runs $Of part(s) of the self-mutation run and there are $($Name.Count): $($Name -join ', '). A part nobody runs is source nobody checked."
    }
    if ($Requested -notin $Name) { return "There is no part '$Requested' of the self-mutation run. The parts are $($Name -join ', ')." }
    return $null
}

function Get-PSCxSelfMutationFault {
    # Why a self-mutation run fails the gate, or $null when it holds.
    #
    # Exit code 1 has more than one cause, so the message comes from the reason the run gives rather
    # than blaming the score. A run without a single mutant proved nothing, whatever its exit code.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Result)
    if ($Result.FailureReason -eq 'StaleEquivalents') {
        return "Equivalence declarations no longer describe this run: $($Result.StaleEquivalents -join '; '). Delete each one or fix its key."
    }
    if ($Result.ExitCode -ne 0) { return "Mutation score $($Result.Score)% does not pass ($($Result.FailureReason))." }
    if ($Result.Total -le 0) { return 'The run evaluated no mutants, so it proved nothing.' }
    return $null
}

function Get-PSCxCiRunVerdict {
    <#
    .SYNOPSIS
        Whether CI proved this commit, so that it may be published. Pure.
    .DESCRIPTION
        Only a run of ci.yml that was not started by a pull request counts. Such a run also reports
        both `test` checks on the branch's own commit, but it tests the merge with main and skips the
        gates the change cannot reach, so it does not prove the commit.

        The newest run decides, because an older one can say something else about the same commit.

        A run cancelled while it waited to start has no `test` jobs at all. It is refused as soon as it
        has ended, and so is a commit without any run: waiting cannot change either.
    .OUTPUTS
        One object: State is 'passed', 'waiting' or 'refused', and Message says why.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        # The full id of the commit to publish.
        [Parameter(Mandatory)] [string]$Commit,
        # The runs as GitHub's API returns them: id, head_sha, event, status and conclusion. $null when
        # GitHub did not answer, which says nothing about the commit.
        [Parameter(Mandatory)] [AllowNull()] [AllowEmptyCollection()] [object[]]$Run,
        # The conclusions of the newest run's `test` jobs, by name. Empty while there are none.
        [hashtable]$TestConclusion = @{},
        [Parameter(Mandatory)] [double]$WaitedMinutes,
        [Parameter(Mandatory)] [double]$LimitMinutes,
        # A run appears seconds after the push that starts it. This leaves room for a slow GitHub.
        [double]$StartMinutes = 5,
        # The checks branch protection asks for. One missing proves as little as one that failed.
        [string[]]$Check = @('test (ubuntu-latest)', 'test (windows-latest)')
    )
    $state = 'waiting'
    $failed = @($Check | Where-Object { $TestConclusion[$_] -ne 'success' } | ForEach-Object { "$_ is '$($TestConclusion[$_])'" })
    $newest = Get-PSCxNewestCiRun -Run $Run -Commit $Commit
    if ($null -eq $Run) { $message = 'GitHub did not say which CI runs this commit has.' }
    elseif ($null -eq $newest) {
        $message = 'CI has no run for this commit. A pull request''s run does not count.'
        if ($WaitedMinutes -ge $StartMinutes) { $state = 'refused' }
    }
    elseif ($newest.status -ne 'completed') { $message = "CI run $($newest.id) is $($newest.status)." }
    elseif ($newest.conclusion -eq 'success' -and -not $failed) {
        return [pscustomobject]@{ State = 'passed'; Message = "CI run $($newest.id) passed." }
    }
    else {
        $state = 'refused'
        $message = "CI run $($newest.id) did not pass: $((@("the run is '$($newest.conclusion)'") + $failed) -join ', ')."
    }
    if ($state -eq 'waiting' -and $WaitedMinutes -ge $LimitMinutes) {
        $state = 'refused'
        $message = "CI did not pass within $LimitMinutes minutes. $message"
    }
    return [pscustomobject]@{ State = $state; Message = $message }
}

function Get-PSCxNewestCiRun {
    # The newest run that can prove a commit, or $null. Ids only go up, and a re-run keeps its id.
    # The commit is compared here too: a list GitHub did not filter holds other commits' green runs.
    [OutputType([object])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowNull()] [AllowEmptyCollection()] [object[]]$Run,
        [Parameter(Mandatory)] [string]$Commit
    )
    $newest = $null
    foreach ($r in $Run) {
        if ($r.head_sha -eq $Commit -and $r.event -notlike 'pull_request*' -and ($null -eq $newest -or [long]$r.id -gt [long]$newest.id)) { $newest = $r }
    }
    return $newest
}
