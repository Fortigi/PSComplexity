# End-to-end tests for the public API: file/directory resolution, per-unit records,
# the <script-body> unit, parse-error handling, and the Test-PSComplexity gate.

BeforeAll {
    # The comparison a real run makes on this platform's usual file system. Tests about case
    # pass both values explicitly instead (#151).
    $script:PathCmp = $IsLinux ? [System.StringComparison]::Ordinal : [System.StringComparison]::OrdinalIgnoreCase
    $src = Join-Path (Split-Path -Parent $PSScriptRoot) 'src'
    # Every src file, discovered rather than listed. A hand-kept list here is a second copy
    # of the one in PSComplexity.psm1, and this is the copy that goes stale -- a file
    # missing from it fails with 'term not recognized' in whichever test happens to call
    # into it, which reads as a broken test rather than an unloaded file. Order does not
    # matter: every cross-file reference sits in a function body and resolves at call time.
    foreach ($f in Get-ChildItem $src -Filter *.ps1 -Recurse) { . $f.FullName }

    $script:work = Join-Path ([System.IO.Path]::GetTempPath()) "cxmeasure-$([System.Guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path (Join-Path $script:work 'nested') -Force | Out-Null
    Set-Content (Join-Path $script:work 'a.ps1') "function Get-A { param(`$x) if (`$x) { 1 } }`n`$top = 1" -Encoding utf8
    Set-Content (Join-Path $script:work 'nested/b.ps1') "function Get-B { param(`$y) foreach (`$i in `$y) { if (`$i) { 1 } } }" -Encoding utf8
    # Unparseable fixtures live APART from the clean ones, and outside any path the other
    # tests walk. Kept in the shared root they made every measurement emit an error that
    # most tests did not care about, and the only way to keep those readable was to silence
    # them one by one -- which is how an unexpected error becomes invisible.
    $script:broken = Join-Path ([System.IO.Path]::GetTempPath()) "cxbroken-$([System.Guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $script:broken -Force | Out-Null
    Set-Content (Join-Path $script:broken 'broken.ps1') "function Oops { param(" -Encoding utf8
}

AfterAll {
    Remove-Item $script:work -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item $script:broken -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'the record shape a consumer depends on' {
    # This object IS the public API, besides the two command names. Unpinned, it was still a
    # contract -- just one discoverable only by running the command, and unchangeable once
    # anyone had. Four queued features want to widen it (#2 baseline, #3 attribution,
    # #5 report, #7 changed-files), so widening has to fail here first and be a decision.

    It 'emits exactly these five fields, in this order' {
        $row = @(Measure-PSComplexity -Path (Join-Path $script:work 'a.ps1'))[0]
        # Joined, so the order is compared too: property order is
        # what Format-Table shows a consumer, so a reordering is a visible change.
        ($row.PSObject.Properties.Name -join ',') | Should-Be 'File,Unit,Line,Cyclomatic,Cognitive,MetricVersion'
    }

    It 'emits those fields with the types a consumer sorts and compares on' {
        # Line being a string rather than an int is as breaking as a rename: it silently
        # turns a numeric sort into a lexical one, where 10 precedes 2.
        $row = @(Measure-PSComplexity -Path (Join-Path $script:work 'a.ps1'))[0]
        $row.File       | Should-HaveType ([string])
        $row.Unit       | Should-HaveType ([string])
        $row.Line       | Should-HaveType ([int])
        $row.Cyclomatic | Should-HaveType ([int])
        $row.Cognitive  | Should-HaveType ([int])
        $row.MetricVersion | Should-HaveType ([int])
    }

    It 'pins the shape for every record, not only the first' {
        # The kept half of the pair. Asserting the first record alone passes against a
        # command that emits a different shape for the <script-body> unit, or for the second
        # file in a directory walk -- which is exactly where a widening would land.
        $rows = @(Measure-PSComplexity -Path $script:work -Recurse)
        $rows.Count | Should-BeGreaterThan 2
        $shapes = @($rows | ForEach-Object { $_.PSObject.Properties.Name -join ',' } | Sort-Object -Unique)
        ($shapes -join ' | ') | Should-Be 'File,Unit,Line,Cyclomatic,Cognitive,MetricVersion'
    }
}

Describe 'two units on one line are two units' {
    # A unit was keyed by name-and-LINE, and a line is not unique. Two overloads written on
    # one physical line produced ONE key, so their scores were ADDED and the file reported a
    # single unit that exists nowhere in the source -- a wrong number, not just a wrong name.

    BeforeAll {
        $script:oneline = Join-Path $script:work 'overloads.ps1'
        Set-Content $script:oneline `
            'class Repo { [void] Add([int]$a) { if ($a) { } } [void] Add([string]$b) { if ($b) { } } }' -Encoding utf8
    }

    It 'emits one row per overload, each separately named' {
        $rows = @(Measure-PSComplexity -Path $script:oneline | Where-Object Unit -like 'Repo.Add*')
        $rows.Count | Should-Be 2
        # An ordinal on BOTH, not just the second: suffixing only the later one would
        # silently rename the first the day an overload is added.
        ($rows | ForEach-Object Unit | Sort-Object) -join ',' | Should-Be 'Repo.Add#1,Repo.Add#2'
    }

    It 'scores each overload on its own rather than summing them' {
        # The number is the point. Merged, this file reported cyclomatic 3 for a unit that
        # does not exist; each overload is 2. Asserting only the row COUNT would pass against
        # code that split the rows and still divided one total between them.
        $rows = @(Measure-PSComplexity -Path $script:oneline | Where-Object Unit -like 'Repo.Add*')
        ($rows | ForEach-Object Cyclomatic | Sort-Object) -join ',' | Should-Be '2,2'
        ($rows | ForEach-Object Cognitive  | Sort-Object) -join ',' | Should-Be '1,1'
    }

    It 'still merges nothing that was never separate' {
        # The kept half: a file whose units are on distinct lines must be unaffected, or the
        # test above passes against code that splits every unit into duplicates.
        $rows = @(Measure-PSComplexity -Path (Join-Path $script:work 'a.ps1'))
        ($rows | ForEach-Object Unit | Sort-Object) -join ',' | Should-Be '<script-body>,Get-A'
    }
}

Describe 'a unit name a second machine can match' {
    # Neither published field used to be both unique-within-file and stable-across-machines.
    # Anything comparing two runs -- a committed baseline, a per-file report, a changed-files
    # scan -- needs one that is.

    BeforeAll {
        $script:nested = Join-Path $script:work 'nestednames.ps1'
        Set-Content $script:nested @'
function Get-OuterA { function Get-Inner { if ($x) { 1 } } }
function Get-OuterB { function Get-Inner { if ($y) { 1 } if ($z) { 2 } } }
'@ -Encoding utf8
    }

    It 'qualifies a nested function by the unit that encloses it' {
        # Both used to read `Get-Inner`, and they score differently, so a baseline keyed on
        # the name merged two units and reported whichever it saw last.
        $rows = @(Measure-PSComplexity -Path $script:nested | Where-Object Unit -like '*Get-Inner')
        ($rows | ForEach-Object Unit | Sort-Object) -join ',' |
            Should-Be 'Get-OuterA/Get-Inner,Get-OuterB/Get-Inner'
    }

    It 'leaves an unnested function unqualified' {
        # The kept half: qualification must apply where there is something to qualify BY, or
        # every top-level function would grow a prefix nobody asked for.
        $rows = @(Measure-PSComplexity -Path $script:nested | Where-Object Unit -notlike '*/*' | Where-Object Unit -like 'Get-Outer*')
        ($rows | ForEach-Object Unit | Sort-Object) -join ',' | Should-Be 'Get-OuterA,Get-OuterB'
    }

    It 'reports a path relative to where the caller stands, with forward slashes' {
        # File was absolute and platform-separated, so the two CI legs produced disjoint key
        # sets for identical source. A backslash key cannot be matched by a Linux run at all.
        Push-Location $script:work
        try {
            $rows = @(Measure-PSComplexity -Path 'nested/b.ps1')
            $rows[0].File | Should-Be 'nested/b.ps1'
        }
        finally { Pop-Location }
    }

    It 'keeps a full path for a file outside the root' {
        # A ../../ chain is no more portable than the absolute path and says less about where
        # the file came from, so outside the root the full path is the honest answer.
        $outside = Join-Path ([System.IO.Path]::GetTempPath()) "cxout-$([System.Guid]::NewGuid().ToString('N')).ps1"
        Set-Content $outside 'function Get-X { 1 }' -Encoding utf8
        try {
            Push-Location $script:work
            try { $rows = @(Measure-PSComplexity -Path $outside) } finally { Pop-Location }
            $rows[0].File | Should-NotBeLikeString '*..*'
            $rows[0].File | Should-BeLikeString '*cxout-*'
            # Separators too. Without this the assertion passes whatever character the
            # normaliser replaces, so a full path could keep its backslashes and read as
            # portable while being unmatchable by a Linux run.
            $rows[0].File | Should-NotBeLikeString '*\*'
        }
        finally { Remove-Item $outside -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Get-PSCxRelativePath' {
    It 'resolves a relative path against Root, not against the working directory' {
        # The function only gave the right answer while its one caller happened to pass an
        # absolute path AND a Root equal to the CWD. Both had to hold; neither was stated. A
        # second caller passing a relative path would have got a path under wherever the shell
        # happened to be standing, which is a wrong answer that looks entirely plausible.
        $root = Join-Path ([System.IO.Path]::GetTempPath()) 'some-repo'
        Push-Location ([System.IO.Path]::GetTempPath())
        try { Get-PSCxRelativePath -PathComparison $script:PathCmp -Path 'src/a.ps1' -Root $root | Should-Be 'src/a.ps1' }
        finally { Pop-Location }
    }

    It 'still takes an absolute path as it stands' {
        # The kept half: the production caller passes absolute paths, so a fix that only
        # handled the relative case would break the one path that actually runs.
        $root = Join-Path ([System.IO.Path]::GetTempPath()) 'some-repo'
        Get-PSCxRelativePath -PathComparison $script:PathCmp -Path (Join-Path $root 'src/b.ps1') -Root $root | Should-Be 'src/b.ps1'
    }

    It 'strips a root that already ends with a separator' {
        # A root ending in a separator is not exotic -- a drive root and the temp directory
        # both do. Appending a second one unconditionally makes the prefix match fail, and the
        # path silently comes back absolute rather than relative.
        $root = [System.IO.Path]::GetTempPath()   # ends with a separator on both platforms
        $file = Join-Path $root 'rooted.ps1'
        Get-PSCxRelativePath -PathComparison $script:PathCmp -Path $file -Root $root | Should-Be 'rooted.ps1'
    }

    It 'strips a root that does not end with a separator' {
        # The kept half: both shapes must give the same answer, or the test above passes
        # against code that only ever handles one of them.
        $root = ([System.IO.Path]::GetTempPath()).TrimEnd([System.IO.Path]::DirectorySeparatorChar)
        $file = Join-Path $root 'rooted.ps1'
        Get-PSCxRelativePath -PathComparison $script:PathCmp -Path $file -Root $root | Should-Be 'rooted.ps1'
    }
}

Describe 'a function nested inside a class method' {
    It 'is qualified by the method, and the method is named once' {
        # The walk resolves a method body back to its member, so without the identity check
        # the same method is appended twice and the unit reads C.M/C.M/Inner.
        $f = Join-Path $script:work 'inclass.ps1'
        Set-Content $f 'class C { [void] M() { function Get-Inner { if ($x) { 1 } } } }' -Encoding utf8
        $rows = @(Measure-PSComplexity -Path $f | Where-Object Unit -like '*Get-Inner')
        $rows.Count | Should-Be 1
        $rows[0].Unit | Should-Be 'C.M/Get-Inner'
    }
}

Describe 'a score says which metric produced it' {
    # Two numbers are comparable only if the same metric produced them, and this one has moved
    # twice for unchanged source: 0.3.0 taught it PowerShell's flow constructs, 0.4.0 stopped
    # merging two units written on one line. Both were corrections; both silently re-scored code
    # nobody had touched. A committed baseline (#2) compares a stored score with a fresh one, so
    # without this it would absorb an upgrade as if it were a change in the code.

    It 'stamps every record with the metric version' {
        $rows = @(Measure-PSComplexity -Path $script:work -Recurse)
        $rows.Count | Should-BeGreaterThan 1
        # Every record, not the first: a stamp applied in one branch of the emitter and not
        # another is worse than none, because the gap is invisible.
        @($rows | Where-Object { $_.MetricVersion -ne (Get-PSCxMetricVersion) }).Count | Should-Be 0
    }

    It 'is an int, so a consumer can compare it rather than parse it' {
        (@(Measure-PSComplexity -Path (Join-Path $script:work 'a.ps1'))[0]).MetricVersion |
            Should-HaveType ([int])
    }
}

Describe 'a scan says what it is reading' {
    # A slow scan and a stuck one looked identical: no output at all until everything was
    # measured. That matters because analysis is O(nodes x depth), so one deeply nested file
    # can dominate a run -- and because Test-PSComplexity is the entry point people automate,
    # so it runs against whole repositories where nobody is watching a terminal.

    It 'names each file as it is read' {
        $lines = @(Measure-PSComplexity -Path $script:work -Recurse -Verbose 4>&1 |
                Where-Object { $_ -is [System.Management.Automation.VerboseRecord] })
        ($lines -join "`n") | Should-MatchString 'a\.ps1'
        ($lines -join "`n") | Should-MatchString 'b\.ps1'
    }

    It 'names the file BEFORE measuring it, so a stuck scan points at the culprit' {
        # The ordering is the whole feature. Written afterwards, the last line names a file
        # that is already finished, and a scan stuck on the next one looks exactly like a scan
        # that completed. Asserted by counting: the first verbose line must arrive before the
        # first record does.
        $stream = @(Measure-PSComplexity -Path (Join-Path $script:work 'a.ps1') -Verbose 4>&1)
        $firstVerbose = [array]::FindIndex($stream, [Predicate[object]] { param($x) $x -is [System.Management.Automation.VerboseRecord] })
        $firstRecord = [array]::FindIndex($stream, [Predicate[object]] { param($x) $x -isnot [System.Management.Automation.VerboseRecord] })
        $firstVerbose | Should-BeLessThan $firstRecord
    }

    It 'says nothing when the caller did not ask' {
        # The kept half. A gate that chatters by default gets its output filtered, and the
        # filter takes the parse errors with it -- which are the one thing this command must
        # never lose.
        $lines = @(Measure-PSComplexity -Path (Join-Path $script:work 'a.ps1') 4>&1 |
                Where-Object { $_ -is [System.Management.Automation.VerboseRecord] })
        $lines.Count | Should-Be 0
    }

    It 'reaches the gate, which is the command people automate' {
        # Test-PSComplexity calls Measure-PSComplexity, so -Verbose has to survive the nested
        # call for this to be worth anything to CI.
        $lines = @(Test-PSComplexity -Path $script:work -Recurse -Verbose 4>&1 |
                Where-Object { $_ -is [System.Management.Automation.VerboseRecord] })
        $lines.Count | Should-BeGreaterThan 0
    }
}

Describe 'the declared output types' {
    It 'declares what a caller actually receives, not an array of it' {
        # These commands STREAM individual records. [pscustomobject[]] claimed a single
        # return value that is a collection, which neither ever produces -- and OutputType
        # is what Get-Help and IntelliSense show, so it is documentation that no test could
        # previously contradict.
        ((Get-Command Measure-PSComplexity).OutputType.Name -join ',') |
            Should-Be 'System.Management.Automation.PSObject'
        ((Get-Command Test-PSComplexity).OutputType.Name -join ',') | Should-Be 'System.Boolean'
    }
}

Describe 'the shipped help' {
    It 'describes every kind of unit the module actually reports' {
        # The synopsis said "each function/filter, plus one <script-body>" for two releases
        # after class members became units. Nothing contradicted it, because help text is
        # prose and prose is checked by nobody. This asserts the claim against the vocabulary
        # the code actually produces.
        $h = (Get-Help Measure-PSComplexity).Synopsis -replace '\s+', ' '
        foreach ($kind in 'function', 'class method', 'constructor', 'property', '<script-body>') {
            $h | Should-BeLikeString "*$kind*" -Because "the synopsis omits $kind"
        }
    }

    It 'documents every parameter it accepts' {
        # Every parameter must carry SOME description. This does not police where the text
        # comes from: PowerShell synthesises a description from a comment sitting immediately
        # above a parameter as readily as from a .PARAMETER block, and -Detailed shipped
        # documented that way -- by an argument written for a maintainer rather than guidance
        # written for a caller, which is a different complaint and not one a test can make.
        #
        # What it does catch is a parameter with neither, where Get-Help shows a bare name.
        # Confirmed by adding one; an earlier version of this test asserted on parameter NAMES
        # and passed against exactly that.
        $common = @([System.Management.Automation.Cmdlet]::CommonParameters) +
                  @([System.Management.Automation.Cmdlet]::OptionalCommonParameters)
        foreach ($cmd in 'Measure-PSComplexity', 'Test-PSComplexity') {
            # Filtered on DESCRIPTION, not on name. PowerShell synthesises a parameter entry
            # from the param block whether or not a .PARAMETER block exists, so a name check
            # passes against exactly the undocumented switch this test was written to catch --
            # it did, before this line.
            $documented = @((Get-Help $cmd).parameters.parameter |
                    Where-Object { ($_.Description | Out-String).Trim() } |
                    ForEach-Object { $_.Name })
            $declared = @((Get-Command $cmd).Parameters.Keys | Where-Object { $_ -notin $common })
            $missing = @($declared | Where-Object { $_ -notin $documented })
            ($missing -join ',') | Should-Be '' -Because "$cmd does not document $($missing -join ', ')"
        }
    }

    It 'names every field the record actually carries in its .OUTPUTS' {
        # The .OUTPUTS block said "these five names" and listed five, from the release that
        # made it six. The record contract is pinned by a test; the prose describing it to
        # consumers was not, so the two could disagree indefinitely.
        #
        # The expected list is read off a REAL record rather than written out here, so a field
        # added to the record fails this until the help mentions it.
        $fields = @((Measure-PSComplexity -Path (Join-Path $script:work 'a.ps1') -Detailed)[0].PSObject.Properties.Name)
        $fields.Count | Should-Be 8 -Because 'six published fields plus Contributions and LinesOfCode under -Detailed'
        $outputs = ((Get-Help Measure-PSComplexity).returnValues | Out-String) -replace '\s+', ' '
        foreach ($f in $fields) {
            $outputs | Should-BeLikeString "*$f*" -Because "the .OUTPUTS block never names $f"
        }
    }

    It 'resolves to the command help, not to a file header' {
        # A <# #> block immediately before `function` becomes that function's help, so a file
        # header written that way silently shadows the documentation meant for users. Paired
        # with the case above: both would pass on an empty synopsis otherwise.
        (Get-Help Test-PSComplexity).Synopsis | Should-BeLikeString '*Return $true if every unit*'
    }
}

Describe 'Measure-PSComplexity' {
    It 'reports a record per unit including the script body' {
        $recs = Measure-PSComplexity -Path (Join-Path $script:work 'a.ps1')
        ($recs | Where-Object Unit -eq 'Get-A').Cyclomatic | Should-Be 2
        @($recs | Where-Object Unit -eq '<script-body>').Count | Should-Be 1
    }
    It 'emits units in SOURCE order, not hashtable order' {
        # The names are deliberately anti-alphabetical, and the hashtable happens to
        # enumerate them Alpha, Mike, <script-body>, Zulu -- neither source order nor
        # alphabetical, and not required to be stable at all.
        #
        # JOINED and compared as a string: the order is the entire claim being made here.
        $f = Join-Path $script:work 'order.ps1'
        Set-Content $f @'
$top = 1
function Zulu { if ($a) { 1 } }
function Alpha { if ($b) { 1 } }
function Mike { if ($c) { 1 } }
'@ -Encoding utf8
        ((Measure-PSComplexity -Path $f | ForEach-Object Unit) -join ',') |
            Should-Be '<script-body>,Zulu,Alpha,Mike'
    }

    It 'breaks a same-line tie by unit name, so the order is total' {
        # Two units CAN start on one line. A tie left unbroken puts the nondeterminism
        # straight back, in the one case a line-number sort cannot separate.
        $f = Join-Path $script:work 'sameline.ps1'
        Set-Content $f 'function Beta { if ($a) { 1 } } function Alfa { if ($b) { 1 } }' -Encoding utf8
        ((Measure-PSComplexity -Path $f | Where-Object Unit -ne '<script-body>' | ForEach-Object Unit) -join ',') |
            Should-Be 'Alfa,Beta'
    }

    It 'measures a file once when two inputs name it' {
        # A directory and a file inside it. Measuring it twice doubled that file's
        # contribution to anything that counts rows rather than taking a max.
        $recs = @(Measure-PSComplexity -Path $script:work, (Join-Path $script:work 'a.ps1'))
        @($recs | Where-Object Unit -eq 'Get-A').Count | Should-Be 1
    }

    It 'still measures two DIFFERENT files given as two inputs' {
        # Paired with the test above: deduplicating on something too coarse -- the input
        # string, or the directory -- would satisfy it by measuring less.
        $recs = @(Measure-PSComplexity -Path (Join-Path $script:work 'a.ps1'), (Join-Path $script:work 'nested/b.ps1'))
        @($recs | Where-Object Unit -eq 'Get-A').Count | Should-Be 1
        @($recs | Where-Object Unit -eq 'Get-B').Count | Should-Be 1
    }

    It 'does not report enum members as units' {
        # An initialised member is a PropertyMemberAst with a value, exactly like a class
        # property, so `Red = 1` became a unit while a bare `Green` did not -- an enum's
        # complexity depended on whether anyone numbered it. A label is not code.
        $f = Join-Path $script:work 'enum.ps1'
        Set-Content $f @'
enum Colour {
    Red = 1
    Green
    Blue = 3
}
'@ -Encoding utf8
        ((Measure-PSComplexity -Path $f | ForEach-Object Unit) -join ',') | Should-Be '<script-body>'
    }

    It 'still reports an initialised CLASS property as a unit' {
        # The other half of the same predicate. Excluding enum members by testing for an
        # initialiser alone would take class properties with it, and those do hold code.
        $f = Join-Path $script:work 'class-prop.ps1'
        Set-Content $f 'class Box { [int]$Size = $(if ($env:BIG) { 9 } else { 1 }) }' -Encoding utf8
        @(Measure-PSComplexity -Path $f | Where-Object Unit -eq 'Box.Size').Count | Should-Be 1
    }

    It 'reports Cyclomatic 1 / Cognitive 0 for a decision-free unit' {
        $flat = Join-Path $script:work 'flat.ps1'
        Set-Content $flat 'function Get-Flat { param($x) $x }' -Encoding utf8
        $r = Measure-PSComplexity -Path $flat | Where-Object Unit -eq 'Get-Flat'
        $r.Cyclomatic | Should-Be 1
        $r.Cognitive  | Should-Be 0
    }
    It 'recurses a directory and finds nested files' {
        $recs = Measure-PSComplexity -Path $script:work -Recurse
        @($recs | Where-Object Unit -eq 'Get-B').Count | Should-Be 1
    }
    It 'measures a flat directory without -Recurse, and only that directory' {
        # Two assertions, and the FIRST one is the test. Asserting only that the nested
        # unit is absent passes just as well when discovery found nothing at all, which
        # is what it used to do -- so the gate returned $true over breaching code.
        $recs = Measure-PSComplexity -Path $script:work
        @($recs | Where-Object Unit -eq 'Get-A').Count | Should-Be 1
        @($recs | Where-Object Unit -eq 'Get-B').Count | Should-Be 0
    }
    It 'gives a directory the same units with and without -Recurse when nothing is nested' {
        # The flat and recursive forms must agree on a flat folder. They did not: one
        # measured every file and the other measured none, and nothing compared them.
        $flatDir = Join-Path $script:work 'flatonly'
        New-Item -ItemType Directory -Path $flatDir -Force | Out-Null
        Set-Content (Join-Path $flatDir 'c.ps1') 'function Get-C { if ($z) { 1 } }' -Encoding utf8

        $shallow = @(Measure-PSComplexity -Path $flatDir)
        $deep    = @(Measure-PSComplexity -Path $flatDir -Recurse)
        $shallow.Count | Should-Be 2   # Get-C and the script body
        $shallow.Count | Should-Be $deep.Count
    }
    It 'measures a directory whose name contains wildcard characters' {
        # -Path glob-parses '[': a real directory called 'my[1]proj' matched nothing, so
        # a monorepo folder with a bracket in its name scored a confident, empty zero.
        $odd = Join-Path $script:work 'my[1]proj'
        New-Item -ItemType Directory -Path $odd -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $odd 'd.ps1') 'function Get-D { if ($q) { 1 } }' -Encoding utf8

        $recs = @(Measure-PSComplexity -Path $odd -Recurse)
        @($recs | Where-Object Unit -eq 'Get-D').Count | Should-Be 1
    }
    It 'still accepts a wildcard path that matches nothing literally' {
        # Resolving an existing path literally must not cost wildcard support: a pattern
        # names no file on disk, so it has to keep falling through to -Path.
        $recs = @(Measure-PSComplexity -Path (Join-Path $script:work '*.ps1'))
        @($recs | Where-Object Unit -eq 'Get-A').Count | Should-Be 1
    }
    It 'measures a file named explicitly whatever its extension, but not one it discovered' {
        # Two halves of one contract, and both are needed. The extension filter belongs to
        # DISCOVERY: name a file and you get it measured; hand over a directory and only
        # PowerShell files come back. Drop the leaf check and the explicit half returns
        # nothing, silently, for the file the caller pointed straight at.
        $odd = Join-Path $script:work 'named.psx'
        Set-Content -LiteralPath $odd 'function Get-Odd { if ($a) { 1 } }' -Encoding utf8

        @(Measure-PSComplexity -Path $odd | Where-Object Unit -eq 'Get-Odd').Count | Should-Be 1
        @(Measure-PSComplexity -Path $script:work -Recurse | Where-Object Unit -eq 'Get-Odd').Count | Should-Be 0
    }

    It 'skips an unparseable file, and says so on the error stream' {
        # The error stream, not the warning stream: CI logs routinely swallow warnings, and
        # this is the module admitting it did not measure something it was asked to.
        $ev = $null
        $recs = Measure-PSComplexity -Path (Join-Path $script:broken 'broken.ps1') -ErrorVariable ev -ErrorAction SilentlyContinue
        @($recs).Count | Should-Be 0
        @($ev).Count | Should-Be 1
        ($ev[0].Exception.Message) | Should-BeLikeString '*parse error*'
    }

    It 'keeps measuring the files it CAN parse' {
        # Lenient by design: one broken file in a tree must not cost the other results.
        # Paired with the refusal below -- Measure reports, Test refuses.
        Set-Content (Join-Path $script:broken 'fine.ps1') 'function Get-Fine { if ($a) { 1 } }' -Encoding utf8
        $recs = Measure-PSComplexity -Path $script:broken -ErrorVariable ev -ErrorAction SilentlyContinue
        @($recs | Where-Object Unit -eq 'Get-Fine').Count | Should-Be 1
        @($ev).Count | Should-BeGreaterThan 0
    }
    It 'accepts pipeline input' {
        $recs = (Join-Path $script:work 'a.ps1') | Measure-PSComplexity
        @($recs | Where-Object Unit -eq 'Get-A').Count | Should-Be 1
    }
}

