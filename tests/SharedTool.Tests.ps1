# tools/shared: the folder that is the same in this repository and in PSMutant, and its comparison.

BeforeAll {
    $script:repo = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:repo 'tools/ReleaseDecisions.ps1')
}

Describe 'Get-PSCxSharedToolFault' {
    It 'names what differs and what is on one side only, and not what is the same' {
        $ours = @{ 'Same.ps1' = 'a'; 'Changed.ps1' = 'Word'; 'Mine.ps1' = 'a' }
        $theirs = @{ 'Same.ps1' = 'a'; 'Changed.ps1' = 'word'; 'Theirs.ps1' = 'a' }
        $faults = Get-PSCxSharedToolFault -Ours $ours -Theirs $theirs
        Should-BeCollection -Actual $faults -Expected @(
            'tools/shared/Changed.ps1 differs.'
            'tools/shared/Mine.ps1 is only in PSComplexity.'
            'tools/shared/Theirs.ps1 is only in PSMutant.'
        )
    }

    It 'does not count line endings as a difference' {
        $faults = @(Get-PSCxSharedToolFault -Ours @{ 'A.ps1' = "a`r`nb" } -Theirs @{ 'A.ps1' = "a`nb" })
        Should-Be -Actual $faults.Count -Expected 0
    }

    It 'does not call an empty folder the same as anything' {
        Should-BeLikeString -Actual (Get-PSCxSharedToolFault -Ours @{} -Theirs @{}) -Expected '*no files in PSComplexity*'
        Should-BeLikeString -Actual (Get-PSCxSharedToolFault -Ours @{ 'A.ps1' = 'a' } -Theirs @{}) -Expected '*no files in PSMutant*'
    }
}

Describe 'Compare-PSCxSharedTool.ps1' {
    BeforeAll {
        $script:compare = Join-Path $script:repo 'tools/Compare-PSCxSharedTool.ps1'
        $script:other = Join-Path ([System.IO.Path]::GetTempPath()) "cxshared-$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path (Join-Path $script:other 'tools')
        Copy-Item -LiteralPath (Join-Path $script:repo 'tools/shared') -Destination (Join-Path $script:other 'tools') -Recurse
    }
    AfterAll { Remove-Item -LiteralPath $script:other -Recurse -Force }

    It 'says nothing about a copy, and names a file that was changed or added in it' {
        Should-Be -Actual @(& $script:compare -OtherRoot $script:other).Count -Expected 0
        Add-Content -LiteralPath (Join-Path $script:other 'tools/shared/CiJobs.ps1') -Value '# changed'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:other 'tools/shared/sub')
        Set-Content -LiteralPath (Join-Path $script:other 'tools/shared/sub/New.ps1') -Value '# new'
        $faults = & $script:compare -OtherRoot $script:other
        Should-BeCollection -Actual $faults -Expected @('tools/shared/CiJobs.ps1 differs.', 'tools/shared/sub/New.ps1 is only in PSMutant.')
    }

    It 'refuses a checkout that is not there' {
        { & $script:compare -OtherRoot (Join-Path $script:other 'gone') } | Should-Throw -ExceptionMessage '*no checkout of PSMutant*'
    }
}

Describe 'tools/shared' {
    It 'names no function of either module' {
        # Such a call works here and fails in the other repository, where the function does not exist.
        $files = @(Get-ChildItem -LiteralPath (Join-Path $script:repo 'tools/shared') -Recurse -File)
        Should-BeGreaterThan -Actual $files.Count -Expected 0
        $named = @($files | Select-String -Pattern '-(PSCx|PSMutant|PSComplexity|PSMutation)', '\$script:PS')
        Should-Be -Actual $named.Count -Expected 0 -Because "of $($named -join '; ')"
    }

    It 'calls only its own functions, PowerShell''s commands and gh' {
        # The rest are found here because something outside the folder happened to load them.
        $trees = @(Get-ChildItem -LiteralPath (Join-Path $script:repo 'tools/shared') -Recurse -File -Filter *.ps1 | ForEach-Object {
                [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$null) })
        $own = @($trees | ForEach-Object { $_.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) }).Name
        $called = @($trees | ForEach-Object { $_.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true) } |
                ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Sort-Object -Unique)
        # Both kinds were found, so an empty answer below means something.
        @($called | Where-Object { $_ -in $own }).Count | Should-BeGreaterThan 0
        $called | Should-ContainCollection 'Where-Object'
        $foreign = @($called | Where-Object { $_ -notin $own -and $_ -ne 'gh' -and -not (Get-Command -Name $_ -CommandType Cmdlet -ErrorAction Ignore) })
        ($foreign -join ', ') | Should-Be ''
    }
}
