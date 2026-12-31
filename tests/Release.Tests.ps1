# The release gate decides whether an irreversible publish may proceed. A gate that quietly
# stops being able to fail looks exactly like a green build, so each decision is exercised
# with a case that passes AND a case that does not -- a fixture with only one outcome
# certifies whatever the code happens to do.

BeforeAll {
    . (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'tools/ReleaseDecisions.ps1')

    $script:Changelog = @(
        '# Changelog'
        ''
        '## [Unreleased]'
        ''
        '## [1.2.3] - 2026-01-01'
        ''
        '### For consumers'
        ''
        'A thing changed.'
        'It changed for a reason.'
        ''
        '### Fixed'
        '- an internal detail nobody outside needs'
        ''
        '## [1.2.2] - 2025-12-01'
        '### For consumers'
        'The previous release.'
    )
    $script:ChangelogText = $script:Changelog -join "`n"
}

Describe 'Get-PSCxNewestVersion' {
    It 'takes the first released heading and not [Unreleased]' {
        # [Unreleased] sits above every version and is not one. Reading it as a version
        # would compare ModuleVersion against a word.
        Get-PSCxNewestVersion -Lines $script:Changelog | Should-Be '1.2.3'
    }
    It 'returns null when there is no released heading at all' {
        Get-PSCxNewestVersion -Lines @('# Changelog', '', '## [Unreleased]') | Should-BeNull
    }
}

Describe 'Get-GateConsumerNotes' {
    It 'collects the block with its lines intact' {
        # Not collapsed to one line: the blank line between two entries is how the headlines
        # are found.
        Get-GateConsumerNotes -Section (Get-GateChangelogBody -Changelog $script:ChangelogText -Name '1.2.3') |
            Should-Be "A thing changed.`nIt changed for a reason."
    }
    It 'stops at the next ### heading, so internal entries never reach the gallery' {
        # The paired half of the test above: if the block ran on, the Fixed bullet would
        # appear in the published notes, which is where maintainer prose leaks to consumers.
        Get-GateConsumerNotes -Section (Get-GateChangelogBody -Changelog $script:ChangelogText -Name '1.2.3') |
            Should-NotBeLikeString '*internal detail*'
    }
    It 'stops at the next version heading' {
        Get-GateConsumerNotes -Section (Get-GateChangelogBody -Changelog $script:ChangelogText -Name '1.2.2') |
            Should-Be 'The previous release.'
    }
    It 'returns null when the version has no For consumers block' {
        Get-GateConsumerNotes -Section "### Fixed`n- something" | Should-BeNull
    }
}

Describe 'Get-GateReleaseHeadline' {
    It 'takes the bold opening of each entry, as plain text' {
        $notes = @(
            '**`-Detailed` reports lines', 'of code.** Then the detail, with **emphasis** inside.'
            ''
            'A second paragraph of the same entry, which is not a headline.'
            '   '
            '**A [linked](https://x/y) thing.** More.'
        ) -join "`n"
        Get-GateReleaseHeadline -Notes $notes | Should-BeCollection @('-Detailed reports lines of code.', 'A linked thing.')
    }
    It 'reads a block checked out with CRLF line endings the same way' {
        Get-GateReleaseHeadline -Notes "**One.** a`r`n`r`n**Two.** b" | Should-BeCollection @('One.', 'Two.')
    }
    It 'returns an empty list for a block with no bold opening' {
        @(Get-GateReleaseHeadline -Notes "plain`n`ntext").Count | Should-Be 0
    }
}

Describe 'Get-GateChangelogBody' {
    It 'takes every block under the version, up to the next version' {
        Get-GateChangelogBody -Changelog $script:ChangelogText -Name '1.2.3' |
            Should-Be "### For consumers`n`nA thing changed.`nIt changed for a reason.`n`n### Fixed`n- an internal detail nobody outside needs"
    }
    It 'runs to the end of the file for the oldest version' {
        Get-GateChangelogBody -Changelog $script:ChangelogText -Name '1.2.2' | Should-Be "### For consumers`nThe previous release."
    }
    It 'returns null when the version has no heading' {
        Get-GateChangelogBody -Changelog $script:ChangelogText -Name '9.9.9' | Should-BeNull
    }
    It 'matches the version exactly, not as a pattern' {
        Get-GateChangelogBody -Changelog "## [1x2x3] - d`nwrong`n## [1.2.3] - d`nright" -Name '1.2.3' | Should-Be 'right'
    }
}

Describe 'the real CHANGELOG, as the gallery will see it' {
    # The consumer block becomes the manifest's ReleaseNotes, which the gallery prints as text.
    # An issue reference there renders as "(#159)" pointing nowhere -- 0.6.0 carried sixteen of
    # them before this test. The sibling module's release tests hold the same rule.
    BeforeAll {
        $root = Split-Path -Parent $PSScriptRoot
        $version = (Import-PowerShellDataFile (Join-Path $root 'PSComplexity.psd1')).ModuleVersion
        $script:RealConsumer = Get-GateConsumerNotes -Section (Get-GateChangelogBody -Changelog (Get-Content (Join-Path $root 'CHANGELOG.md') -Raw) -Name $version)
    }

    It 'has a consumer block for the version in the manifest' {
        Should-NotBeNull -Actual $script:RealConsumer
    }

    It 'carries no issue reference a gallery reader cannot follow' {
        # Not preceded by a word character or a backtick, so a unit ordinal written as code --
        # `Get-Thing#1` -- is left alone. Every match is listed, so the failure names them.
        $refs = @([regex]::Matches($script:RealConsumer, '(?<![\w`])#\d+') | ForEach-Object Value)
        ($refs -join ', ') | Should-Be ''
    }

    It 'gives the gallery a headline for every entry, with no Markdown left in it' {
        $h = @(Get-GateReleaseHeadline -Notes $script:RealConsumer)
        $h.Count | Should-Be @([regex]::Matches($script:RealConsumer, '(?m)^\*\*')).Count
        ($h -join ' ') | Should-NotMatchString '[*`]'
    }

    It 'would catch one, so the check above is not vacuous' {
        $planted = 'A fix (#159). And `Get-Thing#1` is code.'
        @([regex]::Matches($planted, '(?<![\w`])#\d+') | ForEach-Object Value) -join ',' | Should-Be '#159'
    }
}

Describe 'Get-GateGalleryNotes' {
    It 'names the release, lists the headlines and appends the link' {
        Get-GateGalleryNotes -Module PSComplexity -Version '1.2.3' -Notes "**A thing.** Why.`n`n**Another.** How." -ReleaseUrl 'https://x/releases/tag/v1.2.3' |
            Should-Be "PSComplexity 1.2.3`n`n- A thing.`n- Another.`n`nFull release notes: https://x/releases/tag/v1.2.3"
    }
    It 'omits the link entirely when there is no url' {
        # Paired with the case above: appending an empty url would publish a dangling
        # "Full release notes:" with nothing after it.
        Get-GateGalleryNotes -Module PSComplexity -Version '1.2.3' -Notes '**A thing.** Why.' -ReleaseUrl '' |
            Should-Be "PSComplexity 1.2.3`n`n- A thing."
    }
}