Describe 'Test-PSComplexity' {
    It 'judges EVERY path piped to it, not just the last' {
        # The discriminating case, and the reason this is not a one-word fix. Adding
        # ValueFromPipeline to a function whose body is a bare block gives it an `end` block
        # only: it runs once, with $Path holding the LAST item, and the gate then returns a
        # confident verdict about one path while silently ignoring the rest.
        #
        # The breaching file is piped FIRST and the clean one second, so a gate that kept
        # only the last item would answer $true.
        $big = Join-Path $script:work 'piped-big.ps1'
        $small = Join-Path $script:work 'piped-small.ps1'
        Set-Content $big 'function PipedBig { if ($a) { if ($b) { if ($c) { 1 } } } }' -Encoding utf8
        Set-Content $small 'function PipedSmall { 1 }' -Encoding utf8

        (@($big, $small) | Test-PSComplexity -MaxCognitive 1 -WarningAction SilentlyContinue) |
            Should-BeFalse
    }

    It 'accepts a single path from the pipeline' {
        $small = Join-Path $script:work 'piped-only.ps1'
        Set-Content $small 'function PipedOnly { 1 }' -Encoding utf8
        ($small | Test-PSComplexity) | Should-BeTrue
    }

    It 'still accepts paths as an argument' {
        # Paired with the pipeline cases: restructuring into begin/process/end must not cost
        # the ordinary call, which is how every consumer uses it today.
        $small = Join-Path $script:work 'piped-only.ps1'
        Set-Content $small 'function PipedOnly { 1 }' -Encoding utf8
        Test-PSComplexity -Path $small | Should-BeTrue
    }

    It 'returns $true when everything is within the ceilings' {
        Test-PSComplexity -Path (Join-Path $script:work 'a.ps1') | Should-BeTrue
    }
    It 'returns $false and warns when a unit exceeds a ceiling' {
        $wv = $null
        $result = Test-PSComplexity -Path (Join-Path $script:work 'a.ps1') -MaxCyclomatic 1 -WarningVariable wv -WarningAction SilentlyContinue
        $result | Should-BeFalse
        @($wv).Count | Should-Be 1   # Get-A breaches; the script body does not
    }
    It 'honours the cognitive ceiling independently' {
        # Get-B has cognitive 3 (foreach + nested if); ceiling 2 should trip it.
        #
        # Pointed at nested/ rather than the whole fixture: the root holds a deliberately
        # unparseable file, and the gate now refuses to give a verdict when it could not
        # read something. This test is about the CEILING, so it must not be answering the
        # refusal instead.
        Test-PSComplexity -Path $script:work -Recurse -MaxCognitive 2 -WarningAction SilentlyContinue | Should-BeFalse
    }

    It 'refuses a verdict when a file did not parse' {
        # The gate's other silence: "no unit exceeded a ceiling" is trivially true of a file
        # that produced no units. Paired with the ceiling test above, which must still return
        # a real $false rather than throwing.
        # Asserted on the TAIL of the message, not the head. Break the concatenation that
        # builds it and PowerShell raises a conversion error that QUOTES its left operand --
        # so "Cannot convert value "Refusing to vouch for 1 file(s) it could not measure: "
        # to type System.Int32" still matches a '*could not measure*' pattern. The assertion
        # matched the very failure it existed to detect. Only text from after the break
        # distinguishes them.
        #
        # The advice no longer names SYNTAX, and that is the point of the change it pins: an
        # unreadable file arrives through the same channel as an unparseable one, and telling
        # somebody to fix the syntax of a file that is merely gone is a misdiagnosis.
        { Test-PSComplexity -Path $script:broken -Recurse } |
            Should-Throw -ExceptionMessage '*Fix the fault named*'
    }
    It 'names every file it could not measure, one apart from the next' {
        $two = Join-Path $TestDrive 'two-broken'
        New-Item -ItemType Directory -Path $two -Force | Out-Null
        Set-Content (Join-Path $two 'a.ps1') 'function Oops { param(' -Encoding utf8
        Set-Content (Join-Path $two 'b.ps1') 'function Oops { param(' -Encoding utf8
        { Test-PSComplexity -Path $two } |
            Should-Throw -ExceptionMessage '*2 file(s) it could not measure: *a.ps1 -- *; *b.ps1 -- *Fix the fault named*'
    }

    It 'throws rather than passing when it measured nothing' {
        # A directory with no PowerShell in it. Returning $true here is the same answer
        # the gate gives for code that is entirely within its ceilings, so a gate aimed
        # at the wrong path reported clean and nothing distinguished the two.
        $empty = Join-Path $script:work 'nosource'
        New-Item -ItemType Directory -Path $empty -Force | Out-Null
        Set-Content (Join-Path $empty 'notes.txt') 'not powershell' -Encoding utf8

        { Test-PSComplexity -Path $empty -Recurse } | Should-Throw -ExceptionMessage '*Measured no units*'
    }
    It 'names the path it measured nothing under' {
        # The message has to say WHERE. A gate that fails without naming the path sends
        # the reader to the ceilings, which are not the problem.
        $empty = Join-Path $script:work 'nosource2'
        New-Item -ItemType Directory -Path $empty -Force | Out-Null

        { Test-PSComplexity -Path $empty -Recurse } |
            Should-Throw -ExceptionMessage "*$([System.IO.Path]::GetFileName($empty))*"
    }
    It 'suggests -Recurse only when -Recurse was not given' {
        # Two calls, because a hint that always appears is not a hint. Suggesting
        # -Recurse to someone who passed it sends them to look at the wrong thing.
        $empty = Join-Path $script:work 'nosource3'
        New-Item -ItemType Directory -Path $empty -Force | Out-Null

        # Inspect the message rather than using -Not -Throw: both calls throw, and the
        # claim is about what the message says, not about whether one was raised.
        $withRecurse = $null
        try { Test-PSComplexity -Path $empty -Recurse } catch { $withRecurse = $_.Exception.Message }

        { Test-PSComplexity -Path $empty } | Should-Throw -ExceptionMessage '*-Recurse*'
        $withRecurse | Should-BeLikeString '*Measured no units*'
        $withRecurse | Should-NotBeLikeString '*-Recurse*'
    }
    It 'still passes over a real file that is within the ceilings' {
        # Paired with the refusal above: the empty case must fail and a measured, clean
        # case must still succeed, or "throws on empty" is satisfied by throwing always.
        Test-PSComplexity -Path (Join-Path $script:work 'a.ps1') | Should-BeTrue
    }
}

# -----------------------------------------------------------------------------
# Top-level script code: decisions and calls that sit OUTSIDE any function.
# Every fixture above wraps its logic in one, so the "walked to the top without
# finding a function" fallbacks in Ast.ps1 were never reached. That shape is not
# exotic -- a crawler entry point, a build script or a profile is exactly this,
# and it is the code most likely to be complex and least likely to be tested.
# -----------------------------------------------------------------------------

Describe 'Measure-PSComplexity - script-level code outside any function' {

    # NOTE: no angle brackets in It names here. Pester expands <...> in a test
    # name as a -ForEach data placeholder, so 'to <script-body>' is parsed as the
    # expression $script-body and the test dies with a token error before it runs.
    It 'attributes a top-level decision to the script-body unit' {
        # Get-PSCxUnitName walks to the nearest enclosing function; with none, it
        # falls back to '<script-body>'. Without a top-level DECISION that fallback
        # never runs: an assignment at script level creates the unit but asks
        # nothing about which unit a decision belongs to.
        $p = Join-Path $script:work 'toplevel-if.ps1'
        Set-Content $p 'if ($env:CI) { "ci" } else { "local" }' -Encoding utf8
        $body = Measure-PSComplexity -Path $p | Where-Object Unit -eq '<script-body>'
        @($body).Count   | Should-Be 1
        $body.Cyclomatic | Should-Be 2   # baseline 1 + the if
        $body.Cognitive  | Should-Be 2   # +1 the if, +1 the else branch
    }

    It 'nests top-level decisions the same way it nests them inside a function' {
        # Pins that the script body is a real unit for cognitive scoring, not a
        # bucket that only collects a flat count: the inner if is +2 (nesting), so
        # a body that ignored depth would score 2 instead of 3.
        $p = Join-Path $script:work 'toplevel-nested.ps1'
        Set-Content $p 'if ($a) { if ($b) { "x" } }' -Encoding utf8
        $body = Measure-PSComplexity -Path $p | Where-Object Unit -eq '<script-body>'
        $body.Cyclomatic | Should-Be 3
        $body.Cognitive  | Should-Be 3
    }

    It 'does not count a top-level call as recursion' {
        # Recursion detection compares a call name against its ENCLOSING function
        # name. At script level there is none, so the lookup returns $null and the
        # call must not be scored -- a script that calls a command sharing its file
        # name would otherwise pick up a phantom recursion point.
        $p = Join-Path $script:work 'toplevel-call.ps1'
        Set-Content $p 'Get-Date' -Encoding utf8
        $body = Measure-PSComplexity -Path $p | Where-Object Unit -eq '<script-body>'
        $body.Cognitive | Should-Be 0
    }

    It 'still detects recursion inside a function in the same file' {
        # The counterpart to the case above: proving the $null guard did not simply
        # switch recursion detection off.
        $p = Join-Path $script:work 'toplevel-plus-recursion.ps1'
        Set-Content $p "Get-Date`nfunction Get-Loop { Get-Loop }" -Encoding utf8
        $recs = Measure-PSComplexity -Path $p
        ($recs | Where-Object Unit -like 'Get-Loop*').Cognitive | Should-Be 1
        ($recs | Where-Object Unit -eq '<script-body>').Cognitive | Should-Be 0
    }
}

Describe 'Measure-PSComplexity - a scope modifier is not part of a unit (#158)' {
    It 'names a function defined with a modifier without it, and counts its recursion' {
        # The name is the baseline and acceptance key, so adding `global:` used to rename the
        # unit; and its self-call `Get-Fact` never matched `global:Get-Fact`, so it scored 1.
        $p = Join-Path $script:work 'scoped-recursion.ps1'
        Set-Content $p 'function global:Get-Fact { param($n) if ($n -gt 1) { $n * (Get-Fact ($n - 1)) } else { 1 } }' -Encoding utf8
        $unit = @(Measure-PSComplexity -Path $p | Where-Object Unit -ne '<script-body>')
        $unit.Unit | Should-Be 'Get-Fact'
        # if(1) + else(1) + recursion(1)
        $unit.Cognitive | Should-Be 3
    }

    It 'tells a scoped definition and a plain one of the same name apart by ordinal' {
        # The cost of the decision, pinned: they are now the same NAME, so they number like any
        # duplicate -- and a baseline refuses an ordinal rather than guess which one it meant.
        $p = Join-Path $script:work 'scoped-duplicate.ps1'
        Set-Content $p "function global:Get-Twin { 1 }`nfunction Get-Twin { 2 }" -Encoding utf8
        ((Measure-PSComplexity -Path $p | Where-Object Unit -ne '<script-body>' | ForEach-Object Unit) -join ',') |
            Should-Be 'Get-Twin#1,Get-Twin#2'
    }
}

