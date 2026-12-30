# Which files a run is about: the ones -ChangedFile or -ChangedDiff names, without the ones the config
# excludes, and the changes the run should have read and did not.
#
# Apart from Scan.ps1, which walks the paths and measures what it finds. This file answers its
# questions about a change and never measures. What a diff's text says is Diff.ps1's.

function Get-PSCxChangeScope {
    # What a command's -ChangedFile or -ChangedDiff restricts the run to, checked: the changed set
    # the walk filters files by, the hunks per file for a diff, and the diff as read. Each $null
    # when not given, which is what tells the walk to read everything.
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        # The command's $PSBoundParameters.
        [Parameter(Mandatory)] [System.Collections.IDictionary]$Bound,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    $scope = [pscustomobject]@{ Set = $null; Line = $null; Diff = $null }
    if ($Bound.ContainsKey('ChangedDiff')) {
        $scope.Diff = Read-PSCxChangedDiff -Bound $Bound
        $scope.Line = Get-PSCxChangedLine -Diff $scope.Diff -Root $Root -PathComparison $PathComparison
        $scope.Set = Get-PSCxChangedSet -ChangedFile @($scope.Line.Keys) -Root $Root -PathComparison $PathComparison
    }
    elseif ($Bound.ContainsKey('ChangedFile')) {
        Assert-PSCxChangedFile -ChangedFile $Bound['ChangedFile']
        $scope.Set = Get-PSCxChangedSet -ChangedFile $Bound['ChangedFile'] -Root $Root -PathComparison $PathComparison
    }
    return $scope
}

function Assert-PSCxChangedFile {
    # Refuse a changed-file list that is empty, or that names PowerShell files not there, naming why.
    #
    # An empty list means "nothing changed", and taken at face value it produces a confident pass
    # over zero units -- the vacuous score this module exists to find in other people's code,
    # aimed inward. It is also the single most likely thing a caller passes by accident: a git
    # command that failed, matched nothing, or ran against a shallow clone where the base ref does
    # not exist prints nothing and exits 0.
    #
    # A caller who genuinely has no changed files wants to SKIP the gate, and that is a decision
    # only they can make -- so it is theirs to make, in their own script, where it is visible.
    #
    # A listed .ps1 or .psm1 that does not exist is refused too (#160). The list is resolved
    # against the current directory and git prints it relative to the repository root, so a gate
    # run from a subdirectory matched nothing, measured 0 units and PASSED -- a filtered run that
    # measures nothing is ordinary, so nothing downstream could object. Only PowerShell entries are
    # checked: a missing README changes no answer. Checked here, before any route scans, so
    # Measure-PSComplexity refuses the list too: its scope would name files it never read.
    [OutputType([void])]
    [CmdletBinding()]
    param(
        # AllowEmptyString for the same reason as Get-PSCxChangedSet: a blank entry is what a
        # diff emits as a trailing line, and rejecting it at the binder turns the refusal this
        # function exists to make into a message about parameter binding.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowNull()] [AllowEmptyString()] [string[]]$ChangedFile
    )
    $listed = @($ChangedFile | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($listed.Count -eq 0) {
        throw ('-ChangedFile was given no files. An empty list would restrict the run to nothing and ' +
            'report a pass over zero units, which is the failure this module exists to find -- and it ' +
            'is what a diff command prints when it fails, matches nothing, or runs against a shallow ' +
            'clone whose base ref is missing. If nothing changed, skip the gate rather than asking it ' +
            'to measure an empty set.')
    }
    $fault = Get-PSCxMissingChangeFault -File $listed -Parameter '-ChangedFile'
    if ($fault) { throw ($fault + ' A file the change deleted has nothing left to measure: list changes with ' +
            '`git diff --name-only --diff-filter=d`.') }
}

function Read-PSCxChangedDiff {
    # -ChangedDiff's text as files and hunks, refusing a diff that cannot be read, one naming
    # PowerShell files not there, and -ChangedFile beside it. Checked before any route scans, like
    # -ChangedFile, so Measure-PSComplexity refuses it too.
    #
    # A diff naming no PowerShell file at all -- a docs-only change -- is not refused: like a
    # -ChangedFile list holding only a README, it measures nothing and the run says so.
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    [CmdletBinding()]
    param(
        # The command's $PSBoundParameters.
        [Parameter(Mandatory)] [System.Collections.IDictionary]$Bound
    )
    if ($Bound.ContainsKey('ChangedFile')) {
        throw '-ChangedFile and -ChangedDiff cannot be combined: one gates every unit in the files it names and the other only the units a diff changed. Pass one.'
    }
    $diff = Get-PSCxUnifiedDiff -Text $Bound['ChangedDiff']
    if ($diff.Fault) { throw $diff.Fault }
    # A deleted file never reaches the list, so unlike -ChangedFile there is no filter to suggest.
    $fault = Get-PSCxMissingChangeFault -File @($diff.Files.Keys) -Parameter '-ChangedDiff'
    if ($fault) { throw $fault }
    return $diff.Files
}

function Get-PSCxMissingChangeFault {
    # Why the PowerShell files a change names are not all there, as text, or nothing when they are.
    # Only .ps1 and .psm1 are checked: a missing README changes no answer.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]]$File,
        [Parameter(Mandatory)] [string]$Parameter
    )
    $root = Get-PSCxWorkingRoot
    $missing = @($File | ForEach-Object { Resolve-PSCxWrittenPath -Path $_ -Root $root } | Where-Object {
            [System.IO.Path]::GetExtension($_) -in '.ps1', '.psm1' -and -not [System.IO.File]::Exists($_) })
    if ($missing.Count -eq 0) { return }
    # Named as a record would name them, from the reading that was looked for.
    $named = $missing | ForEach-Object { Get-PSCxRelativePath -Path $_ -Root $root -PathComparison Ordinal }
    return ("$Parameter names $($missing.Count) PowerShell file(s) that do not exist from " +
        "'$root': " + ($named -join ', ') + '. The list is resolved against the ' +
        'current directory, and git prints paths relative to the repository root -- run from the ' +
        'root.')
}

