# What a file is called, whoever wrote its name.
#
# The COVERING SUITE for src/Path.ps1. Cheap: small trees under one GUID-named temp directory, and
# nothing is measured. That the gate then reads the right file is tests/Scan.Tests.ps1, and that a
# whole run does is tests/Measure.Tests.ps1.
#
# Windows and Linux can each build only half of these trees, so what the other platform's file system
# would answer is passed in or mocked. The self-mutation gate runs on Linux.

BeforeAll {
    # The comparison a real run makes on this platform's usual file system. Tests about case
    # pass both values explicitly instead (#151).
    $script:PathCmp = $IsLinux ? [System.StringComparison]::Ordinal : [System.StringComparison]::OrdinalIgnoreCase
    $src = Join-Path (Split-Path -Parent $PSScriptRoot) 'src'
    foreach ($f in Get-ChildItem $src -Filter *.ps1) { . $f.FullName }

    $script:work = [System.IO.Path]::GetFullPath((Join-Path ([System.IO.Path]::GetTempPath()) "cxpath-$([System.Guid]::NewGuid().ToString('N'))"))
    New-Item -ItemType Directory -Path $script:work -Force | Out-Null

    function script:NewDir {
        param([string]$Relative)
        $p = Join-Path $script:work $Relative
        New-Item -ItemType Directory -Path $p -Force | Out-Null
        return $p
    }
    function script:NewTree {
        # A fresh directory holding the files named, each by a path with forward slashes.
        param([string[]]$File)
        $root = NewDir "tree-$([System.Guid]::NewGuid().ToString('N'))"
        foreach ($f in $File) {
            $full = [System.IO.Path]::Combine($root, $f)
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($full))
            [System.IO.File]::WriteAllText($full, 'function Get-It { 1 }')
        }
        return $root
    }
    function script:NewRepo {
        # A fresh repository under the work directory, with .git as a directory or as a file.
        param([switch]$GitFile)
        $repo = NewDir "repo-$([System.Guid]::NewGuid().ToString('N'))"
        if ($GitFile) { Set-Content -LiteralPath (Join-Path $repo '.git') -Value 'gitdir: elsewhere' }
        else { New-Item -ItemType Directory -Path (Join-Path $repo '.git') | Out-Null }
        return $repo
    }
    function script:LinkTo {
        # A link to a directory. A junction on Windows, which needs no rights a symbolic link does.
        param([string]$Path, [string]$Target)
        New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') -Path $Path -Target $Target | Out-Null
    }
    function script:NewKnown { return , [System.Collections.Generic.Dictionary[string, object]]::new() }
    function script:Slashed { param([string]$Path) return $Path.Replace([System.IO.Path]::DirectorySeparatorChar, '/') }
}

AfterAll { Remove-Item $script:work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'where the caller stands (#171)' {
    It 'reads the working root as a file-system path from a qualified location' {
        Push-Location -LiteralPath "Microsoft.PowerShell.Core\FileSystem::$script:work"
        try { Get-PSCxWorkingRoot | Should-Be $script:work }
        finally { Pop-Location }
    }
}

Describe 'the repository root' {

    It 'is the nearest directory holding .git, as a directory or as a file' {
        foreach ($repo in (NewRepo), (NewRepo -GitFile)) {
            $deep = Join-Path $repo 'a/b'
            New-Item -ItemType Directory -Path $deep -Force | Out-Null
            Get-PSCxRepositoryRoot -Directory $deep | Should-Be $repo
            Get-PSCxRepositoryRoot -Directory $repo | Should-Be $repo
        }
    }

    It 'is nothing outside a repository, and for no directory at all' {
        Get-PSCxRepositoryRoot -Directory (NewDir 'norepo/x') | Should-BeNull
        Get-PSCxRepositoryRoot -Directory '' | Should-BeNull
    }
}

Describe 'Get-PSCxDirectoryAbove' {
    It 'goes up to the repository root and no further' {
        $repo = NewRepo
        $deep = Join-Path $repo 'a/b'
        New-Item -ItemType Directory -Path $deep -Force | Out-Null
        @(Get-PSCxDirectoryAbove -Directory ([System.IO.Path]::GetFullPath($deep))) |
            Should-BeCollection @([System.IO.Path]::GetFullPath($deep), (Join-Path $repo 'a'), $repo)
        @(Get-PSCxDirectoryAbove -Directory $repo) | Should-BeCollection @($repo)
    }

    It 'is only the directory itself outside a repository' {
        $dir = NewDir 'plain/x'
        @(Get-PSCxDirectoryAbove -Directory $dir) | Should-BeCollection @($dir)
    }
}

Describe 'Get-PSCxFullPath' {
    It 'reads a relative path from Root and keeps a full one' {
        $root = [System.IO.Path]::GetFullPath('/repo')
        Get-PSCxFullPath -Path './src/../a.ps1' -Root $root | Should-Be (Join-Path $root 'a.ps1')
        $full = [System.IO.Path]::GetFullPath('/elsewhere/a.ps1')
        Get-PSCxFullPath -Path $full -Root $root | Should-Be $full
    }
}

Describe 'Get-PSCxRelativePath' {
    It 'renders a path under the root relative, with forward slashes' {
        $root = [System.IO.Path]::GetFullPath('/repo')
        $file = Join-Path $root (Join-Path 'src' 'A.ps1')
        Get-PSCxRelativePath -PathComparison $script:PathCmp -Path $file -Root $root | Should-Be 'src/A.ps1'
    }

    It 'decides what is under the root by the run path comparison, both ways (#151)' {
        # On a case-sensitive file system /REPO is not /repo, so a file there is outside the root
        # and keeps its full path. Ignoring case it is the same directory, the file is relative
        # to it, and a config spelling the root in another case does not name one file twice.
        $root = [System.IO.Path]::GetFullPath('/repo')
        $file = Join-Path ([System.IO.Path]::GetFullPath('/REPO')) 'A.ps1'
        Get-PSCxRelativePath -PathComparison Ordinal -Path $file -Root $root |
            Should-BeString $file.Replace([System.IO.Path]::DirectorySeparatorChar, '/') -CaseSensitive
        Get-PSCxRelativePath -PathComparison OrdinalIgnoreCase -Path $file -Root $root | Should-BeString 'A.ps1' -CaseSensitive
    }

    It 'resolves a RELATIVE path against Root, not the working directory' {
        # GetFullPath alone silently uses the CWD, so the function only gave the right answer
        # while its caller happened to pass an absolute path AND a Root equal to the CWD -- two
        # conditions that both had to hold and neither of which was stated.
        Get-PSCxRelativePath -PathComparison $script:PathCmp -Path 'src/A.ps1' -Root ([System.IO.Path]::GetFullPath('/repo')) |
            Should-Be 'src/A.ps1'
    }

    It 'keeps the FULL path for a file outside the root' {
        # A ../../ chain says less than the absolute path does and is no more portable, so
        # pretending would only hide where the file came from.
        $out = Get-PSCxRelativePath -PathComparison $script:PathCmp -Path ([System.IO.Path]::GetFullPath('/elsewhere/B.ps1')) `
            -Root ([System.IO.Path]::GetFullPath('/repo'))
        $out | Should-BeLikeString '*elsewhere/B.ps1'
        $out | Should-NotBeLikeString '..*'
    }

    It 'treats a root with and without a trailing separator alike' {
        $root = [System.IO.Path]::GetFullPath('/repo')
        $sep = [System.IO.Path]::DirectorySeparatorChar
        $file = Join-Path $root (Join-Path 'src' 'A.ps1')
        (Get-PSCxRelativePath -PathComparison $script:PathCmp -Path $file -Root $root) |
            Should-Be (Get-PSCxRelativePath -PathComparison $script:PathCmp -Path $file -Root ($root + $sep))
    }

    It 'separates every level with a forward slash' {
        # Asserted as the exact string it should be, on BOTH platforms.
        #
        # Written as "contains no DirectorySeparatorChar" this passed on Windows and failed on
        # Linux, where that character IS '/' and the correct answer is full of them. The claim it
        # was reaching for -- that the code replaces the PLATFORM separator rather than a literal
        # backslash -- is a no-op on Linux and therefore not observable there at all, which
        # CLAUDE.md already records as the reason a hard-coded backslash once survived every
        # mutant while looking tested. An exact expectation says the observable half on both.
        $root = [System.IO.Path]::GetFullPath('/repo')
        $file = Join-Path $root (Join-Path 'a' (Join-Path 'b' 'C.ps1'))
        Get-PSCxRelativePath -PathComparison $script:PathCmp -Path $file -Root $root | Should-Be 'a/b/C.ps1'
    }
}

Describe 'ConvertFrom-PSCxGitPath' {
    # The names are built from code points, because this file is ASCII only.
    It 'reads <Path> as the name on disk' -ForEach @(
        @{ Path = '"src/caf\303\251.ps1"'; Expected = "src/caf$([char]0xE9).ps1" }
        # One character of four bytes, and a digit after it that is no part of the escape.
        @{ Path = '"\360\237\230\2001.ps1"'; Expected = "$([char]::ConvertFromUtf32(0x1F600))1.ps1" }
        # An escaped backslash followed by digits is not an octal escape.
        @{ Path = '"a\\303.ps1"'; Expected = 'a\303.ps1' }
        @{ Path = '"a\tb\"c.ps1"'; Expected = "a`tb`"c.ps1" }
        # With core.quotepath off, git still quotes for the double quote and writes the letter itself.
        @{ Path = "`"caf$([char]0xE9)\`".ps1`""; Expected = "caf$([char]0xE9)`".ps1" }
        # Not escapes git writes: a Windows path that a caller put in quotes.
        @{ Path = '"C:\Users\Test.ps1"'; Expected = 'C:\Users\Test.ps1' }
        @{ Path = '""'; Expected = '' }
    ) {
        ConvertFrom-PSCxGitPath -Path $Path | Should-Be $Expected
    }

    It 'leaves <Path> alone, which git did not quote' -ForEach @(
        @{ Path = 'src/a.ps1' }
        @{ Path = 'src\303.ps1' }
        @{ Path = '"\303\251.ps1' }
        @{ Path = '\303\251.ps1"' }
        @{ Path = '"' }
        @{ Path = '' }
    ) {
        ConvertFrom-PSCxGitPath -Path $Path | Should-Be $Path
    }
}