Describe 'Measure-PSComplexity - reporting details that the suite never pinned' {

    It 'reports the script body as starting at line 1' {
        # The unit table seeds '<script-body>' with its start line. Nothing asserted
        # the Line column for it, so the seed could be any number and every score
        # stayed correct while the record pointed at the wrong place.
        $p = Join-Path $script:work 'body-line.ps1'
        Set-Content $p "if (`$a) { 1 }" -Encoding utf8
        (Measure-PSComplexity -Path $p | Where-Object Unit -eq '<script-body>').Line | Should-Be 1
    }

    It 'counts a ternary as exactly one cyclomatic decision' {
        # Every branch contributes Amount = 1. A ternary scoring 2 would inflate
        # every unit using one, and no cyclomatic test used a ternary at all.
        $p = Join-Path $script:work 'ternary-cyc.ps1'
        Set-Content $p 'function Get-T { param($x) $x ? 1 : 2 }' -Encoding utf8
        (Measure-PSComplexity -Path $p | Where-Object Unit -like 'Get-T*').Cyclomatic | Should-Be 2
    }

    It 'names the FIRST parse error in the skip message' {
        # The message reads $errors[0]. Read as $errors[1] it reports a different error, or
        # nothing at all when there is only one -- leaving a report that says a file was
        # skipped without saying why, which is the only thing the message is for.
        $p = Join-Path $script:broken 'one-error.ps1'
        Set-Content $p 'if ($a) {' -Encoding utf8
        Measure-PSComplexity -Path $p -ErrorVariable ev -ErrorAction SilentlyContinue | Out-Null
        (@($ev) -join ' ') | Should-BeLikeString "*Missing closing '}'*"
    }

    It 'ignores a DIRECTORY whose name ends in .ps1' {
        # File discovery filters to files. Drop that filter and a directory matching
        # the include pattern is handed to ParseFile, which cannot read it -- so one
        # legal (if odd) directory name pollutes or breaks a whole scan.
        #
        # -Recurse matters: without it, Get-ChildItem -Include returns nothing at
        # all for this shape, so the filtered and unfiltered forms agree and the
        # case proves nothing. The recursive walk is where they diverge.
        $d = Join-Path $script:work 'weird.ps1'
        New-Item -ItemType Directory -Path $d -Force | Out-Null
        Set-Content (Join-Path $d 'inner.ps1') 'function Get-Inner { 1 }' -Encoding utf8

        $ev = $null
        $recs = Measure-PSComplexity -Path $script:work -Recurse -ErrorVariable ev -ErrorAction SilentlyContinue
        # The real file inside it is still measured...
        @($recs | Where-Object Unit -like 'Get-Inner*').Count | Should-Be 1
        # ...and the directory itself is never treated as a source file.
        @($recs | Where-Object File -eq $d).Count | Should-Be 0
        # ...and it is never even HANDED to the parser. Drop the -File filter in discovery
        # and a directory called weird.ps1 passes the extension test, reaches ParseFile and
        # fails there -- producing no record, so the two assertions above still pass. This
        # is the only one that can tell.
        (@($ev) -join ' ') | Should-NotBeLikeString "*weird.ps1'*"
    }
}

Describe 'Measure-PSComplexity - class members as units' {
    BeforeAll {
        $script:clsFile = Join-Path $script:work 'cls.ps1'
        Set-Content $script:clsFile @'
class Order {
    [int] $Threshold = $(if ($env:X) { 5 } else { 1 })
    [string] $Plain
    Order() { if ($env:Y) { $this.Plain = 'y' } }
    [int] Process([object]$o) {
        if ($o.A) { if ($o.B) { foreach ($x in $o.C) { if ($x) { return 1 } } } }
        return 0
    }
    static [int] Helper() { return 1 }
}
class Invoice {
    [int] Process([object]$o) { return 0 }
}
function Process { if (1) { } }
'@ -Encoding utf8
        $script:clsRecs = Measure-PSComplexity -Path $script:clsFile
    }

    It 'qualifies a method with its class name' {
        # A method body is itself a FunctionDefinitionAst, so an unqualified 'Process'
        # is what you get without treating the member as the unit -- and then three
        # different units in this file all answer to that one name.
        ($script:clsRecs | Where-Object Unit -eq 'Order.Process').Cyclomatic | Should-Be 5
        ($script:clsRecs | Where-Object Unit -eq 'Order.Process').Cognitive  | Should-Be 10
    }

    It 'reports each method exactly once' {
        @($script:clsRecs | Where-Object Unit -eq 'Order.Process') | Should-BeCollection -Count 1
    }

    It 'keeps same-named methods on different classes apart, and apart from a function' {
        $names = @($script:clsRecs | Where-Object { $_.Unit -like '*Process*' } | ForEach-Object Unit | Sort-Object)
        # Joined, so the order is compared too. The sort above makes that comparison deterministic.
        ($names -join ',') | Should-Be 'Invoice.Process,Order.Process,Process'
    }

    It 'names a constructor after its class' {
        ($script:clsRecs | Where-Object Unit -eq 'Order.Order').Cyclomatic | Should-Be 2
    }

    It 'scores code in a base() call in the constructor, not in the script body (#241)' {
        $file = Join-Path $TestDrive "base-$([guid]::NewGuid()).ps1"
        Set-Content -LiteralPath $file -Value @'
class A { A([object]$x) { } }
class B : A {
    B([bool]$x, [bool]$y) : base(
        $(if ($x -and $y) { 1 } else { 2 })
    ) {
        if ($x) { 'z' }
    }
}
'@
        $units = @(Measure-PSComplexity -Path $file -Detailed)
        $line = foreach ($u in $units) { '{0} {1}/{2}' -f $u.Unit, $u.Cyclomatic, $u.Cognitive }
        (($line | Sort-Object) -join ', ') | Should-Be '<script-body> 1/0, A.A 1/0, B.B 4/4'
        $parts = foreach ($c in ($units | Where-Object Unit -eq 'B.B').Contributions) { "$($c.Line) $($c.Construct)" }
        ($parts -join ', ') | Should-Be '4 if, 4 boolean-run, 4 else, 6 if'
    }

    It 'reports a static method' {
        ($script:clsRecs | Where-Object Unit -eq 'Order.Helper').Cyclomatic | Should-Be 1
    }

    It 'makes an initialised property its own unit and leaves the script body alone' {
        ($script:clsRecs | Where-Object Unit -eq 'Order.Threshold').Cyclomatic | Should-Be 2
        ($script:clsRecs | Where-Object Unit -eq '<script-body>').Cyclomatic  | Should-Be 1
    }

    It 'does not create a unit for a property with no initialiser' {
        # No initialiser means no code, so there is nothing to measure or gate.
        @($script:clsRecs | Where-Object Unit -eq 'Order.Plain').Count | Should-Be 0
    }

    It 'reports the line of the member, not of the class' {
        ($script:clsRecs | Where-Object Unit -eq 'Order.Process').Line | Should-Be 5
    }

    It 'lets the gate fail a single over-complex method' {
        # The point of the whole change: a per-unit ceiling can now name the method.
        Test-PSComplexity -Path $script:clsFile -MaxCognitive 9 -WarningAction SilentlyContinue | Should-BeFalse
        Test-PSComplexity -Path $script:clsFile -MaxCognitive 10 -WarningAction SilentlyContinue | Should-BeTrue
    }
}

