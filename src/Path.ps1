# File paths: the one form a file is named in, whatever the caller, git, a config or a baseline wrote.
#
# That form is a record's File: relative to the working directory, with forward slashes, or the full
# path for a file outside it. Everything that comes in goes through here once, so no other file
# compares two spellings of one path.
#
# Two questions are kept apart. How a file is NAMED follows the path the caller took to it: a tree
# gated through a link keeps the link's name in its records, and so in the baselines written from
# them. Whether two names are the SAME FILE looks through links (Get-PSCxFileKey), because a change
# list gives the real name of a file the gate reaches through a link.

function Get-PSCxWorkingRoot {
    # Where the caller is standing, as a FILE-SYSTEM path: the root every File is made relative to.
    #
    # (Get-Location).Path is the PowerShell path, and on a UNC share -- or after Set-Location to a
    # provider-qualified path -- it carries the 'Microsoft.PowerShell.Core\FileSystem::' prefix.
    # Handed to [System.IO.Path] as a root, that turned every relative path under it into a file
    # nobody could open (#171). One reader, so the next caller cannot pick the wrong property.
    [OutputType([string])]
    [CmdletBinding()]
    param()
    return (Get-Location).ProviderPath
}

function Get-PSCxRepositoryRoot {
    # The nearest directory at or above Directory that holds .git -- a directory in a clone, a FILE
    # in a worktree or a submodule -- or $null outside any repository.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string]$Directory)
    $current = $Directory
    while ($current) {
        if (Test-Path -LiteralPath (Join-Path $current '.git')) { return $current }
        $current = Split-Path -Parent $current
    }
    return $null
}

function Get-PSCxFullPath {
    # A path as a full one. A RELATIVE path resolves against Root: [System.IO.Path]::GetFullPath alone
    # uses the process's current directory, which PowerShell does not keep equal to its own location.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [string]$Root
    )
    return [System.IO.Path]::GetFullPath(([System.IO.Path]::IsPathRooted($Path) ? $Path : (Join-Path $Root $Path)))
}

function Get-PSCxRelativePath {
    # A path two machines can agree on.
    #
    # Not absolute and platform-separated, or the same source measured on the two CI legs
    # produces disjoint key sets -- C:\...\src\A.ps1 against /home/.../src/A.ps1 -- and anything
    # comparing runs across them matches nothing while looking like it works.
    #
    # Separators are normalised to '/' because that is the half that does not vary: a Windows
    # reader understands src/A.ps1, and a key containing a backslash cannot be matched by a
    # Linux run at all.
    #
    # The PLATFORM separator, not a literal backslash. On Linux a backslash is an ordinary
    # filename character, so replacing it there corrupts a legal path -- and the replacement
    # is a no-op on the one platform where the self-mutation gate runs, which is how a
    # hard-coded one survived every mutant while looking tested.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [string]$Root,
        # Whether a path is under Root is a question about the file system's names: on a
        # case-sensitive one /REPO is not /repo (#151).
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    $full = Get-PSCxFullPath -Path $Path -Root $Root
    $rootFull = [System.IO.Path]::GetFullPath($Root)
    if (-not $rootFull.EndsWith([System.IO.Path]::DirectorySeparatorChar)) {
        $rootFull += [System.IO.Path]::DirectorySeparatorChar
    }
    # Outside the root, keep the full path. A ../../ chain says less than the absolute path
    # does and is no more portable, so pretending would only hide where the file came from.
    if (-not $full.StartsWith($rootFull, $PathComparison)) {
        return $full.Replace([System.IO.Path]::DirectorySeparatorChar, '/')
    }
    return $full.Substring($rootFull.Length).Replace([System.IO.Path]::DirectorySeparatorChar, '/')
}