Describe 'Get-GateRewrittenManifest' {
    BeforeAll {
        $script:Manifest = @'
@{
    # A comment that explains WHY, which is the kind a manifest most needs.
    ModuleVersion = '1.2.3'
    PrivateData = @{
        PSData = @{
            ProjectUri   = 'https://example/repo'
            ReleaseNotes = 'old notes'
        }
    }
}
'@
    }

    It 'changes the notes and nothing else' {
        # The whole reason this exists rather than Update-ModuleManifest, which regenerates
        # the file: the comment, the layout and every other value have to survive.
        $out = Get-GateRewrittenManifest -ManifestText $script:Manifest -Notes 'new notes'
        $out | Should-BeLikeString "*ReleaseNotes = 'new notes'*"
        $out | Should-BeLikeString '*A comment that explains WHY*'
        $out | Should-BeLikeString "*ProjectUri   = 'https://example/repo'*"
        $out | Should-NotBeLikeString '*old notes*'
    }

    It 'doubles a quote so the result still parses' {
        # An apostrophe in the notes would otherwise close the string and leave a manifest
        # that cannot be read at all -- discovered at publish, on the irreversible step.
        $out = Get-GateRewrittenManifest -ManifestText $script:Manifest -Notes "it's fixed"
        $out | Should-BeLikeString "*'it''s fixed'*"
        $f = Join-Path ([System.IO.Path]::GetTempPath()) "psd-$([System.Guid]::NewGuid().ToString('N')).psd1"
        try {
            Set-Content -LiteralPath $f -Value $out -Encoding utf8
            (Import-PowerShellDataFile -LiteralPath $f).PrivateData.PSData.ReleaseNotes |
                Should-Be "it's fixed"
        }
        finally { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    }

    It 'replaces a value that holds a quoted phrase at the end of a line, as a whole' {
        # Read as the end of the value, that quote leaves the rest of it behind as loose words, and the
        # manifest cannot be read any more.
        $once = Get-GateRewrittenManifest -ManifestText $script:Manifest -Notes "- Says 'no'`n- And 'yes' }"
        $twice = Get-GateRewrittenManifest -ManifestText $once -Notes 'short'
        $twice | Should-Be (Get-GateRewrittenManifest -ManifestText $script:Manifest -Notes 'short')
    }

    It 'refuses a manifest with no ReleaseNotes value rather than silently doing nothing' {
        # Returning the text unchanged would make -Apply a no-op and the verify step would
        # then fail forever with no way to fix it.
        { Get-GateRewrittenManifest -ManifestText '@{ ModuleVersion = ''1.0.0'' }' -Notes 'x' } |
            Should-Throw
    }
}

Describe 'Get-PSCxReleaseFault' {
    BeforeAll {
        $script:Good = @{
            ModuleVersion = '1.2.3'; ChangelogVersion = '1.2.3'
            ConsumerNotes = '**A thing changed.** Why.'; ActualNotes = "PSComplexity 1.2.3`n`n- A thing changed."; ReleaseUrl = ''
        }
    }
    It 'reports nothing when all three agree' {
        @(Get-PSCxReleaseFault @script:Good).Count | Should-Be 0
    }
    It 'catches a manifest version that does not match the changelog' {
        $a = $script:Good.Clone(); $a.ModuleVersion = '1.2.4'
        @(Get-PSCxReleaseFault @a).Count | Should-Be 1
    }
    It 'catches a missing For consumers block' {
        $a = $script:Good.Clone(); $a.ConsumerNotes = $null
        (@(Get-PSCxReleaseFault @a) -join ' ') | Should-BeLikeString '*For consumers*'
    }
    It 'catches notes that drifted from the changelog' {
        # The exact failure this gate exists for: the two were edited separately.
        $a = $script:Good.Clone(); $a.ActualNotes = "PSComplexity 1.2.3`n`n- Something else entirely."
        (@(Get-PSCxReleaseFault @a) -join ' ') | Should-BeLikeString '*do not match the CHANGELOG*'
    }
    It 'accepts notes checked out with CRLF line endings' {
        $a = $script:Good.Clone(); $a.ActualNotes = "PSComplexity 1.2.3`r`n`r`n- A thing changed."
        @(Get-PSCxReleaseFault @a).Count | Should-Be 0
    }
    It 'refuses a block that does not open with a bold sentence, which the gallery list would drop' {
        $a = $script:Good.Clone(); $a.ConsumerNotes = "A thing changed.`n`n**Another.** b"
        $f = @(Get-PSCxReleaseFault @a)
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString '*does not open with a bold sentence*'
    }
    It 'refuses a changelog with no released version, and says so first' {
        $a = $script:Good.Clone(); $a.ChangelogVersion = $null
        (@(Get-PSCxReleaseFault @a) -join ' ') | Should-BeLikeString '*no released version heading*'
    }
    It 'reports BOTH a version mismatch and a missing block in one run' {
        # Collected rather than thrown one at a time: a release is prepared by hand, and
        # finding the second fault only after fixing the first costs another full run.
        $a = $script:Good.Clone(); $a.ModuleVersion = '9.9.9'; $a.ConsumerNotes = ''
        @(Get-PSCxReleaseFault @a).Count | Should-Be 2
    }
}

Describe 'Get-GatePinValue' {
    BeforeAll {
        $script:Pins = @(
            '# a comment'
            ''
            'PSSA_VERSION=1.25.0'
            'PSSA_PATHS=./src ./tests ./tools'
            '#PSSA_VERSION=9.9.9'
            'ODD=a=b'
        )
    }

    It 'reads a simple value' {
        Get-GatePinValue -Line $script:Pins -Name 'PSSA_VERSION' | Should-Be '1.25.0'
    }
    It 'keeps a value containing spaces, because PSSA_PATHS is a list' {
        Get-GatePinValue -Line $script:Pins -Name 'PSSA_PATHS' | Should-Be './src ./tests ./tools'
    }
    It 'splits on the FIRST equals only' {
        # A value may legitimately contain one. Splitting on all of them silently truncates.
        Get-GatePinValue -Line $script:Pins -Name 'ODD' | Should-Be 'a=b'
    }
    It 'ignores a commented-out key rather than reading it' {
        # Paired with the first test: the same key appears commented below, and reading it
        # would pin the analyzer to a version nobody chose.
        Get-GatePinValue -Line $script:Pins -Name 'PSSA_VERSION' | Should-Be '1.25.0'
    }
    It 'matches the key in full' {
        # PSSA_VERSION must not answer for PSSA, or a prefix silently wins.
        Get-GatePinValue -Line $script:Pins -Name 'PSSA' | Should-BeNull
    }
    It 'returns null for a key that is not there' {
        # The caller turns this into an error. If it returned an empty string instead, the
        # analyzer gate would scan nothing and pass.
        Get-GatePinValue -Line $script:Pins -Name 'NOPE' | Should-BeNull
    }
    It 'survives a file of only blank lines and comments' {
        Get-GatePinValue -Line @('', '# x', '   ') -Name 'ANY' | Should-BeNull
    }
}

Describe 'Get-GateExemptHostFault' {
    It 'accepts an exemption that names the host minor, whatever its patch' {
        # Patch is deliberately ignored: the runner image takes 7.6.1 without anyone deciding it,
        # and a check that failed on that would be muted within a week.
        @(Get-GateExemptHostFault -ExemptMinor @('7.6') -HostVersion '7.6.1').Count | Should-Be 0
    }

    It 'reports an exemption the host has moved past, naming both minors and the fix' {
        # The failure this exists for: the runner moves to 7.7, and 7.6 keeps its exemption while
        # nothing runs it any more.
        $f = @(Get-GateExemptHostFault -ExemptMinor @('7.6') -HostVersion '7.7.0')
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString 'EXEMPTION: PowerShell 7.6 is exempted*this host runs 7.7.0.*'
        $f[0] | Should-BeLikeString '*Move 7.6 into PS_COMPAT_VERSIONS as a downloaded leg, and exempt 7.7 instead.'
    }

    It 'compares the minor, not the major alone' {
        # 7.6 against a 7.60 host would pass a major-only or a prefix comparison.
        @(Get-GateExemptHostFault -ExemptMinor @('7.6') -HostVersion '7.60.0').Count | Should-Be 1
    }

    It 'judges each exemption on its own' {
        $f = @(Get-GateExemptHostFault -ExemptMinor @('7.5', '7.6', '7.4') -HostVersion '7.6.0')
        ($f | ForEach-Object { $_.Split(' ')[2] }) -join ',' | Should-Be '7.5,7.4'
    }

    It 'has nothing to say about an empty exemption list' {
        @(Get-GateExemptHostFault -ExemptMinor @() -HostVersion '7.6.0').Count | Should-Be 0
    }
}

Describe 'Get-GateVersionListFault' {
    BeforeAll {
        # One shape reused: three legs at 5.0/5.1/6.0, and a feed that has more.
        $script:ours = @('5.0.4', '5.1.1', '6.0.1')
        $script:feed = @('4.9.0', '5.0.1', '5.0.4', '5.1.0', '5.1.1', '6.0.0', '6.0.1')
    }

    It 'says nothing when every leg is the newest patch of its minor' {
        # The kept case. Without it every assertion below would pass against a function that
        # returned a fault for everything.
        @(Get-GateVersionListFault -Name 'X' -Ours $script:ours -Available $script:feed).Count | Should-Be 0
    }

    It 'reports a leg that is no longer the newest patch of its minor' {
        (Get-GateVersionListFault -Name 'X' -Ours @('5.0.1', '5.1.1', '6.0.1') -Available $script:feed) -join ' ' |
            Should-BeLikeString '*PATCH: X leg 5.0.1 is superseded by 5.0.4*'
    }

    It 'reports a released minor that no leg covers' {
        (Get-GateVersionListFault -Name 'X' -Ours @('5.0.4', '6.0.1') -Available $script:feed) -join ' ' |
            Should-BeLikeString '*MINOR: X 5.1 has been released*'
    }

    It 'reports a whole major that nothing tests' {
        (Get-GateVersionListFault -Name 'X' -Ours @('5.0.4', '5.1.1') -Available $script:feed) -join ' ' |
            Should-BeLikeString '*MAJOR: X 6.x exists*'
    }

    It 'ignores everything below the lowest leg' {
        # The floor. The feed holds 4.9.0 and the promise starts at 5.0 -- reporting it would be a
        # gap in a range the module never claimed, and the first run of this check did exactly that
        # for two whole Pester majors.
        (Get-GateVersionListFault -Name 'X' -Ours $script:ours -Available $script:feed) -join ' ' |
            Should-NotBeLikeString '*4.9*'
    }

    It 'honours an exemption for a minor nobody covers' {
        @(Get-GateVersionListFault -Name 'X' -Ours @('5.0.4', '6.0.1') -Available $script:feed -ExemptMinor @('5.1')).Count |
            Should-Be 0
    }

    It 'refuses an exemption for a version that was never released' {
        (Get-GateVersionListFault -Name 'X' -Ours $script:ours -Available $script:feed -ExemptMinor @('9.9')) -join ' ' |
            Should-BeLikeString '*EXEMPTION: X 9.9 is exempted but has never been released*'
    }

    It 'refuses an exemption for a minor that IS covered' {
        # Both halves of a contradiction are faults, because either one alone is a lie about the
        # list: an exemption that is also tested has stopped describing anything, exactly like a
        # stale equivalence declaration.
        (Get-GateVersionListFault -Name 'X' -Ours $script:ours -Available $script:feed -ExemptMinor @('5.1')) -join ' ' |
            Should-BeLikeString '*exempted and also covered by a leg*'
    }

    It 'reports an unreachable feed rather than reading silence as good news' {
        (Get-GateVersionListFault -Name 'X' -Ours $script:ours -Available @()) -join ' ' |
            Should-BeLikeString '*could not be checked*'
    }

    It 'reports an empty list rather than passing over nothing' {
        (Get-GateVersionListFault -Name 'X' -Ours @() -Available $script:feed) -join ' ' |
            Should-BeLikeString '*no compatibility versions pinned*'
    }

    It 'survives a prerelease string in the feed' {
        # A gallery feed answers with things like 6.2.0-beta1, which [version] refuses outright. One
        # such entry must not fail the whole check -- and its MINOR still counts as released.
        (Get-GateVersionListFault -Name 'X' -Ours $script:ours -Available ($script:feed + '6.2.0-beta1')) -join ' ' |
            Should-BeLikeString '*MINOR: X 6.2*'
    }
}

Describe 'the pins file itself' {
    It 'declares every key the workflows require' {
        # The workflows assert this at run time; asserting it here means a missing pin fails
        # in the suite rather than five minutes into a job.
        $pins = Get-Content (Join-Path (Split-Path -Parent $PSScriptRoot) '.github/pins.env')
        foreach ($k in 'PESTER_VERSION', 'PESTER_COMPAT_VERSIONS', 'PESTER_COMPAT_EXEMPT_MINORS', 'PSSA_VERSION',
            'PS_COMPAT_VERSIONS', 'PS_COMPAT_EXEMPT_MINORS', 'PSMUTANT_VERSION', 'CONVERTTOSARIF_VERSION', 'PSSA_PATHS') {
            Get-GatePinValue -Line $pins -Name $k | Should-NotBeNull -Because "pins.env must define $k"
        }
    }
    It 'lists a compatibility version for every supported Pester minor' {
        # The gate proves whatever this list names, so the list IS the compatibility claim. A leg
        # silently dropped here would narrow the promise without narrowing what the README says,
        # and the run would stay green -- which is the shape this project refuses elsewhere.
        #
        # Minors, not the exact patches: a patch may be superseded and the pin bumped, but a whole
        # minor disappearing means a range nobody tests any more.
        $pins = Get-Content (Join-Path (Split-Path -Parent $PSScriptRoot) '.github/pins.env')
        $versions = @((Get-GatePinValue -Line $pins -Name 'PESTER_COMPAT_VERSIONS') -split ' ' | Where-Object { $_ })
        $minors = @($versions | ForEach-Object { $v = [version]$_; "$($v.Major).$($v.Minor)" })

        # No exact-version assertion here, deliberately. Every leg is the newest patch of its minor,
        # including the floor's, so pinning one exactly would freeze the single leg the rule says
        # should move -- and the rule is what this test defends. The floor's MINOR is in the list
        # below like any other.
        foreach ($m in '5.0', '5.1', '5.2', '5.3', '5.4', '5.5', '5.6', '5.7', '5.8', '5.9', '6.0', '6.1', '6.2', '6.3') {
            $minors | Should-ContainCollection $m -Because "no leg covers Pester $m"
        }
    }
    It 'lists a PowerShell version for every supported minor' {
        # The manifest's PowerShellVersion is the floor consumers are told; this list is what
        # executes against it. A minor quietly dropped here narrows what is proven without
        # narrowing what is promised, and the run stays green.
        #
        # The floor itself must be covered by its own minor, and the ceiling is open on purpose:
        # the runners' PowerShell is newer than anything listed and the ordinary suite covers it.
        $pins = Get-Content (Join-Path (Split-Path -Parent $PSScriptRoot) '.github/pins.env')
        $versions = @((Get-GatePinValue -Line $pins -Name 'PS_COMPAT_VERSIONS') -split ' ' | Where-Object { $_ })
        $minors = @($versions | ForEach-Object { $v = [version]$_; "$($v.Major).$($v.Minor)" })

        $manifest = Import-PowerShellDataFile (Join-Path (Split-Path -Parent $PSScriptRoot) 'PSComplexity.psd1')
        $floor = [version]$manifest.PowerShellVersion
        $minors | Should-ContainCollection "$($floor.Major).$($floor.Minor)" -Because 'the declared floor must be one of the versions actually run'
        foreach ($m in '7.0', '7.1', '7.2', '7.3', '7.4', '7.5', '7.7') {
            $minors | Should-ContainCollection $m -Because "no leg covers PowerShell $m"
        }
    }
    It 'exempts from the PowerShell legs only the PowerShell this runner ships' -Skip:($env:GITHUB_ACTIONS -ne 'true' -or $env:PSCX_COMPAT_LEG) {
        # The exemption's REASON is that the ordinary suite already runs under that minor -- true
        # only on the runner, so only checked there, and not in a compatibility leg, which runs this
        # suite under a downloaded PowerShell. Every leg of `gates` runs this suite, so the first PR
        # after the runner image moves fails here, naming the cause, instead of the old minor
        # losing all coverage while the weekly watcher stays quiet.
        $pins = Get-Content (Join-Path (Split-Path -Parent $PSScriptRoot) '.github/pins.env')
        $exempt = @((Get-GatePinValue -Line $pins -Name 'PS_COMPAT_EXEMPT_MINORS') -split ' ' | Where-Object { $_ })
        $faults = @(Get-GateExemptHostFault -ExemptMinor $exempt -HostVersion $PSVersionTable.PSVersion)
        $faults -join [Environment]::NewLine | Should-Be '' -Because "this host runs PowerShell $($PSVersionTable.PSVersion)"
    }
    It 'states in CLAUDE.md the Pester pins the pins file actually names' {
        # CLAUDE.md writes the estate pin and the leg range out in prose, and every one of them went
        # stale on a pin bump with nothing noticing. It ALSO names older Pesters on purpose, as
        # recorded measurements -- so "every version here is pinned" fails on correct history, and
        # "this version is pinned somewhere" passed on the stale one, which stays a compatibility leg.
        #
        # So each claim is an anchored sentence compared for EQUALITY with what pins.env derives.
        # Rewording one fails here rather than leaving it unchecked.
        $root = Split-Path -Parent $PSScriptRoot
        $pins = Get-Content (Join-Path $root '.github/pins.env')
        $claude = Get-Content -LiteralPath (Join-Path $root 'CLAUDE.md') -Raw
        $estate = Get-GatePinValue -Line $pins -Name 'PESTER_VERSION'
        $legs = @((Get-GatePinValue -Line $pins -Name 'PESTER_COMPAT_VERSIONS') -split ' ' | Where-Object { $_ } |
                ForEach-Object { [version]$_ } | Sort-Object)
        $minor = { param($v) "$($v.Major).$($v.Minor)" }
        $words = @('zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten',
            'eleven', 'twelve', 'thirteen', 'fourteen', 'fifteen', 'sixteen', 'seventeen', 'eighteen', 'nineteen', 'twenty')

        $claims = @(
            @{ Pattern = 'tested against \*\*(?<v>\d+\.\d+\.\d+)\*\*, which is'; Expected = @{ v = $estate } }
            @{ Pattern = 'one leg per minor from \*\*(?<lo>\d+\.\d+) to (?<hi>\d+\.\d+)\*\*,\s+(?<n>[a-z]+)\s+in all'
                Expected = @{ lo = (& $minor $legs[0]); hi = (& $minor $legs[-1]); n = $words[$legs.Count] } }
            @{ Pattern = 'identical on every version through (?<v>\d+\.\d+\.\d+)'; Expected = @{ v = [string]$legs[-1] } }
        )
        foreach ($c in $claims) {
            $found = [regex]::Match($claude, $c.Pattern)
            $found.Success | Should-BeTrue -Because "CLAUDE.md no longer matches /$($c.Pattern)/, so nothing checks the claim it made"
            foreach ($k in $c.Expected.Keys) {
                $found.Groups[$k].Value | Should-Be $c.Expected[$k] -Because "CLAUDE.md /$($c.Pattern)/ group $k"
            }
        }
    }
    It 'exempts only minors that are neither covered nor imaginary, in <ExemptKey>' -ForEach @(
        @{ ExemptKey = 'PESTER_COMPAT_EXEMPT_MINORS'; ListKey = 'PESTER_COMPAT_VERSIONS' }
        @{ ExemptKey = 'PS_COMPAT_EXEMPT_MINORS'; ListKey = 'PS_COMPAT_VERSIONS' }
    ) {
        # An exemption is a claim, and the watcher fails a claim that stopped describing anything.
        # Asserted here so a typo fails in the suite rather than as a weekly issue. Both lists,
        # because the watcher reads both: a rule asserted for one of them is how the two came to
        # differ without anybody deciding they should.
        $pins = Get-Content (Join-Path (Split-Path -Parent $PSScriptRoot) '.github/pins.env')
        $exempt = @((Get-GatePinValue -Line $pins -Name $ExemptKey) -split ' ' | Where-Object { $_ })
        $minors = @((Get-GatePinValue -Line $pins -Name $ListKey) -split ' ' | Where-Object { $_ } |
                ForEach-Object { $v = [version]$_; "$($v.Major).$($v.Minor)" })
        $minors.Count | Should-BeGreaterThan 0 -Because "$ListKey must hold legs, or there is nothing to compare an exemption with"
        foreach ($e in $exempt) {
            $e | Should-MatchString '^\d+\.\d+$' -Because 'an exemption names a minor, not a full version'
            $minors | Should-NotContainCollection $e -Because "$e is exempted and also covered by a leg; one of the two is wrong"
        }
    }
    It 'names only paths that exist' {
        # An entry naming a moved directory makes the analyzer refuse rather than scan less,
        # but only because it checks; this catches it a step earlier.
        $root = Split-Path -Parent $PSScriptRoot
        $pins = Get-Content (Join-Path $root '.github/pins.env')
        foreach ($p in (Get-GatePinValue -Line $pins -Name 'PSSA_PATHS') -split ' ') {
            Test-Path (Join-Path $root $p) | Should-BeTrue -Because "PSSA_PATHS names $p"
        }
    }
}

Describe 'Get-GateLintFault' {
    It 'passes a run that found nothing' {
        Should-BeNull -Actual (Get-GateLintFault -FindingCount 0)
    }

    It 'fails on a single finding' {
        # One, not many. No -Severity filter reaches the analyzer and rules are excluded by name
        # with a reason, so anything reported at all is a rule somebody decided to keep -- a gate
        # needing two would let every lone Information-severity finding through.
        Get-GateLintFault -FindingCount 1 | Should-BeLikeString '*lint gate failed*'
    }

    It 'says how many it found' {
        # A failure without a number sends the reader back to run it again to size the work.
        Get-GateLintFault -FindingCount 4 | Should-BeLikeString '*4 PSScriptAnalyzer finding*'
    }
}

Describe 'Get-GateTestRunFault' {
    It 'says nothing about a run where every container passed' {
        Get-GateTestRunFault -FailedCount 0 -ContainerResult @('Passed', 'Passed') -ContainerName @('a', 'b') |
            Should-BeNull
    }

    It 'reports failing tests, and reports them FIRST' {
        # When a test genuinely fails its container is 'Failed' too. "3 tests failed" is the
        # better answer; "a file did not run" would send the reader to the wrong place.
        Get-GateTestRunFault -FailedCount 3 -ContainerResult @('Failed') -ContainerName @('a') |
            Should-BeLikeString '*3 test(s) failed*'
    }

    It 'does not say that a file never ran, because an AfterAll can fail after its tests' {
        Get-GateTestRunFault -FailedCount 0 -ContainerResult @('Failed') -ContainerName @('a.Tests.ps1') |
            Should-Be ('1 test file(s) failed without a failing test: a.Tests.ps1. Either the file did not load, for example because of a parse error, ' +
                'or something outside its tests failed, such as an AfterAll.')
    }

    It 'catches a file that never ran, which FailedCount cannot see' {
        # The whole point. A test file with a parse error contributes zero tests and zero
        # failures, so every gate asking only about FailedCount reports green.
        Get-GateTestRunFault -FailedCount 0 -ContainerResult @('Passed', 'Failed') -ContainerName @('ok.Tests.ps1', 'broken.Tests.ps1') |
            Should-BeLikeString '*broken.Tests.ps1*'
    }

    It 'allows a deliberately skipped container' {
        # Paired with the case above: treating every non-Passed result as a fault would make
        # a legitimate -Skip fail the build, and the fix would be to remove the check.
        Get-GateTestRunFault -FailedCount 0 -ContainerResult @('Passed', 'Skipped') -ContainerName @('a', 'b') |
            Should-BeNull
    }

    It 'names every unrun file, not just the first' {
        (Get-GateTestRunFault -FailedCount 0 -ContainerResult @('Failed', 'Failed') -ContainerName @('x.Tests.ps1', 'y.Tests.ps1')) |
            Should-BeLikeString '*x.Tests.ps1, y.Tests.ps1*'
    }
}

Describe 'Get-PSCxTestRunError' {
    BeforeAll {
        # As Pester gives them: a block has a path, a file has an item.
        function script:Broken {
            param([string]$Path, $Item, [string[]]$Message = @())
            return [pscustomobject]@{ ExpandedPath = $Path; Item = $Item
                ErrorRecord = @($Message | ForEach-Object { [pscustomobject]@{ Exception = [System.Exception]::new($_) } }) }
        }
    }

    It 'names a failed test, a failed block and a file that did not load, each with its error' {
        $run = [pscustomobject]@{
            Failed           = @(Broken 'd.bad' -Message "Expected 1,`r`n`n  but got 2.")
            FailedBlocks     = @(Broken 'd' -Message 'after boom', 'and more')
            FailedContainers = @(Broken '' -Item '/t/x.Tests.ps1' -Message 'Missing closing }')
        }
        (Get-PSCxTestRunError -Result $run) -join "`n" | Should-Be (@(
                '[-] d.bad :: Expected 1, |   but got 2.', '[-] d :: after boom || and more', '[-] /t/x.Tests.ps1 :: Missing closing }') -join "`n")
    }

    It 'names a test without an error, which its BeforeAll kept from running' {
        $run = [pscustomobject]@{ Failed = @(Broken 'd.x'); FailedBlocks = @(); FailedContainers = @() }
        (Get-PSCxTestRunError -Result $run) -join "`n" | Should-Be '[-] d.x :: no error of its own'
    }

    It 'is empty for a run without a failure' {
        @(Get-PSCxTestRunError -Result ([pscustomobject]@{ Failed = @(); FailedBlocks = $null; FailedContainers = @() })).Count | Should-Be 0
    }
}

Describe 'Get-GatePesterLegFault' {
    It 'has nothing to say about a leg that passed' {
        Get-GatePesterLegFault -Module PSComplexity -Version 5.7.1 -HostVersion 7.6.0 -ExitCode 0 -Output @('STARTED 7.6.0') | Should-BeNull
    }

    It 'does not pass a child that ended well before its first line' {
        Get-GatePesterLegFault -Module PSComplexity -Version 5.7.1 -ExitCode 0 -Output @() | Should-BeLikeString 'Pester 5.7.1: that PowerShell never started (exit code 0)*'
    }

    It 'does not blame the module when PowerShell crashed before it ran a line' {
        foreach ($out in @(), $null, @('', 'free(): invalid pointer')) {
            Get-GatePesterLegFault -Module PSComplexity -Version 5.7.1 -ExitCode 134 -Output $out |
                Should-BeLikeString 'Pester 5.7.1: that PowerShell never started (exit code 134), so nothing was proven about this module.*'
        }
    }

    It 'gives exit code <Code> its own cause' -ForEach @(
        @{ Code = 1; Like = '*PSComplexity does not work correctly under it (exit code 1).' }
        @{ Code = 2; Like = '*unusable on this PowerShell*' }
        @{ Code = 3; Like = '*not installed*' }
        @{ Code = 4; Like = "*the gate's own fixture did not run*" }
    ) {
        # More lines than the first, which must not hide it.
        Get-GatePesterLegFault -Module PSComplexity -Version 5.7.1 -HostVersion 7.6.0 -ExitCode $Code -Output @('STARTED 7.6.0', 'another line') | Should-BeLikeString $Like
    }
}

Describe 'Get-PSCxSuiteLegFault' {
    It 'has nothing to say about a suite that passed' {
        Get-PSCxSuiteLegFault -Version 7.0.13 -ExitCode 0 -Output @('STARTED 7.0.13', '  PowerShell 7.0.13: 9 tests passed, 1 skipped, in 3 s.') | Should-BeNull
    }

    It 'refuses a run that ended without its last line, whatever its exit code says' {
        Get-PSCxSuiteLegFault -Version 7.0.13 -ExitCode 0 -Output @('STARTED 7.0.13', 'a warning') | Should-BeLikeString '*the suite stopped before its end*'
    }

    It 'refuses a PowerShell that is not the version it was asked for' {
        Get-PSCxSuiteLegFault -Version 7.5.13 -ExitCode 0 -Output @('STARTED 7.7.1', '  PowerShell 7.7.1: 9 tests passed, 1 skipped, in 3 s.') |
            Should-BeLikeString 'PowerShell 7.5.13: another version ran (STARTED 7.7.1)*'
    }

    It 'blames neither the module nor the tests when PowerShell ran nothing, whatever its exit code' {
        foreach ($code in 0, 1, 134) {
            Get-PSCxSuiteLegFault -Version 7.0.13 -ExitCode $code -Output @('No usable version of libssl was found') |
                Should-BeLikeString "PowerShell 7.0.13: that PowerShell never started (exit code $code), so nothing was proven about this module.*"
        }
    }

    It 'tells a failed test from a Pester that did not work' {
        Get-PSCxSuiteLegFault -Version 7.0.13 -ExitCode 1 -Output @('STARTED 7.0.13') | Should-Be "PowerShell 7.0.13: this project's own tests fail on it. They are named above."
        Get-PSCxSuiteLegFault -Version 7.0.13 -ExitCode 2 -Output @('STARTED 7.0.13') | Should-BeLikeString '*Pester could not run the suite on it (exit code 2)*Not a module failure.'
    }
}

Describe 'Get-PSCxSuiteGapFault' {
    It 'accepts the listed tests before 7.4, and nowhere else' {
        Get-PSCxSuiteGapFault -Version 7.3.12 -HostPassed 'a', 'b' -LegPassed 'a' -Gap 'b' | Should-BeNull
        Get-PSCxSuiteGapFault -Version 7.4.22 -HostPassed 'a', 'b' -LegPassed 'a' -Gap 'b' | Should-BeLikeString 'PowerShell 7.4.22: 1 test(s) that pass on this host were skipped or not found: b. *'
        Get-PSCxSuiteGapFault -Version 7.4.22 -HostPassed 'a', 'b' -LegPassed 'b', 'a' -Gap 'b' | Should-BeNull
    }

    It 'names a test that is lost and not listed' {
        Get-PSCxSuiteGapFault -Version 7.3.12 -HostPassed 'a', 'b', 'c' -LegPassed 'a' -Gap 'b' | Should-BeLikeString '*1 test(s)*not found: c. *'
    }

    It 'refuses a listed test that passes after all, and a host on which nothing passed' {
        Get-PSCxSuiteGapFault -Version 7.3.12 -HostPassed 'a', 'b' -LegPassed 'a', 'b' -Gap 'b' | Should-BeLikeString '*do pass on it: b. *'
        Get-PSCxSuiteGapFault -Version 7.3.12 -HostPassed @() -LegPassed @() | Should-BeLikeString '*nothing to compare with*'
    }
}

Describe 'Get-GateProcessStateFault' {
    It 'says nothing about a run that put everything back' {
        $m = @{ 'env:PATH' = '/usr/bin'; 'env:HOME' = '/home/x' }
        Get-GateProcessStateFault -Before $m -After @{ 'env:PATH' = '/usr/bin'; 'env:HOME' = '/home/x' } |
            Should-BeNull
    }

    It 'says nothing when there was nothing to compare' {
        # Paired with the case above rather than left out: an empty environment must read as
        # clean, not as every variable having been removed.
        Get-GateProcessStateFault -Before @{} -After @{} | Should-BeNull
    }

    It 'names a variable the run added' {
        Get-GateProcessStateFault -Before @{} -After @{ 'env:PSCX_LEAK' = '1' } |
            Should-BeLikeString '*added: env:PSCX_LEAK*'
    }

    It 'names a variable the run removed' {
        # The actual failure observed was this one: an AfterEach cleared a variable and never
        # put it back, so every file after it ran in a different environment.
        Get-GateProcessStateFault -Before @{ 'env:GITHUB_ACTIONS' = 'true' } -After @{} |
            Should-BeLikeString '*removed: env:GITHUB_ACTIONS*'
    }

    It 'names a variable the run changed' {
        Get-GateProcessStateFault -Before @{ 'env:TERM' = 'xterm' } -After @{ 'env:TERM' = 'dumb' } |
            Should-BeLikeString '*changed: env:TERM*'
    }

    It 'treats a change of CASE as a change' {
        # The comparison is -cne, not -ne. A case-insensitive compare calls 'true' and 'True'
        # equal, and a variable whose value is read case-sensitively downstream is then reported
        # as untouched. The one input that tells the two operators apart.
        Get-GateProcessStateFault -Before @{ 'env:CI' = 'true' } -After @{ 'env:CI' = 'TRUE' } |
            Should-BeLikeString '*changed: env:CI*'
    }

    It 'withholds the values' {
        # Not tidiness. An environment variable holds tokens as often as it holds flags, and
        # this message is printed into a build log that anybody can read. The key says which
        # variable; the value would say what it was.
        $fault = Get-GateProcessStateFault -Before @{ 'env:TOKEN' = 'ghp_secret' } `
            -After @{ 'env:TOKEN' = 'ghp_other' }
        $fault | Should-BeLikeString '*env:TOKEN*'
        $fault | Should-NotBeLikeString '*ghp_secret*'
        $fault | Should-NotBeLikeString '*ghp_other*'
    }

    It 'reports all three kinds at once, and every key in each' {
        # One fault per run, so a message that stopped at the first kind would send the reader
        # back for another round per variable.
        $fault = Get-GateProcessStateFault `
            -Before @{ 'env:GONE_A' = '1'; 'env:GONE_B' = '1'; 'env:SAME' = 'x'; 'env:MOVED' = 'x' } `
            -After @{ 'env:SAME' = 'x'; 'env:MOVED' = 'y'; 'env:NEW' = '1' }
        $fault | Should-BeLikeString '*added: env:NEW*'
        $fault | Should-BeLikeString '*removed: env:GONE_A, env:GONE_B*'
        $fault | Should-BeLikeString '*changed: env:MOVED*'
        $fault | Should-NotBeLikeString '*env:SAME*'
    }
}

Describe 'the gallery description names what the metric scores' {
    # The manifest Description is the gallery page, and nothing held it to the code. #74 fixed
    # it once and it drifted again: 0.6.0 scores the .ForEach() and .Where() methods (#159), and
    # the Description went on listing the extensions without them (#184). The README's
    # "PowerShell-specific increments" table is the list a construct joins when it starts being
    # scored, so the Description is checked against that table rather than against a third copy.

    BeforeAll {
        $root = Split-Path -Parent $PSScriptRoot
        $script:galleryText = (Import-PowerShellDataFile (Join-Path $root 'PSComplexity.psd1')).Description
        $readme = Get-Content (Join-Path $root 'README.md')
        $start = [array]::IndexOf($readme, '### PowerShell-specific increments')
        $rows = @($readme[($start + 1)..($readme.Count - 1)] | Where-Object { $_ -like '| ``*' })
        # The table's construct column, unescaped: `\|\|` is how a table cell spells ||. The
        # one-character aliases (% and ?) are left out -- the README itself says they are aliases,
        # and a gallery summary that names the cmdlet has named the construct.
        $script:scored = @(foreach ($row in $rows) {
                foreach ($m in [regex]::Matches(($row -split '(?<!\\)\|')[1], '`([^`]+)`')) {
                    $m.Groups[1].Value -replace '\\\|', '|'
                }
            }) | Where-Object { $_.Length -gt 1 }
    }

    It 'reads the table it checks against' {
        # A check over an empty list passes every time, and a reworded heading would empty it.
        (@($script:scored) -join ' ') | Should-Be 'ForEach-Object Where-Object .ForEach() .Where() && || ?? ??='
    }

    It 'names <_> in the manifest Description' -ForEach @(
        'ForEach-Object', 'Where-Object', '.ForEach()', '.Where()', '&&', '||', '??', '??='
    ) {
        # Listed here as well as read from the README so each construct fails by name. The test
        # above ties this list to the table, so the table stays the one place to add a construct.
        $script:galleryText.Contains($_) | Should-BeTrue -Because "the README scores $_ and the gallery page should say so"
    }
}