Describe 'a file name as somebody wrote it' {
    BeforeAll {
        $script:tree = NewTree 'src/a.ps1', 'src/test.ps1', ' lead.ps1', 'lead.ps1', "src/caf$([char]0xE9).ps1"
        function script:Written {
            param([string]$Path, [string]$Root = $script:tree)
            return Get-PSCxRecordName -Path $Path -Base $Root -Root $Root -PathComparison $script:PathCmp
        }
    }

    It 'reads <Written> as <Name>' -ForEach @(
        @{ Written = 'src/a.ps1'; Name = 'src/a.ps1' }
        @{ Written = './src/a.ps1'; Name = 'src/a.ps1' }
        @{ Written = 'src\a.ps1'; Name = 'src/a.ps1' }
        @{ Written = '.\src\a.ps1'; Name = 'src/a.ps1' }
        @{ Written = 'src//sub/../a.ps1'; Name = 'src/a.ps1' }
        @{ Written = "  src/a.ps1`t"; Name = 'src/a.ps1' }
        @{ Written = "src/a.ps1`r"; Name = 'src/a.ps1' }
        @{ Written = 'src/a.ps1/'; Name = 'src/a.ps1' }
        @{ Written = 'src\a.ps1\'; Name = 'src/a.ps1' }
        @{ Written = '"src/a.ps1"'; Name = 'src/a.ps1' }
        @{ Written = 'src/gone.ps1'; Name = 'src/gone.ps1' }
        @{ Written = ' src\gone.ps1 '; Name = 'src/gone.ps1' }
        @{ Written = 'src\gone.ps1\'; Name = 'src/gone.ps1' }
        @{ Written = ''; Name = '' }
    ) {
        Written $Written | Should-Be $Name
    }

    It 'reads a full path, with either separator' {
        Written (Join-Path $script:tree 'src/a.ps1') | Should-Be 'src/a.ps1'
        Written (Slashed (Join-Path $script:tree 'src/a.ps1')) | Should-Be 'src/a.ps1'
    }

    It 'keeps a quoted Windows path that git would read as an escape (#236)' {
        # To git \a is a bell and \t a tab. The file on disk says it was a folder.
        Written '"src\a.ps1"' | Should-Be 'src/a.ps1'
        Written ' "src\test.ps1" ' | Should-Be 'src/test.ps1'
    }

    It 'reads a name git quoted, there or not' {
        Written '"src/caf\303\251.ps1"' | Should-Be "src/caf$([char]0xE9).ps1"
        Written '"src/gon\303\251.ps1"' | Should-Be "src/gon$([char]0xE9).ps1"
    }

    It 'keeps a space that is part of the name, and drops one that is not (#237)' {
        # Both files are there, so trimming first would name the wrong one.
        Written ' lead.ps1' | Should-Be ' lead.ps1'
        Written " lead.ps1`r`n" | Should-Be ' lead.ps1'
        Written '  lead.ps1' | Should-Be 'lead.ps1'
    }

    It 'takes a backslash as part of the name where a file is called that' -Skip:$IsWindows {
        $root = NewTree 'src/a.ps1', 'src\a.ps1'
        Written 'src\a.ps1' $root | Should-Be 'src\a.ps1'
        Written 'src/a.ps1' $root | Should-Be 'src/a.ps1'
    }

    It 'names a file from another directory than it was written in' {
        $src = Join-Path $script:tree 'src'
        Get-PSCxRecordName -Path 'src/a.ps1' -Base $script:tree -Root $src -PathComparison $script:PathCmp | Should-Be 'a.ps1'
        Get-PSCxRecordName -Path 'lead.ps1' -Base $script:tree -Root $src -PathComparison $script:PathCmp |
            Should-Be (Slashed (Join-Path $script:tree 'lead.ps1'))
    }
}

Describe 'the directory a list of names was written against (#231)' {
    BeforeAll {
        $script:repo = NewRepo
        foreach ($f in 'src/a.ps1', 'pkg/src/b.ps1', 'ci/x.txt') {
            $full = Join-Path $script:repo $f
            New-Item -ItemType Directory -Path (Split-Path -Parent $full) -Force | Out-Null
            Set-Content -LiteralPath $full -Value '1'
        }
        function script:Base { param([string[]]$Name, [string]$Start, [string]$From = '.')
            $from = [System.IO.Path]::GetFullPath($From, $script:repo)
            return Get-PSCxNameBase -Name $Name -Start ([System.IO.Path]::GetFullPath($Start, $script:repo)) -Root $from
        }
    }

    It 'is the working directory when any of the files is there' {
        Base 'src/gone.ps1', 'src/a.ps1' 'ci' | Should-Be $script:repo
        # Also when they are under Start too: a file used where it was written keeps its meaning.
        Set-Content -LiteralPath (Join-Path $script:repo 'pkg/src/a.ps1') -Value '1'
        try { Base 'src/a.ps1' 'pkg' | Should-Be $script:repo }
        finally { Remove-Item -LiteralPath (Join-Path $script:repo 'pkg/src/a.ps1') }
    }

    It 'is found from Start upward, seen from <From>' -ForEach @(
        @{ From = 'src'; Start = 'ci' }
        @{ From = 'src'; Start = '.' }
        @{ From = 'pkg/src'; Start = 'pkg/src' }
    ) {
        Base 'src/a.ps1' $Start $From | Should-Be $script:repo
    }

    It 'is a package in a subfolder that keeps its own list' {
        Base 'src/b.ps1' 'pkg' | Should-Be (Join-Path $script:repo 'pkg')
    }

    It 'is nothing when none of the files is there, or no name says' {
        Base 'src/gone.ps1' 'ci' | Should-BeNull
        Base @() 'ci' | Should-BeNull
        Base '' 'ci' | Should-BeNull
        # A full path is there from everywhere.
        Base (Join-Path $script:repo 'src/a.ps1') 'ci' | Should-BeNull
    }

    It 'takes a file, not a directory of that name' {
        Base 'src' 'ci' | Should-BeNull
    }
}

Describe 'Resolve-PSCxEntryFile' {
    BeforeAll {
        $script:entryRoot = NewTree 'src/a.ps1', 'src/b.ps1'
        function script:EntryOf { param([string[]]$File) return @($File | ForEach-Object { [pscustomobject]@{ file = $_; unit = 'U' } }) }
    }

    It 'renames every entry to the form of this run and says where the names were from' {
        $entry = EntryOf './src/a.ps1', 'src\b.ps1', 'src/gone.ps1'
        Resolve-PSCxEntryFile -Entry $entry -Start $script:entryRoot -Root (Join-Path $script:entryRoot 'src') -PathComparison $script:PathCmp |
            Should-Be $script:entryRoot
        $entry.file -join '|' | Should-Be "a.ps1|b.ps1|gone.ps1"
        $entry.unit -join '|' | Should-Be 'U|U|U'
    }

    It 'reads them from Root when none is there, and says so' {
        $entry = EntryOf '.\src\gone.ps1'
        Resolve-PSCxEntryFile -Entry $entry -Start $script:entryRoot -Root $script:entryRoot -PathComparison $script:PathCmp | Should-BeNull
        $entry.file | Should-Be 'src/gone.ps1'
    }

    It 'reads them from the directory the document names, whatever is there' {
        # src/a.ps1 is under Root too, and in neither place is src/gone.ps1.
        $entry = EntryOf 'src/a.ps1', 'src/gone.ps1'
        $written = Join-Path $script:entryRoot 'pkg'
        Resolve-PSCxEntryFile -Entry $entry -Start $script:entryRoot -Root $script:entryRoot -Written $written -PathComparison $script:PathCmp |
            Should-Be $written
        $entry.file -join '|' | Should-Be 'pkg/src/a.ps1|pkg/src/gone.ps1'
    }

    It 'leaves an entry with no file for the policy to refuse' {
        $entry = @($null, [pscustomobject]@{ unit = 'U' }, [pscustomobject]@{ file = ''; unit = 'U' })
        Resolve-PSCxEntryFile -Entry $entry -Start $script:entryRoot -Root $script:entryRoot -PathComparison $script:PathCmp | Should-BeNull
        $entry[2].file | Should-Be ''
        Resolve-PSCxEntryFile -Entry @() -Start $script:entryRoot -Root $script:entryRoot -PathComparison $script:PathCmp | Should-BeNull
    }
}

Describe 'the real path of a file (#244)' {
    BeforeAll {
        $script:links = NewTree 'src/a.ps1', 'src/sub/b.ps1', 'other/x.ps1', 'other/deep/y.ps1'
        LinkTo (Join-Path $script:links 'lnk') (Join-Path $script:links 'src')
        LinkTo (Join-Path $script:links 'src/out') (Join-Path $script:links 'other')
        LinkTo (Join-Path $script:links 'twice') (Join-Path $script:links 'lnk')
        function script:Real { param([string]$Path) return Get-PSCxRealPath -Path (Join-Path $script:links $Path) -Known (NewKnown) }
    }

    It 'sees <Path> as <Expected>' -ForEach @(
        @{ Path = 'src/a.ps1'; Expected = 'src/a.ps1' }
        @{ Path = 'lnk/a.ps1'; Expected = 'src/a.ps1' }
        @{ Path = 'lnk/sub/b.ps1'; Expected = 'src/sub/b.ps1' }
        @{ Path = 'twice/a.ps1'; Expected = 'src/a.ps1' }
        @{ Path = 'lnk/out/deep/y.ps1'; Expected = 'other/deep/y.ps1' }
        @{ Path = 'lnk/gone.ps1'; Expected = 'src/gone.ps1' }
        @{ Path = 'nowhere/gone.ps1'; Expected = 'nowhere/gone.ps1' }
    ) {
        Real $Path | Should-Be (Join-Path $script:links $Expected)
    }

    It 'keeps the top of a path' {
        $top = [System.IO.Path]::GetPathRoot($script:work)
        Get-PSCxRealPath -Path $top -Known (NewKnown) | Should-Be $top
    }

    It 'steps back from where a link leads, not from where it stands' {
        # Only where .. is not read as text. As text, src/out/../a.ps1 is src/a.ps1. Through the link it is a.ps1 beside other.
        $sep = [System.IO.Path]::DirectorySeparatorChar
        (Get-PSCxPlace -ByText $false -Path (@($script:links, 'src', 'out', '..', 'src', '.', 'a.ps1') -join $sep) -Known (NewKnown)).Real |
            Should-Be (Join-Path $script:links 'src/a.ps1')
        $top = [System.IO.Path]::GetPathRoot($script:work)
        (Get-PSCxPlace -ByText $false -Path "$top..${sep}gone-$([System.Guid]::Empty)" -Known (NewKnown)).Real | Should-Be "${top}gone-$([System.Guid]::Empty)"
    }

    It 'follows a relative link from where the link is, and a link to a file' -Skip:$IsWindows {
        # out/up is reached through a link, so .. is the parent of what the link points to.
        New-Item -ItemType SymbolicLink -Path (Join-Path $script:links 'other/up') -Target '../src/./sub/' | Out-Null
        Real 'src/out/up/b.ps1' | Should-Be (Join-Path $script:links 'src/sub/b.ps1')
        New-Item -ItemType SymbolicLink -Path (Join-Path $script:links 'other/z.ps1') -Target '../lnk/out/../src/a.ps1' | Out-Null
        Real 'other/z.ps1' | Should-Be (Join-Path $script:links 'src/a.ps1')
        New-Item -ItemType SymbolicLink -Path (Join-Path $script:links 'other/top') -Target "/..$($script:links)/src" | Out-Null
        Real 'other/top/a.ps1' | Should-Be (Join-Path $script:links 'src/a.ps1')
    }

    It 'names what a link to nothing points to, and ends where links lead round in a circle' -Skip:$IsWindows {
        New-Item -ItemType SymbolicLink -Path (Join-Path $script:links 'broken') -Target 'gone' | Out-Null
        New-Item -ItemType SymbolicLink -Path (Join-Path $script:links 'one') -Target 'two' | Out-Null
        New-Item -ItemType SymbolicLink -Path (Join-Path $script:links 'two') -Target 'one' | Out-Null
        Real 'broken/a.ps1' | Should-Be (Join-Path $script:links 'gone/a.ps1')
        Real 'one' | Should-Be (Join-Path $script:links 'one')
    }

    It 'remembers what it worked out' {
        $known = NewKnown
        $path = Join-Path $script:links 'lnk/a.ps1'
        [void](Get-PSCxRealPath -Path $path -Known $known)
        $known[(Join-Path $script:links 'lnk')].Real | Should-Be (Join-Path $script:links 'src')
        $known[$path] = [pscustomobject]@{ Real = $script:links }
        Get-PSCxRealPath -Path $path -Known $known | Should-Be $script:links
    }

    It 'finds no link, and no error, for what is not one or is not there, without asking for an item' {
        # An item costs more than its attributes, and this is asked about every folder of every changed file.
        Mock Get-Item { throw 'asked' }
        Get-PSCxLink -Path (Join-Path $script:links 'src') -ErrorAction Stop | Should-BeNull
        Get-PSCxLink -Path (Join-Path $script:links 'gone') -ErrorAction Stop | Should-BeNull
        { Get-PSCxLink -Path (Join-Path $script:links 'lnk') } | Should-Throw -ExceptionMessage 'asked'
    }

    It 'tells a <Type> from the other kind of link, and gives where it points' -ForEach @(
        @{ Type = 'Junction'; Junction = $true }
        @{ Type = 'SymbolicLink'; Junction = $false }
    ) {
        Mock Get-Item { [pscustomobject]@{ Target = 'there'; LinkType = $Type } }
        $link = Get-PSCxLink -Path (Join-Path $script:links 'lnk')
        $link.Target | Should-Be 'there'
        $link.Junction | Should-Be $Junction
    }

    It 'finds no link in a reparse point that leads nowhere, such as a file kept in the cloud' {
        Mock Get-Item { [pscustomobject]@{ Target = $null; LinkType = $null } }
        Get-PSCxLink -Path (Join-Path $script:links 'lnk') | Should-BeNull
    }

    It 'gives one key to a file, whichever way it and the root are reached' {
        $plain = $script:links
        foreach ($root in $plain, (Join-Path $plain 'src')) {
            $expected = $root -eq $plain ? 'src/a.ps1' : 'a.ps1'
            foreach ($file in 'src/a.ps1', 'lnk/a.ps1') {
                Get-PSCxFileKey -Path (Join-Path $plain $file) -Root $root -PathComparison $script:PathCmp -Known (NewKnown) | Should-Be $expected
            }
        }
        Get-PSCxFileKey -Path (Join-Path $plain 'src/a.ps1') -Root (Join-Path $plain 'lnk') -PathComparison $script:PathCmp -Known (NewKnown) |
            Should-Be 'a.ps1'
        # Case by the run's rule.
        $upper = Join-Path $plain 'SRC/a.ps1'
        Get-PSCxFileKey -Path $upper -Root (Join-Path $plain 'src') -PathComparison OrdinalIgnoreCase -Known (NewKnown) | Should-Be 'a.ps1'
    }
}

Describe 'a link that names a volume by its id' {
    # Any junction can be made that way, and a mounted folder always is. Windows only.
    It 'turns <Target> into <Path>' -ForEach @(
        @{ Target = 'Volume{0123abcd-0000-11AA-8f00-0123456789ab}\src\a'; Path = 'D:\src\a' }
        @{ Target = 'Volume{0123abcd-0000-11AA-8f00-0123456789ab}\'; Path = 'D:\' }
        @{ Target = '\\?\Volume{0123abcd-0000-11AA-8f00-0123456789ab}\src'; Path = 'D:\src' }
        # No letter: only its id names it.
        @{ Target = 'Volume{99999999-0000-11AA-8f00-0123456789ab}\src'; Path = '\\?\Volume{99999999-0000-11AA-8f00-0123456789ab}\src' }
        @{ Target = 'C:\Volume{0123abcd-0000-11AA-8f00-0123456789ab}\src'; Path = 'C:\Volume{0123abcd-0000-11AA-8f00-0123456789ab}\src' }
        @{ Target = '..\src'; Path = '..\src' }
        # A folder of that name, which a relative target can lead to.
        @{ Target = 'Volume{old}\src'; Path = 'Volume{old}\src' }
        @{ Target = 'Volume{0123abcd-0000-11AA-0123456789ab}\src'; Path = 'Volume{0123abcd-0000-11AA-0123456789ab}\src' }
    ) {
        Mock Get-PSCxVolumeLetter { $Volume -eq '\\?\Volume{0123abcd-0000-11AA-8f00-0123456789ab}\' ? 'D:' : $null }
        Resolve-PSCxVolumeTarget -Target $Target | Should-Be $Path
    }

    It 'asks Windows for the letter' {
        # Not a command on Linux, so there is nothing to mock without this.
        Set-Item -Path function:Get-CimInstance -Value { }
        Mock Get-CimInstance {
            [pscustomobject]@{ DeviceID = '\\?\Volume{0}\'; DriveLetter = 'C:' }
            [pscustomobject]@{ DeviceID = '\\?\Volume{1}\'; DriveLetter = 'D:' }
            [pscustomobject]@{ DeviceID = '\\?\Volume{2}\'; DriveLetter = $null }
        }
        Get-PSCxVolumeLetter -Volume '\\?\Volume{1}\' | Should-Be 'D:'
        Get-PSCxVolumeLetter -Volume '\\?\Volume{2}\' | Should-BeFalsy
        Get-PSCxVolumeLetter -Volume '\\?\Volume{3}\' | Should-BeFalsy
    }

    It 'says what it asked, and what to do, when Windows gives no answer' {
        Set-Item -Path function:Get-CimInstance -Value {
            [CmdletBinding()] param([Parameter(ValueFromRemainingArguments)] $Question)
            Write-Error "Access denied ($Question)"
        }
        # An error that does not stop by itself would otherwise pass for a volume without a letter. Not
        # through Should-Throw, which makes every error stop.
        $ErrorActionPreference = 'Continue'
        $said = try { Get-PSCxVolumeLetter -Volume '\\?\Volume{1}\' } catch { $_.Exception.Message }
        $said | Should-BeLikeString 'Cannot ask Windows which drive letter ''\\`?\Volume{1}\'' has.*Name the path and the changed files by their real path*Access denied*'
    }

    It 'follows one <Case> on this disk' -Skip:(-not $IsWindows) -ForEach @(@{ Case = 'by its letter' }, @{ Case = 'without a letter' }) {
        $root = NewDir "id-$([System.Guid]::NewGuid().ToString('N'))"
        $folder = Join-Path $root 'inner'
        New-Item -ItemType Directory -Path $folder | Out-Null
        'x' | Set-Content -LiteralPath (Join-Path $folder 'a.ps1')
        $drive = $root.Substring(0, 2)
        $id = (Get-CimInstance -ClassName Win32_Volume | Where-Object DriveLetter -EQ $drive).DeviceID
        New-Item -ItemType Junction -Path (Join-Path $root 'plain') -Target $folder | Out-Null
        cmd /c mklink /J (Join-Path $root 'byId') "$id$($root.Substring(3))" | Out-Null
        if ($Case -eq 'without a letter') { Mock Get-PSCxVolumeLetter { } }
        # Through a second link behind the id, so a folder named by an id can be looked in too.
        $named = [System.IO.Path]::Combine($root, 'byId', 'plain', 'a.ps1')
        [System.IO.File]::ReadAllText($named).Trim() | Should-Be 'x'
        Get-PSCxRealPath -Path $named -Known (NewKnown) | Should-Be (Join-Path $folder 'a.ps1')
        $behind = [System.IO.Path]::Combine($root, 'byId', 'inner', 'a.ps1')
        Get-PSCxRealPath -Path $behind -Known (NewKnown) |
            Should-Be ($Case -eq 'by its letter' ? (Join-Path $folder 'a.ps1') : "$id$($folder.Substring(3))\a.ps1")
    }
}

Describe 'a link that was read wrong' {
    BeforeAll {
        $script:wrongLink = Join-Path $script:work "wrong-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $script:wrongLink | Out-Null
        Mock Get-PSCxPlace { [pscustomobject]@{ Real = "$Path-elsewhere" } }
    }

    It 'refuses a file that is there and seems to lead to nothing' {
        { Get-PSCxRealPath -Path $script:wrongLink -Known (NewKnown) } |
            Should-Throw -ExceptionMessage "Cannot tell where '$($script:wrongLink)' really is.*seems to lead to '$($script:wrongLink)-elsewhere'*"
    }

    It 'takes a deleted file, which is nowhere under either name' {
        Get-PSCxRealPath -Path "$($script:wrongLink)-gone" -Known (NewKnown) | Should-Be "$($script:wrongLink)-gone-elsewhere"
    }
}

Describe 'a link whose target has .. in it (#277)' {
    # Each system reads one its own way. The same links for both blocks below; J marks a junction, which
    # only Windows has.
    BeforeAll {
        $script:linked = [ordered]@{
            'hop'         = @{ Target = 'real/deep' }
            'hopJ'        = @{ Target = '*/real/deep'; J = $true }
            'pkg'         = @{ Target = 'hop/../x' }
            'pkgJ'        = @{ Target = 'hopJ/../x' }
            'far/a/b/up'  = @{ Target = '../x' }
            'near/S'      = @{ Target = '*/far/a/b' }
            'near/J'      = @{ Target = '*/far/a/b'; J = $true }
            'near/JJ'     = @{ Target = '*/near/J'; J = $true }
            'near/SJ'     = @{ Target = 'J' }
            'near/chain'  = @{ Target = 'J/up' }
            'near/toUp'   = @{ Target = '*/near/J/up'; J = $true }
            'far/a/b/sub' = @{ Target = 'in' }
            'far/a/b/in/up' = @{ Target = '../x' }
        }
        $script:linkedFolder = 'real/deep', 'real/x', 'x', 'far/a/b/in', 'far/a/b/x', 'far/a/x', 'near/x'
    }

    Context 'by the rule of either system' {
        BeforeAll {
            # A full path that is not there, so only the mocked links are links.
            $script:ruleRoot = Join-Path $script:work 'rule'
            Mock Get-PSCxLink {
                $name = [System.IO.Path]::GetRelativePath($script:ruleRoot, $Path).Replace('\', '/')
                # A link in a folder is also there under the name of a junction to that folder.
                foreach ($junction in 'near/JJ/', 'near/J/') {
                    if ($name.StartsWith($junction)) { $name = 'far/a/b/' + $name.Substring($junction.Length) }
                }
                $link = $script:linked[$name]
                if ($link) { [pscustomobject]@{ Target = $link.Target.Replace('*', $script:ruleRoot); Junction = [bool]$link.J } }
            }
            function script:Place {
                param([string]$Path, [bool]$ByText)
                $full = [System.IO.Path]::GetFullPath((Join-Path $script:ruleRoot $Path))
                $real = (Get-PSCxPlace -Path $full -Known (NewKnown) -ByText $ByText).Real
                return [System.IO.Path]::GetRelativePath($script:ruleRoot, $real).Replace('\', '/')
            }
        }

        It 'sees <Path> as <Text> where .. is read as text' -ForEach @(
            @{ Path = 'pkg/a.ps1'; Text = 'x/a.ps1' }
            @{ Path = 'pkgJ/a.ps1'; Text = 'x/a.ps1' }
            # The same link, reached through a symbolic link and through a junction.
            @{ Path = 'near/S/up/a.ps1'; Text = 'far/a/x/a.ps1' }
            @{ Path = 'near/J/up/a.ps1'; Text = 'near/x/a.ps1' }
            @{ Path = 'near/JJ/up/a.ps1'; Text = 'near/x/a.ps1' }
            @{ Path = 'near/SJ/up/a.ps1'; Text = 'near/x/a.ps1' }
            @{ Path = 'near/chain/a.ps1'; Text = 'near/x/a.ps1' }
            @{ Path = 'near/toUp/a.ps1'; Text = 'near/x/a.ps1' }
            @{ Path = 'near/J/sub/up/a.ps1'; Text = 'far/a/b/x/a.ps1' }
        ) {
            Place $Path $true | Should-Be $Text
        }

        It 'sees <Path> as <Followed> where the links are followed first' -ForEach @(
            @{ Path = 'pkg/a.ps1'; Followed = 'real/x/a.ps1' }
            @{ Path = 'near/S/up/a.ps1'; Followed = 'far/a/x/a.ps1' }
        ) {
            Place $Path $false | Should-Be $Followed
        }
    }

    Context 'on this disk' {
        BeforeDiscovery {
            # Windows makes a symbolic link only for an administrator or in developer mode. cmd hides the message
            # when it cannot: hidden by PowerShell, it is an error that stops this file on 7.0 and 7.1.
            $probe = Join-Path ([System.IO.Path]::GetTempPath()) "cxlink-$([System.Guid]::NewGuid().ToString('N'))"
            if ($IsWindows) { cmd /c "mklink /D ""$probe"" . >nul 2>&1" }
            $canLink = -not $IsWindows -or (Test-Path -LiteralPath $probe)
            if ($IsWindows -and $canLink) { [System.IO.Directory]::Delete($probe) }
        }

        BeforeAll {
            $script:disk = NewDir "disk-$([System.Guid]::NewGuid().ToString('N'))"
            foreach ($folder in $script:linkedFolder) {
                [void][System.IO.Directory]::CreateDirectory((Join-Path $script:disk $folder))
                [System.IO.File]::WriteAllText(([System.IO.Path]::Combine($script:disk, $folder, 'a.ps1')), $folder)
            }
            foreach ($name in $script:linked.Keys) {
                $link = $script:linked[$name]
                $path = [System.IO.Path]::GetFullPath((Join-Path $script:disk $name))
                $target = $link.Target.Replace('*', $script:disk)
                if ($link.J) { LinkTo $path ([System.IO.Path]::GetFullPath($target)) }
                # Not New-Item, which on Windows looks for a relative target in the current directory to
                # tell whether it is a folder.
                elseif ($IsWindows) { cmd /c mklink /D $path $target.Replace('/', '\') | Out-Null }
                else { New-Item -ItemType SymbolicLink -Path $path -Target $target | Out-Null }
            }
        }

        It 'finds the file the system opens for <_>' -Skip:(-not $canLink) -ForEach @(
            'pkg', 'pkgJ', 'near/S/up', 'near/J/up', 'near/JJ/up', 'near/SJ/up', 'near/chain', 'near/toUp', 'near/J/sub/up'
        ) {
            $named = [System.IO.Path]::GetFullPath(([System.IO.Path]::Combine($script:disk, $_, 'a.ps1')))
            $folder = [System.IO.File]::ReadAllText($named)
            Get-PSCxRealPath -Path $named -Known (NewKnown) | Should-Be ([System.IO.Path]::GetFullPath(([System.IO.Path]::Combine($script:disk, $folder, 'a.ps1'))))
        }
    }
}

Describe 'Test-PSCxMaybeSameVolume (#244)' {
    BeforeAll {
        Mock Get-PSCxDriveType { $Root -eq 'N:\' ? [System.IO.DriveType]::Network : [System.IO.DriveType]::Fixed }
        # As Windows gives them: S:\ and T:\ are folders with a letter, R:\ and U:\ are ReFS.
        Mock Get-PSCxVolumeFormat { $Root -in 'R:\', 'U:\' ? 'ReFS' : 'NTFS' }
        # E:\ is a drive with a name of its own.
        Mock Get-PSCxVolumeLabel { $Root -eq 'E:\' ? 'Data' : '' }
        Mock Get-PSCxRootAttribute { [System.IO.FileAttributes]($Root -in 'R:\', 'U:\', 'S:\', 'T:\' ? 'Directory' : 'Hidden, System, Directory') }
    }

    It 'leaves two names on one drive or share to the names' {
        Mock Get-PSCxVolumeSize { 1 }
        Test-PSCxMaybeSameVolume -Root 'C:\' -Other 'c:\' | Should-BeFalse
        Test-PSCxMaybeSameVolume -Root '\\srv\share' -Other '\\SRV\share' | Should-BeFalse
    }

    It 'cannot tell a network share from anything else' {
        # Sizes that differ, so only the share itself gives the answer.
        Mock Get-PSCxVolumeSize { $Root.Length }
        Test-PSCxMaybeSameVolume -Root '\\localhost\C$' -Other 'C:\' | Should-BeTrue
        Test-PSCxMaybeSameVolume -Root 'C:\' -Other '\\localhost\C$' | Should-BeTrue
    }

    It 'cannot tell a mapped drive from anything else, whatever its size (#258)' {
        # Under a disk quota N: reports the quota, not the size of the drive behind it.
        Mock Get-PSCxVolumeSize { $Root -eq 'N:\' ? 1 : 2 }
        Test-PSCxMaybeSameVolume -Root 'N:\' -Other 'C:\' | Should-BeTrue
        Test-PSCxMaybeSameVolume -Root 'C:\' -Other 'N:\' | Should-BeTrue
        Test-PSCxMaybeSameVolume -Root 'N:\' -Other 'n:\' | Should-BeFalse
    }

    It 'tells two local drives apart by their size, where both have one' {
        Mock Get-PSCxVolumeSize { @{ 'C:\' = 5; 'Z:\' = 5; 'D:\' = 7; 'X:\' = $null; 'Y:\' = $null }[$Root] }
        Test-PSCxMaybeSameVolume -Root 'C:\' -Other 'Z:\' | Should-BeTrue
        Test-PSCxMaybeSameVolume -Root 'C:\' -Other 'D:\' | Should-BeFalse
    }

    It 'cannot tell a folder with a drive letter from the drive it may be on, whatever its size (#262)' {
        # Under a folder quota S: reports the quota, not the size of the drive behind it.
        Mock Get-PSCxVolumeSize { $Root[0] }
        Test-PSCxMaybeSameVolume -Root 'S:\' -Other 'C:\' | Should-BeTrue
        Test-PSCxMaybeSameVolume -Root 'C:\' -Other 'S:\' | Should-BeTrue
        Test-PSCxMaybeSameVolume -Root 'S:\' -Other 'T:\' | Should-BeTrue
        Test-PSCxMaybeSameVolume -Root 'C:\' -Other 'D:\' | Should-BeFalse
    }

    It 'tells two drives apart by their file system, which a folder shares with its drive' {
        Mock Get-PSCxVolumeSize { 5 }
        Test-PSCxMaybeSameVolume -Root 'R:\' -Other 'C:\' | Should-BeFalse
        Test-PSCxMaybeSameVolume -Root 'S:\' -Other 'R:\' | Should-BeFalse
        Test-PSCxMaybeSameVolume -Root 'R:\' -Other 'U:\' | Should-BeTrue
    }

    It 'tells a drive apart by its label from a folder with a letter, and from another drive (#270)' {
        Mock Get-PSCxVolumeSize { 5 }
        Test-PSCxMaybeSameVolume -Root 'S:\' -Other 'E:\' | Should-BeFalse
        Test-PSCxMaybeSameVolume -Root 'E:\' -Other 'C:\' | Should-BeFalse
        Test-PSCxMaybeSameVolume -Root 'S:\' -Other 'C:\' | Should-BeTrue
    }

    It 'takes only a root marked hidden and system for a whole volume: <Attribute>' -ForEach @(
        @{ Attribute = 'Hidden, System, Directory'; Whole = $true }
        @{ Attribute = 'Hidden, Directory'; Whole = $false }
        @{ Attribute = 'System, Directory'; Whole = $false }
        @{ Attribute = 'Directory'; Whole = $false }
    ) {
        Mock Get-PSCxRootAttribute { [System.IO.FileAttributes]$Attribute }
        Test-PSCxVolumeRoot -Root 'C:\' | Should-Be $Whole
    }

    It 'sees a folder behind a letter made by subst, and the drive it is on' -Skip:(-not $IsWindows) {
        # The two attributes themselves, which no other platform has. No letter free is no failure.
        $free = @([char[]](71..90) | Where-Object { -not [System.IO.Directory]::Exists("${_}:\") })[0]
        subst "${free}:" $script:work
        try {
            Mock Get-PSCxRootAttribute { [System.IO.DirectoryInfo]::new($Root).Attributes }
            Mock Get-PSCxVolumeFormat { [System.IO.DriveInfo]::new($Root).DriveFormat }
            Mock Get-PSCxVolumeLabel { [System.IO.DriveInfo]::new($Root).VolumeLabel }
            Mock Get-PSCxVolumeSize { $Root[0] }
            Test-PSCxMaybeSameVolume -Root "${free}:\" -Other ([System.IO.Path]::GetPathRoot($script:work)) | Should-BeTrue
            Test-PSCxVolumeRoot -Root "$env:SystemDrive\" | Should-BeTrue
        }
        finally { subst "${free}:" /D }
    }

    It 'reads the size of a drive that is there' {
        Get-PSCxVolumeSize -Root ([System.IO.Path]::GetPathRoot($script:work)) | Should-BeGreaterThan 0
    }
}

Describe 'Get-PSCxHoldingDirectory (#269)' {
    It 'gives every directory from the start up that holds a name, and the run''s own' {
        $root = NewTree 'src/a.ps1', 'pkg/src/a.ps1', 'pkg/ci/x', 'other/src/b.ps1'
        $names = @{ Name = 'src/none.ps1', 'src/a.ps1', '', (Join-Path $root 'other/src/b.ps1'); Start = (Join-Path $root 'pkg/ci'); PathComparison = $script:PathCmp; Below = '.' }
        @(Get-PSCxHoldingDirectory @names -Root (Join-Path $root 'other')) | Should-BeCollection @((Join-Path $root 'pkg'), $root)
        # The run's own first, and once, under a linked name too.
        @(Get-PSCxHoldingDirectory @names -Root $root) | Should-BeCollection @($root, (Join-Path $root 'pkg'))
        $link = Join-Path $root 'lnk'
        New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') -Path $link -Target (Join-Path $root 'pkg') | Out-Null
        @(Get-PSCxHoldingDirectory @names -Root $link) | Should-BeCollection @($link, $root)
    }

    It 'gives the recorded directory below each of them too, once' {
        $root = NewTree 'src/a.ps1', 'pkg/src/a.ps1', 'pkg/ci/x', 'out/pkg/src/a.ps1', 'out/x'
        $names = @{ Name = 'src/a.ps1'; Below = 'pkg'; PathComparison = $script:PathCmp }
        @(Get-PSCxHoldingDirectory @names -Start $root -Root $root) | Should-BeCollection @($root, (Join-Path $root 'pkg'))
        @(Get-PSCxHoldingDirectory @names -Start (Join-Path $root 'pkg/ci') -Root (Join-Path $root 'out')) |
            Should-BeCollection @((Join-Path $root 'out/pkg'), (Join-Path $root 'pkg'), $root)
    }

    It 'compares directories as the file system does' {
        $root = NewTree 'src/a.ps1'
        $names = @{ Name = @('src/a.ps1'); Start = $root; Root = $root.ToUpperInvariant(); Below = '.' }
        Mock Resolve-PSCxWrittenPath { Join-Path $script:oneTree 'src/a.ps1' }
        $script:oneTree = $root
        $one = @(Get-PSCxHoldingDirectory @names -PathComparison OrdinalIgnoreCase).Count
        @(Get-PSCxHoldingDirectory @names -PathComparison Ordinal).Count | Should-BeGreaterThan $one
    }

    It 'gives nothing when no directory holds a name' {
        $root = NewTree 'src/a.ps1'
        @(Get-PSCxHoldingDirectory -Name 'src/none.ps1' -Below 'src' -Start $root -Root $root -PathComparison $script:PathCmp).Count | Should-Be 0
        @(Get-PSCxHoldingDirectory -Name @() -Below 'src' -Start $root -Root $root -PathComparison $script:PathCmp).Count | Should-Be 0
    }
}

Describe 'Get-PSCxVolumeFormat, Get-PSCxVolumeLabel and Get-PSCxRootAttribute (#262)' {
    It 'are what the system says about the drive and its directory' {
        $root = [System.IO.Path]::GetPathRoot($script:work)
        $drive = [System.IO.DriveInfo]::GetDrives() | Where-Object Name -EQ $root
        Get-PSCxVolumeFormat -Root $root | Should-Be $drive.DriveFormat
        Get-PSCxVolumeLabel -Root $root | Should-Be $drive.VolumeLabel
        Get-PSCxRootAttribute -Root $script:work | Should-Be ([System.IO.File]::GetAttributes($script:work))
    }
}

Describe 'Get-PSCxDriveType (#258)' {
    It 'is what the system says about the drive' {
        $root = [System.IO.Path]::GetPathRoot($script:work)
        Get-PSCxDriveType -Root $root | Should-Be ([System.IO.DriveInfo]::GetDrives() | Where-Object Name -EQ $root).DriveType
    }
}

Describe 'case sensitivity, read from the file system rather than the platform (#151)' {
    # Each CI leg can only build what its own file system allows: a pair of names differing only
    # in case exists on Linux, never on NTFS without a flag CI cannot set. So the both-ways
    # questions are asked with the answer passed IN, and the file-system answers are asserted
    # against the leg's own file system. The self-mutation gate runs on Linux, which is the leg
    # that can build a pair.
    BeforeAll {
        $script:caseRoot = Join-Path $script:work "fs-$([System.Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $script:caseRoot -Force | Out-Null
        function script:NewDir([string[]]$Names) {
            $d = Join-Path $script:caseRoot ([System.Guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $d -Force | Out-Null
            foreach ($n in $Names) { Set-Content -LiteralPath (Join-Path $d $n) -Value "function Get-$([System.Guid]::NewGuid().ToString('N')) { 1 }" -Encoding utf8 }
            return $d
        }
        # The temp directory's own answer on this leg: case-sensitive on Linux's ext4, not on NTFS.
        $script:fsSensitive = [bool]$IsLinux
    }

    It 'compares exactly, or ignoring case, as asked' {
        Get-PSCxPathComparison -CaseSensitive $true | Should-Be ([System.StringComparison]::Ordinal)
        Get-PSCxPathComparison -CaseSensitive $false | Should-Be ([System.StringComparison]::OrdinalIgnoreCase)
    }

    It 'finds an entry only by its exact spelling' {
        $d = NewDir @('Probe.ps1')
        Test-PSCxExactEntry -Directory $d -Name 'Probe.ps1' | Should-BeTrue
        Test-PSCxExactEntry -Directory $d -Name 'PROBE.PS1' | Should-BeFalse
    }

    It 'resolves a file and a directory alike' {
        $d = NewDir @('probe.ps1')
        Test-PSCxEntryExist -Path (Join-Path $d 'probe.ps1') | Should-BeTrue
        Test-PSCxEntryExist -Path $d | Should-BeTrue
        Test-PSCxEntryExist -Path (Join-Path $d 'absent') | Should-BeFalse
    }

    It 'calls a directory case-INSENSITIVE where a flipped name resolves to the same entry, on every leg' {
        # The Windows answer, MOCKED so the Linux leg runs it too: there a flipped name never
        # resolves unless it is an entry of its own, so this arm is otherwise unreachable where
        # the self-mutation gate runs.
        Mock Test-PSCxEntryExist { $true }
        Test-PSCxCaseSensitiveDirectory -Path (NewDir @('probe.ps1')) | Should-BeFalse
    }

    It 'cannot tell from a directory with nothing in it, or nothing with a letter' {
        Test-PSCxCaseSensitiveDirectory -Path (NewDir @()) | Should-BeNull
        Test-PSCxCaseSensitiveDirectory -Path (NewDir @('123')) | Should-BeNull
    }

    It 'reads the file system from a lower-case name and from an upper-case one' {
        # Both, because each takes a different arm of the flip.
        Test-PSCxCaseSensitiveDirectory -Path (NewDir @('probe.ps1')) | Should-Be $script:fsSensitive
        Test-PSCxCaseSensitiveDirectory -Path (NewDir @('PROBE')) | Should-Be $script:fsSensitive
    }

    It 'passes over a name with no letter to the next one' {
        Test-PSCxCaseSensitiveDirectory -Path (NewDir @('123', 'probe.ps1')) | Should-Be $script:fsSensitive
    }

    It 'calls a directory holding both spellings case-sensitive' -Skip:(-not $IsLinux) {
        # The flipped name RESOLVES here, which on its own reads as case-insensitive. Only the
        # exact-entry check tells a directory holding two spellings from one holding one.
        Test-PSCxCaseSensitiveDirectory -Path (NewDir @('Twin', 'TWIN')) | Should-BeTrue
    }

    It 'takes the run answer from the directory, and the fallback only when it cannot say' {
        $empty = NewDir @()
        Get-PSCxRunPathComparison -Root $empty -Fallback $true | Should-Be ([System.StringComparison]::Ordinal)
        Get-PSCxRunPathComparison -Root $empty -Fallback $false | Should-Be ([System.StringComparison]::OrdinalIgnoreCase)
        # The opposite fallback, so a probe that was ignored would show.
        $expected = Get-PSCxPathComparison -CaseSensitive $script:fsSensitive
        Get-PSCxRunPathComparison -Root (NewDir @('probe.ps1')) -Fallback (-not $script:fsSensitive) | Should-Be $expected
    }

    It 'calls two spellings one file when only one of them is an entry' {
        $d = NewDir @('flat.ps1')
        Test-PSCxSameEntry -Path (Join-Path $d 'flat.ps1') -Other (Join-Path $d 'flat.ps1') | Should-BeTrue
        Test-PSCxSameEntry -Path (Join-Path $d 'flat.ps1') -Other (Join-Path $d 'FLAT.PS1') | Should-BeTrue
    }

    It 'calls them two files when a directory holds both spellings, at any depth' -Skip:(-not $IsLinux) {
        $d = NewDir @('A.ps1', 'a.ps1')
        Test-PSCxSameEntry -Path (Join-Path $d 'A.ps1') -Other (Join-Path $d 'a.ps1') | Should-BeFalse
        # The difference in a DIRECTORY name, with the file names alike.
        foreach ($sub in 'Sub', 'sub') { New-Item -ItemType Directory -Path (Join-Path $d $sub) -Force | Out-Null
            Set-Content -LiteralPath (Join-Path (Join-Path $d $sub) 'x.ps1') -Value '1' -Encoding utf8 }
        Test-PSCxSameEntry -Path (Join-Path (Join-Path $d 'Sub') 'x.ps1') -Other (Join-Path (Join-Path $d 'sub') 'x.ps1') |
            Should-BeFalse
    }

    It 'calls two spellings two files when the directory holds both, on every leg' {
        # The file system's answer MOCKED, so the Windows leg -- which cannot create the pair --
        # still runs this arm and keeps coverage at 100% there. The Linux-only test above asks the
        # real file system the same question.
        Mock Test-PSCxExactEntry { $true }
        $d = NewDir @('flat.ps1')
        Test-PSCxSameEntry -Path (Join-Path $d 'flat.ps1') -Other (Join-Path $d 'FLAT.PS1') | Should-BeFalse
    }
}

