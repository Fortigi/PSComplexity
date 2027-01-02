# Which files a run is about, and the changes it should have read: the COVERING SUITE for src/Change.ps1.
#
# Cheap on purpose, as tests/Scan.Tests.ps1 is. Some tests here ask through Get-PSCxScan, because only a
# real walk has files that it did not reach.

BeforeAll {
    # The comparison a real run makes on this platform's usual file system. Tests about case
    # pass both values explicitly instead (#151).
    $script:PathCmp = $IsLinux ? [System.StringComparison]::Ordinal : [System.StringComparison]::OrdinalIgnoreCase
    # Every src file, found and not listed, so a new one cannot be missing here.
    $src = Join-Path (Split-Path -Parent $PSScriptRoot) 'src'
    foreach ($f in Get-ChildItem $src -Filter *.ps1 -Recurse) { . $f.FullName }

    $script:work = Join-Path ([System.IO.Path]::GetTempPath()) "cxchange-$([System.Guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path (Join-Path $script:work 'nested') -Force | Out-Null
    foreach ($f in 'flat.ps1', 'mod.psm1', 'nested/deep.ps1') {
        Set-Content -LiteralPath (Join-Path $script:work $f) -Value 'function Get-It { 1 }' -Encoding utf8
    }
}

AfterAll { Remove-Item $script:work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Get-PSCxChangeScope' {
    BeforeAll {
        function script:Scope {
            param([hashtable]$Bound)
            Push-Location $script:work
            try { return Get-PSCxChangeScope -Bound $Bound -Root $script:work -PathComparison $script:PathCmp }
            finally { Pop-Location }
        }
    }

    It 'restricts nothing when neither is given' {
        $s = Scope @{}
        $s.Set | Should-BeNull
        $s.Line | Should-BeNull
        $s.Diff | Should-BeNull
    }

    It 'gives -ChangedFile a set and no lines' {
        $s = Scope @{ ChangedFile = @('flat.ps1') }
        $s.Set.Contains('flat.ps1') | Should-BeTrue
        $s.Line | Should-BeNull
    }

    It 'gives -ChangedDiff a set, the lines and the diff' {
        $s = Scope @{ ChangedDiff = @('--- a/flat.ps1', '+++ b/flat.ps1', '@@ -1 +1 @@', '-1', '+2') }
        $s.Set.Contains('flat.ps1') | Should-BeTrue
        $s.Line['flat.ps1'][0].Start | Should-Be 1
        @($s.Diff.Keys) | Should-BeCollection @('flat.ps1')
    }

    It 'refuses an empty -ChangedFile' {
        { Scope @{ ChangedFile = @() } } | Should-Throw -ExceptionMessage '-ChangedFile was given no files*'
    }
}