function Get-PSCxChangedSet {
    # The caller's changed-file list, normalised into a set the scan can compare against.
    #
    # Both sides have to be spelled the same way or the filter matches nothing and the run reports
    # a confident pass over zero units. An entry is read as its writer meant it and then named by its
    # REAL path, as the walk asks for a file: 'src/A.ps1', './src/A.ps1', 'src\A.ps1', an absolute
    # path and a path through a link are one entry.
    #
    # Compared as the run's file system compares names: where it is case-sensitive 'src/a.ps1' is
    # not 'src/A.ps1', and a list naming one must not select the other (#151).
    [OutputType([System.Collections.Generic.HashSet[string]])]
    [CmdletBinding()]
    param(
        # AllowEmptyString as well as AllowEmptyCollection: a Mandatory [string[]] rejects a
        # blank ENTRY, and `git diff --name-only` piped through PowerShell routinely yields one
        # as a trailing line. Without it the blank-skipping below is unreachable and the caller
        # gets a binding error instead.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$ChangedFile,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::FromComparison($PathComparison))
    $known = [System.Collections.Generic.Dictionary[string, object]]::new()
    foreach ($f in $ChangedFile) {
        if ([string]::IsNullOrWhiteSpace($f)) { continue }
        [void]$set.Add((Get-PSCxFileKey -Path (Resolve-PSCxWrittenPath -Path $f -Root $Root) -Root $Root -PathComparison $PathComparison -Known $known))
    }
    # -NoEnumerate, because a HashSet is enumerable and PowerShell unrolls it on the way out: an
    # empty one becomes $null and a one-element one becomes the STRING it holds -- both of which
    # fail to bind several frames away from the return that caused them. The comma-wrap does the
    # same job and declares an object[], which is not what this returns.
    Write-Output -InputObject $set -NoEnumerate
}

function Get-PSCxChangedLine {
    # -ChangedDiff's hunks keyed as the changed set is, so the walk can look a file up the same way. Two spellings of one file in a diff -- which git does not write --
    # pool their hunks rather than one hiding the other.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseLiteralInitializerForHashtable', '',
        Justification = 'The literal @{} ignores case; the run path comparison decides instead (#151).')]
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.IDictionary]$Diff,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    $lines = [hashtable]::new([System.StringComparer]::FromComparison($PathComparison))
    $known = [System.Collections.Generic.Dictionary[string, object]]::new()
    foreach ($file in $Diff.Keys) {
        $key = Get-PSCxFileKey -Path (Resolve-PSCxWrittenPath -Path $file -Root $Root) -Root $Root -PathComparison $PathComparison -Known $known
        if (-not $lines.ContainsKey($key)) { $lines[$key] = [System.Collections.Generic.List[object]]::new() }
        $lines[$key].AddRange([object[]]@($Diff[$file]))
    }
    return $lines
}

