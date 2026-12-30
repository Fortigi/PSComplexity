# PSComplexity: guide for AI assistants

Cyclomatic and cognitive complexity for PowerShell, computed from the syntax tree. Ships
`Measure-PSComplexity` (data) and `Test-PSComplexity` (CI gate), published to the PowerShell Gallery.

**This file holds the rules. The reasons, measurements and history are in
[docs/decisions/](docs/decisions/README.md).** Read the linked file before you change the area it
covers or argue with a rule. A new rule goes here in a line or two, its reason goes there.

## The rule that matters most

**This tool's own numbers are the product. PSComplexity holds itself to 100% line coverage and 100%
self-mutation (`thresholds.break` is 100), and passes its own complexity gate: at most 15 cyclomatic and
15 cognitive per unit in `src/`.** A change that drops any of the three is not finished.

## Before you push

- The suite: whole `tests/`, 0 failures, with the classic `Should` syntax disabled as in CI.
- `tools/Invoke-PSCxAnalyzer.ps1`: every severity, throws on a finding.
- `tools/Measure-PSCxCoverage.ps1`: fails below 100%.
- `Test-PSComplexity` over `src/`; `tests/SelfComplexity.Tests.ps1` runs it.
- Self-mutation: PSMutant with `psmutant.self.config.json`, break at 100.
- CI also checks parity with PSMutant, release consistency, reversed test order, and every supported
  Pester and PowerShell minor.

More: [gates and CI](docs/decisions/gates-and-ci.md).

## Branches, versions, releases

- `feature/<name>` or `bugfixes/<name>`, one issue per branch, pull request into `main`.
- Bump `ModuleVersion` in the pull request and write `CHANGELOG.md` by hand. `publish.yml` refuses a tag
  that differs from `ModuleVersion`.
- **No bump and no changelog entry when nothing a consumer runs changes**: only `.github/`, `tools/`,
  `tests/`, a config, this file or `docs/`, only `README.md`, or only comments in `src/`. The package is
  `PSComplexity.psd1`, `PSComplexity.psm1`, `src`, `schemas`, `rules`, `LICENSE` and `README.md`.
- Nothing goes under `[Unreleased]` above a version that is already on the gallery: bump, or drop the entry.
- `ReleaseNotes` is generated from the changelog with `tools/Test-PSCxRelease.ps1 -Apply`. Each
  `### For consumers` entry is a paragraph that opens with a bold sentence. That script checks that the
  version, changelog and notes agree, not that an entry is missing.
- The bump rules and `-ChangedFile` (never a git ref) are the same in PSMutant. Change both or none.

More: [releases](docs/decisions/releases.md).

## The metric

- **The reference scores are the contract.** `tests/Cognitive.Tests.ps1` pins the SonarSource examples:
  prime sieve 7, plain switch 1, recursive fibonacci 3, `if (a -and b -or c)` 3. A change that moves one
  is wrong until proven otherwise.
- The cognitive metric is the SonarSource one in full, **plus** PowerShell constructs it does not cover:
  `ForEach-Object`, `Where-Object`, `.ForEach()`, `.Where()`, `&&`, `||`, `??`. The README lists each with
  its rule; they are pinned too, and moving one is a decision. Tests labelled `DECISION` are cases the
  specification leaves open; the README section "Constructs inside a condition" answers them.
- Every syntax type the parser can emit is scored or excluded with a written reason
  (`tests/Vocabulary.Tests.ps1`), because an unknown construct can only lower a score.
- `$script:PSCxMetricVersion` in `src/Scan.ps1` moves whenever a score can change for source that did not.
  A baseline from another version is refused, never compared.
- **A unit** is a function or filter, a class method or constructor, an initialised class property, and one
  `<script-body>` per file. A class method's body is itself a `FunctionDefinitionAst` inside the
  `FunctionMemberAst`: both must resolve to the member, or the method is found twice.

### Measuring a file

- One object holds everything about the file: `Get-PSCxFileIndex` builds it, and it is passed as `-Index`.
  No function writes a `$script:` variable; such a value is a constant set at load.
- One walk buckets every node by type, with .NET delegates and no PowerShell per node. Collectors read the
  buckets and never call `FindAll` themselves.
