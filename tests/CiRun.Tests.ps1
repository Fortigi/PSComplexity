# What publish.yml waits for before it publishes: CI passed for exactly this commit. A gallery version
# cannot be withdrawn, so every test here is about a commit that nothing proved.

BeforeAll {
    $script:repo = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:repo 'tools/ReleaseDecisions.ps1')
}

Describe 'Get-GateCiRunVerdict' {
    BeforeAll {
        function Get-CiRun {
            param($Id, $Conclusion, $Trigger = 'push', $Sha = 'abc')
            [pscustomobject]@{ id = $Id; head_sha = $Sha; event = $Trigger; status = ($Conclusion ? 'completed' : 'in_progress'); conclusion = $Conclusion }
        }
        function Get-CiVerdict {
            # -Test is how both checks ended, or a table with one conclusion for each.
            param($Run, $Test = '', $Waited = 0)
            if ($Test -isnot [hashtable]) { $Test = $Test ? @{ 'test (ubuntu-latest)' = $Test; 'test (windows-latest)' = $Test } : @{} }
            Get-GateCiRunVerdict -Commit 'abc' -Run $Run -TestConclusion $Test -Check 'test (ubuntu-latest)', 'test (windows-latest)' -WaitedMinutes $Waited -LimitMinutes 120
        }
    }

    It 'passes only when the run and its two test jobs succeeded' {
        (Get-CiVerdict @(Get-CiRun 1 'success') 'success').State | Should-Be 'passed'
        (Get-CiVerdict @(Get-CiRun 1 'success') '').State | Should-Be 'refused'
        (Get-CiVerdict @(Get-CiRun 1 'failure') 'success').State | Should-Be 'refused'
    }

    It 'refuses when one of the two test jobs is missing or did not succeed, and names it' {
        (Get-CiVerdict @(Get-CiRun 1 'success') @{ 'test (ubuntu-latest)' = 'success' }).Message |
            Should-Be "CI run 1 did not pass: the run is 'success', test (windows-latest) is ''."
        (Get-CiVerdict @(Get-CiRun 1 'success') @{ 'test (ubuntu-latest)' = 'skipped'; 'test (windows-latest)' = 'success' }).Message |
            Should-Be "CI run 1 did not pass: the run is 'success', test (ubuntu-latest) is 'skipped'."
    }

    It 'accepts a success that arrives after the limit' {
        (Get-CiVerdict @(Get-CiRun 1 'success') -Test 'success' -Waited 500).State | Should-Be 'passed'
    }

    It 'refuses a run that ended as <_> at once, with or without a test job' -ForEach 'failure', 'cancelled', 'skipped', 'timed_out' {
        (Get-CiVerdict @(Get-CiRun 7 $_) 'failure').Message | Should-Be "CI run 7 did not pass: the run is '$_', test (ubuntu-latest) is 'failure', test (windows-latest) is 'failure'."
        (Get-CiVerdict @(Get-CiRun 7 $_)).State | Should-Be 'refused'
    }

    It 'waits for a run that has not ended, and refuses at the limit' {
        (Get-CiVerdict @(Get-CiRun 1 $null) -Test '' -Waited 119).State | Should-Be 'waiting'
        $late = Get-CiVerdict @(Get-CiRun 1 $null) -Test '' -Waited 120
        $late.State | Should-Be 'refused'
        $late.Message | Should-Be 'CI did not pass within 120 minutes. CI run 1 is in_progress.'
    }

    It 'lets the newest run decide, whatever order GitHub lists them in' {
        # 10 is newer than 9, and would not be if the ids were compared as text.
        $old = Get-CiRun '9' 'success'
        $new = Get-CiRun '10' 'failure'
        (Get-CiVerdict @($old, $new) 'failure').Message | Should-MatchString '^CI run 10 did not pass'
        (Get-CiVerdict @($new, $old) 'failure').Message | Should-MatchString '^CI run 10 did not pass'
    }

    It 'does not let the run of a pull request stand in for one that proves the commit' {
        $pr = Get-CiRun 9 'success' -Trigger 'pull_request'
        (Get-CiVerdict @($pr) -Test 'success' -Waited 5).Message | Should-MatchString '^CI has no run for this commit'
        # The paired half: the same call with a run that does count.
        (Get-CiVerdict @($pr, (Get-CiRun 8 'success' -Trigger 'workflow_dispatch')) -Test 'success' -Waited 5).Message | Should-Be 'CI run 8 passed.'
    }

    It 'does not let the green run of another commit stand in, even when it is newer' {
        $other = Get-CiRun 9 'success' -Sha 'def'
        (Get-CiVerdict @($other) -Test 'success' -Waited 5).State | Should-Be 'refused'
        # The paired half: the same call with a run of the commit itself.
        (Get-CiVerdict @($other, (Get-CiRun 8 'success')) -Test 'success' -Waited 5).Message | Should-Be 'CI run 8 passed.'
    }

    It 'gives a run five minutes to appear, and then refuses' {
        (Get-CiVerdict @() -Test '' -Waited 4.9).State | Should-Be 'waiting'
        (Get-CiVerdict @() -Test '' -Waited 5).State | Should-Be 'refused'
    }

    It 'keeps waiting when GitHub does not answer, and refuses at the limit' {
        # No answer is not the answer "no run", which is refused after five minutes.
        (Get-CiVerdict $null -Test '' -Waited 60).State | Should-Be 'waiting'
        (Get-CiVerdict $null -Test '' -Waited 120).Message | Should-MatchString '^CI did not pass within 120 minutes\. GitHub did not say'
    }
}

