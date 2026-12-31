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

Describe 'Get-GateJobResultFault' {
    It 'accepts jobs that all succeeded' {
        @(Get-GateJobResultFault -Result @{ gates = 'success'; mutation = 'success' }) -join ' ' | Should-Be ''
    }

    It 'names a job that was <_>, and only that one' -ForEach 'failure', 'cancelled', 'skipped', '' {
        $f = @(Get-GateJobResultFault -Result @{ gates = 'success'; mutation = $_ })
        $f.Count | Should-Be 1
        $f[0] | Should-Be "The job 'mutation' did not succeed: its result is '$_'."
    }

    It 'refuses an empty list, which has no failure in it either' {
        @(Get-GateJobResultFault -Result @{}) -join ' ' | Should-BeLikeString 'No job results*'
    }
}

Describe 'Get-GateUngatedJobFault' {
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
        @(Get-GateUngatedJobFault -Line (JobList '[gates, mutation]')) -join ' ' | Should-Be ''
    }

    It 'names the job that can fail unseen, and only that one, for needs: <_>' -ForEach 'gates', '[gates]' {
        $f = @(Get-GateUngatedJobFault -Line (JobList $_))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "*does not wait for the job 'mutation'*"
    }

    It 'refuses the job line "<_>", which it cannot read' -ForEach '  "lint":', '  lint :', '  li.nt:', '  lint: { runs-on: x }', '   lint:' {
        # Unread, the job would be missing from needs without anybody noticing.
        $f = @(Get-GateUngatedJobFault -Line (@('jobs:', $_, '    runs-on: x') + (JobList '[gates, mutation]')[3..10]))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The line '$($_.Trim())' stands where*"
    }

    It 'refuses a workflow without the aggregate, or with nothing beside it' {
        @(Get-GateUngatedJobFault -Line @('jobs:', '  gates:', '    runs-on: x')) -join ' ' | Should-BeLikeString "No job named 'test'*"
        @(Get-GateUngatedJobFault -Line @('jobs:', '  test:', '    runs-on: x')) -join ' ' | Should-BeLikeString '*is the only job*'
    }
}

Describe 'needs written over several lines' {
    BeforeAll { $script:one = '    needs: [gates, mutation, powershell]' }

    It 'is read when it is <Form>' -ForEach @(
        @{ Form = 'a list'; To = '    needs:', '      - gates', '      # why', '      - powershell', '      - mutation # and this' }
        @{ Form = 'a list under the key itself'; To = '    needs:', '    - gates', '    - powershell', '    - "mutation"' }
        @{ Form = 'in brackets'; To = '    needs: [gates, powershell,', '      mutation]' }
    ) {
        @(Get-GateUngatedJobFault -Line (Edited -Find $script:one -Replace $To)) -join ' ' | Should-Be ''
        # And still names what is missing: here the last of the two.
        $short = @($To) -replace 'mutation', 'gates'
        @(Get-GateUngatedJobFault -Line (Edited -Find $script:one -Replace $short)) -join ' ' | Should-BeLikeString "*does not wait for the job 'mutation'*"
    }

    It 'does not take a job named only in a comment, or on the next key, for one it waits for' {
        $to = '    needs: [gates, powershell] # not mutation', '    name: mutation'
        @(Get-GateUngatedJobFault -Line (Edited -Find $script:one -Replace $to)) -join ' ' | Should-BeLikeString "*does not wait for the job 'mutation'*"
    }
}

