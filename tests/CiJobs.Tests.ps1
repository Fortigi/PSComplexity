# The one thing between a red job and a merge is ci.yml's last job, `test`. Branch protection and
# publish.yml read its two legs and nothing else, so every test here is about a failure it could miss.

BeforeAll {
    $script:repo = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:repo 'tools/ReleaseDecisions.ps1')
    # The real workflow, so each case is one edit away from what ships.
    $script:ciLine = @(Get-Content -LiteralPath (Join-Path $script:repo '.github/workflows/ci.yml'))

    function script:Edited {
        # ci.yml with one line replaced by zero or more others. The line must occur exactly once in
        # the part of the file from -From on, or the test would assert against another edit.
        param([string]$Find, [string[]]$Replace = @(), [string]$From = 'jobs:')
        $start = [array]::IndexOf($script:ciLine, $From)
        $at = [array]::IndexOf($script:ciLine, $Find, $start)
        if ($start -lt 0 -or $at -lt 0) { throw "fixture line '$Find' not found after '$From'" }
        return @($script:ciLine[0..($at - 1)]) + $Replace + @($script:ciLine[($at + 1)..($script:ciLine.Count - 1)])
    }
}

Describe 'Get-PSCxJobResultFault' {
    It 'accepts jobs that all succeeded' {
        @(Get-PSCxJobResultFault -Result @{ gates = 'success'; mutation = 'success' }) -join ' ' | Should-Be ''
    }

    It 'names a job that was <_>, and only that one' -ForEach 'failure', 'cancelled', 'skipped', '' {
        $f = @(Get-PSCxJobResultFault -Result @{ gates = 'success'; mutation = $_ })
        $f.Count | Should-Be 1
        $f[0] | Should-Be "The job 'mutation' did not succeed: its result is '$_'."
    }

    It 'refuses an empty list, which has no failure in it either' {
        @(Get-PSCxJobResultFault -Result @{}) -join ' ' | Should-BeLikeString 'No job results*'
    }
}

Describe 'Get-PSCxUngatedJobFault' {
    BeforeAll {
        # `on:` holds an indented key before the jobs and a comment sits at column 0 between them:
        # read as a job, the first is a false alarm; read as the end of the jobs, the second hides one.
        function script:JobList {
            param([string]$Needs)
            return @('on:', '  push:', 'jobs:', '  gates:', '    runs-on: x', '# a note', '  mutation:', '    runs-on: x',
                '  test:', "    needs: $Needs", '    runs-on: x')
        }
    }

    It 'accepts an aggregate that waits for every other job' {
        @(Get-PSCxUngatedJobFault -Line (JobList '[gates, mutation]')) -join ' ' | Should-Be ''
    }

    It 'names the job that can fail unseen, and only that one, for needs: <_>' -ForEach 'gates', '[gates]' {
        $f = @(Get-PSCxUngatedJobFault -Line (JobList $_))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "*does not wait for the job 'mutation'*"
    }

    It 'refuses the job line "<_>", which it cannot read' -ForEach '  "lint":', '  lint :', '  li.nt:', '  lint: { runs-on: x }', '   lint:' {
        # Unread, the job would be missing from needs without anybody noticing.
        $f = @(Get-PSCxUngatedJobFault -Line (@('jobs:', $_, '    runs-on: x') + (JobList '[gates, mutation]')[3..10]))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The line '$($_.Trim())' stands where*"
    }

    It 'refuses a workflow without the aggregate, or with nothing beside it' {
        @(Get-PSCxUngatedJobFault -Line @('jobs:', '  gates:', '    runs-on: x')) -join ' ' | Should-BeLikeString "No job named 'test'*"
        @(Get-PSCxUngatedJobFault -Line @('jobs:', '  test:', '    runs-on: x')) -join ' ' | Should-BeLikeString '*is the only job*'
    }
}