Describe 'a score can say where it came from' {
    # A unit comes back as Cognitive = 23. Correct, and completely unactionable: nothing says
    # whether that is one deeply-nested loop or twenty flat guards, and those call for opposite
    # fixes. The data existed internally and the summation was the only reason it was lost.

    BeforeAll {
        $script:DetailFile = Join-Path $script:work 'detail.ps1'
        Set-Content $script:DetailFile @'
function Invoke-Thing {
    param($a, $b, $xs)
    foreach ($x in $xs) {
        if ($a) { 1 }
        if ($a -and $b) { 2 }
    }
}
'@ -Encoding utf8
    }

    It 'says nothing extra by default' {
        # The default shape is a CONTRACT -- CI consumers parse these records, and a field that
        # appears unbidden is a breaking change dressed as a feature.
        $row = @(Measure-PSComplexity -Path $script:DetailFile)[0]
        ($row.PSObject.Properties.Name -join ',') | Should-Be 'File,Unit,Line,Cyclomatic,Cognitive,MetricVersion'
    }

    It 'adds Contributions when asked' {
        $row = @(Measure-PSComplexity -Path $script:DetailFile -Detailed)[0]
        ($row.PSObject.Properties.Name -join ',') |
            Should-Be 'File,Unit,Line,Cyclomatic,Cognitive,MetricVersion,Contributions,LinesOfCode'
    }

    It 'counts each unit''s lines of code the SonarQube way, with -Detailed only (#166)' {
        $f = Join-Path $script:work "loc-$([System.Guid]::NewGuid().ToString('N')).ps1"
        "# header`n`nfunction F {`n    # note`n    1`n}`n2" | Set-Content -LiteralPath $f -Encoding utf8
        try {
            $rows = @(Measure-PSComplexity -Path $f -Detailed)
            "$(($rows | Where-Object Unit -eq 'F').LinesOfCode)/$(($rows | Where-Object Unit -eq '<script-body>').LinesOfCode)" | Should-Be '3/1'
            @(Measure-PSComplexity -Path $f)[0].PSObject.Properties.Name | Should-NotContainCollection 'LinesOfCode'
        }
        finally { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    }

    It 'accounts for every point: the contributions sum to the score' {
        # Guards ATTRIBUTION, not scoring, and the difference is worth stating because the
        # test looks stronger than it is: the score and this list are summed from the same
        # rows, so dropping or misgrouping a row on the way here fails, while a collector that
        # scores a construct wrong moves both sides equally and passes. Checked by doing both.
        # Whether a construct is scored correctly is what the reference-score suite is for.
        $unit = @(Measure-PSComplexity -Path $script:DetailFile -Detailed | Where-Object Unit -eq 'Invoke-Thing')[0]
        (($unit.Contributions | Measure-Object Amount -Sum).Sum) | Should-Be $unit.Cognitive
    }

    It 'names the construct and the line for each point' {
        $unit = @(Measure-PSComplexity -Path $script:DetailFile -Detailed | Where-Object Unit -eq 'Invoke-Thing')[0]
        # foreach at 3, if at 4 (+1 nesting), then the if at 5 and the boolean run in its condition.
        (($unit.Contributions | ForEach-Object { "$($_.Construct)@$($_.Line)+$($_.Amount)" }) -join ' ') |
            Should-Be 'block@3+1 if@4+2 if@5+2 boolean-run@5+1'
    }

    It 'orders them by line, because that is how the unit is read' {
        $unit = @(Measure-PSComplexity -Path $script:DetailFile -Detailed | Where-Object Unit -eq 'Invoke-Thing')[0]
        $lines = @($unit.Contributions | ForEach-Object { $_.Line })
        ($lines -join ',') | Should-Be (($lines | Sort-Object) -join ',')
    }

    It 'does not build a breakdown nobody asked for' {
        # -Detailed costs an extra walk of the whole AST per file, and this is the command a
        # CI gate runs on every push. The guard is invisible in the output either way -- the
        # records are identical whether or not the map was built -- so nothing but this
        # assertion stops it being dropped, and the cost would land on every consumer.
        #
        # Both halves, because the negative alone passes just as well against a guard that
        # never calls it at all.
        Mock Get-PSCxContributionMap { @{} }
        Measure-PSComplexity -Path $script:DetailFile | Out-Null
        Should-NotInvoke Get-PSCxContributionMap
        Measure-PSComplexity -Path $script:DetailFile -Detailed | Out-Null
        Should-Invoke Get-PSCxContributionMap -Times 1 -Exactly
    }

    It 'gives a decision-free unit an empty list rather than nothing' {
        # Absent and empty are different answers, and a consumer iterating the property should
        # not have to tell them apart.
        $flat = Join-Path $script:work 'flat.ps1'
        Set-Content $flat 'function Get-Flat { param($x) $x }' -Encoding utf8
        try {
            $unit = @(Measure-PSComplexity -Path $flat -Detailed | Where-Object Unit -eq 'Get-Flat')[0]
            ($unit.PSObject.Properties.Name -contains 'Contributions') | Should-BeTrue
            @($unit.Contributions).Count | Should-Be 0
        }
        finally { Remove-Item $flat -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'the scan is the measurement; the record stream is a projection of it' {
    # Facts about the RUN -- which files were skipped and why, what was in scope -- used to be
    # destroyed at emission, exactly as construct and line used to be destroyed when amounts
    # were summed at emission. The gate then rebuilt the skip list by capturing its own
    # module's error stream, which is the shape this pins shut.

    BeforeAll {
        $script:scanDir = Join-Path ([System.IO.Path]::GetTempPath()) "cxscan-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $script:scanDir -Force | Out-Null
        # One good file and one broken one in the SAME directory. A fixture with only the
        # broken file proves a skip was recorded but not that measuring carried on around it,
        # and a fixture with only the good file proves nothing about skips at all.
        Set-Content (Join-Path $script:scanDir 'good.ps1') 'function Get-Good { param($x) if ($x) { 1 } }' -Encoding utf8
        Set-Content (Join-Path $script:scanDir 'bad.ps1') 'function Oops { param(' -Encoding utf8
        New-Item -ItemType Directory -Path (Join-Path $script:scanDir 'nested') -Force | Out-Null
        Set-Content (Join-Path $script:scanDir 'nested/deep.ps1') 'function Get-Deep { param($x) if ($x) { 1 } }' -Encoding utf8
    }

    AfterAll { Remove-Item $script:scanDir -Recurse -Force -ErrorAction SilentlyContinue }

    It 'records a skip as data, writing nothing to the error stream' {
        # The purity claim, and the reason the gate can stop capturing errors. A scan that
        # announced skips on the error stream would leave the caller reconstructing text.
        $ev = $null
        $scan = Get-PSCxScan -Path $script:scanDir -ErrorVariable ev -ErrorAction SilentlyContinue
        @($ev).Count | Should-Be 0
        $scan.Skipped.Count | Should-Be 1
    }

    It 'keeps measuring around a file it had to skip' {
        # The kept half. One broken file must not cost the other results, and asserting only
        # the skip would pass just as well against a scan that stopped at the first failure.
        $scan = Get-PSCxScan -Path $script:scanDir
        (@($scan.Units | Where-Object Unit -eq 'Get-Good')).Count | Should-Be 1
    }

    It 'names the file and the reason for every skip' {
        # A skip that does not say which file or why is the fact this type exists to carry.
        $scan = Get-PSCxScan -Path $script:scanDir
        $scan.Skipped[0].File | Should-BeLikeString '*bad.ps1'
        $scan.Skipped[0].Reason | Should-BeLikeString '*parse error*'
    }

    It 'projects exactly the units the record stream emits' {
        # The projection claim. If these two ever disagree there are two measurements, which
        # is the thing having one noun is for.
        $scan = Get-PSCxScan -Path $script:scanDir
        $streamed = @(Measure-PSComplexity -Path $script:scanDir -ErrorAction SilentlyContinue)
        (@($scan.Units | ForEach-Object { $_.Unit }) -join ',') |
            Should-Be (@($streamed | ForEach-Object { $_.Unit }) -join ',')
    }

    It 'records what it was asked for, not just what it found' {
        # Scope is what a changed-files run and a committed baseline both need: "these units"
        # means nothing without "under this path, recursively or not".
        $scan = Get-PSCxScan -Path $script:scanDir -Recurse
        $scan.Scope.Recurse | Should-BeTrue
        (@($scan.Scope.Path) -join ',') | Should-Be $script:scanDir
        (Get-PSCxScan -Path $script:scanDir).Scope.Recurse | Should-BeFalse
    }

    It 'accepts an empty seen set, which is the normal starting point' {
        # Mandatory alone rejects an empty collection, and the binding failure then surfaces
        # wherever the caller reports errors -- the gate announced it as a file that did not
        # parse. A test because the fix is one attribute that reads like decoration.
        $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $scans = @(Get-PSCxPathScan -PathComparison $script:PathCmp -Path (Join-Path $script:scanDir 'good.ps1') -Seen $seen -Unmatched ([System.Collections.Generic.List[object]]::new()))
        $scans.Count | Should-Be 1
        $scans[0].SkipReason | Should-BeNull
    }

    It 'honours -Recurse when collecting, not only when recording it' {
        # Scope saying Recurse=$true while the walk stayed flat is a scan that lies about
        # itself, and the gate reads this and nothing else. Both halves: asserting only that
        # the nested unit IS found passes just as well against a walk that always recurses.
        $flat = Get-PSCxScan -Path $script:scanDir
        $deep = Get-PSCxScan -Path $script:scanDir -Recurse
        (@($flat.Units | Where-Object Unit -eq 'Get-Deep')).Count | Should-Be 0
        (@($deep.Units | Where-Object Unit -eq 'Get-Deep')).Count | Should-Be 1
    }

    It 'passes -Detailed through to the units it collects, and withholds it otherwise' {
        # The switch travels two hops to reach a record, and nothing about the gate's own
        # output changes if it is dropped or forced -- so only an assertion on both shapes
        # keeps the pass-through honest.
        $with = Get-PSCxScan -Path $script:scanDir -Detailed
        $without = Get-PSCxScan -Path $script:scanDir
        ($with.Units[0].PSObject.Properties.Name -contains 'Contributions') | Should-BeTrue
        ($without.Units[0].PSObject.Properties.Name -contains 'Contributions') | Should-BeFalse
    }

    It 'tells the gate which file it could not read' {
        # The gate used to join Exception.Message from a captured error stream. It now reads
        # File and Reason off the scan, so the message names the file as data rather than as
        # whatever text happened to be in an error record.
        { Test-PSComplexity -Path $script:scanDir } |
            Should-Throw -ExceptionMessage '*bad.ps1*'
    }
}

Describe 'an acceptance is a checkable claim, not a mute button' {
    # Every complexity gate meets a unit that is genuinely, irreducibly complex. The only
    # answers used to be lower the ceiling for everyone or stop measuring the file, and the
    # second is what this repo does to its own tests. An acceptance is the third answer -- and
    # it fails when it stops being true, which is the whole difference between it and a
    # suppression list.

    BeforeAll {
        $script:accDir = Join-Path ([System.IO.Path]::GetTempPath()) "cxacc-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $script:accDir -Force | Out-Null
        # One unit that breaches a low ceiling and one that cannot: an acceptance test needs
        # both, or "accepted" is indistinguishable from "nothing breached".
        Set-Content (Join-Path $script:accDir 'hot.ps1') @'
function Invoke-Hot {
    param($a, $b, $c)
    if ($a) { if ($b) { if ($c) { 1 } } }
}
function Get-Cool { param($x) $x }
'@ -Encoding utf8
        $script:accFile = (Measure-PSComplexity -Path (Join-Path $script:accDir 'hot.ps1') |
                Where-Object Unit -eq 'Invoke-Hot').File
        $script:accPath = Join-Path $script:accDir 'hot.ps1'
    }

    AfterAll { Remove-Item $script:accDir -Recurse -Force -ErrorAction SilentlyContinue }

    It 'lets a breaching unit pass when it carries an argument' {
        $ok = @(@{ File = $script:accFile; Unit = 'Invoke-Hot'; Reason = 'a deliberately nested fixture' })
        Test-PSComplexity -Path $script:accPath -MaxCyclomatic 1 -MaxCognitive 1 -Accept $ok `
            -WarningAction SilentlyContinue | Should-BeTrue
    }

    It 'still fails the same unit when nobody argued for it' {
        # The kept half. Without this the test above passes just as well against a gate that
        # stopped checking ceilings altogether.
        Test-PSComplexity -Path $script:accPath -MaxCyclomatic 1 -MaxCognitive 1 `
            -WarningAction SilentlyContinue | Should-BeFalse
    }

    It 'accepts only the unit named, not every unit in the file' {
        # Accepting Get-Cool must not excuse Invoke-Hot. A key compared too loosely -- on file
        # alone -- passes the first test and silently mutes the whole file.
        $wrong = @(@{ File = $script:accFile; Unit = 'Get-Cool'; Reason = 'r' })
        { Test-PSComplexity -Path $script:accPath -MaxCyclomatic 1 -MaxCognitive 1 -Accept $wrong `
                -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*within both ceilings*'
    }

    It 'throws when the acceptance names a unit that was not measured' {
        # The stale case, and the reason this is a claim rather than a suppression: a unit that
        # was renamed away takes its argument with it, and nothing else would say so.
        $ghost = @(@{ File = $script:accFile; Unit = 'Invoke-Ghost'; Reason = 'r' })
        # Asserted on the TAIL of the message, past the last concatenation. Break the `+` that
        # builds it and PowerShell raises a conversion error QUOTING its left operand -- which
        # contains every earlier phrase, so an assertion on one of those matches the very
        # failure it exists to detect. Only text from after the break tells them apart.
        { Test-PSComplexity -Path $script:accPath -MaxCyclomatic 1 -MaxCognitive 1 -Accept $ghost `
                -WarningAction SilentlyContinue } |
            Should-Throw -ExceptionMessage '*no such unit was measured*ageing quietly*'
    }

    It 'names every stale acceptance, one apart from the next' {
        $ghosts = @(
            @{ File = $script:accFile; Unit = 'Invoke-Ghost'; Reason = 'r' }
            @{ File = $script:accFile; Unit = 'Invoke-Phantom'; Reason = 'r' }
        )
        { Test-PSComplexity -Path $script:accPath -MaxCyclomatic 1 -MaxCognitive 1 -Accept $ghosts `
                -WarningAction SilentlyContinue } |
            Should-Throw -ExceptionMessage '*Invoke-Ghost is accepted*being gated; *Invoke-Phantom is accepted*ageing quietly*'
    }

    It 'throws when the accepted unit is back within both ceilings' {
        # Somebody fixed it and left the note. Left alone, the note goes on excusing a unit
        # that no longer needs excusing, and the next breach of it passes unnoticed.
        $fixed = @(@{ File = $script:accFile; Unit = 'Invoke-Hot'; Reason = 'r' })
        { Test-PSComplexity -Path $script:accPath -MaxCyclomatic 15 -MaxCognitive 15 -Accept $fixed `
                -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*within both ceilings*'
    }

    It 'throws when an acceptance carries no argument' {
        # Whitespace, not absence: a Reason of spaces is the shape a copied template arrives in,
        # and it is exactly the mute button this concept exists instead of.
        $bare = @(@{ File = $script:accFile; Unit = 'Invoke-Hot'; Reason = '   ' })
        { Test-PSComplexity -Path $script:accPath -MaxCyclomatic 1 -MaxCognitive 1 -Accept $bare `
                -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*with no reason*'
    }

    It 'throws when an acceptance does not say which unit it is about' {
        $vague = @(@{ File = $script:accFile; Reason = 'r' })
        { Test-PSComplexity -Path $script:accPath -MaxCyclomatic 1 -MaxCognitive 1 -Accept $vague `
                -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*needs both File and Unit*'
    }

    It 'reports every fault at once rather than the first' {
        # A gate that fixes one acceptance per run costs a CI round trip each time.
        $many = @(
            @{ File = $script:accFile; Unit = 'Invoke-Ghost'; Reason = 'r' }
            @{ File = $script:accFile; Unit = 'Get-Cool'; Reason = 'r' }
        )
        { Test-PSComplexity -Path $script:accPath -MaxCyclomatic 1 -MaxCognitive 1 -Accept $many `
                -WarningAction SilentlyContinue } |
            Should-Throw -ExceptionMessage '*no such unit was measured*within both ceilings*'
    }

    It 'accepts a unit that breaches only the cyclomatic ceiling' {
        # Invoke-Hot is cyclomatic 4, cognitive 6. Ceilings 3/6 put it over one and inside the
        # other, which is the only shape that tells "within BOTH ceilings" from "within either".
        # Every earlier test had a unit over both or under both, where -and and -or agree and
        # the first comparison never decides anything.
        $ok = @(@{ File = $script:accFile; Unit = 'Invoke-Hot'; Reason = 'over on cyclomatic only' })
        Test-PSComplexity -Path $script:accPath -MaxCyclomatic 3 -MaxCognitive 6 -Accept $ok `
            -WarningAction SilentlyContinue | Should-BeTrue
    }

    It 'accepts a unit that breaches only the cognitive ceiling' {
        # The mirror image, ceilings 4/5, so the SECOND comparison is the one that decides.
        # Both halves are needed: each comparison is read separately, and a fault in one is
        # invisible while the other still guards the result.
        $ok = @(@{ File = $script:accFile; Unit = 'Invoke-Hot'; Reason = 'over on cognitive only' })
        Test-PSComplexity -Path $script:accPath -MaxCyclomatic 4 -MaxCognitive 5 -Accept $ok `
            -WarningAction SilentlyContinue | Should-BeTrue
    }

    It 'treats a unit sitting exactly ON both ceilings as within them' {
        # At or under, not under. Ceilings 4/6 against cyclomatic 4 and cognitive 6: the unit is
        # inside, so the acceptance is the one that should be deleted. Read as strictly-less
        # this reports nothing and the stale acceptance survives -- and a fencepost here is
        # silent, because it only ever shows up for a unit that lands exactly on the line.
        $fixed = @(@{ File = $script:accFile; Unit = 'Invoke-Hot'; Reason = 'r' })
        { Test-PSComplexity -Path $script:accPath -MaxCyclomatic 4 -MaxCognitive 6 -Accept $fixed `
                -WarningAction SilentlyContinue } |
            Should-Throw -ExceptionMessage '*within both ceilings*ageing quietly*'
    }

    It 'still measures a unit it accepts' {
        # An acceptance is gate POLICY, not a measurement filter. Hiding the unit from
        # Measure-PSComplexity would take it out of any report or baseline built on the same
        # records, so the argument would disappear along with the number it is about.
        $ok = @(@{ File = $script:accFile; Unit = 'Invoke-Hot'; Reason = 'r' })
        Test-PSComplexity -Path $script:accPath -MaxCyclomatic 1 -MaxCognitive 1 -Accept $ok `
            -WarningAction SilentlyContinue | Out-Null
        (@(Measure-PSComplexity -Path $script:accPath | Where-Object Unit -eq 'Invoke-Hot')).Count |
            Should-Be 1
    }

    It 'keys on file AND unit, so the same name in another file is a different claim' {
        # File is half the identity. Compared on unit name alone, one acceptance excuses every
        # like-named unit in the tree -- which is the failure mode of every suppression list
        # that keys on a symbol.
        $other = Join-Path $script:accDir 'other.ps1'
        Set-Content $other @'
function Invoke-Hot {
    param($a, $b, $c)
    if ($a) { if ($b) { if ($c) { 1 } } }
}
'@ -Encoding utf8
        try {
            # BOTH files in one run, so the acceptance describes this run and the only question
            # left is which unit it excuses. Gating other.ps1 alone would throw instead --
            # correctly, but for the different reason that the claim names a unit not measured.
            $ok = @(@{ File = $script:accFile; Unit = 'Invoke-Hot'; Reason = 'r' })
            Test-PSComplexity -Path $script:accDir -MaxCyclomatic 1 -MaxCognitive 1 -Accept $ok `
                -WarningAction SilentlyContinue | Should-BeFalse
        }
        finally { Remove-Item $other -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'a run can be written down' {
    # The wiring lives in Measure-PSComplexity.ps1, so it is tested HERE: the mutation config
    # maps that file to this suite, and the same assertions written in Report.Tests.ps1 cover
    # the code without being able to kill a single one of its mutants.
    #
    # What the report SAYS is Report.Tests.ps1's business. This is only about the switch.

    BeforeAll {
        $script:rpDir = Join-Path ([System.IO.Path]::GetTempPath()) "cxrp-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $script:rpDir -Force | Out-Null
        Set-Content (Join-Path $script:rpDir 'one.ps1') 'function Get-One { param($x) if ($x) { 1 } }' -Encoding utf8
    }

    AfterAll { Remove-Item $script:rpDir -Recurse -Force -ErrorAction SilentlyContinue }

    It 'writes a report where it was asked to' {
        $p = Join-Path $script:rpDir 'r.json'
        Measure-PSComplexity -Path (Join-Path $script:rpDir 'one.ps1') -ReportPath $p | Out-Null
        Should-BeTrue -Actual (Test-Path -LiteralPath $p)
    }

    It 'writes nothing when no report was asked for' {
        # The paired half. Without it the test above passes against a command that writes a
        # report unbidden, which would litter every consumer's working tree.
        $before = @(Get-ChildItem $script:rpDir -File -Filter *.json).Count
        Measure-PSComplexity -Path (Join-Path $script:rpDir 'one.ps1') | Out-Null
        @(Get-ChildItem $script:rpDir -File -Filter *.json).Count | Should-Be $before
    }

    It 'emits each unit exactly once while also writing a report' {
        # With -ReportPath the whole run is emitted from `end`, out of one scan, and the
        # per-item streaming path returns early. Drop that early return and every unit is
        # emitted TWICE -- once streamed, once from the scan -- which reads as a doubled
        # codebase to anything counting, and no assertion on the report file would show it.
        $p = Join-Path $script:rpDir 'r2.json'
        $units = @(Measure-PSComplexity -Path (Join-Path $script:rpDir 'one.ps1') -ReportPath $p)
        @($units | Where-Object Unit -eq 'Get-One').Count | Should-Be 1
        $units.Count | Should-Be 2
    }

    It 'still reports a file it could not read while writing a report' {
        # The error stream is the same projection either way. A report must not quietly buy
        # silence about a file the run could not measure.
        $bad = Join-Path $script:rpDir 'broken'
        New-Item -ItemType Directory -Path $bad -Force | Out-Null
        Set-Content (Join-Path $bad 'bad.ps1') 'function Oops { param(' -Encoding utf8
        try {
            $ev = $null
            Measure-PSComplexity -Path $bad -ReportPath (Join-Path $script:rpDir 'r3.json') `
                -ErrorVariable ev -ErrorAction SilentlyContinue | Out-Null
            @($ev).Count | Should-Be 1
            ($ev[0].Exception.Message) | Should-BeLikeString '*parse error*'
        }
        finally { Remove-Item $bad -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'a run where errors stop the script, as GitHub Actions sets it (#291)' {
    It 'has written the report and the summary before it stops on <What>' -ForEach @(
        @{ What = 'a file that does not parse'; Name = 'bad.ps1'; Skipped = 1; Message = '*parse error*' }
        @{ What = 'a path that is not there'; Name = 'gone.ps1'; Skipped = 0; Message = '*Measured nothing under*' }
    ) {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "cxstop-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            Set-Content -LiteralPath (Join-Path $dir 'bad.ps1') -Value 'function Oops { param(' -Encoding utf8
            { Measure-PSComplexity -Path (Join-Path $dir $Name) -ReportPath (Join-Path $dir 'r.json') -MarkdownPath (Join-Path $dir 's.md') -ErrorAction Stop } |
                Should-Throw -ExceptionMessage $Message
            Test-Path -LiteralPath (Join-Path $dir 's.md') | Should-BeTrue
            $report = Get-Content -LiteralPath (Join-Path $dir 'r.json') -Raw | ConvertFrom-Json
            @($report.skipped).Count | Should-Be $Skipped
        }
        finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'still gives the units and the skipped file when the report cannot be written, with <Preference>' -ForEach @(
        @{ Preference = 'Stop'; Shown = 1 }
        @{ Preference = 'Continue'; Shown = 1 }
        @{ Preference = 'Ignore'; Shown = 0 }
    ) {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "cxunw-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            Set-Content -LiteralPath (Join-Path $dir 'bad.ps1') -Value 'function Oops { param(' -Encoding utf8
            Set-Content -LiteralPath (Join-Path $dir 'good.ps1') -Value 'function Get-Good { 1 }' -Encoding utf8
            $seen = [System.Collections.Generic.List[object]]::new()
            $failure = ''
            # The report's path is a folder, so writing it fails.
            try { Measure-PSComplexity -Path $dir -ReportPath $dir -ErrorAction $Preference 2>&1 | ForEach-Object { $seen.Add($_) } }
            catch { $failure = "$_" }
            $failure | Should-NotBeLikeString '*parse error*'
            $failure | Should-BeLikeString "*$(Split-Path -Leaf $dir)*"
            @($seen | Where-Object { "$($_.Unit)" -eq 'Get-Good' }).Count | Should-Be 1
            @($seen | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] -and "$_" -like '*parse error*' }).Count | Should-Be $Shown
        }
        finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'a baseline is a ratchet, not a suppression list' {
    # An acceptance answers "this unit is fine and here is why". A baseline answers a different
    # question -- "we have forty of these and want the gate anyway" -- and it is the answer that
    # makes the gate adoptable on a codebase that is already red. The two differ in what they
    # promise, so they fail in different ways, and the tests below pair each permission with the
    # case it must NOT permit.

    BeforeAll {
        $script:blDir = Join-Path ([System.IO.Path]::GetTempPath()) "cxbl-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $script:blDir -Force | Out-Null
        # Two units that breach a low ceiling and one that cannot. Two breaching units, because a
        # single one cannot tell an entry that matched from a file-wide mute; and one that cannot
        # breach, because "recorded" has to be distinguishable from "nothing was over the line".
        Set-Content (Join-Path $script:blDir 'hot.ps1') @'
function Invoke-Hot {
    param($a, $b, $c)
    if ($a) { if ($b) { if ($c) { 1 } } }
}
function Alpha-Hot {
    param($a, $b)
    if ($a) { if ($b) { 1 } }
}
function Get-Cool { param($x) $x }
'@ -Encoding utf8
        # Duplicate definitions, which is the only way a unit name carries an ordinal.
        Set-Content (Join-Path $script:blDir 'dupe.ps1') @'
function Invoke-Twice { param($a) if ($a) { 1 } }
function Invoke-Twice { param($a, $b) if ($a) { if ($b) { 2 } } }
'@ -Encoding utf8

        $script:blPath = Join-Path $script:blDir 'hot.ps1'
        $script:dupePath = Join-Path $script:blDir 'dupe.ps1'
        $script:blHot = Measure-PSComplexity -Path $script:blPath | Where-Object Unit -eq 'Invoke-Hot'
        $script:blAlpha = Measure-PSComplexity -Path $script:blPath | Where-Object Unit -eq 'Alpha-Hot'
        $script:blFile = $script:blHot.File

        # Scores are READ from a real measurement rather than written down here. A hard-coded 4
        # stops being the answer the moment either metric changes, and the test would then be
        # asserting against a number this module no longer produces.
        function script:New-Baseline {
            param($Entries, [int]$MetricVersion = (Get-PSCxMetricVersion), [int]$SchemaVersion = 1)
            $p = Join-Path $script:blDir "bl-$([System.Guid]::NewGuid().ToString('N')).json"
            [pscustomobject]@{
                schemaVersion = $SchemaVersion
                metricVersion = $MetricVersion
                generatedAt   = '2026-01-01T00:00:00Z'
                units         = @($Entries)
            } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $p -Encoding utf8
            return $p
        }
        function script:Entry {
            param([string]$Unit, [int]$Cyclomatic, [int]$Cognitive, [string]$File = $script:blFile)
            return [pscustomobject]@{ file = $File; unit = $Unit; cyclomatic = $Cyclomatic; cognitive = $Cognitive }
        }
    }

    AfterAll { Remove-Item $script:blDir -Recurse -Force -ErrorAction SilentlyContinue }

    Context 'what it permits' {
        It 'lets a recorded unit stay exactly as bad as it already was' {
            $bl = New-Baseline @((Entry 'Invoke-Hot' $script:blHot.Cyclomatic $script:blHot.Cognitive),
                (Entry 'Alpha-Hot' $script:blAlpha.Cyclomatic $script:blAlpha.Cognitive))
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -WarningAction SilentlyContinue | Should-BeTrue
        }

        It 'still fails the same units when no baseline mentions them' {
            # The kept half. Without it the test above passes just as well against a gate that
            # stopped checking ceilings at all.
            $bl = New-Baseline @()
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -WarningAction SilentlyContinue | Should-BeFalse
        }

        It 'records only the unit named, not every unit in the file' {
            # Recording Alpha-Hot must not excuse Invoke-Hot. A key compared on file alone passes
            # the permitting test above and silently mutes the whole file.
            $bl = New-Baseline @(Entry 'Alpha-Hot' $script:blAlpha.Cyclomatic $script:blAlpha.Cognitive)
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -WarningAction SilentlyContinue | Should-BeFalse
        }

        It 'fails a unit that got worse than its record' {
            $bl = New-Baseline @((Entry 'Invoke-Hot' ($script:blHot.Cyclomatic - 1) $script:blHot.Cognitive),
                (Entry 'Alpha-Hot' $script:blAlpha.Cyclomatic $script:blAlpha.Cognitive))
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -WarningAction SilentlyContinue | Should-BeFalse
        }

        It 'holds BOTH metrics, so trading one against the other is not staying the same' {
            # Cyclomatic at the recorded number, cognitive above it. A check written with -or
            # instead of -and passes this, and a unit that grew nesting while shedding a branch
            # would ratchet the wrong way.
            $bl = New-Baseline @((Entry 'Invoke-Hot' $script:blHot.Cyclomatic ($script:blHot.Cognitive - 1)),
                (Entry 'Alpha-Hot' $script:blAlpha.Cyclomatic $script:blAlpha.Cognitive))
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -WarningAction SilentlyContinue | Should-BeFalse
        }
    }

    Context 'when an entry stops describing the run' {
        It 'throws when an entry names a unit that was not measured' {
            $bl = New-Baseline @(Entry 'Invoke-Ghost' 9 9)
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                    -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*no such unit was measured*ageing quietly*'
        }

        It 'throws when a recorded unit is now within both ceilings' {
            # The entry permits nothing the real bar does not already allow, so it is fiction that
            # would sit in the file forever.
            $bl = New-Baseline @(Entry 'Invoke-Hot' $script:blHot.Cyclomatic $script:blHot.Cognitive)
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 99 -MaxCognitive 99 -BaselineFile $bl `
                    -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*within both ceilings*the real bar covers it*'
        }

        It 'throws when a recorded unit improved, and says how to fix it' {
            # The ratchet tightening. Keeping the old number would leave room the code no longer
            # needs, which is how a baseline stops being one.
            $bl = New-Baseline @(Entry 'Invoke-Hot' ($script:blHot.Cyclomatic + 3) ($script:blHot.Cognitive + 3))
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                    -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*improved to cyclomatic*UpdateBaseline*'
        }

        It 'throws when a recorded unit improved on cyclomatic ALONE' {
            # Split from the case above deliberately. Improving both metrics is caught by either
            # half of the check, so it passes against a version where one half is broken -- and a
            # mutation that disabled exactly that half did survive the both-metrics test.
            $bl = New-Baseline @((Entry 'Invoke-Hot' ($script:blHot.Cyclomatic + 3) $script:blHot.Cognitive),
                (Entry 'Alpha-Hot' $script:blAlpha.Cyclomatic $script:blAlpha.Cognitive))
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                    -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*improved to cyclomatic*UpdateBaseline*'
        }

        It 'throws when a recorded unit improved on cognitive ALONE' {
            $bl = New-Baseline @((Entry 'Invoke-Hot' $script:blHot.Cyclomatic ($script:blHot.Cognitive + 3)),
                (Entry 'Alpha-Hot' $script:blAlpha.Cyclomatic $script:blAlpha.Cognitive))
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                    -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*improved to cyclomatic*UpdateBaseline*'
        }

        It 'reports a REGRESSION, not an improvement, when a unit traded one metric for the other' {
            # Recorded cyclomatic below reality and cognitive above it, so the unit is both worse
            # and better than its entry. Those two facts do not weigh the same: the regression is
            # what the gate exists to catch, and an "it improved" message would send somebody to
            # lower an entry for a unit that just got worse.
            $bl = New-Baseline @((Entry 'Invoke-Hot' ($script:blHot.Cyclomatic - 1) ($script:blHot.Cognitive + 3)),
                (Entry 'Alpha-Hot' $script:blAlpha.Cyclomatic $script:blAlpha.Cognitive))
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -WarningAction SilentlyContinue | Should-BeFalse
        }

        It 'throws when a unit is both accepted and recorded' {
            $bl = New-Baseline @(Entry 'Invoke-Hot' $script:blHot.Cyclomatic $script:blHot.Cognitive)
            $acc = @(@{ File = $script:blFile; Unit = 'Invoke-Hot'; Reason = 'a deliberately nested fixture' })
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                    -Accept $acc -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*both accepted and recorded*'
        }

        It 'refuses an entry whose unit name carries an ordinal' {
            # An ordinal renumbers when a duplicate is inserted above it, so the entry would begin
            # capping a function nobody recorded. Refused rather than approximated.
            $dupeUnit = Measure-PSComplexity -Path $script:dupePath | Where-Object Unit -like 'Invoke-Twice#*' | Select-Object -First 1
            $bl = New-Baseline @(Entry $dupeUnit.Unit $dupeUnit.Cyclomatic $dupeUnit.Cognitive $dupeUnit.File)
            { Test-PSComplexity -Path $script:dupePath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                    -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*renumbers when a duplicate*'
        }

        It 'refuses a baseline naming one unit twice' {
            # Whichever entry wins decides what the gate permits and the other silently does
            # nothing, so the file cannot say which one was meant.
            $e = Entry 'Invoke-Hot' $script:blHot.Cyclomatic $script:blHot.Cognitive
            $bl = New-Baseline @($e, $e)
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                    -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*twice*cannot be read off the file*'
        }
    }

    Context 'when the file itself cannot be compared' {
        It 'refuses a baseline recorded against another metric version' {
            # Not smaller or larger numbers -- answers to a different question. Comparing across
            # that would make every entry a guess in whichever direction flattered the run.
            $bl = New-Baseline @(Entry 'Invoke-Hot' $script:blHot.Cyclomatic $script:blHot.Cognitive) -MetricVersion 99
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                    -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*metric version 99*not comparable*'
        }

        It 'refuses a baseline written by another schema version' {
            $bl = New-Baseline @() -SchemaVersion 2
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                    -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*schemaVersion 2*regenerate it with -UpdateBaseline*'
        }

        It 'names the path when the baseline is missing' {
            $missing = Join-Path $script:blDir 'nope.json'
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $missing `
                    -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage "*nope.json*"
        }

        It 'refuses an empty baseline file rather than reading it as permitting nothing' {
            # An empty file parses to $null, and $null read as a document is a baseline with no
            # entries -- a silent change of verdict where an error belongs.
            $empty = Join-Path $script:blDir 'empty.json'
            Set-Content -LiteralPath $empty -Value '' -Encoding utf8
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $empty `
                    -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*is empty*'
        }

        It 'refuses an entry that names no unit' {
            # A half-written entry is the one shape that cannot be judged against anything: with
            # no unit there is nothing to look up, and treating it as "matches nothing" would make
            # it a silent no-op sitting in a committed file.
            $bl = New-Baseline @([pscustomobject]@{ file = $script:blFile; cyclomatic = 9; cognitive = 9 })
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                    -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*needs both file and unit*'
        }

        It 'refuses a file that is valid JSON but holds no document' {
            # 'null' is valid JSON and parses to $null. Passed on as a document it would read as a
            # baseline with no entries -- a verdict change dressed as a successful read.
            $nul = Join-Path $script:blDir 'null.json'
            Set-Content -LiteralPath $nul -Value 'null' -Encoding utf8
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $nul `
                    -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*held no document*'
        }

        It 'refuses a document with no units array' {
            # Absent and empty are different answers. An absent array is a file somebody started
            # and did not finish; an empty one is a deliberate "nothing is recorded".
            $noUnits = Join-Path $script:blDir 'nounits.json'
            Set-Content -LiteralPath $noUnits -Value "{ `"schemaVersion`": 1, `"metricVersion`": $(Get-PSCxMetricVersion) }" -Encoding utf8
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $noUnits `
                    -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*no units array*'
        }

        It 'refuses a baseline that is not JSON' {
            $bad = Join-Path $script:blDir 'bad.json'
            Set-Content -LiteralPath $bad -Value 'this is not json {' -Encoding utf8
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bad `
                    -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*not valid JSON*'
        }
    }

    Context '-UpdateBaseline' {
        It 'refuses to record a unit renamed AND made worse, or a new breach, without -AllowNew (#152)' {
            # The case as reported: A recorded, then renamed to A2 and made worse, and a new B
            # beside it. The gate refused, and the update used to write both in without a word --
            # a regression absorbed by re-running the tool.
            $dir = Join-Path $script:blDir "rename-$([System.Guid]::NewGuid().ToString('N'))"
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $src = Join-Path $dir 'A.ps1'
            $bl = Join-Path $dir 'bl.json'
            Set-Content -LiteralPath $src -Value 'function A { param($a) if ($a) { if ($a) { 1 } } }' -Encoding utf8
            Test-PSComplexity -Path $src -MaxCyclomatic 2 -MaxCognitive 2 -BaselineFile $bl -UpdateBaseline 3>$null | Out-Null
            Set-Content -LiteralPath $src -Encoding utf8 -Value @(
                'function A2 { param($a) if ($a) { if ($a) { if ($a) { if ($a) { 1 } } } } }'
                'function B { param($a) if ($a) { if ($a) { 1 } } }')
            $before = Get-Content -LiteralPath $bl -Raw
            { Test-PSComplexity -Path $src -MaxCyclomatic 2 -MaxCognitive 2 -BaselineFile $bl -UpdateBaseline 3>$null } |
                Should-Throw -ExceptionMessage '*A2 (cyclomatic 5, cognitive 10)*B (cyclomatic 3, cognitive 3)*not in the baseline*'
            (Get-Content -LiteralPath $bl -Raw) | Should-Be $before

            Test-PSComplexity -Path $src -MaxCyclomatic 2 -MaxCognitive 2 -BaselineFile $bl -UpdateBaseline -AllowNew 3>$null |
                Should-BeTrue
            ((Get-Content -LiteralPath $bl -Raw | ConvertFrom-Json).units.unit -join ',') | Should-Be 'A2,B'
        }

        It 'refuses -AllowNew without -UpdateBaseline, before measuring anything' {
            { Test-PSComplexity -Path $script:blPath -AllowNew 3>$null } |
                Should-Throw -ExceptionMessage '*-AllowNew only applies with -UpdateBaseline*'
        }

        It 'seeds a file that then lets the gate pass' {
            $bl = Join-Path $script:blDir "seed-$([System.Guid]::NewGuid().ToString('N')).json"
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -UpdateBaseline -WarningAction SilentlyContinue | Should-BeTrue
            Test-Path -LiteralPath $bl | Should-BeTrue
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -WarningAction SilentlyContinue | Should-BeTrue
        }

        It 'records the breaching units and leaves the compliant one out' {
            # Get-Cool is under every ceiling, so an entry for it would permit nothing and would
            # then fail the run it was written by.
            $bl = Join-Path $script:blDir "only-$([System.Guid]::NewGuid().ToString('N')).json"
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -UpdateBaseline -WarningAction SilentlyContinue | Out-Null
            $doc = Get-Content -LiteralPath $bl -Raw | ConvertFrom-Json
            @($doc.units).Count | Should-Be 2
            ($doc.units.unit -join ',') | Should-Be 'Alpha-Hot,Invoke-Hot'
        }

        It 'orders entries so a regenerated file has a readable diff' {
            # Asserted as a JOINED string: the order is the claim, and a reshuffle is what this
            # exists to prevent.
            $bl = Join-Path $script:blDir "order-$([System.Guid]::NewGuid().ToString('N')).json"
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -UpdateBaseline -WarningAction SilentlyContinue | Out-Null
            $doc = Get-Content -LiteralPath $bl -Raw | ConvertFrom-Json
            ($doc.units | ForEach-Object { "$($_.file):$($_.unit)" }) -join ' ' |
                Should-Be "$($script:blFile):Alpha-Hot $($script:blFile):Invoke-Hot"
        }

        It 'refuses to record a unit worse than the file already does' {
            # The whole ratchet. Without this refusal, re-running the tool absorbs whatever
            # regression the gate had just caught.
            $bl = New-Baseline @((Entry 'Invoke-Hot' ($script:blHot.Cyclomatic - 1) $script:blHot.Cognitive),
                (Entry 'Alpha-Hot' $script:blAlpha.Cyclomatic $script:blAlpha.Cognitive))
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                    -UpdateBaseline -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage '*worse than recorded*only ever ratchets down*'
        }

        It 'lowers an entry whose unit improved' {
            # The paired half of the refusal above: down is allowed, up is not, and a rule that
            # only ever refused would make the switch useless.
            $bl = New-Baseline @((Entry 'Invoke-Hot' ($script:blHot.Cyclomatic + 5) ($script:blHot.Cognitive + 5)),
                (Entry 'Alpha-Hot' ($script:blAlpha.Cyclomatic + 5) ($script:blAlpha.Cognitive + 5)))
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -UpdateBaseline -WarningAction SilentlyContinue | Out-Null
            $doc = Get-Content -LiteralPath $bl -Raw | ConvertFrom-Json
            $rewritten = @($doc.units | Where-Object unit -eq 'Invoke-Hot')[0]
            $rewritten.cyclomatic | Should-Be $script:blHot.Cyclomatic
            $rewritten.cognitive | Should-Be $script:blHot.Cognitive
        }

        It 'regenerates wholesale across a metric version change' {
            # The one case where the ratchet cannot be enforced, because the recorded numbers
            # answer a different question. Refusing instead would leave no way forward at all.
            $bl = New-Baseline @(Entry 'Invoke-Hot' 1 1) -MetricVersion 99
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -UpdateBaseline -WarningAction SilentlyContinue | Should-BeTrue
            $doc = Get-Content -LiteralPath $bl -Raw | ConvertFrom-Json
            $doc.metricVersion | Should-Be (Get-PSCxMetricVersion)
            @($doc.units | Where-Object unit -eq 'Invoke-Hot')[0].cyclomatic | Should-Be $script:blHot.Cyclomatic
        }

        It 'needs a path to write to' {
            { Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -UpdateBaseline `
                    -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*needs -BaselineFile*'
        }

        It 'writes no report, because the verdict would be one it just manufactured' {
            $bl = Join-Path $script:blDir "noreport-$([System.Guid]::NewGuid().ToString('N')).json"
            $rp = Join-Path $script:blDir "noreport-$([System.Guid]::NewGuid().ToString('N')).report.json"
            Test-PSComplexity -Path $script:blPath -MaxCyclomatic 1 -MaxCognitive 1 -BaselineFile $bl `
                -UpdateBaseline -ReportPath $rp -WarningAction SilentlyContinue | Out-Null
            Should-BeFalse -Actual (Test-Path -LiteralPath $rp)
        }
    }
}

Describe 'measuring only what changed' {
    # The gate is whole-tree, so on a pull request touching two files the verdict is dominated by
    # code the author did not write -- which is why teams raise the threshold until it stops
    # meaning anything. -ChangedFile restricts the run to units in the files a caller says changed.

    BeforeAll {
        $script:chgA = Join-Path $script:work 'a.ps1'
        $script:chgDocs = Join-Path $script:work 'notes-for-changed.md'
        Set-Content -LiteralPath $script:chgDocs -Value '# not powershell' -Encoding utf8
    }

    It 'restricts the record stream to the files named' {
        $units = @(Measure-PSComplexity -Path $script:work -Recurse -ChangedFile @($script:chgA))
        @($units | ForEach-Object Unit) | Should-ContainCollection 'Get-A'
        @($units | ForEach-Object Unit) | Should-NotContainCollection 'Get-B'
    }

    It 'measures everything when the parameter is omitted' {
        # The kept half: without it, a filter excluding everything would satisfy the case above.
        @(Measure-PSComplexity -Path $script:work -Recurse | ForEach-Object Unit) |
            Should-ContainCollection 'Get-B'
    }

    It 'filters the same way WITH -ReportPath as without it' {
        # Two output paths reach the same files by different routes -- a streaming walk, and one
        # scan in `end` -- and the filter was wired to only the second. The command then answered
        # differently depending on whether a report was asked for, which is not a difference any
        # caller would expect a report path to make.
        $rp = Join-Path $script:work 'changed-report.json'
        $streamed = @(Measure-PSComplexity -Path $script:work -Recurse -ChangedFile @($script:chgA))
        $reported = @(Measure-PSComplexity -Path $script:work -Recurse -ChangedFile @($script:chgA) -ReportPath $rp)
        (@($streamed | ForEach-Object Unit | Sort-Object) -join ',') |
            Should-Be (@($reported | ForEach-Object Unit | Sort-Object) -join ',')
    }

    It 'refuses an empty list rather than measuring nothing' {
        # An empty list is what a diff command prints when it fails, matches nothing, or runs
        # against a shallow clone whose base ref is missing. Taken at face value it reports a
        # confident pass over zero units.
        { Measure-PSComplexity -Path $script:work -Recurse -ChangedFile @() } |
            Should-Throw -ExceptionMessage '*measure an empty set*'
    }

    It 'refuses a list naming files that are not there, on both routes (#160)' {
        # Its scope would name files it never read. Refused before either route scans, so a
        # report path makes no difference to the answer.
        $rp = Join-Path $script:work 'missing-changed-report.json'
        { Measure-PSComplexity -Path $script:work -Recurse -ChangedFile @('no-such-160.ps1') } |
            Should-Throw -ExceptionMessage '*do not exist from*no-such-160.ps1*'
        { Measure-PSComplexity -Path $script:work -Recurse -ChangedFile @('no-such-160.ps1') -ReportPath $rp } |
            Should-Throw -ExceptionMessage '*do not exist from*no-such-160.ps1*'
    }
}

Describe 'the gate, measuring only what changed' {
    BeforeAll {
        $script:gateA = Join-Path $script:work 'a.ps1'
        $script:gateDocs = Join-Path $script:work 'notes-for-gate.md'
        Set-Content -LiteralPath $script:gateDocs -Value '# not powershell' -Encoding utf8
    }

    It 'judges only the units in the files named' {
        # Ceilings low enough that the whole tree fails, so a filtered pass is a real difference
        # rather than a run that would have passed anyway.
        Test-PSComplexity -Path $script:work -Recurse -MaxCyclomatic 2 -MaxCognitive 1 `
            -WarningAction SilentlyContinue | Should-BeFalse
        Test-PSComplexity -Path $script:work -Recurse -MaxCyclomatic 2 -MaxCognitive 1 `
            -ChangedFile @($script:gateA) -WarningAction SilentlyContinue | Should-BeTrue
    }

    It 'says out loud that it measured a subset' {
        # A filtered pass reported as a whole-tree pass is worse than no gate: it reads as a
        # stronger claim than it is, and a passing gate otherwise prints nothing at all.
        $warnings = @()
        Test-PSComplexity -Path $script:work -Recurse -ChangedFile @($script:gateA) `
            -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        (@($warnings) -join ' ') | Should-BeLikeString '*not the whole tree*'
    }

    It 'says nothing of the sort about a whole-tree run' {
        $warnings = @()
        Test-PSComplexity -Path $script:work -Recurse `
            -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        (@($warnings) -join ' ') | Should-NotBeLikeString '*not the whole tree*'
    }

    It 'judges a file whose name git quoted, in a list and in a diff' {
        # Unread, the list names no PowerShell file and the gate passes as it does for the markdown
        # below. A directory of its own, so no other test measures the file.
        $dir = Join-Path $TestDrive "quoted-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir "caf$([char]0xE9).ps1") -Value 'function Get-Q($a) { if ($a) { if ($a -gt 1) { 1 } } }'
        $gate = @{ Path = '.'; NoConfig = $true; MaxCyclomatic = 2; MaxCognitive = 1; WarningAction = 'SilentlyContinue' }
        Push-Location $dir
        try {
            Test-PSComplexity @gate -ChangedFile @('"caf\303\251.ps1"') | Should-BeFalse
            Test-PSComplexity @gate -ChangedDiff @('diff --git "a/caf\303\251.ps1" "b/caf\303\251.ps1"',
                '--- "a/caf\303\251.ps1"', '+++ "b/caf\303\251.ps1"', '@@ -1 +1 @@', '-x', '+y') | Should-BeFalse
        }
        finally { Pop-Location }
    }

    It 'passes when the changed files hold no source at all' {
        # An ordinary pull request touching only markdown. The unfiltered gate REFUSES a run that
        # measured nothing, and that refusal must not fire here -- it would fail every docs-only
        # build. What keeps it honest is the subset notice above, not a refusal.
        Test-PSComplexity -Path $script:work -Recurse -ChangedFile @($script:gateDocs) `
            -WarningAction SilentlyContinue | Should-BeTrue
    }

    It 'still refuses a whole-tree run that measured nothing' {
        # The paired half, and the one that must not be weakened: with no filter, measuring
        # nothing means the gate was pointed at the wrong place, and a pass would describe an
        # empty set.
        { Test-PSComplexity -Path (Join-Path $script:work 'no-such-dir') -Recurse `
                -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*Measured no units*'
    }

    It 'refuses an empty list' {
        { Test-PSComplexity -Path $script:work -Recurse -ChangedFile @() `
                -WarningAction SilentlyContinue } | Should-Throw -ExceptionMessage '*measure an empty set*'
    }

    It 'refuses a list resolved from the wrong directory rather than passing over nothing (#160)' {
        # The reported case. git prints a.ps1 relative to the root; from a subdirectory it names
        # nothing, and the gate measured 0 units and returned $true with only the subset notice.
        $sub = Join-Path $script:work 'sub-160'
        New-Item -ItemType Directory -Path $sub -Force | Out-Null
        Push-Location $sub
        try {
            { Test-PSComplexity -Path $script:work -Recurse -ChangedFile @('a.ps1') `
                    -WarningAction SilentlyContinue } |
                Should-Throw -ExceptionMessage "*do not exist from*sub-160': a.ps1.*run from the root*"
        }
        finally { Pop-Location }
        # The same list from the root is the ordinary run, so the refusal is about the directory.
        Push-Location $script:work
        try {
            Test-PSComplexity -Path $script:work -Recurse -ChangedFile @('a.ps1') `
                -WarningAction SilentlyContinue | Should-BeTrue
        }
        finally { Pop-Location }
    }
}

Describe 'the gate, measuring only what changed, with a policy (#203)' {
    # A baseline or an acceptance for a file the run never read cannot be judged either way, and
    # refusing it made any repository with one unable to gate a pull request on what it changed.

    BeforeAll {
        # A tree of its own: the shared one gathers files from other tests.
        $script:p203 = Join-Path $script:work "policy-203-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $script:p203 -Force | Out-Null
        $script:p203A = Join-Path $script:p203 'a.ps1'
        Set-Content -LiteralPath $script:p203A "function Get-A { 1 }" -Encoding utf8
        Set-Content -LiteralPath (Join-Path $script:p203 'b.ps1') "function Get-B { param(`$y) foreach (`$i in `$y) { if (`$i) { 1 } } }" -Encoding utf8
        # Get-B breaches these ceilings; Get-A does not.
        $script:p203B = @(Measure-PSComplexity -Path $script:p203 | Where-Object Unit -EQ 'Get-B')[0]
        $script:p203Ceil = @{ MaxCyclomatic = 2; MaxCognitive = 1; NoConfig = $true; WarningAction = 'SilentlyContinue' }
        $script:p203Accept = @{ File = $script:p203B.File; Unit = 'Get-B'; Reason = 'a fixture' }
    }

    It 'leaves out an acceptance for a file it did not read, and still applies it to a whole-tree run' {
        Test-PSComplexity -Path $script:p203 @script:p203Ceil -ChangedFile @($script:p203A) `
            -Accept @($script:p203Accept) | Should-BeTrue
        Test-PSComplexity -Path $script:p203 @script:p203Ceil -Accept @($script:p203Accept) | Should-BeTrue
    }

    It 'still refuses an acceptance for a unit missing from a file it did read' {
        { Test-PSComplexity -Path $script:p203 @script:p203Ceil -ChangedFile @($script:p203A) `
                -Accept @(@{ File = (@(Measure-PSComplexity -Path $script:p203A)[0].File); Unit = 'Ghost'; Reason = 'x' }) } |
            Should-Throw -ExceptionMessage '*Ghost is accepted but no such unit was measured*'
    }

    It 'leaves out a baseline entry for a file it did not read, and keeps the file intact' {
        $bl = Join-Path $script:p203 "bl203-$([System.Guid]::NewGuid().ToString('N')).json"
        Test-PSComplexity -Path $script:p203 @script:p203Ceil -BaselineFile $bl -UpdateBaseline | Should-BeTrue
        $before = Get-Content -LiteralPath $bl -Raw
        Test-PSComplexity -Path $script:p203 @script:p203Ceil -ChangedFile @($script:p203A) -BaselineFile $bl | Should-BeTrue
        Test-PSComplexity -Path $script:p203 @script:p203Ceil -BaselineFile $bl | Should-BeTrue
        Get-Content -LiteralPath $bl -Raw | Should-Be $before
    }

    It 'refuses to update a baseline from a run over the changed files' {
        $bl = Join-Path $script:p203 "bl203u-$([System.Guid]::NewGuid().ToString('N')).json"
        { Test-PSComplexity -Path $script:p203 @script:p203Ceil -ChangedFile @($script:p203A) -BaselineFile $bl -UpdateBaseline } |
            Should-Throw -ExceptionMessage '-UpdateBaseline cannot be combined with -ChangedFile*'
        Test-Path -LiteralPath $bl | Should-BeFalse
    }
}

Describe 'gating only the changed lines (#168)' {
    # -ChangedFile gates every unit of a touched file, so editing one line of a legacy file surfaces
    # every old breach in it. -ChangedDiff gates only the units owning a changed line.

    BeforeAll {
        $script:d168 = Join-Path $script:work "diff-168-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $script:d168 -Force | Out-Null
        # Old breaches the ceilings below; New does not.
        Set-Content -LiteralPath (Join-Path $script:d168 'legacy.ps1') -Encoding utf8 -Value @(
            'function Old {'
            '  param($a) if ($a) { if ($a) { if ($a) { 1 } } }'
            '}'
            'function New {'
            '  1'
            '}'
        )
        $script:d168Ceil = @{ MaxCyclomatic = 2; MaxCognitive = 1; NoConfig = $true; WarningAction = 'SilentlyContinue' }
        function script:LegacyDiff {
            param([string]$Hunk)
            return @('diff --git a/legacy.ps1 b/legacy.ps1', '--- a/legacy.ps1', '+++ b/legacy.ps1', $Hunk, '-0', '+1')
        }
        function script:InD168 {
            param([scriptblock]$Do)
            Push-Location $script:d168
            try { return & $Do }
            finally { Pop-Location }
        }
    }

    It 'passes an edit to a clean function in a file whose other function breaches' {
        InD168 { Test-PSComplexity -Path . @script:d168Ceil -ChangedFile @('legacy.ps1') } | Should-BeFalse
        InD168 { Test-PSComplexity -Path . @script:d168Ceil -ChangedDiff (LegacyDiff '@@ -5 +5 @@') } | Should-BeTrue
    }

    It 'fails an edit to the function that breaches' {
        InD168 { Test-PSComplexity -Path . @script:d168Ceil -ChangedDiff (LegacyDiff '@@ -2 +2 @@') } | Should-BeFalse
    }

    It 'says out loud that it gated the changed lines only' {
        $warnings = @()
        Push-Location $script:d168
        try { Test-PSComplexity -Path . -NoConfig -ChangedDiff (LegacyDiff '@@ -5 +5 @@') -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null }
        finally { Pop-Location }
        (@($warnings) -join ' ') | Should-BeLikeString '*Gated 1 unit(s) owning lines changed in 1 file(s)*'
    }

    It 'still judges an acceptance for an untouched unit in a changed file' {
        # Old is untouched and still over the ceilings, so its acceptance holds; a unit that is not
        # there at all is refused, as in a whole-tree run.
        InD168 { Test-PSComplexity -Path . @script:d168Ceil -ChangedDiff (LegacyDiff '@@ -5 +5 @@') `
                -Accept @(@{ File = 'legacy.ps1'; Unit = 'Old'; Reason = 'legacy' }) } | Should-BeTrue
        { InD168 { Test-PSComplexity -Path . @script:d168Ceil -ChangedDiff (LegacyDiff '@@ -5 +5 @@') `
                    -Accept @(@{ File = 'legacy.ps1'; Unit = 'Ghost'; Reason = 'x' }) } } |
            Should-Throw -ExceptionMessage '*Ghost is accepted but no such unit was measured*'
    }

    It 'reports an acceptance only when its unit was gated, in the code or in a list (#233)' {
        # One breaching unit accepted in the code and one by the list; the diff touches one of them.
        $name = "both-$([System.Guid]::NewGuid().ToString('N')).ps1"
        Set-Content -LiteralPath (Join-Path $script:d168 $name) -Encoding utf8 -Value @(
            '# PSCx-Accept: three ifs, on purpose'
            'function InCode { param($a) if ($a) { if ($a) { if ($a) { 1 } } } }'
            'function InList { param($a) if ($a) { if ($a) { if ($a) { 1 } } } }'
        )
        $run = {
            param([string]$Hunk)
            $rp = Join-Path $script:d168 "r-$([System.Guid]::NewGuid().ToString('N'))"
            $diff = @((LegacyDiff $Hunk) -replace 'legacy\.ps1', $name)
            InD168 { Test-PSComplexity -Path . @script:d168Ceil -ChangedDiff $diff -ReportPath "$rp.json" -MarkdownPath "$rp.md" `
                    -Accept @(@{ File = $name; Unit = 'InList'; Reason = 'legacy' }) } | Should-BeTrue
            Get-Content -LiteralPath "$rp.md" -Raw | Should-BeLikeString '*1 unit(s) accepted with a written reason.*'
            $report = Get-Content -LiteralPath "$rp.json" -Raw | ConvertFrom-Json
            @($report.units.Unit) -join ',' | Should-Be (@($report.accepted.unit) -join ',')
            return @($report.accepted.unit) -join ','
        }
        & $run '@@ -2 +2 @@' | Should-Be 'InCode'
        & $run '@@ -3 +3 @@' | Should-Be 'InList'
    }

    It 'reports only the accepted unit the diff touched, for <Case> (#261)' -ForEach @(
        @{ Case = 'a class method'; Units = 'Shape.Area', 'Shape.Edge'
            Code = 'class Shape {', '[int] Area($a) { if ($a) { if ($a) { return 1 } } return 0 }', '[int] Edge($a) { if ($a) { if ($a) { return 1 } } return 0 }', '}'
        }
        @{ Case = 'two functions of one name'; Units = 'Get-Same#1', 'Get-Same#2'
            Code = '# twice', 'function Get-Same($a) { if ($a) { if ($a) { 1 } } }', 'function Get-Same($a) { if ($a) { if ($a) { 2 } } }'
        }
        @{ Case = 'a path in another case'; Units = 'Get-One', 'Get-Two'; OtherCase = $true
            Code = '# two', 'function Get-One($a) { if ($a) { if ($a) { 1 } } }', 'function Get-Two($a) { if ($a) { if ($a) { 2 } } }'
        }
    ) {
        $other = [bool]$_['OtherCase']
        $name = "touched-$([System.Guid]::NewGuid().ToString('N')).ps1"
        $file = Join-Path $script:d168 $name
        Set-Content -LiteralPath $file -Encoding utf8 -Value $Code
        $written = $other ? $name.ToUpperInvariant() : $name
        if ($other -and -not (Test-Path -LiteralPath (Join-Path $script:d168 $written))) { Set-ItResult -Skipped -Because 'this file system tells case apart' }
        $accept = @($Units | ForEach-Object { @{ File = $written; Unit = $_; Reason = 'legacy' } })
        # Line 2 holds the first unit and line 3 the second.
        foreach ($i in 0, 1) {
            $rp = Join-Path $script:d168 "r-$([System.Guid]::NewGuid().ToString('N')).json"
            $diff = @((LegacyDiff "@@ -$($i + 2) +$($i + 2) @@") -replace 'legacy\.ps1', $name)
            InD168 { Test-PSComplexity -Path . @script:d168Ceil -ChangedDiff $diff -ReportPath $rp -Accept $accept } | Should-BeTrue
            $report = Get-Content -LiteralPath $rp -Raw | ConvertFrom-Json
            @($report.accepted.unit) -join ',' | Should-Be ($report.units.Unit -join ',')
            $report.units.Unit -join ',' | Should-BeLikeString "$($Units[$i])*"
            @($report.accepted).Count | Should-Be 1
        }
    }

    It 'still judges a baseline entry for an untouched unit in a changed file' {
        $bl = Join-Path $script:d168 "bl-$([System.Guid]::NewGuid().ToString('N')).json"
        InD168 { Test-PSComplexity -Path legacy.ps1 @script:d168Ceil -BaselineFile $bl -UpdateBaseline } | Should-BeTrue
        InD168 { Test-PSComplexity -Path legacy.ps1 @script:d168Ceil -ChangedDiff (LegacyDiff '@@ -2 +2 @@') -BaselineFile $bl } | Should-BeTrue
        { InD168 { Test-PSComplexity -Path legacy.ps1 @script:d168Ceil -ChangedDiff (LegacyDiff '@@ -2 +2 @@') -BaselineFile $bl -UpdateBaseline } } |
            Should-Throw -ExceptionMessage '-UpdateBaseline cannot be combined*'
    }

    It 'measures only the units owning a changed line, on both routes' {
        $rp = Join-Path $script:d168 'diff-report.json'
        $streamed = @(InD168 { Measure-PSComplexity -Path . -ChangedDiff (LegacyDiff '@@ -5 +5 @@') })
        $reported = @(InD168 { Measure-PSComplexity -Path . -ChangedDiff (LegacyDiff '@@ -5 +5 @@') -ReportPath $rp })
        @($streamed.Unit) | Should-BeCollection @('New')
        @($reported.Unit) | Should-BeCollection @('New')
        (Get-Content -LiteralPath $rp -Raw | ConvertFrom-Json).scope.changedLines.'legacy.ps1'[0].start | Should-Be 5
    }

    It 'refuses <Why>, on both commands' -ForEach @(
        @{ Why = 'an empty diff'; Extra = @{ ChangedDiff = @() }; Like = '-ChangedDiff was given an empty diff*' }
        @{ Why = 'a list of file names'; Extra = @{ ChangedDiff = @('legacy.ps1') }; Like = '*not a unified diff*' }
        @{ Why = '-ChangedFile beside it'; Extra = @{ ChangedDiff = @('--- a/legacy.ps1', '+++ b/legacy.ps1'); ChangedFile = @('legacy.ps1') }; Like = '-ChangedFile and -ChangedDiff cannot be combined*' }
        @{ Why = 'a PowerShell file that is not there'; Extra = @{ ChangedDiff = @('--- a/gone.ps1', '+++ b/gone.ps1') }; Like = '-ChangedDiff names 1 PowerShell file(s)*gone.ps1*' }
    ) {
        $extra = $Extra
        { InD168 { Test-PSComplexity -Path . -NoConfig @extra } } | Should-Throw -ExceptionMessage $Like
        { InD168 { Measure-PSComplexity -Path . @extra } } | Should-Throw -ExceptionMessage $Like
        { InD168 { Measure-PSComplexity -Path . @extra -ReportPath (Join-Path $script:d168 'never.json') } } | Should-Throw -ExceptionMessage $Like
    }

    It 'passes a diff that changes no PowerShell' {
        InD168 { Test-PSComplexity -Path . @script:d168Ceil -ChangedDiff @('--- a/notes.md', '+++ b/notes.md', '@@ -1 +1 @@', '-a', '+b') } | Should-BeTrue
    }
}

Describe 'a changed file the gate did not read is refused, not passed over (#240)' {
    BeforeAll {
        $script:d240 = Join-Path $TestDrive "unread-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path (Join-Path $script:d240 'src/sub') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:d240 'src/good.ps1') -Value 'function Get-Good { 1 }'
        Set-Content -LiteralPath (Join-Path $script:d240 'src/sub/bad.ps1') -Value 'function Get-Bad($a) { if ($a) { if ($a -gt 1) { 1 } } }'
        Set-Content -LiteralPath (Join-Path $script:d240 'policy.json') -Value '{ "schemaVersion": 1, "exclude": ["src/sub"] }'
        $script:gate240 = @{ Path = './src'; MaxCyclomatic = 2; MaxCognitive = 1; WarningAction = 'SilentlyContinue' }
        $script:diff240 = @('--- a/src/sub/bad.ps1', '+++ b/src/sub/bad.ps1', '@@ -1 +1 @@', '-x', '+y')
    }
    BeforeEach { Push-Location $script:d240 }
    AfterEach { Pop-Location }

    It 'refuses without -Recurse, alone, beside a file that was read, and in a diff' {
        $refusal = '*were not read: src/sub/bad.ps1. Add -Recurse*'
        { Test-PSComplexity @script:gate240 -NoConfig -ChangedFile 'src/sub/bad.ps1' } | Should-Throw -ExceptionMessage $refusal
        { Test-PSComplexity @script:gate240 -NoConfig -ChangedFile 'src/good.ps1', 'src/sub/bad.ps1' } | Should-Throw -ExceptionMessage $refusal
        { Test-PSComplexity @script:gate240 -NoConfig -ChangedDiff $script:diff240 } | Should-Throw -ExceptionMessage $refusal
    }

    It 'judges the file with -Recurse' {
        Test-PSComplexity @script:gate240 -NoConfig -Recurse -ChangedFile 'src/sub/bad.ps1' | Should-BeFalse
    }

    It 'passes when the config excludes it' {
        Test-PSComplexity @script:gate240 -ConfigFile ./policy.json -ChangedFile 'src/good.ps1', 'src/sub/bad.ps1' | Should-BeTrue
    }
}

Describe 'every path is read the same way, wherever the gate runs (#231, #236, #237, #244)' {
    # End to end: the rules are in tests/Path.Tests.ps1 and tests/Scan.Tests.ps1. One function that
    # breaches, so a run that quietly read nothing passes and fails these tests.
    BeforeAll {
        $script:d244 = Join-Path $TestDrive "paths-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path (Join-Path $script:d244 'pkg/src'), (Join-Path $script:d244 '.git'), (Join-Path $script:d244 'out') -Force | Out-Null
        $code = 'function Get-Bad($a) { if ($a) { if ($a -gt 1) { 1 } } }'
        Set-Content -LiteralPath (Join-Path $script:d244 'pkg/src/test.ps1') -Value $code
        Set-Content -LiteralPath (Join-Path $script:d244 ' lead.ps1') -Value $code
        New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') -Path (Join-Path $script:d244 'lnk') -Target ([System.IO.Path]::GetFullPath((Join-Path $script:d244 'pkg'))) | Out-Null
        $script:gate244 = @{ MaxCyclomatic = 2; MaxCognitive = 1; NoConfig = $true; Recurse = $true; WarningAction = 'SilentlyContinue' }
        $script:bad244 = @{ Unit = 'Get-Bad'; Reason = 'a fixture' }
        function script:In244 { param([string]$From, [scriptblock]$Do)
            Push-Location (Join-Path $script:d244 $From)
            try { & $Do } finally { Pop-Location }
        }
    }

    It 'judges the file named <Changed> under <Path>' -ForEach @(
        @{ Path = './pkg'; Changed = 'pkg/src/test.ps1' }
        @{ Path = './pkg'; Changed = '.\pkg\src\test.ps1' }
        @{ Path = './pkg'; Changed = '"pkg\src\test.ps1"' }
        @{ Path = './pkg'; Changed = 'pkg/src/test.ps1\' }
        @{ Path = './pkg'; Changed = 'lnk/src/test.ps1' }
        @{ Path = './lnk'; Changed = 'pkg/src/test.ps1' }
        @{ Path = '.'; Changed = ' lead.ps1' }
    ) {
        In244 '.' { Test-PSComplexity @script:gate244 -Path $Path -ChangedFile $Changed } | Should-BeFalse
    }

    It 'judges a file behind a symbolic link with .. in its target, from either side (#277)' {
        # The bad file is only where this system looks, so a gate that follows the link its own way reads the
        # good one, or none.
        $root = Join-Path $script:d244 'dots'
        $opened, $other = $IsWindows ? ('x', 'real/x') : ('real/x', 'x')
        New-Item -ItemType Directory -Path (Join-Path $root 'real/deep'), (Join-Path $root 'real/x'), (Join-Path $root 'x') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $root "$opened/a.ps1") -Value 'function Get-Bad($a) { if ($a) { if ($a -gt 1) { 1 } } }'
        Set-Content -LiteralPath (Join-Path $root "$other/a.ps1") -Value 'function Get-Good { 1 }'
        foreach ($link in @{ Name = 'hop'; Target = 'real/deep' }, @{ Name = 'dotted'; Target = 'hop/../x' }) {
            $path = [System.IO.Path]::GetFullPath((Join-Path $root $link.Name))
            # cmd hides the message, because PowerShell 7.0 and 7.1 make an error of one they hide themselves.
            if ($IsWindows) { cmd /c "mklink /D ""$path"" ""$($link.Target.Replace('/', '\'))"" >nul 2>&1" }
            else { New-Item -ItemType SymbolicLink -Path $path -Target $link.Target | Out-Null }
        }
        if (-not (Test-Path -LiteralPath (Join-Path $root 'dotted'))) { Set-ItResult -Skipped -Because 'this account cannot make a symbolic link' }
        In244 'dots' { Test-PSComplexity @script:gate244 -Path ./dotted -ChangedFile "$opened/a.ps1" } | Should-BeFalse
        In244 'dots' { Test-PSComplexity @script:gate244 -Path "./$opened" -ChangedFile 'dotted/a.ps1' } | Should-BeFalse
    }

    It 'judges a file behind a junction that names the volume by its id, from either side' -Skip:(-not $IsWindows) {
        $full = [System.IO.Path]::GetFullPath((Join-Path $script:d244 'pkg'))
        $id = (Get-CimInstance -ClassName Win32_Volume | Where-Object DriveLetter -EQ $full.Substring(0, 2)).DeviceID
        cmd /c mklink /J ([System.IO.Path]::GetFullPath((Join-Path $script:d244 'byId'))) "$id$($full.Substring(3))" | Out-Null
        In244 '.' { Test-PSComplexity @script:gate244 -Path ./byId -ChangedFile 'pkg/src/test.ps1' } | Should-BeFalse
        In244 '.' { Test-PSComplexity @script:gate244 -Path ./pkg -ChangedFile 'byId/src/test.ps1' } | Should-BeFalse
    }

    It 'refuses when the path or the change is given over a network share' -Skip:(-not $IsWindows) {
        # The drive's own share, which an administrator can read, as CI is. Elsewhere there is no share to ask.
        $full = [System.IO.Path]::GetFullPath((Join-Path $script:d244 'pkg'))
        $share = '\\localhost\' + $full.Substring(0, 1) + '$' + $full.Substring(2)
        if (-not (Test-Path -LiteralPath $share)) { Set-ItResult -Skipped -Because 'this account cannot read the drive share' }
        $refusal = '*on another drive or network share than the path(s) given: *test.ps1.*'
        { In244 '.' { Test-PSComplexity @script:gate244 -Path $share -ChangedFile 'pkg/src/test.ps1' } } | Should-Throw -ExceptionMessage $refusal
        { In244 '.' { Test-PSComplexity @script:gate244 -Path ./pkg -ChangedFile (Join-Path $share 'src/test.ps1') } } | Should-Throw -ExceptionMessage $refusal
        In244 '.' { Test-PSComplexity @script:gate244 -Path $share -ChangedFile (Join-Path $share 'src/test.ps1') } | Should-BeFalse
    }

    It 'takes an acceptance written <File>' -ForEach @(@{ File = './pkg/src/test.ps1' }, @{ File = 'pkg\src\test.ps1' }, @{ File = 'pkg/src/test.ps1' }) {
        $accept = $script:bad244 + @{ File = $File }
        In244 '.' { Test-PSComplexity @script:gate244 -Path ./pkg -Accept $accept } | Should-BeTrue
        # The caller's own object is left as it was.
        $accept.File | Should-Be $File
    }

    It 'takes a baseline from the root, from a subdirectory and from outside a package' {
        In244 '.' { Test-PSComplexity @script:gate244 -Path ./pkg -BaselineFile ./root.json -UpdateBaseline } | Should-BeTrue
        In244 'pkg/src' { Test-PSComplexity @script:gate244 -Path . -BaselineFile ../../root.json } | Should-BeTrue
        In244 'out' { Test-PSComplexity @script:gate244 -Path ../pkg -BaselineFile ../root.json } | Should-BeTrue
        In244 'pkg' { Test-PSComplexity @script:gate244 -Path ./src -BaselineFile ./pkg.json -UpdateBaseline } | Should-BeTrue
        In244 '.' { Test-PSComplexity @script:gate244 -Path ./pkg -BaselineFile ./pkg/pkg.json } | Should-BeTrue
        In244 '.' { Test-PSComplexity @script:gate244 -Path ./pkg } | Should-BeFalse
    }
}

Describe 'a baseline for more, or for another place, than the run (#232, #257)' {
    BeforeAll {
        $script:d232 = Join-Path $TestDrive "loss-$([System.Guid]::NewGuid().ToString('N'))"
        $code = 'function Get-Big($a) { if ($a) { if ($a -gt 1) { 1 } } }'
        New-Item -ItemType Directory -Path (Join-Path $script:d232 '.git') -Force | Out-Null
        foreach ($f in 'src/a.ps1', 'src/b.ps1', 'tests/t.ps1', 'pkg/src/a.ps1', 'pkg/src/p.ps1') {
            $full = Join-Path $script:d232 $f
            New-Item -ItemType Directory -Path (Split-Path -Parent $full) -Force | Out-Null
            Set-Content -LiteralPath $full -Value $code
        }
        $script:gate232 = @{ MaxCyclomatic = 2; MaxCognitive = 1; WarningAction = 'SilentlyContinue' }
        function script:In232 { param([string]$From, [scriptblock]$Do)
            Push-Location (Join-Path $script:d232 $From)
            try { & $Do } finally { Pop-Location }
        }
    }

    It 'refuses an update over one folder, and leaves the others their entries' {
        In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src, ./tests -BaselineFile ./all.json -UpdateBaseline } | Should-BeTrue
        { In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ./all.json -UpdateBaseline } } |
            Should-Throw -ExceptionMessage 'Refusing to update *all.json : this run did not read tests/t.ps1, and*'
        In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src, ./tests -BaselineFile ./all.json } | Should-BeTrue
    }

    It 'drops the entries of files the config excludes' {
        In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src, ./tests -BaselineFile ./some.json -UpdateBaseline } | Should-BeTrue
        $config = Join-Path $script:d232 'exclude.json'
        Set-Content -LiteralPath $config -Value '{ "schemaVersion": 1, "exclude": ["tests/**"] }'
        In232 '.' { Test-PSComplexity @script:gate232 -ConfigFile $config -Path ./src, ./tests -BaselineFile ./some.json -UpdateBaseline 6>$null } | Should-BeTrue
        (Get-Content -LiteralPath (Join-Path $script:d232 'some.json') -Raw | ConvertFrom-Json).units.file -join '|' | Should-Be 'src/a.ps1|src/b.ps1'
    }

    It 'holds a package to its own baseline from the root, which has a file of the same name' {
        In232 'pkg' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ./base.json -UpdateBaseline } | Should-BeTrue
        In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./pkg/src -BaselineFile ./pkg/base.json } | Should-BeTrue
        # The root's own file is not what that baseline excuses.
        { In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src/a.ps1 -BaselineFile ./pkg/base.json } } |
            Should-Throw -ExceptionMessage '*pkg/src/a.ps1 Get-Big is recorded but no such unit*looked up from*pkg*'
    }

    It 'holds the root to a baseline kept in a package, which has a file of the same name' {
        In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ./pkg/root.json -UpdateBaseline } | Should-BeTrue
        # Recorded, and as a baseline from before 0.8.1, which is read as that version did.
        foreach ($recorded in $true, $false) {
            $file = Join-Path $script:d232 'pkg/root.json'
            if (-not $recorded) {
                $old = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json | Select-Object -ExcludeProperty directory
                $old | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $file
            }
            In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ./pkg/root.json } | Should-BeTrue
            # The package's unit has the same name and scores, and was never recorded.
            { In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./pkg/src/a.ps1 -BaselineFile ./pkg/root.json } } |
                Should-Throw -ExceptionMessage '*: src/a.ps1 Get-Big is recorded but no such unit*'
        }
    }

    It 'keeps to the root''s files when the baseline is moved into a package (#265)' {
        In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ./moved.json -UpdateBaseline } | Should-BeTrue
        Move-Item -LiteralPath (Join-Path $script:d232 'moved.json') -Destination (Join-Path $script:d232 'pkg/moved.json')
        In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ./pkg/moved.json } | Should-BeTrue
        In232 'pkg' { Test-PSComplexity @script:gate232 -NoConfig -Path ../src -BaselineFile ./moved.json } | Should-BeTrue
        { In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./pkg/src/a.ps1 -BaselineFile ./pkg/moved.json } } |
            Should-Throw -ExceptionMessage '*: src/a.ps1 Get-Big is recorded but no such unit*'
    }

    It 'excuses no file of the root after the package its baseline was written in is renamed (#267)' {
        $old = Join-Path $script:d232 'old'
        New-Item -ItemType Directory -Path (Join-Path $old 'src') | Out-Null
        Copy-Item -LiteralPath (Join-Path $script:d232 'src/a.ps1') -Destination (Join-Path $old 'src/a.ps1')
        In232 'old' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ./base.json -UpdateBaseline } | Should-BeTrue
        Rename-Item -LiteralPath $old -NewName 'new'
        $file = Join-Path $script:d232 'new/base.json'
        foreach ($update in $false, $true) {
            { In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src/a.ps1 -BaselineFile $file -UpdateBaseline:$update } } |
                Should-Throw -ExceptionMessage "Cannot use the baseline *base.json : the files it names are relative to '*old', which is not there.*"
        }
        # As the message says to: corrected, it holds the package again, and still not the root.
        (Get-Content -LiteralPath $file -Raw).Replace('"old"', '"new"') | Set-Content -LiteralPath $file
        In232 'new' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ./base.json } | Should-BeTrue
        { In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./src/a.ps1 -BaselineFile $file } } |
            Should-Throw -ExceptionMessage '*new/src/a.ps1 Get-Big is recorded but no such unit*'
    }

    It 'excuses no file of the root, or of the package, in a copy without .git (#269)' {
        # Beside the repository of the other tests, so that none is found from here.
        $copy = "$script:d232-copy"
        $name = "../$(Split-Path -Leaf $copy)"
        foreach ($d in '.git', 'src', 'pkg/src') { New-Item -ItemType Directory -Path (Join-Path $copy $d) -Force | Out-Null }
        foreach ($d in 'src', 'pkg/src') { Copy-Item -LiteralPath (Join-Path $script:d232 'src/a.ps1') -Destination (Join-Path $copy "$d/a.ps1") }
        In232 "$name/pkg" { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ./own.json -UpdateBaseline } | Should-BeTrue
        In232 $name { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ./pkg/root.json -UpdateBaseline } | Should-BeTrue
        In232 "$name/pkg" { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ../above.json -UpdateBaseline } | Should-BeTrue
        Remove-Item -LiteralPath (Join-Path $copy '.git') -Recurse -Force
        # The package's own holds the package, and not the same name in the root, wherever it is kept.
        foreach ($file in './pkg/own.json', './above.json') {
            In232 $name { Test-PSComplexity @script:gate232 -NoConfig -Path ./pkg/src -BaselineFile $file } | Should-BeTrue
            { In232 $name { Test-PSComplexity @script:gate232 -NoConfig -Path ./src/a.ps1 -BaselineFile $file } } |
                Should-Throw -ExceptionMessage '*pkg/src/a.ps1 Get-Big is recorded but no such unit*'
        }
        # The root's, kept in the package, does not say which of the two it holds.
        { In232 "$name/pkg" { Test-PSComplexity @script:gate232 -NoConfig -Path ./src -BaselineFile ./root.json } } |
            Should-Throw -ExceptionMessage "Cannot use the baseline *root.json : its directory '.' is a path from the root of the repository, and there is no .git here*"
    }

    It 'follows a file that is renamed, with -AllowNew' {
        $one = Join-Path $script:d232 'one'
        New-Item -ItemType Directory -Path $one | Out-Null
        Set-Content -LiteralPath (Join-Path $one 'x.ps1') -Value 'function Get-Big($a) { if ($a) { if ($a -gt 1) { 1 } } }'
        In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./one -BaselineFile ./one.json -UpdateBaseline } | Should-BeTrue
        Rename-Item -LiteralPath (Join-Path $one 'x.ps1') -NewName 'y.ps1'
        In232 '.' { Test-PSComplexity @script:gate232 -NoConfig -Path ./one -BaselineFile ./one.json -UpdateBaseline -AllowNew } | Should-BeTrue
        (Get-Content -LiteralPath (Join-Path $script:d232 'one.json') -Raw | ConvertFrom-Json).units.file | Should-Be 'one/y.ps1'
    }
}