function ConvertFrom-PSCxGitPath {
    # A path as git printed it, back to the name on disk. A path git did not quote is unchanged.
    #
    # git quotes a name holding a double quote, a backslash, a control character or, unless
    # core.quotepath is off, anything outside ASCII, and writes the last as the octal value of each
    # UTF-8 byte: "src/caf\303\251.ps1". Left as it is, that names no file, and it does not even end
    # in .ps1 -- so a gate would take it for a file that is not PowerShell and pass over it.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string]$Path)
    if ($Path -notmatch '^"(.*)"$') { return $Path }
    # Only the escapes git writes, so a backslash in a Windows path that a caller quoted is left
    # alone. A whole run of them at once, because one character can be several escaped bytes.
    return $Matches[1] -creplace '(?:\\(?:[0-7]{3}|[abtnvfr"\\]))+', {
        $bytes = [System.Text.Encoding]::GetEncoding('iso-8859-1').GetBytes([regex]::Unescape($_.Value))
        [System.Text.Encoding]::UTF8.GetString($bytes)
    }
}

function Get-PSCxLink {
    # A symbolic link or junction: Target, where it points as the link writes it, and Junction, which of
    # the two it is. Nothing for anything else.
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path)
    $attributes = [int][System.IO.FileInfo]::new($Path).Attributes
    # -1 for a path that is not there, which has every flag set. A deleted file is an ordinary entry
    # in a change list, and asking Get-Item about it would be an error of its own.
    if ($attributes -eq -1 -or -not ($attributes -band [int][System.IO.FileAttributes]::ReparsePoint)) { return }
    $item = Get-Item -LiteralPath $Path -Force
    # Target rather than .NET's ResolveLinkTarget, which PowerShell 7.0 and 7.1 do not have. Empty for
    # a reparse point that is no link, such as a file kept in the cloud.
    $target = [string]$item.Target
    if ($target) { return [pscustomobject]@{ Target = $target; Junction = $item.LinkType -eq 'Junction' } }
}

function Get-PSCxRealPath {
    # A full path, without `..` in it, with every link in it followed.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Path,
        # Answers already worked out, shared by the caller across a run: the files of one directory
        # ask the same question about it. A Dictionary, because it compares exactly.
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.Generic.Dictionary[string, object]]$Known
    )
    $real = (Get-PSCxPlace -Path $Path -Known $Known).Real
    # A file that is there cannot really be somewhere that is not. Then a link was read wrong here, and
    # passing over the file would hide it.
    if (-not (Test-PSCxEntryExist -Path $real) -and (Test-PSCxEntryExist -Path $Path)) {
        throw "Cannot tell where '$Path' really is. A link in it seems to lead to '$real', which is not there. Name the file by its real path."
    }
    return $real
}

