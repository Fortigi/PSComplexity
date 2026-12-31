# tools/shared and src/shared: the folders that are the same in this repository and in PSMutant, and
# their comparison.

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
            'Changed.ps1 differs.'
            'Mine.ps1 is only in PSComplexity.'
            'Theirs.ps1 is only in PSMutant.'
        )
    }

    It 'does not count line endings as a difference' {
        $faults = @(Get-PSCxSharedToolFault -Ours @{ 'A.ps1' = "a`r`nb" } -Theirs @{ 'A.ps1' = "a`nb" })
        Should-Be -Actual $faults.Count -Expected 0
    }

    It 'does not call nothing the same as anything' {
        Should-BeLikeString -Actual (Get-PSCxSharedToolFault -Ours @{} -Theirs @{}) -Expected '*no shared files in PSComplexity*'
        Should-BeLikeString -Actual (Get-PSCxSharedToolFault -Ours @{ 'A.ps1' = 'a' } -Theirs @{}) -Expected '*no shared files in PSMutant*'
    }
}

Describe 'Compare-PSCxSharedTool.ps1' {
    BeforeAll {
        $script:compare = Join-Path $script:repo 'tools/Compare-PSCxSharedTool.ps1'
        $script:other = Join-Path ([System.IO.Path]::GetTempPath()) "cxshared-$([guid]::NewGuid().ToString('N'))"
        foreach ($folder in 'tools', 'src', 'tests') { $null = New-Item -ItemType Directory -Path (Join-Path $script:other $folder) }
        foreach ($folder in 'tools', 'src') {
            Copy-Item -LiteralPath (Join-Path $script:repo "$folder/shared") -Destination (Join-Path $script:other $folder) -Recurse
        }
        foreach ($file in 'Link', 'Document') {
            Copy-Item -LiteralPath (Join-Path $script:repo "tests/$file.Tests.ps1") -Destination (Join-Path $script:other 'tests')
        }
    }
    AfterAll { Remove-Item -LiteralPath $script:other -Recurse -Force }

    It 'says nothing about a copy, and names a file that was changed or added in it' {
        Should-Be -Actual @(& $script:compare -OtherRoot $script:other).Count -Expected 0
        Add-Content -LiteralPath (Join-Path $script:other 'tools/shared/CiJobs.ps1') -Value '# changed'
        $null = New-Item -ItemType Directory -Path (Join-Path $script:other 'tools/shared/sub')
        Set-Content -LiteralPath (Join-Path $script:other 'tools/shared/sub/New.ps1') -Value '# new'
        Add-Content -LiteralPath (Join-Path $script:other 'src/shared/Link.ps1') -Value '# changed'
        Add-Content -LiteralPath (Join-Path $script:other 'tests/Link.Tests.ps1') -Value '# changed'
        Remove-Item -LiteralPath (Join-Path $script:other 'tests/Document.Tests.ps1')
        # A test that only happens to be in both is not shared.
        Set-Content -LiteralPath (Join-Path $script:other 'tests/Layering.Tests.ps1') -Value '# other'
        $faults = & $script:compare -OtherRoot $script:other
        Should-BeCollection -Actual $faults -Expected @(
            'src/shared/Link.ps1 differs.'
            'tests/Document.Tests.ps1 is only in PSComplexity.'
            'tests/Link.Tests.ps1 differs.'
            'tools/shared/CiJobs.ps1 differs.'
            'tools/shared/sub/New.ps1 is only in PSMutant.'
        )
    }

    It 'refuses a checkout that is not there' {
        { & $script:compare -OtherRoot (Join-Path $script:other 'gone') } | Should-Throw -ExceptionMessage '*no checkout of PSMutant*'
    }
}

Describe '<_>/shared' -ForEach 'tools', 'src' {
    BeforeAll { $script:shared = Join-Path $script:repo "$_/shared" }

    It 'names no function of either module' {
        # Such a call works here and fails in the other repository, where the function does not exist.
        $files = @(Get-ChildItem -LiteralPath $script:shared -Recurse -File)
        Should-BeGreaterThan -Actual $files.Count -Expected 0
        $named = @($files | Select-String -Pattern '-(PSCx|PSMutant|PSComplexity|PSMutation)', '\$script:PS')
        Should-Be -Actual $named.Count -Expected 0 -Because "of $($named -join '; ')"
    }

    It 'calls only its own functions, PowerShell''s commands and the programs every machine here has' {
        # The rest are found here because something outside the folder happened to load them.
        $trees = @(Get-ChildItem -LiteralPath $script:shared -Recurse -File -Filter *.ps1 | ForEach-Object {
                [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$null) })
        $own = @($trees | ForEach-Object { $_.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) }).Name
        $called = @($trees | ForEach-Object { $_.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true) } |
                ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Sort-Object -Unique)
        # Both kinds were found, so an empty answer below means something.
        @($called | Where-Object { $_ -in $own }).Count | Should-BeGreaterThan 0
        $called | Should-ContainCollection 'ForEach-Object'
        # Expand-Archive comes with PowerShell, as a function. Get-CimInstance exists on Windows only, where the function that calls it is used.
        $foreign = @($called | Where-Object { $_ -notin $own -and $_ -notin 'gh', 'tar', 'chmod', 'Expand-Archive', 'Get-CimInstance' -and -not (Get-Command -Name $_ -CommandType Cmdlet -ErrorAction Ignore) })
        ($foreign -join ', ') | Should-Be ''
    }
}