Describe 'a path the gate cannot read is refused, not skipped' {
    # The failure this whole module exists to name, aimed inward. Get-PSCxEmptyScanFault counts
    # UNITS, so it can only see a run that measured nothing at all -- and a single valid path
    # alongside a mistyped one measures plenty. Verified before the fix: this returned $true.

    It 'refuses a verdict when ONE of several paths does not exist' {
        $missing = Join-Path $script:work 'no-such-directory'
        { Test-PSComplexity -Path @((Join-Path $script:work 'a.ps1'), $missing) } |
            Should-Throw -ExceptionMessage '*could not read*'
    }

    It 'names the offending path and leaves the good one out of the complaint' {
        # A refusal that cannot say WHICH argument was wrong is a refusal somebody has to
        # bisect by hand.
        $missing = Join-Path $script:work 'no-such-directory'
        $message = $null
        try { $null = Test-PSComplexity -Path @((Join-Path $script:work 'a.ps1'), $missing) }
        catch { $message = $_.Exception.Message }
        $message | Should-BeLikeString "*$missing -- no such path*"
        $message | Should-NotBeLikeString '*a.ps1 --*'
    }

    It 'still passes when every path is real' {
        # The other half of the same call, so the refusal above cannot be satisfied by a gate
        # that refuses everything.
        Test-PSComplexity -Path @((Join-Path $script:work 'a.ps1'), (Join-Path $script:work 'nested')) |
            Should-BeTrue
    }

    It 'refuses a directory that is there but holds no PowerShell, beside one that does' {
        # A ceiling applied to nothing is not a gate. Measure-PSComplexity treats this as an
        # ordinary empty measurement; the gate does not, and the two differ on purpose.
        $empty = Join-Path $script:work 'nosourcegate'
        New-Item -ItemType Directory -Path $empty -Force | Out-Null
        { Test-PSComplexity -Path @((Join-Path $script:work 'a.ps1'), $empty) } |
            Should-Throw -ExceptionMessage '*holds no .ps1 or .psm1 file*'
    }

    It 'reaches the empty-scan rule when EVERY path is wrong' {
        # Both refusals stay reachable, and each says the true thing: every path wrong measures
        # nothing and is answered by the count rule, some paths wrong by the path rule. Were the
        # order reversed, one of the two could never fire and would look exactly like a rule
        # that keeps passing.
        { Test-PSComplexity -Path (Join-Path $script:work 'no-such-directory') } |
            Should-Throw -ExceptionMessage '*Measured no units under*'
    }
}