function Resolve-PSCxVolumeTarget {
    # A link target on Windows as a path. One that names a volume by its id (mountvol shows them) comes from
    # Get-Item without the \\?\ in front, and so looks like a relative path. It gets its drive letter, because
    # that is how every other path names the volume; one without a letter keeps the id.
    # Only a real id counts: a relative target can lead to a folder that is called Volume{old}.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Target)
    if ($Target -notmatch '^(?:\\\\\?\\)?(Volume\{[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\}\\)(.*)$') { return $Target }
    $volume, $rest = ('\\?\' + $Matches[1]), $Matches[2]
    $letter = Get-PSCxVolumeLetter -Volume $volume
    return ($letter ? "$letter\" : $volume) + $rest
}

function Get-PSCxVolumeLetter {
    # The drive letter (C:) of a volume id, or nothing for a volume without one.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Volume)
    try { $all = Get-CimInstance -ClassName Win32_Volume -Property DeviceID, DriveLetter -ErrorAction Stop }
    catch {
        throw "Cannot ask Windows which drive letter '$Volume' has. A link names that volume by its id. Name the path and the changed files by their real path, not through the link. Windows says: $($_.Exception.Message)"
    }
    foreach ($v in $all) {
        if ($v.DeviceID -eq $Volume) { return $v.DriveLetter }
    }
}

function Get-PSCxPlace {
    # Where a full path leads, one directory at a time from the top: Real, with every link followed, and
    # Named, with symbolic links followed and junctions kept.
    #
    # Both, because the systems read `..` in a symbolic link's target differently:
    #   * Linux and macOS follow the links in front of it first. `hop/../x` is beside what hop points to.
    #   * Windows takes `..` out of the text first. `hop\..\x` is beside hop itself. And it reads the
    #     target from the directory by the name it was reached under, in which a junction still stands
    #     and a symbolic link does not. So one link leads to two places when a junction leads to it too.
    # Without junctions Named and Real are the same, so only the reading of `..` needs a choice.
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.Generic.Dictionary[string, object]]$Known,
        # Windows' reading. A parameter, so both are testable on either system.
        [bool]$ByText = $IsWindows
    )
    if ($Known[$Path]) { return $Known[$Path] }
    $parent = [System.IO.Path]::GetDirectoryName($Path)
    # The top: a drive, a share or /.
    if (-not $parent) { return [pscustomobject]@{ Named = $Path; Real = $Path } }
    $directory = Get-PSCxPlace -Path $parent -Known $Known -ByText $ByText
    $name = [System.IO.Path]::GetFileName($Path)
    if ($name -in '', '.') { return $directory }
    if ($name -eq '..') {
        $above = [System.IO.Path]::GetDirectoryName($directory.Real) ?? $directory.Real
        return Get-PSCxPlace -Path $above -Known $Known -ByText $ByText
    }
    $place = [pscustomobject]@{
        Named = [System.IO.Path]::Combine($directory.Named, $name)
        Real  = [System.IO.Path]::Combine($directory.Real, $name)
    }
    # Known before the link is followed, so links that lead round in a circle come back to a name
    # instead of going round for ever.
    $Known[$Path] = $place
    # By Named, because PowerShell 7.0 to 7.2 cannot look in a folder whose volume is named by its id.
    $link = Get-PSCxLink -Path $place.Named
    if (-not $link) { return $place }
    $target = $ByText ? [System.IO.Path]::GetFullPath((Resolve-PSCxVolumeTarget -Target $link.Target), $directory.Named) :
        [System.IO.Path]::Combine($directory.Named, $link.Target)
    $end = Get-PSCxPlace -Path $target -Known $Known -ByText $ByText
    $Known[$Path] = [pscustomobject]@{ Named = $link.Junction ? $place.Named : $end.Named; Real = $end.Real }
    return $Known[$Path]
}