Describe 'Get-PSCxSwallowedFailureFault' {
    It 'accepts the words where they are no key: <_>' -ForEach @(
        '      - run: ./tool.ps1 -exclude x'
        '      - name: Files to exclude from continue-on-error'
        '      - uses: x # exclude nothing, no continue-on-error'
        "      - run: |`n          exclude: x`n`n          continue-on-error: true"
        "      - shell: pwsh`n        run: >-`n          exclude: x"
    ) {
        $f = @(Get-PSCxSwallowedFailureFault -Line (Edited -Find '      - *modules' -Replace (@('      - *modules') + ($_ -split "`n")) -From '  mutation:'))
        $f -join ' ' | Should-Be ''
    }

    It 'still sees a key that follows a block of text' {
        # The key stands no deeper than `run`, so the text has ended.
        $add = '      - run: |', '          exit 1', '        continue-on-error: true'
        $f = @(Get-PSCxSwallowedFailureFault -Line (Edited -Find '      - *modules' -Replace $add -From '  mutation:'))
        $f.Count | Should-Be 1
    }

    It 'accepts the last job''s condition in ${{ }}' {
        @(Get-PSCxSwallowedFailureFault -Line (Edited -Find '    if: always()' -Replace '    if: ${{ always() }} # why')) -join ' ' | Should-Be ''
    }

    It 'catches legs that all run on one system' {
        $f = @(Get-PSCxSwallowedFailureFault -Line (Edited -Find '    runs-on: ${{ matrix.os }}' -Replace '    runs-on: ubuntu-latest'))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The job 'gates' has an os matrix but*"
    }

    It 'catches an os matrix without both systems: <_>' -ForEach '[ubuntu-latest]', '[ubuntu-latest, ubuntu-latest]', '' {
        $os = '        os: [ubuntu-latest, windows-latest]'
        $f = @(Get-PSCxSwallowedFailureFault -Line (Edited -Find $os -Replace "        os: $_"))
        $f.Count | Should-Be 1
        $f[0] | Should-Be "The job 'gates' has the os matrix '$_', so it does not run on both systems. Write os: [ubuntu-latest, windows-latest]."
    }

    It 'reads an os matrix of both systems written <Case>' -ForEach @(
        @{ Case = 'the other way round'; To = @('        os: [ windows-latest,ubuntu-latest ] # both') }
        @{ Case = 'with quotes'; To = @("        os: ['ubuntu-latest', `"windows-latest`"]") }
        @{ Case = 'as a list'; To = @('        os:', '          - ubuntu-latest', '          # why', '          - "windows-latest"') }
        @{ Case = 'as a list under the key itself'; To = @('        os:', '        - ubuntu-latest', '        - windows-latest') }
        @{ Case = 'in brackets over several lines'; To = @('        os: [', '          ubuntu-latest,', '          windows-latest', '        ]') }
    ) {
        $os = '        os: [ubuntu-latest, windows-latest]'
        @(Get-PSCxSwallowedFailureFault -Line (Edited -Find $os -Replace $To)) -join ' ' | Should-Be ''
        # And still sees that one is missing.
        $f = @(Get-PSCxSwallowedFailureFault -Line (Edited -Find $os -Replace ($To -replace 'windows', 'ubuntu')))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The job 'gates' has the os matrix *does not run on both systems*"
    }

    It 'refuses an os matrix in a form it cannot read: <_>' -ForEach @(
        '        "os": [ubuntu-latest]', "        'os' : [ubuntu-latest]", '        os : [ubuntu-latest]', '        include: [{ os: ubuntu-latest }]'
        '          - os: ubuntu-latest', '            os: ubuntu-latest', '      matrix: {os: [ubuntu-latest]}', '      matrix: { part: [a],os: [ubuntu-latest] }'
    ) {
        $f = @(Get-PSCxSwallowedFailureFault -Line (Edited -Find '        os: [ubuntu-latest, windows-latest]' -Replace $_))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The job 'gates' has an os matrix that cannot be read: *"
    }

    It 'catches a shell that can hide a failure: <_>' -ForEach @(
        '        shell: pwsh -Command "& {0}; exit 0"', '        "shell" : bash', '    defaults: { run: { shell: sh } }'
    ) {
        $find = '      - name: Self-assess (PSMutant mutation testing, one part)'
        $line = $_ -match '^    defaults' ? (Edited -Find '  mutation:' -Replace '  mutation:', $_) : (Edited -Find $find -Replace $find, $_)
        $f = @(Get-PSCxSwallowedFailureFault -Line $line)
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The job 'mutation' has the shell *Write shell: pwsh."
    }

    It 'accepts pwsh in quotes and with a comment' {
        $find = '      - name: Self-assess (PSMutant mutation testing, one part)'
        @(Get-PSCxSwallowedFailureFault -Line (Edited -Find $find -Replace $find, '        shell: "pwsh" # why')) -join ' ' | Should-Be ''
    }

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

Describe 'Get-GateStepConditionFault' {
    It 'catches <Case>' -ForEach @(
        @{ Case = 'a misspelled plan output'; Find = "        if: steps.plan.outputs.selfmutation != 'false'"; Replace = @("        if: steps.plan.outputs.selfmutations == 'true'"); Step = 'Self-assess*' }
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
        $f = @(Get-GateStepConditionFault -Allowed $script:PSCxStepCondition -ListName '$script:PSCxStepCondition in tools/ReleaseDecisions.ps1' -Line (Edited -Find $Find -Replace $Replace))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The step '$Step' has the condition*"
    }

    It 'reads a condition and a name as YAML does: <Case>' -ForEach @(
        @{ Case = 'a comment behind the condition'; Find = "        if: steps.plan.outputs.selfmutation != 'false'"; To = "        if: steps.plan.outputs.selfmutation != 'false' # why" }
        @{ Case = 'the condition in quotes'; Find = "        if: steps.plan.outputs.selfmutation != 'false'"; To = "        if: `"steps.plan.outputs.selfmutation != 'false'`"" }
        @{ Case = 'the name in quotes'; Find = '      - name: Self-assess (PSMutant mutation testing, one part)'; To = "      - name: 'Self-assess (PSMutant mutation testing, one part)' # why" }
    ) {
        @(Get-PSCxHiddenFailureFault -Line (Edited -Find $Find -Replace $To)) -join ' ' | Should-Be ''
    }

    It 'accepts a listed condition in ${{ }}, and says where to list a new one' {
        $if = "        if: steps.plan.outputs.selfmutation != 'false'"
        @(Get-GateStepConditionFault -Allowed $script:PSCxStepCondition -ListName '$script:PSCxStepCondition in tools/ReleaseDecisions.ps1' -Line (Edited -Find $if -Replace "        if: `${{ steps.plan.outputs.selfmutation != 'false' }}")) -join ' ' | Should-Be ''
        @(Get-GateStepConditionFault -Allowed $script:PSCxStepCondition -ListName '$script:PSCxStepCondition in tools/ReleaseDecisions.ps1' -Line (Edited -Find $if -Replace '        if: success()')) -join ' ' | Should-BeLikeString '*put it in $script:PSCxStepCondition*'
    }

    It 'lists only steps ci.yml has, each with its condition' {
        # With nothing allowed every condition is named, which also shows that they are all read.
        $f = @(Get-GateStepConditionFault -Line $script:ciLine -ListName 'the list' -Allowed @{})
        $f.Count | Should-Be $script:PSCxStepCondition.Count
        foreach ($name in $script:PSCxStepCondition.Keys) { ($f -join "`n").Contains("'$name'") | Should-BeTrue -Because $name }
    }
}

Describe 'ConvertFrom-GateYamlScalar' {
    It 'reads <Text> as <Value>' -ForEach @(
        @{ Text = ' plan '; Value = 'plan' }
        @{ Text = ' plan # why'; Value = 'plan' }
        @{ Text = ' a#b'; Value = 'a#b' }
        @{ Text = ' # only a comment'; Value = '' }
        @{ Text = ' "a # b" # why'; Value = 'a # b' }
        @{ Text = " 'it''s'"; Value = "it's" }
        @{ Text = " 'a' == 'b'"; Value = "'a' == 'b'" }
    ) {
        ConvertFrom-GateYamlScalar -Text $Text | Should-Be $Value
    }
}

Describe 'Get-PSCxStepFault' {
    It 'finds the plan step by its id written <_>' -ForEach '"plan"', "'plan'", 'plan # the gate plan' {
        @(Get-PSCxStepFault -Line (Edited -Find '        id: plan' -Replace "        id: $_")) -join ' ' | Should-Be ''
    }

    It 'catches a step whose command is <Case>' -ForEach @(
        @{ Case = 'empty'; To = @('        run:') }
        @{ Case = 'an empty string'; To = @("        run: ''") }
        @{ Case = 'only comments'; To = @('        run: |', '          # ./tools/Test-PSCxCiParity.ps1', '') }
        @{ Case = 'gone'; To = @() }
    ) {
        $f = @(Get-PSCxStepFault -Line (Edited -Find '        run: ./tools/Test-PSCxCiParity.ps1' -Replace $To))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The step 'CI parity*' of the job 'gates', on line *has no command and uses no action*"
    }

    It 'catches steps written <Case>, whose conditions no rule reads' -ForEach @(
        @{ Case = 'four spaces deep'; To = @('    steps:', '    - name: x', '      if: false', '      run: exit 1') }
        @{ Case = 'eight spaces deep'; To = @('    steps:', '        - name: x', '          if: false', '          run: exit 1') }
        @{ Case = 'on one line'; To = @('    steps: [{ if: false, run: exit 1 }]') }
    ) {
        $new = @('  lint:', '    runs-on: x') + $To
        $f = @(Get-PSCxStepFault -Line (Edited -Find '  mutation:' -Replace ($new + '  mutation:')))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The steps of the job 'lint' cannot be read*"
    }

    It 'catches a plan step <Case>, in every job that uses it' -ForEach @(
        @{ Case = 'without its id'; To = @() }
        @{ Case = 'with another id'; To = @('        id: gateplan') }
    ) {
        # The outputs are then empty, and the plan decides nothing.
        $f = @(Get-PSCxStepFault -Line (Edited -Find '        id: plan' -Replace $To))
        $f.Count | Should-Be 4
        @($f | Where-Object { $_ -like "*reads steps.plan, but no earlier step of the job 'gates'*" }).Count | Should-Be 1
        @($f | Where-Object { $_ -like "*reads steps.plan, but no earlier step of the job 'mutation'*" }).Count | Should-Be 1
        @($f | Where-Object { $_ -like "*reads steps.plan, but no earlier step of the job 'powershell'*" }).Count | Should-Be 2
    }

    It 'catches a plan that runs after the step that reads it' {
        $moved = @(Edited -Find '      - *plan' -From '  mutation:') + '      - *plan'
        # The alias now stands in the last job, so the mutation job has lost it as well.
        $f = @(Get-PSCxStepFault -Line $moved)
        $f.Count | Should-Be 2
        $f[0] | Should-BeLikeString "The job 'mutation' has no step 'Gate plan*"
        $f[1] | Should-BeLikeString "*no earlier step of the job 'mutation'*"
    }

    It 'catches the deleted step <_>' -ForEach 'Tests (reference scores + self-complexity gate)', 'Self-assess (PSMutant mutation testing, one part)' {
        $f = @(Get-PSCxStepFault -Line (Edited -Find "      - name: $_" -Replace '      - name: Something else'))
        $f.Count | Should-Be 1
        $f[0] | Should-BeLikeString "The job '*' has no step '$_'*"
    }

    It 'requires every step that can fail a job' {
        # A new gate is not protected until it is listed. Only the steps that set the tools up are
        # left out: without one of those, a later step fails.
        $setup = 'Load pinned versions', 'Cache pinned PowerShell modules', 'Install pinned modules', 'Cache downloaded PowerShell runtimes'
        foreach ($job in 'gates', 'mutation', 'powershell', 'test') {
            $names = @(Get-PSCxWorkflowStep -Line $script:ciLine | Where-Object { $_.Job -eq $job -and $_.Name -and $_.Name -notin $setup } | ForEach-Object Name)
            ($names -join "`n") | Should-Be ($script:PSCxRequiredStep[$job] -join "`n") -Because (
                "`$script:PSCxRequiredStep in tools/ReleaseDecisions.ps1 lists the steps of the job '$job' in their order. Add a new step there")
        }
    }
}

Describe 'ci.yml as shipped' {
    It 'lets no failure past its last job' {
        @(Get-PSCxHiddenFailureFault -Line $script:ciLine) -join "`n" | Should-Be ''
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
            Edited -Find '    needs: [gates, mutation, powershell]' -Replace '    needs: [mutation, powershell]' | Set-Content -LiteralPath $file
            { & $script:tool -NeedsJson '{"mutation":{"result":"success"}}' -WorkflowFile $file } |
                Should-Throw -ExceptionMessage "*does not wait for the job 'gates'*"
        }
        finally { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Get-GateSelfMutationFault' {
    BeforeAll {
        function script:RunResult {
            param([int]$ExitCode, [string]$Reason, [int]$Total = 10, [string[]]$Stale = @())
            [pscustomobject]@{ ExitCode = $ExitCode; FailureReason = $Reason; Score = 90.0; Total = $Total; StaleEquivalents = $Stale }
        }
    }

    It 'accepts a run that passed' {
        Should-BeNull -Actual (Get-GateSelfMutationFault -Result (RunResult 0 'None'))
    }

    It 'names the stale declarations rather than blaming the score' {
        Get-GateSelfMutationFault -Result (RunResult 1 'StaleEquivalents' -Stale 'a:F:d') | Should-BeLikeString '*no longer describe this run: a:F:d.*'
    }

    It 'fails a score that does not pass, with its reason' {
        Get-GateSelfMutationFault -Result (RunResult 1 'BelowThreshold') | Should-Be 'Mutation score 90% does not pass (BelowThreshold).'
    }

    It 'fails a run without a mutant, whatever its exit code' {
        Get-GateSelfMutationFault -Result (RunResult 0 'None' -Total 0) | Should-BeLikeString 'The run evaluated no mutants*'
    }
}