Describe 'paths arrive by property as well as by value' {
    # `Get-ChildItem | Measure-PSComplexity` already appeared to work, but bound by coercion --
    # a FileInfo has no Path property, so it reached the parameter through ToString(). Anything
    # carrying its path as a PROPERTY measured NOTHING, silently.

    It 'binds a FullName property' {
        $file = Join-Path $script:work 'a.ps1'
        @([pscustomobject]@{ FullName = $file } | Measure-PSComplexity).Count | Should-BeGreaterThan 0
    }

    It 'binds a Path property' {
        $file = Join-Path $script:work 'a.ps1'
        @([pscustomobject]@{ Path = $file } | Measure-PSComplexity).Count | Should-BeGreaterThan 0
    }

    It 'still binds a bare string by value' {
        # The route that already worked. Widening the binding must not cost it.
        @((Join-Path $script:work 'a.ps1') | Measure-PSComplexity).Count | Should-BeGreaterThan 0
    }

    It 'measures piped file objects exactly as it measures their directory' {
        # The real claim: the new route is the SAME measurement, not merely a route that returns
        # something. Counts alone would pass for any two runs that both found units.
        # -File matters: this fixture set contains a DIRECTORY named weird.ps1, and piping that in
        # would scan its contents while the directory run does not descend into it. A difference
        # about what was asked for, not about how the answer was reached.
        $viaObjects = @(Get-ChildItem $script:work -Filter *.ps1 -File | Measure-PSComplexity |
                Sort-Object File, Unit | ForEach-Object { "$($_.File)|$($_.Unit)|$($_.Cyclomatic)|$($_.Cognitive)" })
        $viaPath = @(Measure-PSComplexity -Path $script:work |
                Sort-Object File, Unit | ForEach-Object { "$($_.File)|$($_.Unit)|$($_.Cyclomatic)|$($_.Cognitive)" })
        $viaObjects.Count | Should-BeGreaterThan 0
        ($viaObjects -join ';') | Should-Be ($viaPath -join ';')
    }

    It 'spells File the same way whichever route the path took' {
        # FullName is absolute and a caller's own string usually is not. File is the identity two
        # machines have to agree on, so it must not start depending on how the path was bound.
        #
        # Asserted as EQUALITY between the two routes rather than as "is relative": these fixtures
        # live outside the working directory, where a full path is the correct answer, so a
        # relativeness assertion would pin the fixture's location rather than the behaviour.
        $abs = (Resolve-Path (Join-Path $script:work 'a.ps1')).Path
        $viaProperty = @([pscustomobject]@{ FullName = $abs } | Measure-PSComplexity)[0].File
        $viaString = @($abs | Measure-PSComplexity)[0].File
        $viaProperty | Should-Be $viaString
    }

    It 'binds the gate the same way' {
        # The gate and the measurement must accept the same input, or a pipeline that measures
        # cleanly fails to gate.
        Get-ChildItem $script:work -Filter *.ps1 | Test-PSComplexity -MaxCyclomatic 99 -MaxCognitive 99 |
            Should-BeTrue
    }

    It 'binds a POSITIONAL path, the form every README example uses' {
        # `Measure-PSComplexity ./src -Recurse` is how the README calls both commands, and every
        # other test here spells -Path out. Asserted as the same measurement, not merely a count.
        $file = Join-Path $script:work 'a.ps1'
        $positional = @(Measure-PSComplexity $file | ForEach-Object { "$($_.File)|$($_.Unit)|$($_.Cyclomatic)" })
        $named = @(Measure-PSComplexity -Path $file | ForEach-Object { "$($_.File)|$($_.Unit)|$($_.Cyclomatic)" })
        $positional.Count | Should-BeGreaterThan 0
        ($positional -join ';') | Should-Be ($named -join ';')
    }

    It 'binds a positional path to the gate, which then judges THAT path' {
        # Both verdicts, so a gate that ignored the path -- or never received it -- cannot pass:
        # every unit is at least cyclomatic 1, so a cognitive ceiling of 0 fails the
        # one with a branch in it.
        $file = Join-Path $script:work 'a.ps1'
        Test-PSComplexity $file -MaxCyclomatic 99 -MaxCognitive 99 3>$null | Should-BeTrue
        Test-PSComplexity $file -MaxCyclomatic 1 -MaxCognitive 0 3>$null | Should-BeFalse
    }
}