function Get-PSCxFileKey {
    # What a file is matched by when two names have to be the same file: its real path, in the form a
    # record's File has. Root is looked through as well, so a run from a linked directory still
    # gives src/a.ps1.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.Generic.Dictionary[string, object]]$Known
    )
    return Get-PSCxRelativePath -Path (Get-PSCxRealPath -Path $Path -Known $Known) `
        -Root (Get-PSCxRealPath -Path $Root -Known $Known) -PathComparison $PathComparison
}

function Resolve-PSCxWrittenPath {
    # A file name as somebody wrote it -- git, a caller, a baseline -- as a full path.
    #
    # Taken as written when that file is there. Only otherwise as something that needs reading: spaces
    # around it, git's quotes and escapes, quotes the caller added, backslashes on Linux. In that
    # order, because each reading spoils a name that needed none: ` lead.ps1` is a file whose name
    # starts with a space, and the \t in a quoted "src\test.ps1" is a tab to git and a folder to the
    # caller. The disk says which was meant.
    #
    # A name that is nowhere reads as git means it, so the refusal names the file git named.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [string]$Root
    )
    $line = $Path.TrimEnd("`r", "`n")
    $trimmed = $Path.Trim()
    $git = ConvertFrom-PSCxGitPath -Path $trimmed
    foreach ($spelling in $line, $git, ($trimmed -replace '^"(.*)"$', '$1')) {
        foreach ($written in $spelling, $spelling.Replace('\', '/')) {
            $full = Get-PSCxWrittenFull -Path $written -Root $Root
            if (Test-PSCxEntryExist -Path $full) { return $full }
        }
    }
    return Get-PSCxWrittenFull -Path $git.Replace('\', '/') -Root $Root
}

function Get-PSCxWrittenFull {
    # One spelling as a full path, without the separator that may end it: `a.ps1\` has no extension,
    # so it would pass for a file that is not PowerShell.
    #
    # Not through Join-Path, which turns a backslash into a slash on Linux, where it can be part of a
    # name.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Path,
        [Parameter(Mandatory)] [string]$Root
    )
    return [System.IO.Path]::TrimEndingDirectorySeparator([System.IO.Path]::GetFullPath($Path, $Root))
}

function Get-PSCxRecordName {
    # A file name as somebody wrote it, in the form a record's File has. Base is the directory the name
    # was written against and Root the one records are relative to; they differ for a baseline used
    # from another directory than the one it was written in.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        # Empty for an entry that names no file, which the policy refuses in its own words.
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Path,
        [Parameter(Mandatory)] [string]$Base,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    if (-not $Path) { return '' }
    return Get-PSCxRelativePath -Path (Resolve-PSCxWrittenPath -Path $Path -Root $Base) -Root $Root -PathComparison $PathComparison
}

function Get-PSCxNameBase {
    # The directory a list of file names was written against, or nothing when no directory tried holds
    # any of them.
    #
    # A baseline or a report names files relative to where the gate ran, and does not say where that
    # was. The working directory comes first, so a file used where it was written means what it always
    # meant. Then Start and the directories above it, up to the repository root; outside a repository
    # only Start, because there is no place to stop.
    #
    # One name that is there decides it. Asking for all of them would let one deleted file move the
    # whole list to another directory.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Name,
        [Parameter(Mandatory)] [string]$Start,
        [Parameter(Mandatory)] [string]$Root
    )
    # A full path is there whatever the directory, so it says nothing about which one was meant.
    $relative = @($Name | Where-Object { $_ -and -not [System.IO.Path]::IsPathRooted($_) } | Select-Object -Unique)
    foreach ($directory in @($Root) + @(Get-PSCxDirectoryAbove -Directory $Start)) {
        foreach ($n in $relative) {
            if ([System.IO.File]::Exists((Resolve-PSCxWrittenPath -Path $n -Root $directory))) { return $directory }
        }
    }
}

function Get-PSCxHoldingDirectory {
    # Every directory that holds one of the named files: of Root, Start and all directories above Start,
    # and of Below seen from each of those, each once under whatever name. For telling whether more than
    # one can be meant.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]]$Name,
        # A relative directory: the run and the baseline can both be above the one that is meant.
        [Parameter(Mandatory)] [string]$Below,
        [Parameter(Mandatory)] [string]$Start,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison
    )
    $known = [System.Collections.Generic.Dictionary[string, object]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::FromComparison($PathComparison))
    $relative = @($Name | Where-Object { $_ -and -not [System.IO.Path]::IsPathRooted($_) } | Select-Object -Unique)
    $next = $Start
    $place = @($Root; while ($next) { $next; $next = Split-Path -Parent $next })
    foreach ($directory in $place | ForEach-Object { $_; Get-PSCxWrittenFull -Path $Below -Root $_ }) {
        $held = @($relative | Where-Object { [System.IO.File]::Exists((Resolve-PSCxWrittenPath -Path $_ -Root $directory)) })
        if ($held -and $seen.Add((Get-PSCxRealPath -Path $directory -Known $known))) { $directory }
    }
}

function Get-PSCxDirectoryAbove {
    # A directory and the ones above it, up to the repository root. Outside a repository only itself.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Directory)
    $Directory
    $repository = Get-PSCxRepositoryRoot -Directory $Directory
    if (-not $repository) { return }
    $current = $Directory
    while ($current.Length -gt $repository.Length) {
        $current = Split-Path -Parent $current
        $current
    }
}

function Resolve-PSCxEntryFile {
    # The entries of a document read from disk -- a baseline, a previous report -- with every file
    # renamed, in place, to the form this run's records have. Returns the directory the names were
    # written against, or nothing when none of them is there, and they are read from Root.
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowNull()] [object[]]$Entry,
        # Where to look when the names are not relative to Root.
        [Parameter(Mandatory)] [string]$Start,
        [Parameter(Mandatory)] [string]$Root,
        [Parameter(Mandatory)] [System.StringComparison]$PathComparison,
        # The directory the names were written against, where the document says so. Nothing is looked for then.
        [string]$Written
    )
    $base = $Written ? $Written : (Get-PSCxNameBase -Name @($Entry | ForEach-Object { [string]$_.file }) -Start $Start -Root $Root)
    foreach ($e in $Entry) {
        if ($e.file) { $e.file = Get-PSCxRecordName -Path $e.file -Base ($base ? $base : $Root) -Root $Root -PathComparison $PathComparison }
    }
    return $base
}

function Test-PSCxMaybeSameVolume {
    # Whether a file on Root could be the same file as one on Other, a different drive or network share.
    # Nothing in the names says so: \\server\share, a mapped Z: and C: can all be one folder. Where it
    # cannot be ruled out the answer is yes, because the caller refuses a run on it.
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        # Path roots, as [System.IO.Path]::GetPathRoot gives them.
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Root,
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Other
    )
    # On one root, the names below it decide.
    if ($Root -eq $Other) { return $false }
    if ((Test-PSCxNetworkRoot -Root $Root) -or (Test-PSCxNetworkRoot -Root $Other)) { return $true }
    # Two local drive letters. One made with subst is a folder of the drive behind it, and reports that
    # drive's file system, label and size.
    if ((Get-PSCxVolumeFormat -Root $Root) -ne (Get-PSCxVolumeFormat -Root $Other)) { return $false }
    if ((Get-PSCxVolumeLabel -Root $Root) -ne (Get-PSCxVolumeLabel -Root $Other)) { return $false }
    # Under a folder quota it reports the quota instead of the size, so sizes that differ only count
    # between two drives that are no such folder (#262).
    if (-not (Test-PSCxVolumeRoot -Root $Root) -or -not (Test-PSCxVolumeRoot -Root $Other)) { return $true }
    return (Get-PSCxVolumeSize -Root $Root) -eq (Get-PSCxVolumeSize -Root $Other)
}

function Test-PSCxVolumeRoot {
    # Whether a drive letter is certain to be a whole volume, and not a folder given a letter by subst.
    # NTFS marks its own root hidden and system. ReFS and FAT do not, so there it is never certain. A
    # folder somebody marked the same way passes for a volume, which nothing here can see.
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Root)
    $own = [System.IO.FileAttributes]'Hidden, System'
    return ((Get-PSCxRootAttribute -Root $Root) -band $own) -eq $own
}

function Get-PSCxRootAttribute {
    # The attributes of the directory a drive letter stands for. All of them for a drive that is not there.
    [OutputType([System.IO.FileAttributes])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Root)
    return [System.IO.DirectoryInfo]::new($Root).Attributes
}

function Get-PSCxVolumeLabel {
    # The name a drive was given, empty when it was given none, or $null for one that is not ready.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Root)
    return [System.IO.DriveInfo]::new($Root).VolumeLabel
}

function Get-PSCxVolumeFormat {
    # A drive's file system, or $null for one that is not ready.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Root)
    return [System.IO.DriveInfo]::new($Root).DriveFormat
}

function Test-PSCxNetworkRoot {
    # Whether a path root is on the network: a share by its own name, or a drive letter mapped to one.
    # A mapped drive cannot be recognised by its size: under a disk quota it reports the quota (#258).
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string]$Root)
    return $Root.StartsWith('\\') -or (Get-PSCxDriveType -Root $Root) -eq [System.IO.DriveType]::Network
}

function Get-PSCxDriveType {
    # What kind of drive a drive letter is.
    [OutputType([System.IO.DriveType])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Root)
    return [System.IO.DriveInfo]::new($Root).DriveType
}

function Get-PSCxVolumeSize {
    # A drive's size in bytes, or $null for one that is not ready.
    [OutputType([long])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Root)
    return [System.IO.DriveInfo]::new($Root).TotalSize
}

function Get-PSCxPathComparison {
    # How to compare two file paths: exactly, or ignoring case. Pure; the question of WHICH is
    # answered by the file system, in Get-PSCxRunPathComparison below.
    [OutputType([System.StringComparison])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [bool]$CaseSensitive)
    if ($CaseSensitive) { return [System.StringComparison]::Ordinal }
    return [System.StringComparison]::OrdinalIgnoreCase
}

function Test-PSCxExactEntry {
    # Whether a directory holds an entry spelled exactly so. Not Test-Path: on a case-insensitive
    # directory that answers yes for any casing, which is the question being asked, not the answer.
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Directory,
        [Parameter(Mandatory)] [string]$Name
    )
    foreach ($entry in [System.IO.Directory]::EnumerateFileSystemEntries($Directory)) {
        if ([System.IO.Path]::GetFileName($entry) -ceq $Name) { return $true }
    }
    return $false
}

function Test-PSCxEntryExist {
    # Whether a name resolves to anything, file or directory, by the file system's own lookup.
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path)
    return [System.IO.File]::Exists($Path) -or [System.IO.Directory]::Exists($Path)
}

function Test-PSCxCaseSensitiveDirectory {
    # Whether this directory tells names apart by case: $true, $false, or $null when nothing in it
    # can answer. Asked of the FILE SYSTEM, not the platform (#151): Windows PowerShell reaching a
    # WSL project through \\wsl.localhost is on Windows and on a case-sensitive file system, and
    # Windows can mark any directory case-sensitive -- a clone made inside one inherits it.
    #
    # One existing name, looked up with its case flipped; nothing is written. Not found: the
    # directory is case-sensitive. Found: it is not -- unless the flipped spelling is an entry of
    # its own, which only a case-sensitive directory can hold.
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path)
    foreach ($entry in [System.IO.Directory]::EnumerateFileSystemEntries($Path)) {
        $name = [System.IO.Path]::GetFileName($entry)
        $flipped = $name.ToUpperInvariant()
        if ($flipped -ceq $name) { $flipped = $name.ToLowerInvariant() }
        # A name with no cased letter in it (123.ps1) cannot be flipped; try the next one.
        if ($flipped -ceq $name) { continue }
        return (-not (Test-PSCxEntryExist -Path (Join-Path $Path $flipped))) -or
            (Test-PSCxExactEntry -Directory $Path -Name $flipped)
    }
    return $null
}

function Get-PSCxRunPathComparison {
    # How THIS run compares file paths: as the working directory's file system does. Every File
    # is relative to it and every baseline, acceptance and -ChangedFile list describes it, so one
    # answer serves the whole run and every identity in it agrees.
    #
    # The platform only when the directory cannot say (nothing in it has a cased letter) -- the
    # assumption .NET makes: Linux case-sensitive, Windows and macOS not. A parameter rather than
    # $IsLinux in the body, so both answers are testable on the one platform the self-mutation
    # gate runs on.
    [OutputType([System.StringComparison])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Root,
        [bool]$Fallback = $IsLinux
    )
    $probed = Test-PSCxCaseSensitiveDirectory -Path $Root
    $caseSensitive = ($null -eq $probed) ? $Fallback : $probed
    return Get-PSCxPathComparison -CaseSensitive $caseSensitive
}

function Test-PSCxSameEntry {
    # Whether two paths that differ only in case reach the same file. Asked of each directory on
    # the way down, not of the run: a case-sensitive folder can sit inside a case-insensitive
    # tree, and only that folder knows it holds two entries where the run sees one name.
    #
    # Different exactly where some directory holds BOTH spellings as entries of their own. A
    # spelling that is not an entry is the other one reached by a case-insensitive lookup.
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [string]$Other
    )
    # The root (C:\, \\server\share, /) is not a directory entry, and on every file system that
    # has letters in it, it ignores case.
    $parent = [System.IO.Path]::GetPathRoot($Path)
    $mine = $Path.Substring($parent.Length).Split([System.IO.Path]::DirectorySeparatorChar)
    $theirs = $Other.Substring([System.IO.Path]::GetPathRoot($Other).Length).Split([System.IO.Path]::DirectorySeparatorChar)
    for ($i = 0; $i -lt $mine.Count; $i++) {
        if ($mine[$i] -cne $theirs[$i] -and (Test-PSCxExactEntry -Directory $parent -Name $mine[$i]) -and
            (Test-PSCxExactEntry -Directory $parent -Name $theirs[$i])) { return $false }
        $parent = Join-Path $parent $mine[$i]
    }
    return $true
}