Describe 'Assert-PSCxChangedFile' {
    # From the fixture directory, as a gate runs from the repository root: the list is resolved
    # against the current directory, which is the whole of #160.
    BeforeEach { Push-Location $script:work }
    AfterEach { Pop-Location }

    It 'accepts a list naming files that are there, however each is spelled' {
        # Trimmed, backslashed, and a non-PowerShell entry that is NOT there -- a deleted README
        # changes no answer, so only .ps1 and .psm1 entries are checked. And a blank line.
        Assert-PSCxChangedFile -ChangedFile @(' flat.ps1 ', 'nested\deep.ps1', 'mod.psm1', 'gone.md', '')
        # No exception is the assertion; Pester fails the test on one. Paired with the refusals
        # below, which is what stops a guard that refuses everything passing this file.
        $true | Should-BeTrue
    }

    It 'refuses a listed <Name> that is not there, naming it and the likely cause (#160)' -ForEach @(
        @{ Name = '.ps1'; File = 'gone.ps1' }
        @{ Name = '.psm1'; File = 'gone.psm1' }
        @{ Name = 'extension in another case'; File = 'gone.PS1' }
    ) {
        # Only the missing entry is named, not the one that is there beside it.
        { Assert-PSCxChangedFile -ChangedFile @('flat.ps1', $File) } |
            Should-Throw -ExceptionMessage "*names 1 PowerShell file(s) that do not exist from '*': $File. The list is resolved against the current directory*run from the root*--diff-filter=d*"
    }

    It 'refuses a missing file whose name git quoted, naming it as it is on disk' {
        # Quoted, the entry ends in .ps1" -- which is no PowerShell extension, so it was not checked.
        { Assert-PSCxChangedFile -ChangedFile @(' "gone\303\251.ps1" ') } |
            Should-Throw -ExceptionMessage "*names 1 PowerShell file(s)*: gone$([char]0xE9).ps1. The list*"
    }

    It 'refuses a list resolved from the wrong directory -- the case behind #160' {
        # git prints nested/deep.ps1 relative to the root. From inside nested/ that names nothing,
        # and the run used to measure 0 units and pass.
        Push-Location (Join-Path $script:work 'nested')
        try {
            { Assert-PSCxChangedFile -ChangedFile @('nested/deep.ps1') } |
                Should-Throw -ExceptionMessage '*that do not exist from*nested*: nested/deep.ps1.*'
        }
        finally { Pop-Location }
    }

    It 'refuses a listed directory that merely ends in .ps1' {
        # A directory cannot be the changed FILE the entry claims; measured as a path it would be
        # walked for its contents instead.
        New-Item -ItemType Directory -Path (Join-Path $script:work 'dir.ps1') -Force | Out-Null
        { Assert-PSCxChangedFile -ChangedFile @('dir.ps1') } | Should-Throw -ExceptionMessage '*: dir.ps1.*'
    }

    It 'refuses an empty list' {
        # An empty list restricts the run to nothing and reports a pass over zero units -- and it
        # is what a diff command prints when it fails, matches nothing, or runs against a shallow
        # clone whose base ref is missing.
        { Assert-PSCxChangedFile -ChangedFile @() } |
            Should-Throw -ExceptionMessage '*skip the gate rather than asking it to measure an empty set*'
    }

    It 'refuses a list of nothing but blanks' {
        # `git diff --name-only` piped through PowerShell can yield an empty trailing line, so a
        # "non-empty" list is not the same as a list naming a file.
        { Assert-PSCxChangedFile -ChangedFile @('', '   ') } |
            Should-Throw -ExceptionMessage '*empty set*'
    }
}

Describe 'Read-PSCxChangedDiff' {
    BeforeAll {
        function script:ReadDiff {
            param([hashtable]$Bound)
            Push-Location $script:work
            try { return Read-PSCxChangedDiff -Bound $Bound }
            finally { Pop-Location }
        }
    }

    It 'refuses -ChangedFile beside it' {
        { ReadDiff @{ ChangedDiff = @('--- a/flat.ps1', '+++ b/flat.ps1'); ChangedFile = @('flat.ps1') } } |
            Should-Throw -ExceptionMessage '-ChangedFile and -ChangedDiff cannot be combined*Pass one.'
    }

    It 'refuses a diff it cannot read, with the reason' {
        { ReadDiff @{ ChangedDiff = @() } } | Should-Throw -ExceptionMessage '-ChangedDiff was given an empty diff*'
    }

    It 'refuses PowerShell files that are not there, and not a missing README' {
        { ReadDiff @{ ChangedDiff = @('--- a/gone.ps1', '+++ b/gone.ps1', '--- a/gone.md', '+++ b/gone.md') } } |
            Should-Throw -ExceptionMessage "-ChangedDiff names 1 PowerShell file(s) that do not exist from*: gone.ps1. *run from the root."
        @((ReadDiff @{ ChangedDiff = @('--- a/flat.ps1', '+++ b/flat.ps1', '--- a/gone.md', '+++ b/gone.md') }).Keys) |
            Should-BeCollection @('flat.ps1', 'gone.md')
    }

    It 'takes a diff naming no PowerShell file' {
        @((ReadDiff @{ ChangedDiff = @('--- a/notes.md', '+++ b/notes.md', '@@ -1 +1 @@', '-a', '+b') }).Keys) | Should-BeCollection @('notes.md')
    }
}