function Test-PSCxSelectedFile {
    # Whether the walk measures this file: named by -ChangedFile when a list was given, and not
    # excluded by the config (#164). An excluded file is recorded, because a report has to be able
    # to say what it left out -- and only one the run would otherwise have measured, so the list
    # does not fill up with files a diff-scoped run was never going to read.
    #
    # Out of the walk's loop for the ceiling this module gates itself on: two filters nested two
    # loops deep cost the walk its nesting twice.
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$File,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison,
        [System.Collections.Generic.HashSet[string]]$ChangedSet,
        # The walk's real paths so far (Get-SharedRealPath). Only a changed set asks for them.
        [System.Collections.Generic.Dictionary[string, object]]$Known = [System.Collections.Generic.Dictionary[string, object]]::new(),
        # The resolved config's Exclude -- Base, Pattern, Regex -- or $null for none.
        $Exclude,
        [System.Collections.Generic.List[string]]$Excluded
    )
    if ($null -ne $ChangedSet -and -not $ChangedSet.Contains(
            (Get-PSCxFileKey -Path $File -Root $Root -PathComparison $PathComparison -Known $Known))) { return $false }
    if ($null -eq $Exclude) { return $true }
    # Matched relative to the CONFIG's directory, which is what its patterns are written against. A
    # file outside that directory comes back as a full path, and is never excluded: `**` would
    # otherwise match it, and a config cannot speak for a tree it does not sit in.
    $underConfig = Get-PSCxRelativePath -Path $File -Root $Exclude.Base -PathComparison $PathComparison
    if ([System.IO.Path]::IsPathRooted($underConfig)) { return $true }
    foreach ($regex in $Exclude.Regex) {
        if ($regex.IsMatch($underConfig)) {
            $Excluded.Add((Get-PSCxRelativePath -Path $File -Root $Root -PathComparison $PathComparison))
            return $false
        }
    }
    return $true
}