Describe 'a path that produced nothing is reported, not swallowed' {
    It 'writes an error naming the missing path' {
        # It used to write nothing the caller could catch: the Get-ChildItem PathNotFound was
        # attributed to Get-ChildItem, named this module's own source line, and did not reach
        # -ErrorVariable at all. All a consumer saw was zero units.
        $err = @()
        $null = Measure-PSComplexity -Path (Join-Path $script:work 'no-such-directory') `
            -ErrorVariable err -ErrorAction SilentlyContinue
        @($err).Count | Should-Be 1
        "$($err[0])" | Should-BeLikeString '*no such path*'
    }

    It 'still emits the units of the paths that DID match' {
        # A run is not all-or-nothing: the error is about one argument, and the measurement of
        # the others is still worth having.
        $err = @()
        $rows = @(Measure-PSComplexity -Path @((Join-Path $script:work 'a.ps1'), (Join-Path $script:work 'no-such-directory')) `
                -ErrorVariable err -ErrorAction SilentlyContinue)
        $rows.Count | Should-BeGreaterThan 0
        @($err).Count | Should-Be 1
    }

    It 'says nothing about a real directory that simply holds no PowerShell' {
        $empty = Join-Path $script:work 'nosourcemeasure'
        New-Item -ItemType Directory -Path $empty -Force | Out-Null
        $err = @()
        $rows = @(Measure-PSComplexity -Path $empty -ErrorVariable err -ErrorAction SilentlyContinue)
        $rows.Count | Should-Be 0
        @($err).Count | Should-Be 0
    }
}

Describe 'the gate ceilings a caller gets without asking' {
    # Both default to 15, and the README says so. The 15 lives in src/Config.ps1 since #164 --
    # it applies only when neither the command line nor a config sets a ceiling, which a param()
    # default could not express -- and tests/Config.Tests.ps1 kills its mutants. This is the
    # end-to-end proof. Each case sits exactly on one side of ONE ceiling with the other well
    # clear, so a moved default fails exactly one case.
    BeforeAll {
        $script:ceil = Join-Path ([System.IO.Path]::GetTempPath()) "cxceil-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $script:ceil -Force | Out-Null
        function script:Write-Unit([string]$Name, [string]$Body) {
            $p = Join-Path $script:ceil "$Name.ps1"
            Set-Content -LiteralPath $p -Value "function $Name { param(`$a) $Body }" -Encoding utf8
            return $p
        }
        # n sequential ifs: cyclomatic n + 1, cognitive n.
        $flat = { param($n) (1..$n | ForEach-Object { "if (`$a) { $_ }" }) -join '; ' }
        # One outer if holding k inner ifs: cognitive 1 + 2k, cyclomatic k + 2.
        $nested = { param($k) "if (`$a) { " + ((1..$k | ForEach-Object { "if (`$a) { $_ }" }) -join '; ') + ' }' }
        $script:cyc15 = Write-Unit 'Cyc15' (& $flat 14)
        $script:cyc16 = Write-Unit 'Cyc16' (& $flat 15)
        $script:cog15 = Write-Unit 'Cog15' (& $nested 7)
        $script:cog16 = Write-Unit 'Cog16' ((& $nested 7) + '; if ($a) { 0 }')
    }
    AfterAll { Remove-Item -LiteralPath $script:ceil -Recurse -Force -ErrorAction SilentlyContinue }

    It 'measures the fixtures it claims to' {
        # The boundary cases only mean something if the scores are the ones intended.
        $byUnit = @{}
        foreach ($r in Measure-PSComplexity -Path $script:ceil) { $byUnit[$r.Unit] = $r }
        "$($byUnit.Cyc15.Cyclomatic)/$($byUnit.Cyc15.Cognitive)" | Should-Be '15/14'
        "$($byUnit.Cyc16.Cyclomatic)/$($byUnit.Cyc16.Cognitive)" | Should-Be '16/15'
        "$($byUnit.Cog15.Cyclomatic)/$($byUnit.Cog15.Cognitive)" | Should-Be '9/15'
        "$($byUnit.Cog16.Cyclomatic)/$($byUnit.Cog16.Cognitive)" | Should-Be '10/16'
    }

    It 'passes cyclomatic 15 and fails 16 by default' {
        Test-PSComplexity -Path $script:cyc15 3>$null | Should-BeTrue
        Test-PSComplexity -Path $script:cyc16 3>$null | Should-BeFalse
    }

    It 'passes cognitive 15 and fails 16 by default' {
        Test-PSComplexity -Path $script:cog15 3>$null | Should-BeTrue
        Test-PSComplexity -Path $script:cog16 3>$null | Should-BeFalse
    }
}