Describe 'main must not claim a version that already shipped' {
    # It once did: main stood at 0.2.0, 0.2.0 was on the gallery, and merged work sat under
    # [Unreleased] with every gate passing. Two people installing "0.2.0" -- one from the
    # gallery, one from a clone -- got different code, and nothing in the repo could tell
    # them apart.

    It 'faults when a published version has unreleased entries above it' {
        Get-GateStaleVersionFault -ModuleVersion '0.2.0' -IsPublished $true -HasUnreleasedContent $true |
            Should-MatchString ([regex]::Escape('already on the gallery'))
    }

    It 'is silent when a published version has nothing unreleased' {
        # The resting state between releases, and the first of two kept cases. Without it a
        # gate that faults on IsPublished alone would fail every green main.
        Should-BeNull -Actual (Get-GateStaleVersionFault -ModuleVersion '0.2.0' -IsPublished $true -HasUnreleasedContent $false)
    }

    It 'is silent when unreleased entries sit above a version not yet shipped' {
        # The second kept case: a release being prepared. Faulting here would refuse exactly
        # the state this repo is in while writing a release.
        Should-BeNull -Actual (Get-GateStaleVersionFault -ModuleVersion '0.5.0' -IsPublished $false -HasUnreleasedContent $true)
    }

    It 'reads content under [Unreleased] and stops at the next heading' {
        $lines = @('# CL', '', '## [Unreleased]', '', '### Fixed', '- a thing', '', '## [0.4.0] - 2026-08-23', '- x')
        Should-BeFalse -Actual (Test-GateUnreleasedEmpty -Changelog ($lines -join "`n"))
    }

    It 'treats a whitespace-only [Unreleased] as empty' {
        # Blank lines are how the section looks between releases; counting them as content
        # would fault every repo that keeps the heading in place.
        $lines = @('# CL', '', '## [Unreleased]', '', '   ', '', '## [0.4.0] - 2026-08-23', '- x')
        Should-BeTrue -Actual (Test-GateUnreleasedEmpty -Changelog ($lines -join "`n"))
    }

    It 'does not mistake a later version body for unreleased content' {
        # The discriminating case: entries exist in the file, but below the next heading. A
        # scan that forgets to stop would report every changelog as having unreleased work.
        $lines = @('# CL', '', '## [Unreleased]', '', '## [0.4.0] - 2026-08-23', '', '### Fixed', '- a released thing')
        Should-BeTrue -Actual (Test-GateUnreleasedEmpty -Changelog ($lines -join "`n"))
    }

    It 'treats a missing [Unreleased] heading as empty' {
        $lines = @('# CL', '', '## [0.4.0] - 2026-08-23', '- x')
        Should-BeTrue -Actual (Test-GateUnreleasedEmpty -Changelog ($lines -join "`n"))
    }
}