function Get-PSCxUnreadChange {
    # The changed PowerShell files the walk never reached although it should have, or may have, each as
    # File and Certain. Certain: the file lies under a given path. Without -Recurse only a directory's
    # own files are read, and a link inside one is never followed. Not certain: the file is on another
    # drive or network share than a given path, and the two can be one place.
    #
    # Per FILE, not by unit count: a run that read one changed file and missed another measures
    # plenty. A file outside every given path is not listed -- the caller chose what to gate -- and
    # neither is one the config excludes, whether or not the walk got as far as excluding it.
    #
    # Reached is asked in the form the walk matches the changed set in, so a file that was measured is
    # never listed, however the caller spelled it.
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string[]]$Path,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.Generic.HashSet[string]]$ChangedSet,
        # Every file the walk reached, as full paths.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.Generic.HashSet[string]]$Seen,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison,
        $Exclude
    )
    $known = [System.Collections.Generic.Dictionary[string, object]]::new()
    $reached = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::FromComparison($PathComparison))
    foreach ($s in $Seen) { [void]$reached.Add((Get-PSCxFileKey -Path $s -Root $Root -PathComparison $PathComparison -Known $known)) }
    $missed = @($ChangedSet | Where-Object { -not $reached.Contains($_) -and [System.IO.Path]::GetExtension($_) -in '.ps1', '.psm1' })
    # Before looking for links, which walks the given directories again.
    if ($missed.Count -eq 0) { return }
    $place = @(Get-PSCxReachableDirectory -Directory @(Get-PSCxPathDirectory -Path $Path) -Known $known)
    $volume = @(@($place.Real) + @($Seen | ForEach-Object { Get-SharedRealPath -Path $_ -Known $known }) |
            ForEach-Object { [System.IO.Path]::GetPathRoot($_) } | Select-Object -Unique)
    $selection = @{ Root = $Root; PathComparison = $PathComparison; Exclude = $Exclude
        # A list of its own: Scope.Excluded names only files the run would otherwise have measured.
        Excluded = [System.Collections.Generic.List[string]]::new() }
    # The set names files relative to the real root, so this is where they really are.
    $realRoot = Get-SharedRealPath -Path $Root -Known $known
    foreach ($file in $missed) {
        if (Test-PSCxSelectedFile -File (Get-PSCxWrittenFull -Path $file -Root $Root) @selection) {
            Get-PSCxMissedChange -File $file -Real (Get-PSCxWrittenFull -Path $file -Root $realRoot) `
                -Place $place -Volume $volume -Selection $selection
        }
    }
}

function Get-PSCxMissedChange {
    # What one unreached change means for the run: a record as Get-PSCxUnreadChange gives it, or nothing
    # for a file that is not the run's concern.
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        # As the changed set names it.
        [Parameter(Mandatory)] [string]$File,
        [Parameter(Mandatory)] [string]$Real,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]]$Place,
        # The drives and shares the run read from.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Volume,
        # What Test-PSCxSelectedFile needs besides the file.
        [Parameter(Mandatory)] [hashtable]$Selection
    )
    $named = @(Get-PSCxNameUnder -File $Real -Place $Place -PathComparison $Selection.PathComparison)
    if ($named.Count -eq 0) {
        $own = [System.IO.Path]::GetPathRoot($Real)
        $unsure = @($Volume | Where-Object { Test-PSCxMaybeSameVolume -Root $_ -Other $own })
        if ($unsure.Count -gt 0) { [pscustomobject]@{ File = $File; Certain = $false } }
        return
    }
    # Excluded under every name it has there is excluded.
    $read = @($named | Where-Object { Test-PSCxSelectedFile -File $_ @Selection })
    if ($read.Count -eq 0) { return }
    $through = Get-PSCxRelativePath -Path $read[0] -Root $Selection.Root -PathComparison $Selection.PathComparison
    return [pscustomobject]@{ File = $through -eq $File ? $File : "$File (reached as $through)"; Certain = $true }
}

function Get-PSCxNameUnder {
    # Every name a file has under the given places: the place as named, and the path below it.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # Its real path.
        [Parameter(Mandatory)] [string]$File,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]]$Place,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    foreach ($p in $Place) {
        # Relative to a directory it is under, and still a full path for one it is not.
        $below = Get-PSCxRelativePath -Path $File -Root $p.Real -PathComparison $PathComparison
        if (-not [System.IO.Path]::IsPathRooted($below)) { Get-PSCxWrittenFull -Path $below -Root $p.Named }
    }
}

function Get-PSCxPathDirectory {
    # The directories the given paths name, as full paths: a directory itself, and the directories a
    # wildcard matches. Read as Get-PSCxSourceFile reads a path: literally when it exists, else as a
    # wildcard. A path that names files, or nothing, gives none.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string[]]$Path)
    foreach ($p in $Path) {
        $item = @()
        if (Test-Path -LiteralPath $p) { $item = @(Get-Item -LiteralPath $p -Force) }
        elseif (Test-Path -Path $p) { $item = @(Get-Item -Path $p -Force) }
        foreach ($i in $item) { if ($i.PSIsContainer) { $i.FullName } }
    }
}

function Get-PSCxReachableDirectory {
    # The given directories and every directory a link below them leads to, each as Named, the path that
    # reaches it, and Real, where it is. The walk does not follow a link inside a directory, so a file
    # behind one lies under the given path without ever being read.
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]]$Directory,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.Generic.Dictionary[string, object]]$Known
    )
    $queue = [System.Collections.Generic.List[string]]::new($Directory)
    $walked = [System.Collections.Generic.HashSet[string]]::new()
    for ($i = 0; $i -lt $queue.Count; $i++) {
        $real = Get-SharedRealPath -Path $queue[$i] -Known $Known
        [pscustomobject]@{ Named = $queue[$i]; Real = $real }
        # Named again but walked once: a link to a directory above itself would otherwise never end.
        if (-not $walked.Add($real)) { continue }
        foreach ($link in (Get-ChildItem -LiteralPath $queue[$i] -Recurse -Force -Attributes 'Directory+ReparsePoint')) {
            $queue.Add($link.FullName)
        }
    }
}

function Get-PSCxUnreadChangeFault {
    # Why a run cannot vouch for a change it did not read, as text. Nothing when it read all of it.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # Get-PSCxUnreadChange's answer.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]]$Change,
        [switch]$Recurse
    )
    $unread = @($Change | Where-Object { $_.Certain })
    if ($unread.Count -gt 0) {
        $fix = $Recurse ?
            'Subdirectories were read, but not through a link to a directory: give that directory as a path of its own.' :
            'Add -Recurse, which reads subdirectories too, though not through a link to a directory: give that directory as a path of its own.'
        return ("Refusing to vouch for $($unread.Count) changed PowerShell file(s) under the path(s) given that were " +
            "not read: $($unread.File -join ', '). $fix To leave them out on purpose, exclude them in a " +
            '.pscomplexity.json in a folder above them, or take them out of the list of changes.')
    }
    if ($Change.Count -eq 0) { return $null }
    return ("Refusing to vouch for $($Change.Count) changed PowerShell file(s) on another drive or network share than " +
        "the path(s) given: $($Change.File -join ', '). They were not read, and one folder can be reached as both, so " +
        'this run cannot tell whether they belong to it. Write the path(s) and the changed files from the same drive or ' +
        'share, or take these files out of the list of changes.')
}