Describe 'two files whose names differ only in case, on Linux (#151)' {
    # The failure exactly as reported: the second file was skipped as already seen, so a gate
    # passed over the one complex file in the pair. Linux only -- on Windows and macOS the two
    # names are one file and cannot be created side by side.
    It 'fails the gate on the complex one, which used to be dropped' -Skip:(-not $IsLinux) {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "cxcase-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            Set-Content -LiteralPath (Join-Path $dir 'A.ps1') -Value 'function Get-Simple { 1 }' -Encoding utf8
            Set-Content -LiteralPath (Join-Path $dir 'a.ps1') -Encoding utf8 `
                -Value 'function Get-Deep { param($a) if ($a) { if ($a) { if ($a) { 1 } } } }'
            # -CaseSensitive: Sort-Object -Unique ignores case by default, and would merge the
            # very pair this exists to keep apart.
            # From inside the directory, so the run reads its own file system's case rule.
            Push-Location -LiteralPath $dir
            try {
                @(Measure-PSComplexity -Path . | ForEach-Object File | Sort-Object -Unique -CaseSensitive).Count | Should-Be 2
                Test-PSComplexity -Path . -MaxCognitive 3 3>$null | Should-BeFalse
            }
            finally { Pop-Location }
        }
        finally { Remove-Item -LiteralPath $dir -Recurse -Force }
    }
}

Describe 'a config file (#164)' {

    BeforeAll {
        $script:cfgRepo = [System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) "cxcfg-$([System.Guid]::NewGuid().ToString('N'))"))
        New-Item -ItemType Directory -Path (Join-Path $script:cfgRepo '.git'), (Join-Path $script:cfgRepo 'src'), (Join-Path $script:cfgRepo 'tests'), (Join-Path $script:cfgRepo 'gen') -Force | Out-Null
        # n sequential ifs: cyclomatic n + 1.
        function script:Write-IfChain([string]$Relative, [string]$Name, [int]$N) {
            $body = (1..$N | ForEach-Object { "if (`$a) { $_ }" }) -join '; '
            Set-Content -LiteralPath (Join-Path $script:cfgRepo $Relative) -Value "function $Name { param(`$a) $body }" -Encoding utf8
        }
        Write-IfChain 'src/a.ps1' 'Get-A' 2      # cyclomatic 3
        Write-IfChain 'tests/t.ps1' 'Get-T' 4    # cyclomatic 5
        Write-IfChain 'gen/g.ps1' 'Get-G' 8      # cyclomatic 9
        function script:Set-Config([string]$Json) {
            Set-Content -LiteralPath (Join-Path $script:cfgRepo '.pscomplexity.json') -Value $Json -Encoding utf8
        }
        function script:Gate {
            param([hashtable]$Extra = @{})
            Push-Location $script:cfgRepo
            try { return Test-PSComplexity -Path . -Recurse @Extra 3>$null 6>$null }
            finally { Pop-Location }
        }
    }

    AfterAll { Remove-Item -LiteralPath $script:cfgRepo -Recurse -Force -ErrorAction SilentlyContinue }

    It 'is found and applied, and ignored with -NoConfig' {
        Set-Config '{"schemaVersion": 1, "maxCyclomatic": 4}'
        Gate | Should-BeFalse
        Gate @{ NoConfig = $true } | Should-BeTrue
    }

    It 'says which config it used' {
        Set-Config '{"schemaVersion": 1}'
        Push-Location $script:cfgRepo
        try { $said = @(Test-PSComplexity -Path . -Recurse 6>&1 | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }) }
        finally { Pop-Location }
        "$($said[0].MessageData)" | Should-Be 'Using config .pscomplexity.json'
    }

    It 'loses to the command line' {
        Set-Config '{"schemaVersion": 1, "maxCyclomatic": 4}'
        Gate @{ MaxCyclomatic = 10 } | Should-BeTrue
    }

    It 'excludes, overrides by path, and records both in the report' {
        Set-Config '{"schemaVersion": 1, "maxCyclomatic": 4, "exclude": ["gen"], "overrides": [{"path": "tests", "maxCyclomatic": 5}]}'
        $report = Join-Path $script:cfgRepo "r-$([System.Guid]::NewGuid().ToString('N')).json"
        Gate @{ ReportPath = $report } | Should-BeTrue
        $d = Get-Content -LiteralPath $report -Raw | ConvertFrom-Json
        $d.config | Should-Be '.pscomplexity.json'
        @($d.scope.exclude) | Should-BeCollection @('gen')
        @($d.scope.excluded) | Should-BeCollection @('gen/g.ps1')
        @($d.units.Unit) | Should-NotContainCollection @('Get-G')
        $d.thresholds.cyclomatic | Should-Be 4
        $d.thresholds.overrides[0].path | Should-Be 'tests'
        $d.thresholds.overrides[0].cyclomatic | Should-Be 5
    }

    It 'names the ceiling a unit faced, an override where one reached it' {
        Set-Config '{"schemaVersion": 1, "maxCyclomatic": 10, "overrides": [{"path": "tests", "maxCyclomatic": 4}]}'
        Push-Location $script:cfgRepo
        try { $warned = @(Test-PSComplexity -Path . -Recurse 3>&1 6>$null | Where-Object { $_ -is [System.Management.Automation.WarningRecord] }) }
        finally { Pop-Location }
        $warned.Count | Should-Be 1
        "$($warned[0].Message)" | Should-BeLikeString 'tests/t.ps1:1 Get-T -- cyclomatic 5 (max 4), cognitive 4 (max 15)'
    }

    It 'takes acceptances from the file, and refuses one that has gone stale' {
        Set-Config '{"schemaVersion": 1, "maxCyclomatic": 4, "exclude": ["gen"], "accept": [{"file": "tests/t.ps1", "unit": "Get-T", "reason": "a table"}]}'
        Gate | Should-BeTrue
        Set-Config '{"schemaVersion": 1, "maxCyclomatic": 4, "exclude": ["gen"], "accept": [{"file": "src/a.ps1", "unit": "Get-A", "reason": "a table"}]}'
        { Gate } | Should-Throw -ExceptionMessage '*src/a.ps1 Get-A is accepted but is within both ceilings*'
    }

    It 'writes and then holds to the baseline the file names' {
        Set-Config '{"schemaVersion": 1, "maxCyclomatic": 4, "baselineFile": "complexity-baseline.json"}'
        $baseline = Join-Path $script:cfgRepo 'complexity-baseline.json'
        Remove-Item -LiteralPath $baseline -ErrorAction SilentlyContinue
        Gate @{ UpdateBaseline = $true } | Should-BeTrue
        @((Get-Content -LiteralPath $baseline -Raw | ConvertFrom-Json).units.unit) | Should-BeCollection @('Get-G', 'Get-T')
        Gate | Should-BeTrue
    }

    It 'applies the config -ConfigFile names' {
        Set-Config '{"schemaVersion": 1, "maxCyclomatic": 4}'
        $elsewhere = Join-Path $script:cfgRepo "other-$([System.Guid]::NewGuid().ToString('N')).json"
        Set-Content -LiteralPath $elsewhere -Value '{"schemaVersion": 1, "maxCyclomatic": 9}' -Encoding utf8
        Gate @{ ConfigFile = $elsewhere } | Should-BeTrue
    }

    It 'refuses a config that is not valid, before measuring anything' {
        Set-Config '{"schemaVersion": 1, "maxCyclomatc": 4}'
        { Gate } | Should-Throw -ExceptionMessage "Cannot use the config *unknown key 'maxCyclomatc'*"
    }

    It 'is not read by Measure-PSComplexity, which measures what it is pointed at' {
        Set-Config '{"schemaVersion": 1, "exclude": ["gen"]}'
        Push-Location $script:cfgRepo
        try { $units = @(Measure-PSComplexity -Path . -Recurse 6>&1) }
        finally { Pop-Location }
        @($units.Unit) | Should-ContainCollection @('Get-G')
        @($units | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }).Count | Should-Be 0
    }
}

Describe 'an acceptance written in the code (#165)' {

    BeforeAll {
        $script:inl = [System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) "cxinl-$([System.Guid]::NewGuid().ToString('N'))"))
        New-Item -ItemType Directory -Path $script:inl -Force | Out-Null
        # Cyclomatic 4: over a ceiling of 3.
        $script:big = 'function Get-Big { param($a) if ($a) { 1 }; if ($a) { 2 }; if ($a) { 3 } }'
        function script:Write-Source([string]$Text) {
            $p = Join-Path $script:inl "s-$([System.Guid]::NewGuid().ToString('N')).ps1"
            Set-Content -LiteralPath $p -Value $Text -Encoding utf8
            return $p
        }
    }

    AfterAll { Remove-Item -LiteralPath $script:inl -Recurse -Force -ErrorAction SilentlyContinue }

    It 'excuses the unit below it, and the report says where the argument is written' {
        $p = Write-Source "# PSCx-Accept: three branches, one per verb`n$script:big"
        $report = Join-Path $script:inl "r-$([System.Guid]::NewGuid().ToString('N')).json"
        Test-PSComplexity -Path $p -MaxCyclomatic 3 -NoConfig -ReportPath $report 3>$null | Should-BeTrue
        $a = (Get-Content -LiteralPath $report -Raw | ConvertFrom-Json).accepted
        @($a).Count | Should-Be 1
        $a[0].unit | Should-Be 'Get-Big'
        $a[0].reason | Should-Be 'three branches, one per verb'
        $a[0].source | Should-Be 'inline'
        $a[0].line | Should-Be 1
    }

    It 'still fails the unit when nothing accepts it' {
        Test-PSComplexity -Path (Write-Source $script:big) -MaxCyclomatic 3 -NoConfig 3>$null | Should-BeFalse
    }

    It 'refuses a declaration that excuses nothing' {
        $p = Write-Source "# PSCx-Accept: drifted`n`n$script:big"
        { Test-PSComplexity -Path $p -MaxCyclomatic 3 -NoConfig 3>$null } | Should-Throw -ExceptionMessage '*:1 declares an acceptance, but a blank line separates it*'
    }

    It 'goes stale like any acceptance once the unit is within its ceilings' {
        $p = Write-Source "# PSCx-Accept: no longer true`n$script:big"
        { Test-PSComplexity -Path $p -MaxCyclomatic 10 -NoConfig 3>$null } | Should-Throw -ExceptionMessage '*Get-Big is accepted but is within both ceilings*'
    }

    It 'refuses an acceptance with no reason' {
        $p = Write-Source "# PSCx-Accept:`n$script:big"
        { Test-PSComplexity -Path $p -MaxCyclomatic 3 -NoConfig 3>$null } | Should-Throw -ExceptionMessage '*accepted with no reason*'
    }

    It 'refuses a unit accepted both in its code and by -Accept' {
        $p = Write-Source "# PSCx-Accept: in code`n$script:big"
        $file = Get-PSCxRelativePath -Path $p -Root (Get-PSCxWorkingRoot) -PathComparison $script:PathCmp
        { Test-PSComplexity -Path $p -MaxCyclomatic 3 -NoConfig -Accept @(@{ File = $file; Unit = 'Get-Big'; Reason = 'listed' }) 3>$null } |
            Should-Throw -ExceptionMessage '*Get-Big is accepted twice, in its code at line 1*'
    }

    It 'is not applied by Measure-PSComplexity, which measures every unit' {
        $p = Write-Source "# PSCx-Accept: x`n$script:big"
        @(Measure-PSComplexity -Path $p).Unit | Should-ContainCollection @('Get-Big')
    }
}

Describe 'a Markdown summary (#167)' {

    BeforeAll {
        $script:mdDir = [System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) "cxmdrun-$([System.Guid]::NewGuid().ToString('N'))"))
        New-Item -ItemType Directory -Path $script:mdDir -Force | Out-Null
        # Twelve units scoring 1 to 12 cyclomatic (n - 1 sequential ifs), so a top 10 leaves two out.
        $script:mdSrc = Join-Path $script:mdDir 'many.ps1'
        $fns = foreach ($n in 1..12) {
            $body = ($n -gt 1) ? ((1..($n - 1) | ForEach-Object { "if (`$a) { $_ }" }) -join '; ') : '1'
            "function Get-N$n { param(`$a) $body }"
        }
        Set-Content -LiteralPath $script:mdSrc -Value ($fns -join "`n") -Encoding utf8
        function script:New-MdPath { return Join-Path $script:mdDir "s-$([System.Guid]::NewGuid().ToString('N')).md" }
    }

    AfterAll { Remove-Item -LiteralPath $script:mdDir -Recurse -Force -ErrorAction SilentlyContinue }

    It 'is written by Measure-PSComplexity, which still emits every record' {
        $md = New-MdPath
        $rows = @(Measure-PSComplexity -Path $script:mdSrc -MarkdownPath $md)
        $rows.Count | Should-Be 13
        $text = [System.IO.File]::ReadAllText($md)
        $text | Should-BeLikeString '## PSComplexity*Measured 13 unit(s) in 1 file(s)*### Most complex units (top 10)*'
    }

    It 'lists ten hotspots by default and as many as -MarkdownTop asks' {
        $md = New-MdPath
        Measure-PSComplexity -Path $script:mdSrc -MarkdownPath $md | Out-Null
        $text = [System.IO.File]::ReadAllText($md)
        $text | Should-BeLikeString '*| Get-N3 |*'
        $text | Should-NotBeLikeString '*| Get-N2 |*'
        Measure-PSComplexity -Path $script:mdSrc -MarkdownPath $md -MarkdownTop 11 | Out-Null
        [System.IO.File]::ReadAllText($md) | Should-BeLikeString '*| Get-N2 |*'
    }

    It 'takes a top of one, and refuses zero' {
        $md = New-MdPath
        Measure-PSComplexity -Path $script:mdSrc -MarkdownPath $md -MarkdownTop 1 | Out-Null
        [System.IO.File]::ReadAllText($md) | Should-BeLikeString '*top 1*'
        { Measure-PSComplexity -Path $script:mdSrc -MarkdownPath $md -MarkdownTop 0 } | Should-Throw
        { Test-PSComplexity -Path $script:mdSrc -NoConfig -MarkdownPath $md -MarkdownTop 0 } | Should-Throw
    }

    It 'lists ten hotspots by default from the gate too' {
        $md = New-MdPath
        Test-PSComplexity -Path $script:mdSrc -NoConfig -MarkdownPath $md | Should-BeTrue
        $text = [System.IO.File]::ReadAllText($md)
        $text | Should-BeLikeString '*top 10*| Get-N3 |*'
        $text | Should-NotBeLikeString '*| Get-N2 |*'
    }

    It 'is written by the gate with its verdict and every breach' {
        $md = New-MdPath
        Test-PSComplexity -Path $script:mdSrc -MaxCyclomatic 10 -NoConfig -MarkdownPath $md -MarkdownTop 1 3>$null | Should-BeFalse
        $text = [System.IO.File]::ReadAllText($md)
        $text | Should-BeLikeString '*Gate failed** -- 2 unit(s) over a ceiling*| Get-N11 |*| Get-N12 |*top 1*'
    }

    It 'compares with a previous report' {
        $report = Join-Path $script:mdDir "base-$([System.Guid]::NewGuid().ToString('N')).json"
        $other = Join-Path $script:mdDir 'other.ps1'
        Set-Content -LiteralPath $other -Value 'function Get-Other { 1 }' -Encoding utf8
        Measure-PSComplexity -Path $other -ReportPath $report | Out-Null
        Set-Content -LiteralPath $other -Value "function Get-Other { param(`$a) if (`$a) { 1 } }`nfunction Get-New { 1 }" -Encoding utf8
        $md = New-MdPath
        Test-PSComplexity -Path $other -NoConfig -MarkdownPath $md -CompareTo $report | Should-BeTrue
        $text = [System.IO.File]::ReadAllText($md)
        $text | Should-BeLikeString '*1 new, 1 worse, 0 better.*| Get-New |*| Get-Other |*1 -> 2*'
    }

    It 'refuses to compare with a report of changed files, from both commands (#235)' {
        $report = Join-Path $script:mdDir "part-$([System.Guid]::NewGuid().ToString('N')).json"
        $part = Join-Path $script:mdDir 'part.ps1'
        Set-Content -LiteralPath $part -Value 'function Get-Part { 1 }' -Encoding utf8
        Measure-PSComplexity -Path $part -ChangedFile $part -ReportPath $report 3>$null | Out-Null
        $refusal = 'Cannot compare with * it measured only changed files*'
        { Test-PSComplexity -Path $part -NoConfig -MarkdownPath (New-MdPath) -CompareTo $report } | Should-Throw -ExceptionMessage $refusal
        { Measure-PSComplexity -Path $part -MarkdownPath (New-MdPath) -CompareTo $report } | Should-Throw -ExceptionMessage $refusal
    }

    It 'takes no ceiling the report schema does not allow, and writes a valid report at the lowest (#234)' {
        $report = Join-Path $script:mdDir "low-$([System.Guid]::NewGuid().ToString('N')).json"
        { Test-PSComplexity -Path $script:mdSrc -NoConfig -MaxCyclomatic 0 } | Should-Throw -ExceptionMessage "*'MaxCyclomatic'*"
        { Test-PSComplexity -Path $script:mdSrc -NoConfig -MaxCognitive (-1) } | Should-Throw -ExceptionMessage "*'MaxCognitive'*"
        Test-PSComplexity -Path $script:mdSrc -NoConfig -MaxCyclomatic 1 -MaxCognitive 0 -ReportPath $report 3>$null | Should-BeFalse
        # As text: PowerShell 7.0 has no -SchemaFile.
        $schema = Get-Content -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'schemas/v1/report.schema.json') -Raw
        Get-Content -LiteralPath $report -Raw | Test-Json -Schema $schema | Should-BeTrue
    }

    It 'refuses -CompareTo or -MarkdownTop without -MarkdownPath, before measuring' {
        { Measure-PSComplexity -Path $script:mdSrc -MarkdownTop 3 } | Should-Throw -ExceptionMessage '*only apply with -MarkdownPath*'
        { Test-PSComplexity -Path $script:mdSrc -NoConfig -CompareTo 'x.json' } | Should-Throw -ExceptionMessage '*only apply with -MarkdownPath*'
    }

    It 'is not written by -UpdateBaseline, whose verdict is manufactured' {
        $md = New-MdPath
        $bl = Join-Path $script:mdDir "bl-$([System.Guid]::NewGuid().ToString('N')).json"
        Test-PSComplexity -Path $script:mdSrc -MaxCyclomatic 10 -NoConfig -BaselineFile $bl -UpdateBaseline -MarkdownPath $md | Should-BeTrue
        Test-Path -LiteralPath $md | Should-BeFalse
    }
}