Describe 'Get-PSCxMissingChangeFault' {
    It 'names every missing file, one apart from the next' {
        $a = "cxgone-$([guid]::NewGuid().ToString('N')).ps1"
        $b = "cxgone-$([guid]::NewGuid().ToString('N')).psm1"
        Get-PSCxMissingChangeFault -File @($a, 'notes.md', $b) -Parameter '-ChangedFile' |
            Should-BeLikeString "-ChangedFile names 2 PowerShell file(s) that do not exist from '*': $a, $b. The list is resolved*"
    }
}

Describe 'Get-PSCxChangedSet' {
    # Both sides of the filter have to be spelled the same way or it matches nothing and the run
    # reports a confident pass over zero units. A list arrives from git as repo-relative with
    # forward slashes; a record's File comes from Get-PSCxRelativePath.

    It 'treats every spelling of one path as the same entry' {
        $root = [System.IO.Path]::GetFullPath('/repo')
        $set = Get-PSCxChangedSet -PathComparison $script:PathCmp -Root $root -ChangedFile @(
            'src/A.ps1', './src/A.ps1', (Join-Path $root (Join-Path 'src' 'A.ps1')))
        $set.Count | Should-Be 1
        $set.Contains('src/A.ps1') | Should-BeTrue
    }

    It 'matches case by the run path comparison, both ways (#151)' {
        # On Linux a list naming SRC/A.PS1 names a different file from src/a.ps1.
        $root = [System.IO.Path]::GetFullPath('/repo')
        $exact = Get-PSCxChangedSet -PathComparison Ordinal -Root $root -ChangedFile @('SRC/A.PS1')
        $exact.Contains('src/a.ps1') | Should-BeFalse
        $exact.Contains('SRC/A.PS1') | Should-BeTrue
        (Get-PSCxChangedSet -PathComparison OrdinalIgnoreCase -Root $root -ChangedFile @('SRC/A.PS1')).Contains('src/a.ps1') |
            Should-BeTrue
    }

    It 'ignores blank entries, which a diff can emit as a trailing line' {
        $set = Get-PSCxChangedSet -PathComparison $script:PathCmp -Root ([System.IO.Path]::GetFullPath('/repo')) -ChangedFile @('src/A.ps1', '', '   ')
        $set.Count | Should-Be 1
    }

    It 'trims surrounding whitespace' {
        $set = Get-PSCxChangedSet -PathComparison $script:PathCmp -Root ([System.IO.Path]::GetFullPath('/repo')) -ChangedFile @("  src/A.ps1`t")
        $set.Contains('src/A.ps1') | Should-BeTrue
    }

    It 'reads a name git quoted, so the file it names is selected' {
        $set = Get-PSCxChangedSet -PathComparison $script:PathCmp -Root ([System.IO.Path]::GetFullPath('/repo')) -ChangedFile @(' "src/caf\303\251.ps1" ')
        $set.Contains("src/caf$([char]0xE9).ps1") | Should-BeTrue
    }

    It 'returns an empty SET, not a null, for a list of nothing but blanks' {
        # A HashSet is enumerable, so returning an empty one unrolls it to nothing and the caller
        # gets $null -- which then fails to bind several frames from the return that caused it.
        $set = Get-PSCxChangedSet -PathComparison $script:PathCmp -Root ([System.IO.Path]::GetFullPath('/repo')) -ChangedFile @('')
        ($null -ne $set) | Should-BeTrue
        $set.Count | Should-Be 0
    }
}

Describe 'Get-PSCxChangedLine' {
    It 'keys the hunks by File, pooling two spellings of one file' {
        $root = [System.IO.Path]::GetFullPath('/repo')
        $diff = [ordered]@{ 'src/a.ps1' = @([pscustomobject]@{ Start = 1; Count = 1 }); './src/a.ps1' = @([pscustomobject]@{ Start = 5; Count = 0 }) }
        $lines = Get-PSCxChangedLine -Diff $diff -Root $root -PathComparison $script:PathCmp
        @($lines.Keys) | Should-BeCollection @('src/a.ps1')
        @($lines['src/a.ps1'].Start) | Should-BeCollection @(1, 5)
    }

    It 'compares files as the run does' {
        $root = [System.IO.Path]::GetFullPath('/repo')
        $diff = [ordered]@{ 'src/a.ps1' = @([pscustomobject]@{ Start = 1; Count = 1 }) }
        (Get-PSCxChangedLine -Diff $diff -Root $root -PathComparison Ordinal).ContainsKey('SRC/A.PS1') | Should-BeFalse
        (Get-PSCxChangedLine -Diff $diff -Root $root -PathComparison OrdinalIgnoreCase).ContainsKey('SRC/A.PS1') | Should-BeTrue
    }
}

