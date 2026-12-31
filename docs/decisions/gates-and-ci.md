# Gates, workflows and tools

## Gates

CI (`.github/workflows/ci.yml`) runs:

| Gate | What it is |
|---|---|
| Lint | `tools/Invoke-PSCxAnalyzer.ps1` — **every severity**, and it throws. The same script code scanning and publish run |
| CI parity | `tools/Test-PSCxCiParity.ps1` — the capabilities this repo and PSMutant both promise, checked over `.github/workflows/` |
| PowerShell compatibility | `tools/Test-PSCxPowerShellCompatibility.ps1` — one leg per supported minor, 7.0 upward: a fixture, then the whole suite. A job of its own, Windows only -- see "A declared floor" |
| Unit tests | whole `tests/` directory, 0 failures |
| Order independence | `tools/Test-PSCxOrderIndependence.ps1` -- the same suite again, reversed, plus an environment comparison |
| Complexity | **its own** `Test-PSComplexity` against `src/`, 15 / 15 per unit |
| Self-mutation | PSMutant against `psmutant.self.config.json`, break = 100. Two jobs of its own, three workers each -- see below |

**Three jobs run side by side: `powershell` for the other PowerShell versions, `mutation` for
self-mutation, and `gates` for the rest.** None needs anything another produces, so the slowest sets
the time. The mutation run is divided over
two machines by source file:

- **Both parts together are the gate, and no file can be in neither.** `tools/MutationParts.ps1` names
  the files of one part; the other holds every file it does not name. A file is never cut in pieces, so
  a mutant gets the same verdict as in a whole run. That also needs `coveredLinesOnly: false`: with it
  on, a mutant only the other part's suites reach would drop out unseen, so a part refuses it.
- **A missing part fails.** Each compares how many parts the workflow runs with how many there are.
- **Branch protection and `publish.yml` read `test (ubuntu-latest)` and `test (windows-latest)`, and
  nothing else.** Those are the two legs of the last job, and each checks every other job on both
  operating systems. A new job goes in its `needs`; anything but `success` fails it, so a planned skip
  skips STEPS and never a job. `tools/Test-PSCxJobResult.ps1` also reads `ci.yml` itself and refuses a
  job missing from `needs` or written in a form it cannot read, `continue-on-error`, a `shell` other than `pwsh`, `exclude` in a
  matrix, an `os` matrix that lacks a system or does not run on `matrix.os`, a step that does nothing,
  steps at a depth its rules do not read, a step `if:` that
  `$script:PSCxStepCondition` does not list, a missing step that `$script:PSCxRequiredStep` does, a
  `steps.<id>` no earlier step has, and a last job without `if: always()`: the unit tests hold the
  same, but they run inside a job such an edit can hide.