- `Get-PSCxNodeByTypeName` (exact type) and `Get-PSCxNodeByKind` (`-is`) stay separate. Keep the walk's
  order; don't sort by offset.
- A boundary can be `$null`, so ask the depth table whether a node is known. Nesting is worked out from
  the parent **down**: caching it on the way up gives wrong totals with a green suite. Compare real totals
  over a deep file before and after a change there.
- `Get-PSCxSelfCallCandidate` may let too much through, never too little: a recursion it holds back is
  counted by nobody. A new form of self-call passes there first.
- The metric maps take rows, not a syntax tree, and each row set is collected once. The unit table is a
  mandatory parameter, without a fallback.
- In a loop over nodes, .NET method calls are the cost; indexers and properties are cheap. No C# through
  `Add-Type` and no compiled expression trees: they cannot be mutated.
- Measure speed interleaved, in CPU time, with identical output. One ordered comparison can point the
  wrong way.

More: [metric and measuring](docs/decisions/metric-and-measuring.md).

## Policy: acceptances, baselines, changed files

- **An acceptance** names one unit by file and unit, with a written reason. The gate throws when the unit
  was not measured, is back within both ceilings, or has no reason. Never add a plain suppression beside
  it. An accepted unit is still measured and reported.
- **A baseline** is a ratchet without an argument: it caps a unit at what it already scored.
- Both use one key, `Get-PSCxPolicyKey`: `File` and `Unit` as two fields. It is not `Get-PSCxUnitKey` in
  `Ast.ps1`, which keys a node during a walk.
- `File` is relative to the working directory with forward slashes. A record is named by the path the
  caller took, a change is matched by the real path behind links; keep the two apart. How a
  path is written is decided only in `src/Path.ps1`.
- Duplicate names get an ordinal (`#1`, `#2`) that is not stable, so a baseline entry with one is refused, and an update does not write one.
  Never use a line number instead. A scope modifier (`global:`) is not part of the name, and recursion
  compares names the same way.
- `-ChangedFile` and `-ChangedDiff` take the caller's list or diff. There is no `-ChangedSince <ref>`, and
  the module starts no external process.
- An empty changed list is refused, and so is a listed `.ps1` or `.psm1` that is not there. A list without
  PowerShell passes and says so. `scope.changedFile` is `null` for a whole run, never `[]`.
- `-ChangedDiff` gates only units that own a changed line, but the policy is checked against every unit of
  the files read (`Measured` beside `Units`).
- The ceilings travel with a breach (`Get-PSCxBreach`). No output looks one up for itself. Their default
  is `$script:PSCxDefaultCeiling` in `src/Config.ps1`, not a parameter default.

More: [policy and changes](docs/decisions/policy-and-changes.md).

## Input, errors and reports

- **The gate refuses a path it could not read, not only a run that measured nothing.** Both rules are
  ordered in `Get-PSCxScanFault`; keep that order, or one of them can never fire. For a path without
  PowerShell the gate refuses and `Measure-PSComplexity` does not.
- Nothing in `src/` swallows an error. A `catch` throws again with more detail.
- A file that cannot be read is not a parse error: tell them apart by `ErrorId` (`FileReadError`), never by
  message text.
- Both commands take a path by value and by property name, with `FullName` as alias. `PSPath` is not one.
- `Test-PSComplexity` returns a bool over the same scan. Don't make it return violations. Facts about the
  run go into the scan (`Get-PSCxScan`), which stays internal.
- A published format makes a misleading document impossible: no `passed` without `thresholds`, and
  `metricVersion`, `scope` and `skipped` are required.
- Schemas: validate the report **file**, not a parsed object. `Test-Json` ignores `not`; write a forbidden
  property as `false`. Prefer a type union to `oneOf`. Extra properties stay allowed in the report;
  `schemaVersion` moves only when a field changes meaning or disappears. A test pins the field list.
- `ConvertTo-Json` cuts off below its depth without an error. Write documents through `Save-SharedDocument`,
  which refuses one that was cut off.
- `Save-SharedText` writes every file, and resolves the path through PowerShell: .NET does not follow
  `Set-Location`. Write documents before reporting an error, which may end the command.
- The module checks a config itself, because `Test-Json` words its messages differently per PowerShell; a
  test holds those checks and `schemas/v1/config.schema.json` to the same answers.