Describe 'excluding files by config (#164)' {

    BeforeAll {
        $script:exWork = [System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) "cxexcl-$([System.Guid]::NewGuid().ToString('N'))"))
        New-Item -ItemType Directory -Path (Join-Path $script:exWork 'gen'), (Join-Path $script:exWork 'src') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:exWork 'gen/b.ps1') -Value 'function Get-B { 1 }' -Encoding utf8
        Set-Content -LiteralPath (Join-Path $script:exWork 'gen/a.ps1') -Value 'function Get-A { 1 }' -Encoding utf8
        Set-Content -LiteralPath (Join-Path $script:exWork 'src/c.ps1') -Value 'function Get-C { 1 }' -Encoding utf8
        function script:Exclude {
            param([string[]]$Pattern, [string]$Base = $script:exWork)
            return [pscustomobject]@{
                Base    = $Base
                Pattern = $Pattern
                Regex   = [regex[]]@($Pattern | ForEach-Object { ConvertTo-PSCxGlobRegex -Pattern $_ -PathComparison $script:PathCmp })
            }
        }
        function script:NewExcluded { return , [System.Collections.Generic.List[string]]::new() }
        function script:Selected {
            param([string]$Relative, $Exclude, $ChangedSet, $Excluded = (NewExcluded))
            $file = Join-Path $script:exWork $Relative
            return Test-PSCxSelectedFile -File $file -Root $script:exWork -PathComparison $script:PathCmp `
                -ChangedSet $ChangedSet -Exclude $Exclude -Excluded $Excluded
        }
    }

    AfterAll { Remove-Item $script:exWork -Recurse -Force -ErrorAction SilentlyContinue }

    It 'selects every file with no list and no config' {
        Selected 'src/c.ps1' | Should-BeTrue
    }

    It 'drops a file the changed list does not name, without calling it excluded' {
        $excluded = NewExcluded
        $set = [System.Collections.Generic.HashSet[string]]::new([string[]]@('src/c.ps1'))
        Selected 'gen/a.ps1' -Exclude (Exclude 'gen') -ChangedSet $set -Excluded $excluded | Should-BeFalse
        $excluded.Count | Should-Be 0
        Selected 'src/c.ps1' -Exclude (Exclude 'gen') -ChangedSet $set | Should-BeTrue
    }

    It 'drops a file any pattern matches, recording it as a record names a File' {
        $excluded = NewExcluded
        Selected 'gen/a.ps1' -Exclude (Exclude 'nothing', 'gen') -Excluded $excluded | Should-BeFalse
        $excluded | Should-BeCollection @('gen/a.ps1')
        Selected 'src/c.ps1' -Exclude (Exclude 'nothing', 'gen') | Should-BeTrue
    }

    It 'matches against the config directory, not the working root' {
        $excluded = NewExcluded
        Selected 'gen/a.ps1' -Exclude (Exclude 'a.ps1' -Base (Join-Path $script:exWork 'gen')) -Excluded $excluded | Should-BeFalse
        $excluded | Should-BeCollection @('gen/a.ps1')
    }

    It 'never excludes a file outside the config directory, even with a pattern matching everything' {
        Selected 'src/c.ps1' -Exclude (Exclude '**' -Base (Join-Path $script:exWork 'gen')) | Should-BeTrue
    }
}

Describe 'a changed file under a given path that was not read (#240)' {
    BeforeAll {
        $script:unread = [System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) "cxunread-$([System.Guid]::NewGuid().ToString('N'))"))
        foreach ($f in 'src/top.ps1', 'src/sub/b.ps1', 'src/sub/a.psm1', 'src/sub/data.psd1', 'src/sub/deep/c.ps1', 'src2/d.ps1', 'src/.hid/e.ps1') {
            $file = Join-Path $script:unread $f
            New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force | Out-Null
            Set-Content -LiteralPath $file -Value 'function Get-It { 1 }' -Encoding utf8
        }
        function script:Unread {
            param([string[]]$Path, [string[]]$Changed, $Exclude, [switch]$Recurse)
            Push-Location $script:unread
            try { return , [string[]]@((Get-PSCxScan -Path $Path -ChangedFile $Changed -Exclude $Exclude -Recurse:$Recurse).UnreadChange | ForEach-Object File) }
            finally { Pop-Location }
        }
        function script:ExcludeSub {
            param([string]$Pattern)
            return [pscustomobject]@{ Base = $script:unread; Pattern = @($Pattern)
                Regex = [regex[]]@(ConvertTo-PSCxGlobRegex -Pattern $Pattern -PathComparison $script:PathCmp) }
        }
    }

    AfterAll { Remove-Item $script:unread -Recurse -Force -ErrorAction SilentlyContinue }

    It 'lists every one of them, sorted, and not the file that was read' {
        $unread = Unread './src' 'src/top.ps1', 'src/sub/deep/c.ps1', 'src/sub/b.ps1', 'src/sub/a.psm1'
        $unread -join '|' | Should-Be 'src/sub/a.psm1|src/sub/b.ps1|src/sub/deep/c.ps1'
    }

    It 'lists nothing when -Recurse reads them' {
        $unread = Unread './src' 'src/top.ps1', 'src/sub/b.ps1', 'src/sub/deep/c.ps1' -Recurse
        $unread -is [array] | Should-BeTrue
        $unread.Count | Should-Be 0
    }

    It 'looks for links only when a change was missed, because that walks the directories again' {
        Mock Get-PSCxReachableDirectory { }
        (Unread './src' 'src/top.ps1').Count | Should-Be 0
        Should-NotInvoke Get-PSCxReachableDirectory
        [void](Unread './src' 'src/top.ps1', 'src/sub/b.ps1')
        Should-Invoke Get-PSCxReachableDirectory -Times 1 -Exactly
    }

    It 'lists nothing for a whole-tree run' {
        $scan = Get-PSCxScan -Path @(Join-Path $script:unread 'src')
        $scan.UnreadChange -is [array] | Should-BeTrue
        $scan.UnreadChange.Count | Should-Be 0
    }

    It 'leaves out a changed file that is not PowerShell, or lies outside every path' {
        # src2 begins with the name of the given directory and is not under it.
        (Unread './src' 'src/sub/data.psd1', 'src2/d.ps1', 'src/sub/b.ps1') -join '|' | Should-Be 'src/sub/b.ps1'
    }

    It 'leaves out a file another given path read, and lists one under any of them' {
        (Unread './src2', './src', './src/sub' 'src/sub/b.ps1', 'src/sub/deep/c.ps1') -join '|' | Should-Be 'src/sub/deep/c.ps1'
    }

    It 'leaves out what the config excludes, without recording it as excluded' {
        (Unread './src' 'src/sub/b.ps1', 'src/sub/deep/c.ps1' -Exclude (ExcludeSub 'src/sub/deep')) -join '|' | Should-Be 'src/sub/b.ps1'
        Push-Location $script:unread
        try { $scan = Get-PSCxScan -Path './src' -ChangedFile 'src/sub/b.ps1' -Exclude (ExcludeSub 'src/sub') }
        finally { Pop-Location }
        $scan.UnreadChange.Count | Should-Be 0
        $scan.Scope.Excluded.Count | Should-Be 0
    }

    It 'never lists a file that was read, written as <Spelling>' -ForEach @(
        @{ Spelling = './src/{0}' }
        @{ Spelling = 'src/sub/../{0}' }
        @{ Spelling = 'src//{0}' }
        @{ Spelling = '"src/{0}"' }
        @{ Spelling = 'FULL/src/{0}' }
    ) {
        $written = $Spelling.Replace('FULL', $script:unread)
        # The unread file beside it, so an answer of nothing at all does not pass.
        (Unread './src/' ($written -f 'top.ps1'), ($written -f 'sub/b.ps1')) -join '|' | Should-Be 'src/sub/b.ps1'
    }

    It 'reads a wildcard as the directories it matches, and one that matches only files as none' {
        (Unread './sr?' 'src/sub/b.ps1', 'src2/d.ps1') -join '|' | Should-Be 'src/sub/b.ps1'
        (Unread './src/*.ps1' 'src/top.ps1', 'src/sub/b.ps1').Count | Should-Be 0
        (Unread './src/top.ps1' 'src/top.ps1', 'src/sub/b.ps1').Count | Should-Be 0
    }

    It 'lists a file in a hidden directory' {
        # Read on every platform with -Recurse, so left unread it is missed like any other.
        (Unread './src' 'src/.hid/e.ps1') -join '|' | Should-Be 'src/.hid/e.ps1'
    }

    It 'applies to a diff as it does to a list' {
        Push-Location $script:unread
        try {
            $diff = (Get-PSCxUnifiedDiff -Text @('--- a/src/sub/b.ps1', '+++ b/src/sub/b.ps1', '@@ -1 +1 @@')).Files
            $scan = Get-PSCxScan -Path './src' -ChangedDiff $diff
        }
        finally { Pop-Location }
        $scan.UnreadChange.File -join '|' | Should-Be 'src/sub/b.ps1'
    }

    It 'gives no directory for a file or a path that is not there, and no error, beside one that is' {
        # Stop, so an error about the missing path fails the test: the scan reports that path itself.
        $paths = (Join-Path $script:unread 'nope'), (Join-Path $script:unread 'src/top.ps1'), (Join-Path $script:unread 'src2')
        @(Get-PSCxPathDirectory -Path $paths -ErrorAction Stop) -join '|' | Should-Be (Join-Path $script:unread 'src2')
    }

    It 'takes a directory with brackets in its name literally' {
        # As a wildcard, my[1]proj names my1proj.
        $dir = Join-Path $script:unread 'my[1]proj'
        New-Item -ItemType Directory -Path $dir, (Join-Path $script:unread 'my1proj') -Force | Out-Null
        @(Get-PSCxPathDirectory -Path $dir) -join '|' | Should-Be $dir
    }

    It 'gives a hidden directory, by its name and beside one that a wildcard matches' {
        # A name with a dot is hidden by itself on Linux only.
        $root = Join-Path $script:unread 'hid'
        $hidden, $seen = (Join-Path $root '.xhid'), (Join-Path $root 'hid')
        New-Item -ItemType Directory -Path $hidden, $seen -Force | Out-Null
        if ($IsWindows) { (Get-Item -LiteralPath $hidden -Force).Attributes += 'Hidden' }
        @(Get-PSCxPathDirectory -Path $hidden) -join '|' | Should-Be $hidden
        @(Get-PSCxPathDirectory -Path (Join-Path $root '*hid')) | Sort-Object | Should-BeCollection (@($hidden, $seen) | Sort-Object)
    }
}

Describe 'a change named by another path than the gate uses (#244)' {
    BeforeAll {
        $script:alias = [System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) "cxalias-$([System.Guid]::NewGuid().ToString('N'))"))
        foreach ($f in 'src/a.ps1', 'src/sub/b.ps1', 'elsewhere/x.ps1', 'elsewhere/n.txt', 'far/f.ps1', 'apart/p.ps1') {
            $file = Join-Path $script:alias $f
            New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force | Out-Null
            Set-Content -LiteralPath $file -Value 'function Get-It { 1 }' -Encoding utf8
        }
        $script:linkType = $IsWindows ? 'Junction' : 'SymbolicLink'
        # far/back leads back to src, so the links go round.
        foreach ($l in @('lnk', 'src'), @('src/link', 'elsewhere'), @('src/second', 'elsewhere'), @('elsewhere/tofar', 'far'), @('far/back', 'src')) {
            New-Item -ItemType $script:linkType -Path (Join-Path $script:alias $l[0]) -Target (Join-Path $script:alias $l[1]) | Out-Null
        }
        function script:AliasScan {
            param([string[]]$Path, [string[]]$Changed, $Exclude, [string]$From = '.', [switch]$Recurse)
            Push-Location (Join-Path $script:alias $From)
            try { return Get-PSCxScan -Path $Path -ChangedFile $Changed -Exclude $Exclude -Recurse:$Recurse }
            finally { Pop-Location }
        }
        function script:ExcludeAlias {
            param([string[]]$Pattern)
            return [pscustomobject]@{ Base = $script:alias; Pattern = $Pattern
                Regex = [regex[]]@($Pattern | ForEach-Object { ConvertTo-PSCxGlobRegex -Pattern $_ -PathComparison $script:PathCmp }) }
        }
    }

    AfterAll { Remove-Item $script:alias -Recurse -Force -ErrorAction SilentlyContinue }

    It 'measures a file reached through a link, given by its real name, and keeps the name of the path' {
        $scan = AliasScan './lnk' 'src/a.ps1', 'src/sub/b.ps1' -Recurse
        @($scan.Units.File | Select-Object -Unique) | Should-BeCollection @('lnk/a.ps1', 'lnk/sub/b.ps1')
        $scan.UnreadChange.Count | Should-Be 0
    }

    It 'measures a file given through a link that the path does not use' {
        $scan = AliasScan './src' 'lnk/a.ps1'
        @($scan.Units.File | Select-Object -Unique) | Should-BeCollection @('src/a.ps1')
        $scan.Scope.ChangedFile | Should-BeCollection @('src/a.ps1')
    }

    It 'measures from a directory that is itself a link' {
        $scan = AliasScan '.' 'a.ps1' -From 'lnk'
        @($scan.Units.File | Select-Object -Unique) | Should-BeCollection @('a.ps1')
        # Unread is still seen from there, and so is what the config excludes.
        (AliasScan '.' 'sub/b.ps1' -From 'lnk').UnreadChange.File -join '|' | Should-Be 'sub/b.ps1'
    }

    It 'gives the hunks of a diff to a file reached through a link' {
        Push-Location $script:alias
        try {
            $diff = (Get-PSCxUnifiedDiff -Text @('--- a/src/a.ps1', '+++ b/src/a.ps1', '@@ -1 +1 @@')).Files
            $scan = Get-PSCxScan -Path './lnk' -ChangedDiff $diff
        }
        finally { Pop-Location }
        @($scan.Units.Unit) | Should-BeCollection @('Get-It')
    }

    It 'lists a file behind a link inside the path, by its real name and through the link' -ForEach @(
        @{ Recurse = $true }, @{ Recurse = $false }
    ) {
        $unread = (AliasScan './src' 'elsewhere/x.ps1', 'apart/p.ps1' -Recurse:$Recurse).UnreadChange
        $unread.File -join '|' | Should-Be 'elsewhere/x.ps1 (reached as src/link/x.ps1)'
        $unread[0].Certain | Should-BeTrue
        (AliasScan './src' 'src/link/x.ps1' -Recurse:$Recurse).UnreadChange.File -join '|' | Should-Be 'elsewhere/x.ps1 (reached as src/link/x.ps1)'
    }

    It 'finds a link deep in the path, and a hidden one' {
        $root = Join-Path $script:alias 'nest'
        $deep, $hidden = (Join-Path $root 'one/two/lnk'), (Join-Path $root '.lnk')
        New-Item -ItemType Directory -Path (Join-Path $root 'one/two') -Force | Out-Null
        foreach ($l in $deep, $hidden) { New-Item -ItemType $script:linkType -Path $l -Target (Join-Path $script:alias 'apart') | Out-Null }
        if ($IsWindows) { (Get-Item -LiteralPath $hidden -Force).Attributes += 'Hidden' }
        $known = [System.Collections.Generic.Dictionary[string, object]]::new()
        @((Get-PSCxReachableDirectory -Directory $root -Known $known).Named) | Should-BeCollection @($root, $hidden, $deep) -IgnoreOrder
    }

    It 'follows a link behind a link, and stops where the links go round' {
        (AliasScan './src' 'far/f.ps1' -Recurse).UnreadChange.File -join '|' | Should-Be 'far/f.ps1 (reached as src/link/tofar/f.ps1)'
    }

    It 'lists nothing once the directory behind the link is given too' {
        (AliasScan './src', './elsewhere' 'elsewhere/x.ps1' -Recurse).UnreadChange.Count | Should-Be 0
    }

    It 'leaves out what the config excludes, by its own name or under every name it has there' {
        (AliasScan './src' 'elsewhere/x.ps1', 'src/sub/b.ps1' -Exclude (ExcludeAlias 'elsewhere')).UnreadChange.File -join '|' | Should-Be 'src/sub/b.ps1'
        (AliasScan './src' 'elsewhere/x.ps1', 'src/sub/b.ps1' -Exclude (ExcludeAlias 'src/link')).UnreadChange.File -join '|' |
            Should-Be 'elsewhere/x.ps1 (reached as src/second/x.ps1)|src/sub/b.ps1'
        (AliasScan './src' 'elsewhere/x.ps1', 'src/sub/b.ps1' -Exclude (ExcludeAlias 'src/link', 'src/second')).UnreadChange.File -join '|' | Should-Be 'src/sub/b.ps1'
    }

    It 'lists a file on another drive or share as one it cannot be certain of' {
        # One root here, so the answer about two of them is mocked. The names given are what is asked.
        Mock Test-PSCxMaybeSameVolume { $Root -and $Root -eq $Other }
        $unread = (AliasScan './src/a.ps1' 'src/a.ps1', 'apart/p.ps1').UnreadChange
        $unread.File -join '|' | Should-Be 'apart/p.ps1'
        $unread[0].Certain | Should-BeFalse
        # Under a path given, it is certain, and excluded, it is nobody's concern.
        (AliasScan './src' 'src/sub/b.ps1').UnreadChange[0].Certain | Should-BeTrue
        (AliasScan './src' 'apart/p.ps1' -Exclude (ExcludeAlias 'apart')).UnreadChange.Count | Should-Be 0
        (AliasScan './src' 'elsewhere/n.txt').UnreadChange.Count | Should-Be 0
    }
}

Describe 'Get-PSCxUnreadChangeFault' {
    BeforeAll {
        function script:Missing { param([string[]]$File, [bool]$Certain = $true)
            return @($File | ForEach-Object { [pscustomobject]@{ File = $_; Certain = $Certain } })
        }
    }

    It 'is silent when every changed file was read' {
        Get-PSCxUnreadChangeFault -Change @() | Should-BeNull
    }

    It 'names every file and the way out' {
        Get-PSCxUnreadChangeFault -Change (Missing 'src/sub/a.ps1', 'src/sub/b.ps1') |
            Should-Be ('Refusing to vouch for 2 changed PowerShell file(s) under the path(s) given that were not read: ' +
                'src/sub/a.ps1, src/sub/b.ps1. Add -Recurse, which reads subdirectories too, though not through a link ' +
                'to a directory: give that directory as a path of its own. To leave them out on purpose, exclude them in ' +
                'a .pscomplexity.json in a folder above them, or take them out of the list of changes.')
    }

    It 'does not advise -Recurse to a run that used it' {
        Get-PSCxUnreadChangeFault -Change (Missing 'src/link/a.ps1') -Recurse |
            Should-Be ('Refusing to vouch for 1 changed PowerShell file(s) under the path(s) given that were not read: ' +
                'src/link/a.ps1. Subdirectories were read, but not through a link to a directory: give that directory ' +
                'as a path of its own. To leave them out on purpose, exclude them in a .pscomplexity.json in a folder ' +
                'above them, or take them out of the list of changes.')
    }

    It 'says it cannot tell for a file on another drive or share, after the ones it is certain of' {
        Get-PSCxUnreadChangeFault -Change (Missing 'C:/r/a.ps1', 'C:/r/b.ps1' $false) |
            Should-Be ('Refusing to vouch for 2 changed PowerShell file(s) on another drive or network share than the ' +
                'path(s) given: C:/r/a.ps1, C:/r/b.ps1. They were not read, and one folder can be reached as both, so this ' +
                'run cannot tell whether they belong to it. Write the path(s) and the changed files from the same drive or ' +
                'share, or take these files out of the list of changes.')
        Get-PSCxUnreadChangeFault -Change (@(Missing 'C:/r/a.ps1' $false) + @(Missing 'src/b.ps1')) |
            Should-BeLikeString 'Refusing to vouch for 1 changed*not read: src/b.ps1. Add*'
    }
}