- **`publish.yml` waits for that run through `tools/Wait-PSCxCiRun.ps1`** (#263): the newest `ci.yml` run of
  the tagged commit that no pull request started, up to two hours. A pull request's run reports the same two
  names, but tests the merge with `main` and may skip gates. The job's limit has to stay longer than the wait.
- **`tests/PolicyScale.Tests.ps1` is in no covering suite on purpose** (#242). It is one timing test that
  took most of `tests/Policy.Tests.ps1`'s time for every mutant of `src/Policy.ps1`, and a timing
  failure on a busy machine reads as a kill. The ordinary test run executes it.

Coverage is measured by one committed script, and it is enforced:

```powershell
./tools/Measure-PSCxCoverage.ps1        # fails below 100%
```

It is a script rather than a recipe in this file because a recipe cannot be run by CI: the
figures here were a claim nobody checked, and the count quoted in `CHANGELOG.md` had been
wrong for two releases. Do not quote a command count in prose — the script prints it.

`UseBreakpoints` is set as a **hedge, not a fix**. Elsewhere it is load-bearing, because a
nested Pester run tears down Pester 6's Profiler tracer and every file discovered afterwards
reports a plausible near-zero. Measured here both ways on the same suite, the two agree
exactly, because nothing in `tests/` starts a nested run. The setting costs a little speed
and means a future test that does start one cannot quietly halve the number.

- **Every gate is a committed script, and a figure in prose is one nobody checks** (#27, #28).
  Coverage was claimed here at 100% long before anything measured it; it is
  `tools/Measure-PSCxCoverage.ps1` now. Where a sentence states something checkable -- the pins
  above are the example -- a test in `tests/Release.Tests.ps1` holds it to the source.

- **One committed analyzer script, and running it IS passing it.** All three callers -- the
  lint step in `ci.yml`, the same check in `publish.yml`, and the required `code-scanning.yml`
  -- run `tools/Invoke-PSCxAnalyzer.ps1`, so they cannot analyse different paths, different
  settings or, as they did until #19, different severities. There is **no `-Severity` filter**:
  rules are excluded by name in `PSScriptAnalyzerSettings.psd1`, with a reason, where a severity
  filter mutes a whole band nobody decided about.

  **It throws on a finding**, so the exit code is the answer. It did not always: it returned
  findings and exited 0 either way, the verdict lived in two workflow steps, and running it by
  hand was therefore not the same as passing it. `-PassThru` returns the findings without
  failing, for code scanning, which uploads them rather than gating on them -- an empty set
  there is a meaningful upload that clears alerts for rules already fixed. The decision itself
  is `Get-GateLintFault` in `tools/shared/CiJobs.ps1`, with tests, like every other gate decision.

  **`Write-Output`, never `Write-Host`, in `tools/`.** `PSAvoidUsingWriteHost` is not excluded
  here and every other script in `tools/` prints that way. A project whose gate scripts print for
  a living may exclude the rule instead; that choice does not travel here, and code written under
  it fails this gate on its first run.

- **The two repositories' CI is compared by a rule set, not by memory.** This module and PSMutant
  gate each other, which makes it easy to assume their pipelines are comparable. They were not --
  thirteen capabilities apart at once, and *nothing compared them*, because each workflow reads
  perfectly well on its own and a gap is only visible from outside either repo.

  `tools/Test-PSCxCiParity.ps1` checks `.github/workflows/` against the shared rules in
  `tools/shared/ParityDecisions.ps1`: every job carries a `timeout-minutes`, every workflow a concurrency
  group and a `permissions` block, `publish.yml` never cancels in progress, every action pinned to a
  SHA with the version in a trailing comment, no version written out where `pins.env` should be
  read, no lint spelled inline, every Pester configuration disabling the classic `Should` syntax,
  and `ci.yml` running a matrix over both operating systems with `fail-fast: false`.

  **The rules are stated as shape, never by file name**, so `ParityDecisions.ps1` is the same file in
  both repos, and declining a rule becomes a deletion somebody has to argue for in a diff rather than
  a silence.

  It reads **comment-stripped** text, which is not fussiness: a workflow can spend six lines of
  prose on `Invoke-ScriptAnalyzer` explaining why it does *not* call it, and a grep reads that as
  an inline lint gate. It is text rather than parsed YAML because PowerShell ships no
  YAML parser, and pinning one would add a dependency to the gate that watches the dependencies.

  The rule set found a real gap on its first run: a `publish.yml` ran the suite with the classic
  `Should` syntax still legal while the matching `ci.yml` forbade it -- a publish-time gate weaker
  than the merge gate, which is the direction that matters.

- **`tools/shared/` is the same folder, byte for byte, in this repository and in PSMutant.** Change a
  file there in both, with one pull request each. The names in it start with `Gate` and belong to
  neither module, and nothing in it calls a function from outside the folder. `ReleaseDecisions.ps1`
  loads it, except the files that only one script needs. The weekly `pin-freshness.yml` compares
  the two folders with `tools/Compare-PSCxSharedTool.ps1` and opens an issue when they differ. It does
  not see a difference in line endings or in a byte order mark. A
  function that has to differ moves out of the folder; one that is only alike never goes in.

  Some decisions look alike and stay apart on purpose. The two `ci.yml` files name their last job and
  their steps differently, so what can swallow a failure (`Get-PSCxSwallowedFailureFault`) and which steps
  a job must have are checked by different rules. Which paths a gate does not read differs too, so
  `Test-PSCxSkipSafePath` stays here and only the plan built on it is shared.

- **`src/shared/` is the same agreement for code that ships.** Both modules follow links and write
  documents in the same way, and a fault repaired in one copy only is still in the other. The names there
  start with `Shared`. Each file has a test file of its own, `tests/<name>.Tests.ps1`, which loads nothing
  else and is compared too: a covering suite has to kill the file's mutants in both repositories. Each
  module still ships its own copy, because neither may depend on the other being installed. A message in
  it names neither module nor a parameter that only one has.

- **A pull request pays only for the expensive gates its change can reach.** `Get-PSCxGatePlan` in
  `ReleaseDecisions.ps1` decides, from the files a PR changed, whether self-assessment and the
  compatibility legs run; `tools/Get-PSCxGatePlan.ps1` gathers the inputs and prints the reason for
  each gate. The design is shared with PSMutant, which records the reasons in full: an allowlist of
  SAFE paths so an unknown path runs everything (a changed test runs the compatibility legs too, since
  they run the suite), only pull requests are planned, an empty change
  list runs everything, and steps are skipped by `if:` inside the job rather than by a `paths:`
  filter that would leave a required check pending forever. The parity rules refuse both a
  path-filtered `ci.yml` and one whose expensive steps ignore the plan.

- **`Write-Output` inside a value-returning function joins its return value.** `PSAvoidUsingWriteHost`
  is deliberately not excluded here, so every `tools/` script prints through the pipeline -- and a
  helper that prints progress AND returns a path hands the caller both, concatenated. The symptom
  names a command that is a whole English sentence, and points at the call site rather than the
  print.

  Progress belongs to the caller, whose output nobody captures. Swept the eight scripts in `tools/`
  for functions that both `Write-Output` and `return` a value: there is exactly one such pattern and
  it was fixed on the run that found it, so the negative is confirmed rather than assumed -- and the
  sweep was checked against a planted case first, because a scan that cannot fire proves nothing.