More: [input and reports](docs/decisions/input-and-reports.md).

## Code

- `tests/Layering.Tests.ps1` lists every file-to-file call in `src/`. A new pair needs an entry there, one
  that is gone must leave the list, and the graph has no cycles. `Ast.ps1` knows nothing about metrics;
  `Report.ps1` calls only `shared/Document.ps1`.
- A function belongs where the thing it consults lives, not where it is called. `Ast.ps1` answers what the
  parent chain looks like relative to a unit; it is not a place for helpers.
- A new `src/*.ps1` goes in the list in `PSComplexity.psm1`. Keep that list: no `NestedModules`, no classes.
- File headers in `src/` are `#` lines: a `<# #>` block above a function becomes its help. Check the top of
  a file after moving anything out of it.
- Never start a comment in `src/` with the marker `InlineAccept.ps1` reads: the self-gate takes it as real.
- ASCII only in `src/` and `tests/`.
- **Never use `.GetNewClosure()` on a script block that reads a `$script:` variable.** It comes back empty
  without an error: every function disappears and the gate passes.
- `Write-Output`, never `Write-Host`, in `tools/`. A function that returns a value prints nothing: the text
  would join its result, so the caller prints progress.
- A comment says why the code is right, not what was once wrong; history goes in the changelog or the
  issue. Where a wrong assumption is tempting, the whole argument stays beside the code, because this
  file and `docs/` do not ship.
- Test a claim about PowerShell or .NET before designing around it. When a check finds nothing, first
  prove that it can find something.

More: [overview and architecture](docs/decisions/overview.md).

## Supported versions

- **This repository's own suite** is written for and tested against **6.3.0**, which is `PESTER_VERSION` in
  `.github/pins.env`. It does not run on Pester 5.
- **A consumer** can use the module from Pester 5.0.0 and later:
  one leg per minor from **5.0 to 6.3**, fourteen in all. That gate starts Pester with
  `Invoke-Pester -Path <file> -PassThru`, identical on every version through 6.3.0; never with
  `New-PesterConfiguration`, which 5.0 lacks.
- A test compares these three sentences with `pins.env`. Change them with the pins.
- **PowerShell 7.0 and later.** One leg per minor, on Windows only, because 7.0 and 7.1 do not start on a
  current Ubuntu. Each leg measures a fixture without Pester, compared with the current host and never with
  scores written in the gate, and then runs the whole suite. Don't cross the Pester and PowerShell legs.
- Write `src/` in the form that means the same on every supported version. If none exists, one branch in a
  new `src/Compat.ps1`, on what the host can do and never on its version. Don't declare a mutant equivalent
  because a newer PowerShell makes the line do nothing.
- A test that an older host cannot run asks for the ability, not the version, and is listed in
  `$script:PSCxOlderHostGap`.
- Check in which framework version a new `[Type]` in `src/` arrived. `PSUseCompatibleTypes` does not see it.
- Every leg is the newest patch of its minor, the floor's too. An exemption carries a reason that is checked.
- A gate tells "this version could not be obtained or started" apart from "the module is wrong under it",
  also when the control throws. It tries every leg and refuses an empty list.
- GitHub release lists are paged, and `@(Invoke-RestMethod ...)` nests: assign it directly. Prove a watcher
  with a planted fault.

More: [supported versions](docs/decisions/supported-versions.md).

## Self-mutation and tests

- `psmutant.self.config.json` maps each source file to its covering suites. **A test in another file covers
  the code but cannot kill its mutants**: check the map before choosing where a test goes.
- A covering suite is cheap, because every mutant runs it again. Time a new file alone with a scratch
  config first. Moving a file to a cheaper suite, or changing `workers` (3), needs the same mutant **count**
  and the same **verdicts**, not just the same score.
- `coveredLinesOnly` is `false`, which is safe only while coverage is 100%. If coverage drops, turn it on
  first. CI's division over two machines needs it `false` too.
- Three mutants run at once in one process: a test never writes `$env:` and never names a fixture after
  `$PID`; use a GUID (`tests/ParallelSafety.Tests.ps1`). `Push-Location` is fine.