Describe 'Get-PSCxSwallowedFailureFault' {
    It 'catches continue-on-error on <Where>' -ForEach @(
        @{ Where = 'a job'; Job = 'mutation'; Find = '  mutation:'; Add = '    continue-on-error: true' }
        @{ Where = 'a named step'; Job = 'mutation'; Find = '      - *modules'; Add = '      - name: x', '        continue-on-error: true'; From = '  mutation:' }
        @{ Where = 'the first line of a step'; Job = 'mutation'; Find = '      - *modules'; Add = '      - continue-on-error: true'; From = '  mutation:' }
        @{ Where = 'the last job itself'; Job = 'test'; Find = '    if: always()'; Add = '    continue-on-error: ${{ true }}' }
        @{ Where = 'a job, in quotes'; Job = 'mutation'; Find = '  mutation:'; Add = '    "continue-on-error": true' }
        @{ Where = 'a job, with a space before the colon'; Job = 'mutation'; Find = '  mutation:'; Add = '    continue-on-error : true' }
        @{ Where = 'a step in braces'; Job = 'mutation'; Find = '      - *modules'; Add = '      - { run: exit 1, continue-on-error: true }'; From = '  mutation:' }
        @{ Where = 'a step after two spaces'; Job = 'mutation'; Find = '      - *modules'; Add = '      -  continue-on-error: true'; From = '  mutation:' }
    ) {
        $from = $_.ContainsKey('From') ? $From : 'jobs:'
        $f = @(Get-PSCxSwallowedFailureFault -Line (Edited -Find $Find -Replace (@($Find) + $Add) -From $from))
        $f.Count | Should-Be 1
        $f[0] | Should-Be "The job '$Job' has continue-on-error, so a failure in it counts as success."
    }

    It 'catches a matrix leg left out by <_>' -ForEach '        exclude: [{ os: windows-latest }]', '        "exclude" : [{ os: windows-latest }]' {
        # The remaining legs succeed, so the job does too, and Windows was never tested.
        $os = '        os: [ubuntu-latest, windows-latest]'
        $f = @(Get-PSCxSwallowedFailureFault -Line (Edited -Find $os -Replace $os, $_))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The job 'gates' has 'exclude'*"
    }

    It 'catches a last job that a failed one would skip' {
        # Removed, and replaced by a condition that does not run after a cancelled job.
        foreach ($with in @(, @()), @(, @('    if: failure()'))) {
            $f = @(Get-PSCxSwallowedFailureFault -Line (Edited -Find '    if: always()' -Replace $with[0]))
            $f -join ' ' | Should-BeLikeString "'test' has no 'if: always()'*"
        }
    }
}

Describe 'Get-PSCxStepConditionFault' {
    It 'catches <Case>' -ForEach @(
        @{ Case = 'a misspelled plan output'; Find = "        if: steps.plan.outputs.selfmutation == 'true'"; Replace = @("        if: steps.plan.outputs.selfmutations == 'true'"); Step = 'Self-assess*' }
        @{ Case = 'tests kept off Windows'; Find = '      - name: Tests (reference scores + self-complexity gate)'; Step = 'Tests (reference*'
            Replace = @('      - name: Tests (reference scores + self-complexity gate)', "        if: matrix.os == 'ubuntu-latest'")
        }
        @{ Case = 'the key in quotes'; Find = '      - name: Tests (reference scores + self-complexity gate)'; Step = 'Tests (reference*'
            Replace = @('      - name: Tests (reference scores + self-complexity gate)', '        "if" : false')
        }
        @{ Case = 'a condition before the name'; Find = '      - name: Tests (reference scores + self-complexity gate)'; Step = ''
            Replace = @('      - if: false', '        name: Tests (reference scores + self-complexity gate)')
        }
    ) {
        $f = @(Get-PSCxStepConditionFault -Line (Edited -Find $Find -Replace $Replace))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The step '$Step' has the condition*"
    }

    It 'lists only steps ci.yml has, each with its condition' {
        # With nothing allowed every condition is named, which also shows that they are all read.
        $f = @(Get-PSCxStepConditionFault -Line $script:ciLine -Allowed @{})
        $f.Count | Should-Be $script:PSCxStepCondition.Count
        foreach ($name in $script:PSCxStepCondition.Keys) { ($f -join "`n").Contains("'$name'") | Should-BeTrue -Because $name }
    }
}

