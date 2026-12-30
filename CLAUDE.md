# PSComplexity — AI Assistant Development Guide

Cyclomatic and cognitive complexity for PowerShell, computed from the AST. Cognitive
complexity **implements the SonarSource metric in full, and extends it for PowerShell
constructs the specification does not cover** -- `ForEach-Object`, `Where-Object`, the
`.ForEach()`/`.Where()` methods, `&&`, `||`, `??` -- each scored by the rule it most resembles. Every reference example still scores
exactly as published. This used to say "a faithful port"; that was accurate before the
extensions and is not now, and the README lists them. Ships `Measure-PSComplexity` (data) and `Test-PSComplexity` (CI gate).
Published to the PowerShell Gallery.

---

## The rule that matters most here

> **This is a code-quality tool, so its own numbers are the product. PSComplexity must
> hold itself to 100% line coverage and 100% self-mutation, and must pass its own
> complexity gate.**

A tool that fails a build for complexity has no standing if its own units are over the
ceiling, and a metric nobody has fault-tested is just arithmetic nobody has checked.
`psmutant.self.config.json` sets `thresholds.break` to **100**, and
`tests/SelfComplexity.Tests.ps1` runs the gate against `src/`.

Current state: **100% line coverage, 100% self-mutation, gate passes.** Keep it there —
a change that drops any of the three is not finished.

**What the self-mutation 100% covers.** PSMutant mutates only lines the baseline executed, and
since its 0.6.0 a line counts as executed when the innermost command spanning it ran -- so the
continuation lines of a multi-line statement are in the set, where before they were silently left
out. A line no command spans -- a parameter declaration -- can never count as executed, so the
self config sets **`coveredLinesOnly: false`** and mutates every line. That is safe only because
coverage is gated at 100%: the lines it adds are exactly the parameter declarations, not code
nothing ran. The gate's 15 / 15 ceiling defaults USED to be among them; since #164 they are
`$script:PSCxDefaultCeiling` in `src/Config.ps1`, because 15 applies only when neither the command
line nor a config sets a ceiling and a parameter default cannot tell "not given" from "given as
15". `tests/Config.Tests.ps1` kills its mutants, and `tests/Measure.Tests.ps1` still sits a unit on
each side of each ceiling end to end. The declarations that remain are
`Position = 0 -> 1` and `0 -> (-1)` on `-Path`, **declared equivalent** in the config: `-Path` is each
command's only positional parameter, so 0, 1 and -1 bind identically. If coverage ever drops below 100%,
`coveredLinesOnly` has to come back on first, or every uncovered mutant becomes a survivor.

---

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