- A data file that tests read goes in `sandboxSubtrees`, or the baseline fails with a missing path.
- A `_` comment key is allowed only at the top level of that config, not inside `tests`.
- `tests/PolicyScale.Tests.ps1` is in no covering suite on purpose: it is a timing test.
- Covering a function does not prove it is applied: keep the end-to-end tests in `tests/Measure.Tests.ps1`.
- A test that says something is excluded also asserts, in the same call, that something else is included.
- Assert the exact path string. A pattern on the platform's separator means something else on Linux.
- The suite passes in reversed order and leaves the environment as it was. Failure messages name
  environment variables, never their values.
- When every test fails without an error record, suspect the installed Pester first and reinstall it.
- Coverage keeps `UseBreakpoints`: a nested Pester run destroys the default tracer.

More: [mutation and tests](docs/decisions/mutation-and-tests.md).

## Workflows and tools

- Every gate is a committed script in `tools/`, and running it by hand is the same as passing it. Its pass or
  fail decision is a tested function in `tools/ReleaseDecisions.ps1` or `tools/shared/`.
- `tools/shared/`, `src/shared/` and `tests/<name>.Tests.ps1` of each file in `src/shared/` are the same, byte
  for byte, in PSMutant. Change one there too, one pull request each. Names start with `Gate` in `tools/shared/`
  and with `Shared` in `src/shared/`; both folders call nothing outside themselves.
- Versions and lint paths come from `.github/pins.env`, never inline. Action SHAs are pinned per workflow,
  with the version in a comment.
- Exclude a lint rule by name with a reason, never by severity. There is no `-Severity` filter.
- Every job has `timeout-minutes`; every workflow a concurrency group and `permissions`. `publish.yml` never
  cancels a run in progress. `tools/Test-PSCxCiParity.ps1` checks these; dropping a rule there is a
  decision, and its rules never name a workflow file.
- Branch protection and `publish.yml` read only `test (ubuntu-latest)` and `test (windows-latest)`, the last
  job in `ci.yml`. A new job goes in its `needs`, and it keeps `if: always()`. A planned skip skips steps
  with `if:`, never a job and never through `paths:`.
- `tools/Test-PSCxJobResult.ps1` refuses what could hide a gate in `ci.yml`: `continue-on-error`, a shell
  other than `pwsh`, `exclude` in a matrix, an unlisted step condition (`$script:PSCxStepCondition`), a
  missing step (`$script:PSCxRequiredStep`).
- CI divides self-mutation by source file (`tools/MutationParts.ps1`). All parts together are the gate; a
  file is in exactly one and is never cut in pieces.
- The gate plan lists **safe** paths; an unknown path or empty list runs everything. Only pull requests are
  planned.
- `publish.yml` waits for the newest `ci.yml` run of the tagged commit that no pull request started
  (`tools/Wait-PSCxCiRun.ps1`), up to two hours. Its job limit stays longer than that wait.
- Don't write a count that changes into prose; let a script print it, or let a test compare it.

More: [gates and CI](docs/decisions/gates-and-ci.md).

## Layout

| File in `src/` | Holds |
|---|---|
| `Measure-PSComplexity` | the two public commands; wiring only |
| `Scan` | paths in, measured units out; the metric version. The only file that talks to all metric files |
| `Ast` | unit discovery, which unit owns a node, nesting. Pure |
| `Cyclomatic`, `Cognitive`, `Size` | the two metrics and lines of code |
| `shared/Link`, `shared/Document` | where a path leads; writing a file, and a name as SARIF's URI. The same in PSMutant |
| `Path` | what a file is called, and whether two names are one file |
| `Change` | which files a run is about, and changes it should have read and did not. Asked by the scan, the commands and the editor rule; never scans |
| `Diff` | changed lines from a unified diff. Pure |
| `Policy`, `InlineAccept` | who is excused and on what terms; acceptances written in the code. Pure |
| `BaselineFile` | reads and writes the baseline |
| `Config`, `ConfigFile` | what a `.pscomplexity.json` means (pure); finding it, never outside the repository, and reading it |
| `Report`, `Markdown` | JSON and SARIF, and reading a document back; the Markdown summary |
| `AnalyzerRule` | one file's findings for the editor rule in `rules/`. Applies the policy, never refuses |

Keep deciding and file access in separate files, as with `Policy` and `BaselineFile`. `schemas/v1/` holds
the published formats, `tools/` the gate scripts.