Describe 'a pin is watched, not just written down' {
    # A pin is a decision that was correct on the day it was made. Nothing watched them, and
    # the failure is asymmetric: a stale pin never breaks the build, it just quietly stops
    # protecting you. The PSMutant pin sat at 0.1.0 across two majors -- one of which fixed a
    # bug that scored EVERY mutant killed -- and CI was green throughout.

    It 'reports a pin the gallery has moved past' {
        Get-GateStalePinFault -Name 'Pester' -Pinned '5.0.0' -Latest '6.1.0' |
            Should-MatchString ([regex]::Escape('6.1.0 is available'))
    }

    It 'says nothing when the pin is the newest release' {
        # First kept case. Without it, a checker that faulted on every pin would pass the
        # test above and file an issue every week about nothing.
        Should-BeNull -Actual (Get-GateStalePinFault -Name 'Pester' -Pinned '6.1.0' -Latest '6.1.0')
    }

    It 'says nothing when the pin is ahead of the gallery' {
        # Second kept case, and not hypothetical: a prerelease or a yanked version leaves the
        # pin ahead, and a string comparison would call 6.1.0 newer than 10.0.0.
        Should-BeNull -Actual (Get-GateStalePinFault -Name 'Pester' -Pinned '10.0.0' -Latest '6.1.0')
    }

    It 'reports an unreachable gallery as unknown, not as current' {
        # The one that decides whether this is worth having. Find-Module returns nothing both
        # when a module is current and when the gallery cannot be reached; treating those
        # alike would make every run report all-clear -- a watcher that has silently stopped
        # being able to fail.
        Get-GateStalePinFault -Name 'Pester' -Pinned '6.1.0' -Latest '' |
            Should-MatchString 'freshness is unknown'
    }

    It 'reports a module with no pin at all' {
        Get-GateStalePinFault -Name 'Pester' -Pinned '' -Latest '6.1.0' |
            Should-MatchString 'no pinned version'
    }

    It 'watches every module the workflows install' {
        # The list in the checker and the keys in pins.env must not drift apart: a module
        # installed by CI and absent from the watcher is exactly the pin that goes stale.
        $script = Get-Content -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'tools/Test-PSCxPinFreshness.ps1') -Raw
        foreach ($key in 'PESTER_VERSION', 'PSSA_VERSION', 'PSMUTANT_VERSION', 'CONVERTTOSARIF_VERSION') {
            $script | Should-MatchString ([regex]::Escape($key))
        }
    }
}