**The self-mutation gate runs THREE MUTANTS AT ONCE, and that is safe here for a reason worth
keeping.** `workers: 3` took 554 mutants from 289s to 142s. Every worker is a runspace in ONE
process, so they share the environment and they share `$PID` -- a test that WRITES an environment
variable, or names a temp fixture after the process id, is then a test racing itself. Nothing in
`tests/` does either: no test writes `$env:`, and every fixture already carries a GUID. Both
hazards bit PSMutant's own suite and had to be fixed there first, so this is a property to keep
rather than one to assume -- and `tests/ParallelSafety.Tests.ps1` keeps it (#188). It parses every
file in `tests/` and fails, naming file and line, on an environment write or a use of the process
id. Reads of `$env:` are fine and common; the scan tells a read from a write by the tree, not the
text. The order-independence gate does not cover this: it sees a variable a test leaks, not one
written and restored, which is still a race between workers.

**If every test fails with no error record -- even one with no assertion in it -- suspect the
installed Pester before the code.** It happened here once (PR #114) and a reinstall of that one
version fixed it. It was blamed on PSMutant at the time; Fortigi/PSMutant#156 reproduced it in a
fresh process that never loaded PSMutant, so it was a damaged install, and PSMutant's own red
baseline now says to reinstall when no failing test carried an error.

`Push-Location` is fine, checked rather than assumed: a location is per-runspace, and a child
setting its own leaves both `$PWD` and `[Environment]::CurrentDirectory` alone in the parent.

**The acceptance for changing that number is TWO numbers** -- the same mutant COUNT and the same
VERDICTS as a serial run, not a score that happens to match. That is the same rule this file
already states for moving a file to a cheaper covering suite, and for the same reason: a smaller
mutant set scoring the same is precisely the failure this project exists to find in other people's
code. Measured before it was switched on: 554 both ways, identical and in order.

Three rather than `0`, which means ProcessorCount - 1. The two are the same number on the
ubuntu-latest runner a public repo gets, and `0` is worse on a developer's machine: wall clock has
an optimum and gets worse past it, because the workers share one GC heap.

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

**Pester version split**: the suite is written for and tested against **6.3.0**, which is what
`.github/pins.env` sets as `PESTER_VERSION` and what CI and `publish.yml` both run. It uses the
`Should-Be` assertion family, so it does not run on Pester 5 at all.

The estate pin above, and the leg range and newest leg below, are written out in prose, and
`tests/Release.Tests.ps1` holds each of those three sentences equal to what `pins.env` derives --
so this note deliberately repeats no number of its own. Reword one and that test fails, which is the intent; older
Pesters cited as measurements elsewhere in this file are history and are left alone.

That is a statement about this repo's OWN suite, not about what a consumer needs. **PSComplexity
is usable from Pester >= 5.0.0**: it is an ordinary module with two commands, and a consumer
gating on it does so from inside their own Pester run, which is not this one.
`tools/Test-PSCxPesterCompatibility.ps1` proves that separately against every version in
`PESTER_COMPAT_VERSIONS`, which is why several other Pesters are installed in CI -- it separates
"this Pester cannot run OUR suite" from "this module is broken for a Pester 5 consumer".

**The tested range is now the supported range**: one leg per minor from **5.0 to 6.3**, fourteen
in all, about four seconds each. It used to be one version, 5.7.1, and the floor the manifest
promises had never once been executed.

**One leg per MINOR, and the middle is not interpolation.** Floor-plus-latest was the first plan
and is not enough: `New-PesterConfiguration` arrived in 5.1.0, which is invisible at both ends of
the range and fatal in between. Anything landing mid-range has that shape.

**Every leg is the newest patch of its minor, the floor's included.** It used to be `5.0.0` exactly,
on the argument that the promised number should be the exercised one. A consumer does not install
5.0.0 when 5.0.4 exists, so that proved a version almost nobody runs -- and it made this the one
list needing an exemption, which anything watching these pins for staleness would have to be taught.
A rule with one exception is two rules.

**Pointed at 5.0.0, the old gate said the module was broken -- and it was the gate.** It built its
configuration with `New-PesterConfiguration`, so under 5.0.0 the command was missing, PowerShell
autoloaded a newer Pester by name, and the assemblies collided; the error named versions and never
mentioned this module. It now invokes through `Invoke-Pester -Path <file> -PassThru`, the oldest
surface Pester 5 has and identical on every version through 6.3.0 -- which is also what a consumer
writes, so the gate exercises the path it describes.

**A control that THROWS is an environment failure and must be caught as one.** The control exists
to tell "this Pester cannot run here" from "this module is broken", and the script reported that
correctly whenever the control *returned*. A throw went straight past it to the generic exit-code
check, which blames the module for any non-zero exit. Guard the call, not just its result.

Every leg is tried and every fault collected rather than stopping at the first, and an empty list
is refused: a compatibility gate over zero versions passes every time. A test asserts a leg exists
for every minor in the range, so narrowing the promise by deleting one fails the suite.

This entry read "CI pins 5.8.0, development happens on 6.1.0" -- the two the wrong way round,
and a version that is pinned nowhere. Tracked in **#10**.

---

## Layout

```
src/Ast.ps1                    unit discovery, attribution, nesting depth. Shared. Pure: it
                               parses and walks, and never touches a disk -- which is what lets
                               tests/Ast.Tests.ps1 cover it in two seconds.
src/Cyclomatic.ps1             decision-point counting.
src/Cognitive.ps1              the SonarSource metric (B1 structural, B2 nesting, B3 level).
src/InlineAccept.ps1           acceptances written in the code (#165): which unit a comment above
                               a declaration excuses, and why one excuses none. Pure: text, tokens
                               and the unit table. Do not START a comment in src/ with the marker
                               it reads -- the self-gate would read it as a declaration.
src/Path.ps1                   what a file is called, whoever wrote its name: the one form a path is
                               turned into as it comes in, and whether two names are one file. A
                               record is named by the path the caller took, a change is MATCHED by
                               the real path behind links; keep the two apart, or gating through a
                               link would rename every entry in that project's baseline. Reaches
                               nothing; read a path anywhere else and #231 is back.
src/Diff.ps1                   changed lines from a unified diff (#168): the `+++` and `@@` headers,
                               and which unit owns each changed line. Pure: text and a span table.
src/Change.ps1                 which files a run is about: what -ChangedFile or -ChangedDiff names, less
                               what the config excludes, and the changes the run should have read
                               and did not. Asked by the scan, and never scans.
src/Policy.ps1                 which units are excused from the ceilings, and on what terms:
                               acceptances, baselines, and the ONE unit-identity key both use.
                               Pure.
src/BaselineFile.ps1           the baseline file: read it, refuse it, write it back. The I/O
                               half of the policy, kept apart so the deciding half stays pure.
src/Scan.ps1                   the scan: paths in, measured units out, as data. Owns the
                               metric version, and is the only file that talks to all three
                               metric files.
src/Measure-PSComplexity.ps1   the two public projections over the scan: Measure-PSComplexity
                               and Test-PSComplexity. Wiring, and nothing else.
src/Report.ps1                 the two published formats -- our JSON report and SARIF -- and
                               the two functions that touch a file.
src/Markdown.ps1               the Markdown summary (#167): hotspots, per-file totals, the
                               gate's breaches, a comparison with a previous report. Renders what
                               the scan and the gate decided; Report.ps1 writes the file.
src/AnalyzerRule.ps1           the editor rule (#163): one file's findings with the gate's verdict,
                               for rules/PSComplexity.Rules.psm1 -- the thin PSScriptAnalyzer rule
                               module that ships in the package and calls it through module scope.
                               It applies the policy and never refuses; refusing is the gate's.
src/Config.ps1                 what a .pscomplexity.json may say and what it means for one gate
                               run (#164): the faults, the globs, the command line winning, the
                               per-file ceilings. Pure, like Policy.ps1.
src/ConfigFile.ps1             finding the config (up to the repository root, never outside one)
                               and reading it. The I/O half, like BaselineFile.ps1.
schemas/v1/report.schema.json  the report format. Ships in the package; a consumer validates
                               against it without reading this repo.
schemas/v1/config.schema.json  the config format, for editors. The module checks the same rules
                               itself, because Test-Json's messages differ by PowerShell version
                               and 7.6.7 writes none for a fault inside a list (#197); a test in
                               tests/Config.Tests.ps1 holds the two to the same answers.
```

**A covering suite must be CHEAP, not only complete, and the cost is measured rather than
guessed.** Every mutant of a file re-runs that file's covering suite, so the gate costs
*mutants x suite*. `tests/Measure.Tests.ps1` takes 18 seconds because it measures real source,
and that is the right price for what it proves -- but it is the wrong price to pay 100+ times.

That is why `src/Policy.ps1` and `src/BaselineFile.ps1` exist as separate files with their own
suites rather than sitting in `Measure-PSComplexity.ps1`, and why `src/Ast.ps1` has
`tests/Ast.Tests.ps1`. Measured, not assumed: Policy's 125 mutants cost **19 minutes** against the
measuring suite and **59 seconds** against a pure one; moving the two baseline-file functions out
took another eight minutes off; and Ast's 57 mutants went from **~22s each** -- it was mapped to
*two* suites and paid for both -- to a suite that runs in 2 seconds.

**The obvious cheaper fix for Ast was tried first and is provably wrong, which is worth knowing
before anyone proposes it again.** Simply dropping the second suite gives 84% and **50** mutants
where there were 57: with fewer covered lines, `coveredLinesOnly` produces fewer candidates. A
smaller set scoring the same is precisely the failure this project exists to find in other people's
code. So the acceptance test for moving a file to a cheaper suite is **two** numbers, not one --
the same mutant COUNT and the same verdicts. A score alone cannot tell the two apart.

The eight mutants only the expensive suite had been killing were all in the naming and identity
functions, which the cheap sibling suite never exercised because it tests scores rather than names.
That is the general shape: when one suite covers something only incidentally, moving to a cheaper
one means writing the assertions that were never written. The end-to-end
proofs did not move -- `Measure.Tests.ps1` still drives all of it through `Test-PSComplexity`,
because covering a function is not covering its application and neither gate can tell the
difference. They are simply not what each mutant pays for.

Before adding a file to `mutate`, run it alone with a scratch config and look at the seconds. The
whole gate has to fit inside its CI job alongside everything else, and it reached 34 minutes once
during this work.

**Profile before choosing which half to make cheaper.** The obvious reading of an 18-second suite
is that its fixtures are expensive; measured, `tests/Measure.Tests.ps1` spends **16.7s in test
bodies against 2.3s of setup**, so sharing fixtures would have bought two seconds. The cost is 134
tests each measuring real source, which is what those tests are for. Moving mutants off the suite
is the lever; making the suite cheaper is not.

**An assertion about a SEPARATOR is a platform assumption.** `Should-NotBeLikeString
"*$([System.IO.Path]::DirectorySeparatorChar)*"` passed here and failed on the Linux leg, where
that character IS `/` and the correct answer is full of them. The claim it reached for -- that the
code replaces the platform separator rather than a literal backslash -- is a **no-op on Linux** and
not observable there at all, which is the same reason a hard-coded backslash once survived every
mutant while looking tested. Assert the exact string instead; it says the observable half on both
platforms and is stronger anyway.

**Splitting a file moves whatever now sits first in it into the header's shadow.** A `<# #>` block
immediately before `function` IS that function's comment-based help. `Measure-PSComplexity.ps1`
carried one harmlessly for as long as an internal function sat first; splitting the scan out put a
PUBLIC command there and three help tests failed on the same run. File headers in `src/` are `#`
line comments for exactly this reason -- check the top of a file after moving anything out of it.

**A `_`-prefixed comment key is exempt only at the TOP level of the config.** Inside the `tests`
object it is read as a mutate path, and the run dies looking for a file named after your comment.
Found the hard way.

**The mutation config maps each source file to specific test files.** `src/Cyclomatic.ps1`
maps only to `tests/Cyclomatic.Tests.ps1`; `src/Ast.ps1` maps to the Cognitive and Measure
suites. A test placed in the wrong file covers the code but **cannot kill its mutants**,
which has already happened once here — a ternary case landed in `Measure.Tests.ps1` and
the mutant survived a test that exercised it. Check `psmutant.self.config.json` before
choosing where a test goes.

**`Policy.ps1` holds acceptance and baseline together because they share a key.** An acceptance
is a *decision* -- a written argument that excuses a unit outright. A baseline is a *ratchet* --
no argument, caps a unit at what it already scored, and exists so the gate is adoptable on a
codebase that is already red. Different promises, so they fail differently. What they must never
differ on is what "the same unit" means: two key builders would each be right on their own terms
and disagree in exactly the case nobody tests.

That key is `Get-PSCxPolicyKey`, and it is **not** `Get-PSCxUnitKey` in `Ast.ps1`, which keys an
AST node during a walk. The two collided when this file was split out -- the module loaded and
every measurement failed -- so if you add a third key, check the name first.

**Unit identity is unique but not stable, and only the baseline cares.** Duplicate definitions in
one file are told apart by an ordinal (`Get-Thing#1`, `#2`), which renumbers when a duplicate is
inserted above it -- measured: inserting a third `Get-Thing` at the top moves the unit that was
`#1` to `#2`, and `#1` then names a function nobody recorded. An acceptance keyed that way is
re-read by whoever edits the file; a baseline is committed once and reviewed rarely, so a baseline
entry with an ordinal in it is **refused** rather than approximated. A line number is no better
and worse in the ordinary case, where it churns on every edit above the unit.

A function's **scope modifier is not identity** (#158): `function global:Get-Fact` is the unit
`Get-Fact`, so adding the modifier cannot orphan a baseline entry. It was dropped in 0.6.0 because
that release's metric version change already forces every baseline to be regenerated -- a key
change was never going to be cheaper. Recursion compares names the same way, through the one
pattern in `Ast.ps1`; the two must agree, or a scoped function stops counting its own calls.

**Who decides what "changed" is, is the decision #7 owned.** `-ChangedFile` takes a list; there
is deliberately no `-ChangedSince <ref>`. A diff is not a fact this module can compute -- it needs
a base, and every way that goes wrong goes wrong in the CALLER's environment: a shallow clone where
the ref was never fetched, a detached HEAD, a merge base that is not what the reviewer sees.
Resolving it here would turn those into a complexity tool refusing to run, several layers from the
shell where they can be fixed. It also keeps this module free of an external process, which it has
never had.

`-ChangedDiff` (#168) keeps that decision: the caller still produces the diff, and the module reads
only its headers. It narrows `-ChangedFile` to the units owning a changed line, but the policy is
still checked against every unit of the files read -- the scan carries `Measured` beside `Units` for
exactly that -- so an acceptance for an untouched unit in a touched file is judged, not mistaken for
a renamed one.

The guard that earns its place is the **empty list**: a `git diff` that fails prints nothing and
exits 0, and taken at face value that is a confident pass over zero units. So an empty
`-ChangedFile` is refused, while a run whose changed files simply hold no PowerShell passes and
says so -- those are different situations and only one of them indicates a broken pipeline.

The second guard is a **listed `.ps1`/`.psm1` that is not there** (#160). The list is resolved
against the current directory and git prints it relative to the repository root, so a gate run from
a subdirectory matched nothing and passed -- the docs-only exemption above is exactly what let it
through. It is still not a git dependency: the module checks the list it was handed against the
disk, and the fix it names (run from the root, `--diff-filter=d`) stays in the caller's script.

A filtered run emits a notice because a passing gate is otherwise silent, and `scope.changedFile`
in the report is `null` for a whole-tree run rather than `[]`: absent and empty are different
answers, and only absent may be read as a measurement of everything under `path`.

**The unit table is built once per file and passed down.** `Get-PSCxUnitTable` used to be a full
`FindAll` traversal invoking a PowerShell predicate for every node, run three times against the
same AST in one pass -- once for the line numbers and once inside each metric map. It reads the
index's type buckets now (#155): 209ms to 7ms on a 28k-node file. The maps still take it as a
**mandatory** parameter: an optional one with a fallback would be a branch whose two arms produce
identical output, which no test could distinguish from its own absence.

**One object holds everything about the file being measured.** `Get-PSCxFileIndex` builds it,
`Get-PSCxParsedScan` keeps it for the length of one measurement, and every lookup and collector takes
it as `-Index`. So there is nothing to clear between files and no caller that has to remember to.
`tests/Layering.Tests.ps1` holds the other half: no function in `src/` writes a `$script:` variable.
State of one run or one file is passed along; a `$script:` value is a constant set at load.

**The per-row helpers read its tables through indexers** (#155), because a .NET method call costs
PowerShell many times what an indexer does. A boundary can be `$null` (top-level code), which an
indexer cannot tell from a miss, so `Get-PSCxUnitBoundary` asks the DEPTH table whether a node is
known: a depth is never `$null`.

**One walk buckets every node by TYPE, and the metrics read the buckets.** Each collector used to
call `Ast.FindAll(scriptblock, $true)`, which invokes a PowerShell predicate per node -- **34 full
traversals per file, 52 with `-Detailed`**. `Get-PSCxFileIndex` walks once, and runs no
PowerShell per node at all: `FindAll` gets `HashSet.Add` as its predicate and `ToLookup` gets
`Object.GetType`, both as delegates. A per-node loop was the most expensive thing in a measurement,
and most nodes are never asked about.

Exact-type and assignable lookups are spelled separately, and that is easy to undo.
`Get-PSCxNodeByTypeName` answers `GetType().Name -eq`; `Get-PSCxNodeByKind` answers `-is`. They agree
today for every type in the vocabulary -- the only Ast subclass, `BaseCtorInvokeMemberExpressionAst`, is not reachable
through `FindAll` in PowerShell 7.6, which the suite pins -- and they stop agreeing the day that
changes. One spelling for both would pick a winner nobody decided on.

The union path orders by the walk (`Intersect` with its node list) and not by extent offset, because a node
and the node it CONTAINS can start at the same offset and pre-order puts the container first. There
is no single-bucket shortcut: its answer is the same nodes in the same order, so it would be a branch
nothing could observe.

**A node's unit and nesting depth are worked out on demand, from its parent's.** `boundary(n)` is the
parent's boundary unless the parent is a body owner, `nesting(n)` is the parent's nesting plus one if
the parent raises it. `Initialize-PSCxNodePlace` goes up only to collect the ancestors, as far as the
first one already known, and works the answers out on the way down again. Each node is worked out at
most once, so a deep file stays linear, and only the nodes a metric asks about are.

**The nesting half of that is easy to get wrong in a way tests do not catch.** Memoising the upward
walk was tried first: boundary answers along a chain are all equal, so caching them on the way up is
correct, but nesting answers *decrease* going up. Cached on the way up they come out one too high
for every node except the one asked about -- which reported cognitive **200 where the answer was
20100**, with all 558 tests passing, because the suite pins shapes and small fixtures rather than
totals over a deep one. Anything touching this needs a before/after comparison of real totals, not
a green suite.

**In a per-node loop, a .NET METHOD call is the cost -- not PowerShell being interpreted** (#154).
PowerShell reaches an indexer or a property through a fast path, under 1us, and a .NET method through
its general binder: measured per call, `TryGetValue` with a `[ref]` 17us, `HashSet.Contains` 7.6us,
`List.Add` 8.7us, `GetType()` 4us. Handing a .NET method to .NET code as a delegate pays none of that.
So a C# `AstVisitor` compiled with `Add-Type` stays declined: there is no exception to the
self-mutation rule here, and none needed. A compiled LINQ expression tree is not a way round it
either -- its logic is data PSMutant cannot mutate.

**`Get-PSCxSelfCallCandidate` is a sieve, and may only err one way.** What it lets through wrongly
costs time; what it holds back wrongly is a recursion nobody counts. So it knows less than
`Test-PSCxSelfCall`: a nameless command, a name starting like a script path, and the name of any
function in the file all go through. A new form of self-call has to pass the sieve first.

**`FindAll` does not return every parent.** The `base()` call PowerShell synthesises for a class
constructor (`BaseCtorInvokeMemberExpressionAst`) is left out, while its arguments are returned. The
`Parent` chain does run through it, so walking up needs no case for it. `tests/Vocabulary.Tests.ps1`
pins that it is the only one: a second would be a construct no collector can find.

**Measure a performance claim by interleaving, and check the direction before believing it.** The
issue behind this reported ~18%. Two wall-clock A/B attempts here disagreed about the SIGN -- the
change looked 32% slower when its process ran second and 6% faster when it ran first -- because
whichever side ran later paid for whatever else the machine was doing. Interleaved CPU time over
three pairs gave a consistent **~8%**, with byte-identical output every run. The lesson is not the
number; it is that a single ordered A/B can report the opposite of the truth.

## What a "unit" is

A unit is anything with a body that gets gated on its own: a function/filter, a class
method or constructor, an initialised class property, plus one synthetic `<script-body>`
per file. Class members report as `Class.Member@line`.

Two subtleties worth knowing before touching `Ast.ps1`:

- A class method's body is **itself** a `FunctionDefinitionAst`, nested inside the
  `FunctionMemberAst`. Both are body-owners, so they must resolve to the member or the
  same method is discovered twice — once unqualified.
- Do **not** use `.GetNewClosure()` on a predicate that references a `$script:` variable.
  A closure built inside a function loses the module scope and the variable comes back
  empty. The per-type loops in `Cyclomatic.ps1`/`Cognitive.ps1` *do* need their closure —
  they capture a local loop variable. Opposite requirements, a few lines apart.

## Conventions

- Branches: `feature/<name>` or `bugfixes/<name>`, PR into `main`. One issue per branch.
- **Version**: bump `ModuleVersion` in `PSComplexity.psd1` in the PR; `publish.yml`
  refuses to publish when the git tag and `ModuleVersion` disagree. Update `ReleaseNotes`
  in the same edit. `tools/Test-PSCxRelease.ps1` checks the three agree -- `ModuleVersion`, the
  CHANGELOG heading and `ReleaseNotes` -- which is CONSISTENCY, not completeness: an entry
  nobody wrote is not something it can miss.

  **`ReleaseNotes` is a list of headlines, not the entries.** The gallery prints it as plain
  text -- line breaks kept, no Markdown -- and the whole consumer block arrived there as literal
  `**` and backticks broken mid-sentence. So it holds each `### For consumers` entry's bold
  opening sentence, one line apiece, and a link to the GitHub release, whose body
  `publish.yml` takes from the same CHANGELOG section where GitHub renders it. An entry is a
  paragraph that OPENS bold; the gate refuses a block that does not, because its first entry
  would vanish from the list. `-Apply` regenerates it.
- **Unless the change ships nothing, in which case it takes neither a bump nor a CHANGELOG
  entry.** `publish.yml` stages `PSComplexity.psd1`, `PSComplexity.psm1`, `src`, `schemas`, `rules`,
  `LICENSE` and `README.md`. A branch touching only `.github/`, `tools/`, `tests/`, a config
  or this file leaves the repo at version N building a module byte-identical to the gallery's
  N, so there is nothing for a consumer to observe. The release gate refuses entries under
  `[Unreleased]` above a published `ModuleVersion` and is right to -- that is two people
  installing "N" and getting different code -- but its advice to bump applies when something
  SHIPPED changed. Otherwise drop the entry rather than claim a release, and record the
  reasoning here, beside the gate it describes. A pin bump is the usual case.

  **A change to `README.md` alone takes no bump either**, although `README.md` is staged. Nothing a
  consumer runs is different, and a version that moves for a sentence tells every consumer to
  upgrade for nothing. The packaged README catches up at the next release that ships code. This is
  decided the same way in both Fortigi modules, which gate each other; a rule one states and the
  other contradicts is the drift the parity rules exist to stop for workflows.

  **A change to comments in `src/` alone takes no bump either**, although `src/` is staged, and for
  the same reason: nothing a consumer runs is different. The packaged files catch up at the next
  release that ships code. A comment-only change has no `### For consumers` entry to write, and the
  gate would force one that says nothing.
- **ASCII only** in `src/` and `tests/` — non-ASCII without a BOM trips
  `PSUseBOMForUnicodeEncodedFile` and fails lint.
- Reference scores are the contract: `tests/Cognitive.Tests.ps1` pins the SonarSource
  examples (prime sieve = 7, plain switch = 1, recursive fibonacci = 3,
  `if (a -and b -or c)` = 3). If a change moves one of those, the change is wrong until
  proven otherwise.

---

## Practices to preserve

Habits this repo already has. They are written down because they are cheap to lose in a hurry
and expensive to rebuild, and because each one has already earned its keep.

- **A published format makes the dangerous shape unrepresentable, not merely undocumented.**
  `schemas/v1/report.schema.json` forbids `passed` unless `thresholds` are present, so a
  measurement report cannot carry a verdict nobody computed; and it requires `metricVersion`,
  `scope` and `skipped`, so no number in it can be read without what it excluded. Copied from
  a mutation report, which forbids a score on a partial run for the same reason.

  Four traps come with it, all already paid for elsewhere. **Validate the FILE, not a parsed
  object** -- `ConvertFrom-Json` re-types the ISO-8601 `generatedAt` into a `[datetime]`.
  **`Test-Json` silently ignores `not`**, so a forbidden property is written as
  `"passed": false` in a `properties` block; the obvious spelling is a rule that can never
  fire. **Prefer a type union to `oneOf`**, which reports a failure in every branch. And
  **`additionalProperties` stays true** for the report, because `schemaVersion` moves only when
  a field changes meaning or disappears -- the exact field list is pinned in a test instead, so
  widening is a decision rather than a side effect.

  **A data file the tests read must be in `sandboxSubtrees`.** The mutation sandbox copies only
  what that list names, so `schemas` is there beside `src` and `tests`. Leave it out and the
  baseline goes red before a single mutant is tried, with an error naming a missing path rather
  than the missing subtree -- which is a long way from the cause.

  **`ConvertTo-Json` truncates past its depth SILENTLY**, leaving valid JSON with a .NET type
  name where a value belongs. That shipped here once: every SARIF location read
  `System.Collections.Specialized.OrderedDictionary`. `Save-PSCxDocument` now refuses to write a
  document containing such a marker, because raising the depth fixes today's document and the
  next nested field reintroduces it.

- **A new file-to-file edge in `src/` is a decision, and `tests/Layering.Tests.ps1` makes you
  make it.** Every other gate is blind to DIRECTION: a shortcut call from `Report.ps1` back into
  `Ast.ps1` reaches full coverage and survives self-mutation exactly as a well-layered one does.
  The graph is acyclic because nobody has added a shortcut, not because anything caught one.

  The allowlist holds one entry per file-to-file **relationship**, not per call site, so adding a
  call between files that already have an edge is free and adding the first is deliberate. It
  fails in **both** directions -- an undeclared edge fails, and so does a declared edge the code
  no longer has, because a list describing dropped relationships is one nobody can trust and it
  silently readmits an edge later. It also asserts the graph is **acyclic**, which the allowlist
  alone cannot give: two edges each reasonable on their own review make a cycle between them, and
  nobody reviewing the second is looking at the first.

  Two directions are design decisions rather than bookkeeping. `Ast.ps1` is the shared foundation
  and knows nothing about metrics; `Report.ps1` is a **sink**, asserted separately, because a
  serialiser that reached back into measurement would be deciding what a number MEANS while
  claiming only to write it down.

  So the ceilings a breach is reported against arrive WITH it. `Get-PSCxBreach` in `Policy.ps1` gives
  each unit over a ceiling the ones its file faced, and the warnings, SARIF, Markdown and the editor
  rule all print those. An output that looks a ceiling up for itself is a second answer.

  This file was deliberately not written earlier. With no interior node a cycle was unreachable
  and an allowlist would have been ceremony. The condition for revisiting was recorded in advance
  -- a module that both exported commands consume, living in its own file -- and `src/Report.ps1`
  met it. Writing it while the edges are few and obviously correct is the
  cheap moment -- ratifying a graph nobody remembers agreeing to is the expensive one.

  There is no "one Write-Host" assertion here, and that is deliberate:
  `PSAvoidUsingWriteHost` is not excluded here, so PSScriptAnalyzer already fails the build. A
  second gate over the same property is one more thing to keep in step for no extra coverage.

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
  loads it, except the two files that only one script needs. The weekly `pin-freshness.yml` compares
  the two folders with `tools/Compare-PSCxSharedTool.ps1` and opens an issue when they differ. It does
  not see a difference in line endings or in a byte order mark. A
  function that has to differ moves out of the folder; one that is only alike never goes in.

- **A declared floor is exercised, or it is not a floor.** Two of them here, and they are separate
  gates on purpose: `tools/Test-PSCxPesterCompatibility.ps1` proves a consumer can gate on this
  module from inside every supported Pester, and `tools/Test-PSCxPowerShellCompatibility.ps1` proves
  the module loads and computes the same answers on every supported PowerShell.

  **Do not cross them.** The product would be 14 x 7 legs to answer two questions. Nothing in `src/`
  calls a Pester API, so one says nothing about the other. Each PowerShell leg first measures a fixture
  without Pester, so a Pester that breaks on a host is not mistaken for this module.

  **The PowerShell legs run the whole suite too** (#216), because a fixture runs only a small part of
  `src/`. Planted: `Join-Path` with a list for `-ChildPath`, which only 7.6 and later take, passes the
  fixture on 7.5 and the whole suite on 7.6, and fails the suite on 7.5. Pester 6 does not load on 7.0
  to 7.3, where it picks its .NET 8 build. The gate gives those legs a copy with Pester's Windows
  PowerShell build in that place; an older Pester has no `Should-Be`. If a later Pester drops that
  build, the gate says so. A test that cannot hold on an older host asks that host for the ability, as
  `tests/Report.Tests.ps1` does for `const` in `Test-Json`, and never compares version numbers.
  A test that passes on the runner's own PowerShell and not in a leg fails the gate, skipped or not,
  unless `$script:PSCxOlderHostGap` lists it.

  **Write `src/` for the whole range, not for the newest host** (#215). Prefer the form that means the
  same on 7.0 and on the newest PowerShell. If a newer one makes part of a line do nothing, rewrite the
  line; do not declare its mutant equivalent, because on an older host it is not. Only when no such
  form exists is a branch allowed: then in one file, `src/Compat.ps1`, on what the host can do and not
  on its version number. That file does not exist yet, because nothing needs it. Until PSMutant can run
  a mutant on more than one PowerShell (Fortigi/PSMutant#300), such a branch is not fully
  mutation-tested.

  **One leg per MINOR, and the middle is not interpolation.** `New-PesterConfiguration` arrived in
  Pester 5.1.0 -- invisible at both ends of the range and fatal in between. Every leg, the floor's
  included, is the newest patch of its minor (#120): a consumer does not install the `.0` when a
  later patch exists. A test ties the manifest's own `PowerShellVersion` to the list, so raising the
  floor without adding a leg fails the suite.

  **Compare against the current host, not against numbers written in the gate.** A leg must
  reproduce what this host measured from the same fixture. Hardcoded scores would pin the metric a
  second time -- `tests/Cognitive.Tests.ps1` already does that against the published examples -- and
  would need editing whenever the metric legitimately changes, which is exactly when a compatibility
  gate should keep working.

  **The PowerShell legs run on WINDOWS, and the floor is a Windows guarantee by decision.**
  PowerShell 7.0 and 7.1 are built on .NET Core 3.1 and .NET 5 and need libssl 1.1, which a current
  Ubuntu runner does not ship -- they die with "No usable version of libssl was found" before
  executing a line, so on Linux the gate tested 7.2 upward and reported the declared floor as a
  module failure. The Windows archives are self-contained and all of them start.

  That was left as 7.0 rather than raised to the oldest version runnable on both, and the reason is
  worth keeping so it is not re-argued: a Linux user on a current distribution will not have 7.0
  installed at all, so proving it where it can be run is the useful guarantee. If that stops being
  true -- a distribution shipping a libssl 1.1 compatibility package, or the floor moving for another
  reason -- the trade changes and the leg can move with it.

  **An unobtainable runtime is not a module failure.** Every one of these gates separates "this
  version could not be obtained or started" from "this module is wrong under it", because the whole
  family exists to stop the second accusation being made from the first's evidence.

- **A watcher that cannot see reports no faults, which looks exactly like nothing being wrong.**
  `tools/Test-PSCxPinFreshness.ps1` grew from four single pins to also cover the two per-minor
  compatibility lists, and building it turned up two ways to be silently blind. Both were caught by
  planting a stale leg and checking the watcher noticed -- never by reading the code.

  **`@(Invoke-RestMethod ...)` NESTS rather than flattens.** That cmdlet hands back a JSON array as
  a single object, so the wrap produces one element whose `.tag_name` is every tag at once, `.Count`
  is 1, a paging loop breaks after one page, and a `Where-Object` filter removes the lone nested
  entry. Assign it directly.

  **The GitHub releases API is paged**, and one page of 100 reaches back only to PowerShell 7.2.3 --
  so an unpaged request cannot see 7.0 or 7.1, and the check is blind to precisely the floor it
  exists to guard while reporting confidently on everything newer.

  **An exemption's REASON is checked too, and not by the watcher.** `PS_COMPAT_EXEMPT_MINORS`
  spares 7.6 a downloaded leg because it is the runners' own PowerShell -- true until GitHub moves
  the image, when the old minor silently loses all coverage while its exemption keeps the watcher
  quiet. `Get-GateExemptHostFault` compares each exempted minor with `$PSVersionTable` of the host
  running the suite, asserted on every CI leg and skipped off CI, so the first pull request after
  the image moves fails naming both minors and the fix.

- **`Write-Output` inside a value-returning function joins its return value.** `PSAvoidUsingWriteHost`
  is deliberately not excluded here, so every `tools/` script prints through the pipeline -- and a
  helper that prints progress AND returns a path hands the caller both, concatenated. The symptom
  names a command that is a whole English sentence, and points at the call site rather than the
  print.

  Progress belongs to the caller, whose output nobody captures. Swept the eight scripts in `tools/`
  for functions that both `Write-Output` and `return` a value: there is exactly one such pattern and
  it was fixed on the run that found it, so the negative is confirmed rather than assumed -- and the
  sweep was checked against a planted case first, because a scan that cannot fire proves nothing.

- **A claim about the framework is checkable in ten seconds, so check it before paying for it.**
  The AST index passed `ReferenceEqualityComparer` explicitly, with a comment saying the default
  comparer "would conflate" two structurally identical nodes. It would not: `Ast` overrides neither
  `Equals` nor `GetHashCode`, so `EqualityComparer<object>.Default` is identity already. One probe
  settles it -- `GetMethod('Equals').DeclaringType` is `System.Object`, and both comparers keep two
  identical trees apart.

  The cost of not checking was a **version of PowerShell**: that type is .NET 5, so the module's real
  floor was 7.1 rather than 7.0, in exchange for nothing. The declared floor is what a consumer is
  told; the real floor is whatever the newest API in `src/` needs, and they drift apart silently
  because nothing runs on the declared one.

  **The floor is proven by running on it** (#118): the first PowerShell compatibility leg is 7.0.
  The static proof was tried first and rejected: `PSUseCompatibleTypes` against a 7.0 profile
  reports clean on `[System.DateOnly]`, `[System.Half]` and `Get-Error` alike, so a clean result
  from it says nothing. The leg runs only when the gate plan says so, so when you add a `[Type]` to
  `src/`, still check what framework version it arrived in rather than wait for CI to say.

  What replaced the comparer is the guard that was always the real one: `tests/Ast.Tests.ps1` keeps
  two structurally identical functions apart. Verified it can fail -- swap the tables for a comparer
  that calls everything equal and the second function answers with the first one's unit.

- **An acceptance is a checkable claim, and there must never be a plain suppression beside
  it.** `-Accept` names one unit by file AND unit, carries a written argument, and the gate
  THROWS when the claim stops describing the run: no such unit measured, the unit back within
  both ceilings, or no reason given. The value is entirely in the failure -- a suppression that
  stops applying sits there excusing nothing while the next breach of that unit passes
  unnoticed, which is how every suppression list ages into a mute button nobody dares delete.

  Two design points that are easy to undo. The gate **throws** rather than returning `$false`,
  because a stale acceptance is a fault in the policy and not a complaint about the code --
  returning `$false` sends someone to refactor a unit that is fine. And an accepted unit is
  still **measured**: this is gate policy, not a measurement filter, so a report or a baseline
  built on the same records still sees the unit and its number.

  There is deliberately no ambiguity arm, unlike an equivalence
  declarations. A unit identity is unique within a file, so an exact File+Unit match is one or
  none by construction, and a rule that cannot fire looks exactly like a rule that passes. If
  unit identity ever stops being unique, that is the moment to add one.

- **A gate must refuse a path it could not read, not just a run that measured nothing** (#15).
  These are two rules and both are reachable, which is why they are sequenced in one place --
  `Get-PSCxScanFault`. Every path wrong measures nothing and is answered by the COUNT rule, which
  carries the `-Recurse` hint; SOME paths wrong measures plenty and is answered by the PATH rule.
  Reversed, the count rule could never fire, and a rule that cannot fire looks exactly like a rule
  that keeps passing.

  The second one closed a real hole, and it was this project's own failure aimed inward:
  `Test-PSComplexity @('./src/Ast.ps1', '/nope')` returned **`$true`**. A unit count cannot see a
  mistyped path standing next to a good one, and the underlying `Get-ChildItem` error was
  attributed to `Get-ChildItem`, named a line inside `src/Scan.ps1`, and never reached the
  caller's `-ErrorVariable` -- so all a consumer saw was a green gate.

  `Get-PSCxSourceFile` now returns empty for a path that is neither a literal nor a wildcard match
  rather than letting `Get-ChildItem` raise, and the walk records the fact. **The two reasons are
  kept apart because the two consumers differ**: a path that is not there is a mistake and
  `Measure-PSComplexity` reports it; a path that IS there and holds no PowerShell is an ordinary
  empty outcome, and a measurement command that refused one would fail every legitimately empty
  run -- terminally, under `ErrorActionPreference = Stop`, which is what `Measure-PSCxCoverage.ps1`
  sets. The gate refuses both, because a ceiling applied to nothing is not a gate.

- **An I/O failure is not a parse error, and `ParseFile` will tell you which it was.**
  `Parser::ParseFile` reports a missing file, a directory, a permission denial and a file deleted
  mid-scan through the SAME `[ref]$errors` out-parameter as a syntax error -- it does not throw, so
  no `try` is needed and none was added. What it does carry is `ErrorId`, and `FileReadError`
  separates the two cleanly. Discriminate on that, never on the message text, which is prose and
  may be localised.

  Calling every skip a "parse error" sent the reader to inspect syntax that was perfectly correct,
  and the gate's own advice compounded it -- *"Fix the syntax"* for a file that was merely gone. It
  now says *"could not measure"* and *"Fix the fault named"*, and each skip says which it was. This
  is the same misdiagnosis the scan was built to end, one layer further down.

- **The two public commands take a path by VALUE and by PROPERTY NAME, with `FullName` aliased.**
  `Get-ChildItem | Measure-PSComplexity` appeared to work all along, but bound by coercion -- a
  `FileInfo` has no `Path` property, so it reached the parameter through `ToString()`. Anything
  carrying its path as a property, which is the ordinary shape for an object a caller builds,
  selects or filters, bound to nothing and measured **nothing, silently**.

  `PSPath` is NOT aliased, because it would add nothing: every `FileInfo` and `DirectoryInfo`
  carries `FullName` too, so it would only be a second route for input that already binds.

  *The reason this used to give is no longer true.* It said a provider-qualified path
  (`Microsoft.PowerShell.Core\FileSystem::/x`) could not be matched, and until #171 that was so:
  `.Path` kept the prefix, and the module could not even read a file on a UNC share. Paths are now
  resolved through `.ProviderPath`, and the location through `Get-PSCxWorkingRoot`, so a
  provider-qualified path measures and is named exactly as a plain one. If the alias is ever
  wanted, the open question is which property binds when an object carries both -- not whether
  the path can be resolved.

- **The scan is the measurement; the published output is a projection of it.** `Get-PSCxScan`
  returns what was asked for, which units were found, and which files were skipped and why.
  `Measure-PSComplexity` renders the units to the pipeline and each skip to the error stream;
  `Test-PSComplexity` reads the skips as data. Both walk once, through `Get-PSCxPathScan`,
  which streams per-file scans so the streaming command does not have to buffer a tree to
  share the aggregate.

  Facts about the RUN have nowhere else to live, and a fact that exists only on the error
  stream has to be rebuilt by whoever needs it. The gate used to capture its own module's
  errors with `-ErrorAction SilentlyContinue` -- which swallowed every OTHER error into the
  same variable, so a parameter-binding failure reached the user described as a file that did
  not parse. That was observed during the change that introduced this, not imagined.

  It is the same shape as the rows underneath: emit the rich thing once, project it. A
  consumer that needs run-level facts extends the scan rather than inventing a second shape,
  which is what stops the first one shipped becoming the contract by accident. It is
  deliberately **internal** until something publishes it; when that happens, the cost to weigh
  is that one command would then have two output shapes, and a `| Where-Object` written
  against the record stream returns nothing under the other one.

- **The reference scores are the contract, not examples.** `tests/Cognitive.Tests.ps1` pins the
  SonarSource cases -- prime sieve 7, plain switch 1, recursive fibonacci 3,
  `if (a -and b -or c)` 3. If a change moves one of those, the change is wrong until proven
  otherwise. All eleven reference cases currently pass, including both of the ones the
  specification calls the classic implementation error.

  That is a claim about the SPECIFICATION's cases only. The metric also increments for
  constructs the specification does not cover -- `ForEach-Object`, `Where-Object`, the
  `.ForEach()`/`.Where()` methods, `&&`, `||`, `??` -- which are listed in the README with the rule each is scored by. Those cases
  are pinned in the same file and are equally contractual; the difference is that moving one
  of them is a decision about PowerShell, while moving a reference case is a bug.

  A third kind is labelled `DECISION`: cases the specification leaves open and SonarSource's own
  implementations answer differently, such as a ternary in an `if` condition (#156). The README
  section "Constructs inside a condition" records the choice and both implementations, checked
  against their source -- so a report that one of these is a bug is answered there.

- **A test has to live in the file the mutation config maps to.** `psmutant.self.config.json`
  maps each source file to specific test files. A test in the wrong file covers the code and
  **cannot kill its mutants** -- that has already happened here once, with a ternary case that
  landed in `Measure.Tests.ps1` and left a mutant alive. Check the mapping before choosing
  where a test goes.

- **The metric maps take ROWS, not an Ast.** "The map is a projection of the rows" is then
  structural rather than a claim about a private local, and it is what lets one row set feed two
  projections: `-Detailed` used to collect the cognitive rows a second time for the contributions,
  which was eighteen more traversals of a tree that had just produced them. `Get-PSCxFileScan`
  collects each row set once and hands it on.

- **`Test-PSComplexity` is a thin predicate over `Measure-PSComplexity`, and should stay one.**
  It duplicates no measurement and re-parses nothing. The temptation is to make it return
  violation objects instead of a bool; resist it. Nothing in the backlog routes through it --
  the queued features all build over `Measure-PSComplexity`'s records. Run-level facts went into
  the scan (`Get-PSCxScan`, published through `-ReportPath`), not into a richer verdict.

- **The construct vocabulary is closed against the parser, in both directions** (#32, #18).
  `tests/Vocabulary.Tests.ps1` asserts that every Ast type the parser can emit is either scored or
  excluded with a written reason, so PowerShell gaining syntax turns the suite red rather than
  quietly lowering everyone's scores. The direction is what makes it matter: an unrecognised
  construct can only LOWER a score, so without it the gate passes most easily on the code it
  understands least.

  This was listed as a gap here long after it was closed, with the measurement that motivated it
  -- "5 of 7 cyclomatic types and 4 of 8 cognitive types can be deleted with the suite still
  green". Re-measured: **15 of 15** deletions are now caught, 1 to 9 failing tests each. Delete a
  type from a collector list and run the mapped suite; that is the whole check, and it takes a
  minute.

- **`Ast.ps1` is a layer, not a shared-helpers bucket.** Every function in it answers one
  question: what the parent chain looks like relative to a unit boundary. That is why
  `Get-PSCxNesting` belongs there even though only `Cognitive.ps1` calls it -- placement
  follows what a function consults, not who calls it.

- **Nothing in `src/` swallows an error.** There is no `-ErrorAction SilentlyContinue`, and every
  `catch` -- in `Read-PSCxDocument`, which attaches the path, and in `Get-PSCxVolumeLetter`, which names
  the volume -- throws again rather than continuing. Keep it that way: the failure this project exists to catch is a number that was
  never measured being reported as a number that was, and a swallowed error is how that happens.

  This entry used to say "there is no `try`", which was false and in a way that mattered: read as
  a ban on the keyword it argues against catching-and-rethrowing, which is the one shape that
  makes an error MORE specific. The rule is about swallowing, not about syntax.

- **`.GetNewClosure()` on a predicate that reads a `$script:` variable breaks it silently.**
  A closure built inside a function loses module scope and the variable comes back empty --
  verified: adding it to `$isBodyOwner` in `Get-PSCxUnitTable` makes every function and method
  vanish, the gate returns `True`, and **no error is raised**. The suite does catch it.

  *The other half of what this file used to say is not true.* The per-type loops in
  `Cyclomatic.ps1` and `Cognitive.ps1` were documented as requiring their closure. Stripping it
  from both gives byte-identical output over 164 units and a green suite under two Pester
  versions. That negative was itself checked for vacuity -- renaming the loop variable so `$tn`
  is genuinely unresolvable collapses the score and breaks ten tests -- so the fixture does
  discriminate and the result means what it says.

- **The suite runs in two orders here, and both are checked.** `Invoke-Pester ./tests` discovers
  files alphabetically; the mutation baseline runs the mapped covering suites in the order
  `psmutant.self.config.json` lists them. Those orders differ, so a developer running the suite by
  hand and the gate running it never see the same sequence -- and an order-dependent suite is green
  in one and red in the other. That is not hypothetical: three CI rounds went on finding a
  variable one file cleared in an `AfterEach` and never restored.

  `tools/Test-PSCxOrderIndependence.ps1` runs the suite **reversed** and compares the environment
  before and after. The two halves fail on opposite ends of the same problem, which is why both are
  there: the reversed run catches a dependency by its **symptom** and is a probe rather than a
  proof -- one more permutation, not all of them -- while the environment comparison catches the
  **cause** and is direction-blind, firing on the file that leaks whether or not anything reads it
  yet. Only the second half would have caught that instance.

  **Two other kinds of state were tried and rejected, and the measurements are in the script.** The
  working directory cannot fire, because Pester restores it around a run -- verified with a test
  that wanders off with `Set-Location` and still leaves the location unchanged. Global variables
  fire on a *clean* suite, because Pester promotes every `-ForEach` case table to global scope, so
  keeping them would mean an allowlist that grows with the tests it is watching. A check that
  cannot fire and a check that always fires are the same defect wearing different clothes; neither
  was written and left in.

  The failure message names keys and **never values**. An environment variable holds tokens as
  often as it holds flags, and this message is printed into a build log anyone can read.

- **A pull request pays only for the expensive gates its change can reach.** `Get-PSCxGatePlan` in
  `ReleaseDecisions.ps1` decides, from the files a PR changed, whether self-assessment and the
  compatibility legs run; `tools/Get-PSCxGatePlan.ps1` gathers the inputs and prints the reason for
  each gate. The design is shared with PSMutant, which records the reasons in full: an allowlist of
  SAFE paths so an unknown path runs everything (a changed test runs the compatibility legs too, since
  they run the suite), only pull requests are planned, an empty change
  list runs everything, and steps are skipped by `if:` inside the job rather than by a `paths:`
  filter that would leave a required check pending forever. The parity rules refuse both a
  path-filtered `ci.yml` and one whose expensive steps ignore the plan.

- **A test that pins an ABSENCE must also pin a presence in the same call** (#29, #34). A flat
  `./src` once measured zero files, and the test pinning non-recursive scanning asserted only that
  a nested unit was missing -- so it passed over nothing and certified the bug. When a test says
  "X is excluded", it also asserts something else was included.

- **A number anyone persists carries a version** (#20). `$script:PSCxMetricVersion` in
  `src/Scan.ps1` is stamped on every record, report and baseline, and moves whenever a score can
  change for source that did not. A baseline from another version is refused rather than
  compared, because an unversioned metric re-baselines everything on upgrade, silently.

- **An identity has to survive a commit and a machine** (#14). `File` is relative to the working
  directory with forward slashes, never absolute or platform-separated, and the policy key is
  `File` and `Unit` as two fields -- see the Layout section for why the unit name and not the line.

- **Every gate is a committed script, and a figure in prose is one nobody checks** (#27, #28).
  Coverage was claimed here at 100% long before anything measured it; it is
  `tools/Measure-PSCxCoverage.ps1` now. Where a sentence states something checkable -- the pins
  above are the example -- a test in `tests/Release.Tests.ps1` holds it to the source.

- **A comment says why the code is right; why it was once wrong goes in the CHANGELOG or the
  issue.** State the invariant and the wrong assumption it kills. "Used to", "this comment
  previously claimed" and how a bug was found are history, and history in a comment goes stale
  without anything failing: `PSMutant.psm1` said nothing enforced the layering long after
  `tests/Layering.Tests.ps1` did, and `PSComplexity.psm1` said "these four" over fifteen files.
  `CLAUDE.md` is not a home a comment can lean on for a reader of the package, because it does not
  ship. Where the wrong assumption is genuinely tempting -- the sandbox name, Pester left out of
  `RequiredModules` -- keep the whole argument: beside the code is the only place it gets read.

- **The root module stays a dot-sourced list. `NestedModules` and classes were weighed and
  declined**, with PSMutant, whose `CLAUDE.md` records the reasons. Here `tests/Layering.Tests.ps1`
  would have to stay for every other edge and for acyclicity whatever a nested module did to one.