Describe 'Wait-PSCxCiRun.ps1' {
    BeforeAll {
        $script:wait = Join-Path -Path $script:repo -ChildPath 'tools/Wait-PSCxCiRun.ps1'
        # Stands in for the command line tool. It answers from $fake, in turn, and $null fails. Not from
        # $script: variables: called by the script under test, those are that script's.
        $fake = @{ Runs = @(); Jobs = @(); Path = [System.Collections.Generic.List[string]]::new() }
        function gh {
            $list = $args[1] -like '*/jobs?*' ? 'Jobs' : 'Runs'
            $fake.Path.Add($args[1])
            $answer, $fake[$list] = $fake[$list]
            $global:LASTEXITCODE = $answer ? 0 : 1
            $answer
        }
        $script:done = '{"workflow_runs":[{"id":3,"head_sha":"abc","event":"push","status":"completed","conclusion":"success"}]}'
        $script:busy = '{"workflow_runs":[{"id":3,"head_sha":"abc","event":"push","status":"queued","conclusion":null}]}'
    }

    BeforeEach { $fake.Path.Clear() }

    It 'waits through failed calls and a queued run, and passes when CI has' {
        # A failed call may not read as "no run" or "no test job": both refuse a commit that is fine.
        $fake.Runs = $null, $script:busy, $script:done, $script:done
        $fake.Jobs = $null, '{"jobs":[{"name":"gates","conclusion":"success"},{"name":"test (ubuntu-latest)","conclusion":"success"},{"name":"test (windows-latest)","conclusion":"success"}]}'
        $said = @(& $script:wait -Commit abc -Repository o/r -PollSeconds 0)
        $unanswered = 'abc: GitHub did not say which CI runs this commit has.'
        $said | Should-BeCollection @($unanswered, 'abc: CI run 3 is queued.', $unanswered, 'abc: CI run 3 passed.')
    }

    It 'asks for the runs of this commit, and for the latest jobs of the run it found' {
        $fake.Runs = @($script:done)
        $fake.Jobs = @('{"jobs":[{"name":"test (ubuntu-latest)","conclusion":"success"},{"name":"test (windows-latest)","conclusion":"success"}]}')
        $null = & $script:wait -Commit abc -Repository o/r -PollSeconds 0
        $fake.Path | Should-BeCollection @(
            'repos/o/r/actions/workflows/ci.yml/runs?head_sha=abc&per_page=100'
            'repos/o/r/actions/runs/3/jobs?filter=latest&per_page=100')
    }

    It 'throws when the test job is missing, although every other job succeeded' {
        $fake.Runs = @($script:done)
        $fake.Jobs = @('{"jobs":[{"name":"gates","conclusion":"success"}]}')
        { & $script:wait -Commit abc -Repository o/r -PollSeconds 0 } |
            Should-Throw -ExceptionMessage "CI run 3 did not pass: the run is 'success', test (ubuntu-latest) is '', test (windows-latest) is ''. Not publishing abc."
    }

    It 'comes before the step that publishes, and before the ones that prepare it' {
        $line = @(Get-Content -LiteralPath (Join-Path $script:repo '.github/workflows/publish.yml'))
        $at = @(foreach ($name in 'Require CI to have passed for this commit', 'Stage the module', 'Publish to PSGallery') {
                [array]::IndexOf($line, "      - name: $name")
            })
        $at[0] | Should-BeGreaterThan -1
        $at[1] | Should-BeGreaterThan $at[0]
        $at[2] | Should-BeGreaterThan $at[1]
        @($line | Where-Object { $_ -match '^\s+Publish-Module ' -and [array]::IndexOf($line, $_) -lt $at[2] }).Count | Should-Be 0
    }

    It 'is given a job that lasts longer than its own limit' {
        # Otherwise the job ends first, with a cancelled run that names no reason.
        $param = (Get-Command $script:wait).ScriptBlock.Ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'LimitMinutes' }
        $yml = Get-Content -LiteralPath (Join-Path -Path $script:repo -ChildPath '.github/workflows/publish.yml') -Raw
        $yml | Should-MatchString '(?m)^        run: \./tools/Wait-PSCxCiRun\.ps1 '
        $job = [int][regex]::Match($yml, '(?ms)^  publish:.*?^    timeout-minutes: (\d+)').Groups[1].Value
        $job | Should-BeGreaterThan ($param.DefaultValue.Value + 15)
    }
}
