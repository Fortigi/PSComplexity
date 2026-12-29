# Dividing the self-mutation run over two machines. The failure every test here is about is the same
# one: source that no part mutates, while both of them pass.

BeforeAll {
    $script:repo = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:repo 'tools/MutationParts.ps1')
    . (Join-Path $script:repo 'tools/ReleaseDecisions.ps1')
    $script:base = Get-Content -LiteralPath (Join-Path $script:repo 'psmutant.self.config.json') -Raw | ConvertFrom-Json

    function script:SmallConfig {
        param([string[]]$Mutate = @('a', 'b'), $CoveredLinesOnly = $false, [hashtable]$Equivalent = @{ 'a:F:d' = 'why'; 'b:F:x:y' = 'why' })
        return [pscustomobject]@{
            _comment = 'x'; workers = 3; mutate = $Mutate; reportPath = 'all.json'; coveredLinesOnly = $CoveredLinesOnly
            tests = [pscustomobject]@{ a = @('ta', 'tb'); b = @('tb') }; equivalents = [pscustomobject]$Equivalent
        }
    }
}

Describe 'the self config' {
    It 'mutates every file in src/' {
        # A new file nobody adds is accepted by a whole run and by the parts, and never mutated.
        # Subfolders too.
        $files = @(Get-ChildItem -LiteralPath (Join-Path $script:repo 'src') -File -Recurse | Where-Object Extension -In '.ps1', '.psm1' |
                ForEach-Object { [System.IO.Path]::GetRelativePath($script:repo, $_.FullName).Replace('\', '/') })
        (@($script:base.mutate | Sort-Object) -join "`n") | Should-Be (@($files | Sort-Object) -join "`n")
    }
}

Describe 'Get-PSCxMutationPart' {
    It 'puts every file of the self config in exactly one part' {
        $held = @(Get-PSCxMutationPart -Mutate @($script:base.mutate) | ForEach-Object { $_.File })
        (@($held | Sort-Object) -join "`n") | Should-Be (@($script:base.mutate | Sort-Object) -join "`n")
    }

    It 'puts a file nobody named in the other part' {
        # What a new source file is: it must be mutated without anyone remembering the list.
        $p = @(Get-PSCxMutationPart -Mutate 'named', 'new' -NamedFile 'named')
        ($p | ForEach-Object { "$($_.Name)=$($_.File -join '+')" }) -join ',' | Should-Be 'scan-and-gate=named,other-files=new'
    }

    It 'makes no empty part when every file is named' {
        # A mutation config refuses an empty mutate list, so the part would fail over nothing.
        @(Get-PSCxMutationPart -Mutate 'named' -NamedFile 'named').Name -join ',' | Should-Be 'scan-and-gate'
    }

    It 'refuses a name the self config does not mutate' {
        { Get-PSCxMutationPart -Mutate 'new' -NamedFile 'gone' } |
            Should-Throw -ExceptionMessage "*names 'gone', which the self config does not mutate*"
    }
}

Describe 'Get-PSCxMutationPartConfig' {
    It 'keeps every declaration of the self config, each in the part that holds its file' {
        # A declaration carried into the wrong part is stale there; one carried nowhere is never judged.
        $kept = foreach ($p in Get-PSCxMutationPart -Mutate @($script:base.mutate)) {
            $c = Get-PSCxMutationPartConfig -BaseConfig $script:base -Part $p -ReportPath 'r.json'
            foreach ($k in $c['equivalents'].Keys) {
                @($p.File | Where-Object { $k.StartsWith("${_}:") }).Count | Should-Be 1 -Because "$k belongs to a file of $($p.Name)"
                $k
            }
        }
        (@($kept | Sort-Object) -join "`n") | Should-Be (@($script:base.equivalents.PSObject.Properties.Name | Sort-Object) -join "`n")
    }

    It 'narrows the files and their tests, and copies every other setting' {
        $c = Get-PSCxMutationPartConfig -BaseConfig (SmallConfig) -Part ([pscustomobject]@{ File = @('a') }) -ReportPath 'part.json'
        ($c.Keys -join ',') | Should-Be 'workers,mutate,reportPath,coveredLinesOnly,tests,equivalents'
        $c['workers'] | Should-Be 3
        ($c['mutate'] -join ',') | Should-Be 'a'
        ($c['tests'].Keys -join ',') | Should-Be 'a'
        ($c['tests']['a'] -join ',') | Should-Be 'ta,tb'
        ($c['equivalents'].Keys -join ',') | Should-Be 'a:F:d'
        $c['reportPath'] | Should-Be 'part.json'
    }

    It 'refuses a declaration about a file no part mutates' {
        { Get-PSCxMutationPartConfig -BaseConfig (SmallConfig -Equivalent @{ 'gone:F:d' = 'why' }) -Part ([pscustomobject]@{ File = @('a') }) -ReportPath 'r' } |
            Should-Throw -ExceptionMessage "*'gone:F:d' names no file in mutate*"
    }

    It 'refuses tests for a file no part mutates, as a whole run does' {
        { Get-PSCxMutationPartConfig -BaseConfig (SmallConfig -Mutate 'a' -Equivalent @{}) -Part ([pscustomobject]@{ File = @('a') }) -ReportPath 'r' } |
            Should-Throw -ExceptionMessage '*maps tests to files it does not mutate: b.*'
    }

    It 'refuses a file without a covering suite' {
        { Get-PSCxMutationPartConfig -BaseConfig (SmallConfig -Mutate 'a', 'b', 'c') -Part ([pscustomobject]@{ File = @('c') }) -ReportPath 'r' } |
            Should-Throw -ExceptionMessage "*maps no covering suite to 'c'*"
    }

    It 'refuses to leave out uncovered lines, which would differ between a part and a whole run' {
        # Absent means on: that is PSMutant's default.
        foreach ($value in $true, $null) {
            { Get-PSCxMutationPartConfig -BaseConfig (SmallConfig -CoveredLinesOnly $value) -Part ([pscustomobject]@{ File = @('a') }) -ReportPath 'r' } |
                Should-Throw -ExceptionMessage '*must set coveredLinesOnly to false*'
        }
    }
}

Describe 'Get-GateMutationPartFault' {
    It 'accepts a part of a complete run' {
        Should-BeNull -Actual (Get-GateMutationPartFault -Requested 'b' -Of 2 -Name 'a', 'b')
    }

    It 'refuses a run with too few parts or too many, whichever part asks' {
        foreach ($of in 1, 3) {
            Get-GateMutationPartFault -Requested 'b' -Of $of -Name 'a', 'b' | Should-BeLikeString "The workflow runs $of part(s)*there are 2*"
        }
    }

    It 'refuses a part that does not exist' {
        Get-GateMutationPartFault -Requested 'c' -Of 2 -Name 'a', 'b' | Should-BeLikeString "There is no part 'c'*"
    }
}

Describe 'the parts ci.yml runs' {
    It 'are the parts there are, each once' {
        # Each part compares the counts, which a name written twice in place of another one passes.
        $line = @(Get-Content -LiteralPath (Join-Path $script:repo '.github/workflows/ci.yml') | Where-Object { $_ -match '^\s+part: \[' })
        $line.Count | Should-Be 1
        $names = (($line[0] -replace '^\s+part: \[', '') -replace '\]\s*$', '') -split ',\s*'
        ($names -join ',') | Should-Be (@(Get-PSCxMutationPart -Mutate @($script:base.mutate)).Name -join ',')
    }
}