Describe 'ci.yml as shipped' {
    It 'lets no failure past its last job' {
        @(Get-PSCxUngatedJobFault -Line $script:ciLine) -join "`n" | Should-Be ''
        @(Get-PSCxSwallowedFailureFault -Line $script:ciLine) -join "`n" | Should-Be ''
        @(Get-PSCxStepConditionFault -Line $script:ciLine) -join "`n" | Should-Be ''
    }

    It 'reports under the two names branch protection and publish.yml wait for' {
        # A matrix leg is named "job (value)", unless the job sets a name of its own.
        $start = [array]::IndexOf($script:ciLine, '  test:')
        $test = $script:ciLine[$start..($script:ciLine.Count - 1)]
        @($test | Where-Object { $_ -match '^        \w+: \[' }) -join ' ' | Should-MatchString '^\s+check: \[ubuntu-latest, windows-latest\]$'
        @($test | Where-Object { $_ -match '^    name:' }).Count | Should-Be 0
    }
}

Describe 'Test-PSCxJobResult.ps1' {
    BeforeAll {
        $script:tool = Join-Path $script:repo 'tools/Test-PSCxJobResult.ps1'
        $script:good = '{"gates":{"result":"success","outputs":{}},"mutation":{"result":"success","outputs":{}}}'
    }

    It 'passes when every job succeeded' {
        (& $script:tool -NeedsJson $script:good) -join ' ' | Should-BeLikeString '*Every job succeeded.'
    }

    It 'fails when one job did not, or when it is told nothing' {
        { & $script:tool -NeedsJson $script:good.Replace('"mutation":{"result":"success"', '"mutation":{"result":"skipped"') } |
            Should-Throw -ExceptionMessage "The job 'mutation' did not succeed: its result is 'skipped'."
        { & $script:tool -NeedsJson '' } | Should-Throw -ExceptionMessage 'No job results*'
    }

    It 'fails on a workflow that hides a failure, although every job it was told about succeeded' {
        # The unit tests above run inside `gates`, so they cannot report an edit that hides `gates`.
        $file = Join-Path ([System.IO.Path]::GetTempPath()) "pscx-ci-$([guid]::NewGuid().ToString('N')).yml"
        try {
            Edited -Find '    needs: [gates, mutation]' -Replace '    needs: [mutation]' | Set-Content -LiteralPath $file
            { & $script:tool -NeedsJson '{"mutation":{"result":"success"}}' -WorkflowFile $file } |
                Should-Throw -ExceptionMessage "*does not wait for the job 'gates'*"
        }
        finally { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Get-PSCxSelfMutationFault' {
    BeforeAll {
        function script:RunResult {
            param([int]$ExitCode, [string]$Reason, [int]$Total = 10, [string[]]$Stale = @())
            [pscustomobject]@{ ExitCode = $ExitCode; FailureReason = $Reason; Score = 90.0; Total = $Total; StaleEquivalents = $Stale }
        }
    }

    It 'accepts a run that passed' {
        Should-BeNull -Actual (Get-PSCxSelfMutationFault -Result (RunResult 0 'None'))
    }

    It 'names the stale declarations rather than blaming the score' {
        Get-PSCxSelfMutationFault -Result (RunResult 1 'StaleEquivalents' -Stale 'a:F:d') | Should-BeLikeString '*no longer describe this run: a:F:d.*'
    }

    It 'fails a score that does not pass, with its reason' {
        Get-PSCxSelfMutationFault -Result (RunResult 1 'BelowThreshold') | Should-Be 'Mutation score 90% does not pass (BelowThreshold).'
    }

    It 'fails a run without a mutant, whatever its exit code' {
        Get-PSCxSelfMutationFault -Result (RunResult 0 'None' -Total 0) | Should-BeLikeString 'The run evaluated no mutants*'
    }
}