Describe 'Get-PSCxGatePlan' {
    BeforeAll {
        $script:covering = @('tests/Policy.Tests.ps1', 'tests/Ast.Tests.ps1')
        function script:Plan {
            param([string[]]$Path, [string]$EventName = 'pull_request')
            Get-PSCxGatePlan -EventName $EventName -ChangedPath $Path -CoveringSuite $script:covering
        }
    }

    It 'skips both expensive gates for documentation alone' {
        # The case this exists for: a README or CLAUDE.md edit paying a quarter of an hour.
        $p = Plan @('README.md', 'CLAUDE.md', 'docs/notes.md', 'examples/azure-pipelines.yml')
        Should-BeFalse -Actual $p.SelfMutation
        Should-BeFalse -Actual $p.Compatibility
        ($p.Reason -join ' ') | Should-BeLikeString '*skipped -- none of the 4 changed file(s)*'
    }

    It 'runs both for a change to the module' {
        foreach ($f in 'src/Scan.ps1', 'schemas/v1/report.schema.json', 'PSComplexity.psd1', 'PSComplexity.psm1') {
            $p = Plan @('README.md', $f)
            Should-BeTrue -Actual $p.SelfMutation -Because "$f is module code"
            Should-BeTrue -Actual $p.Compatibility -Because "$f is module code"
        }
    }

    It 'runs both for a change to the pins or to ci.yml itself' {
        # A workflow change has to run the workflow: the run is the only proof it still works.
        foreach ($f in '.github/pins.env', '.github/workflows/ci.yml') {
            $p = Plan @($f)
            Should-BeTrue -Actual $p.SelfMutation -Because $f
            Should-BeTrue -Actual $p.Compatibility -Because $f
        }
    }

    It 'skips self-mutation, and only it, for <_>' -ForEach @(
        'tests/GateDecisions.Tests.ps1', 'tools/Test-PSCxPackage.ps1', 'tools/Test-PSCxPesterCompatibility.ps1', 'tools/Test-PSCxPowerShellCompatibility.ps1'
    ) {
        # The two gates read different things. The compatibility legs run every test, on PowerShell
        # versions the author of a test does not have, and the tests run scripts from tools/.
        $p = Plan @($_)
        Should-BeFalse -Actual $p.SelfMutation
        Should-BeTrue -Actual $p.Compatibility
    }

    It 'runs self-mutation for the scripts that divide it and judge it' {
        # A mistake in one of them can leave mutants out, and only the run itself would show it.
        foreach ($f in 'tools/MutationParts.ps1', 'tools/Invoke-PSCxMutationPart.ps1', 'tools/ReleaseDecisions.ps1', 'tools/shared/CiJobs.ps1') {
            Should-BeTrue -Actual (Plan @($f)).SelfMutation -Because $f
        }
        Should-BeTrue -Actual (Plan @('tools/ReleaseDecisions.ps1')).Compatibility
    }

    It 'runs both for the script that decides whether they run' {
        $p = Plan @('tools/Get-PSCxGatePlan.ps1')
        Should-BeTrue -Actual $p.SelfMutation
        Should-BeTrue -Actual $p.Compatibility
    }

    It 'runs a gate for a path nobody listed' {
        # The allowlist is of SAFE paths. A new file nothing knows about must cost minutes, never a
        # gate -- the failure that matters is a green build over something that was not checked.
        $p = Plan @('build/something-new.ps1')
        Should-BeTrue -Actual $p.SelfMutation
        Should-BeTrue -Actual $p.Compatibility
    }

    It 'treats a Windows-style path like the one git reports' {
        Should-BeFalse -Actual (Plan @('docs\notes.md')).SelfMutation
        Should-BeTrue -Actual (Plan @('src\Scan.ps1')).SelfMutation
    }

    It 'runs everything outside a pull request, whatever changed' {
        # What main is green at stays fully proven, and publish.yml's check means everything ran.
        foreach ($e in 'push', 'workflow_dispatch', '') {
            $p = Plan @('README.md') -EventName $e
            Should-BeTrue -Actual $p.SelfMutation -Because "event '$e'"
            Should-BeTrue -Actual $p.Compatibility -Because "event '$e'"
        }
        ((Plan @('README.md') -EventName 'push').Reason -join ' ') | Should-BeLikeString '*a push run checks everything*'
    }

    It 'runs everything when the change list is empty or missing' {
        # A failed git diff prints nothing and exits 0. Read as "nothing changed" it would skip
        # every gate on exactly the run where the tooling broke.
        foreach ($paths in @(, @()), @(, $null), @(, @('', ''))) {
            $p = Get-PSCxGatePlan -EventName 'pull_request' -ChangedPath $paths[0] -CoveringSuite $script:covering
            Should-BeTrue -Actual $p.SelfMutation
            Should-BeTrue -Actual $p.Compatibility
        }
        ((Plan @() ).Reason -join ' ') | Should-BeLikeString '*no changed files could be read*'
    }

    It 'names what a gate reads, and says how many more it did not name' {
        $p = Plan @('src/a.ps1', 'src/b.ps1', 'src/c.ps1', 'src/d.ps1', 'src/e.ps1')
        $p.Reason[0] | Should-Be 'SelfMutation: runs -- it reads src/a.ps1, src/b.ps1, src/c.ps1 and 2 more.'
        (Plan @('src/a.ps1')).Reason[0] | Should-Be 'SelfMutation: runs -- it reads src/a.ps1.'
    }
}
