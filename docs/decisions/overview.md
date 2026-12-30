# The 100% rule, layout and architecture

*Introduction of the former CLAUDE.md:*

Cyclomatic and cognitive complexity for PowerShell, computed from the AST. Cognitive
complexity **implements the SonarSource metric in full, and extends it for PowerShell
constructs the specification does not cover** -- `ForEach-Object`, `Where-Object`, the
`.ForEach()`/`.Where()` methods, `&&`, `||`, `??` -- each scored by the rule it most resembles. Every reference example still scores
exactly as published. This used to say "a faithful port"; that was accurate before the
extensions and is not now, and the README lists them. Ships `Measure-PSComplexity` (data) and `Test-PSComplexity` (CI gate).
Published to the PowerShell Gallery.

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
src/shared/Link.ps1            where a path leads: every link in it followed as the system does it.
src/shared/Document.ps1        writing a file a caller asked for, and a file name as SARIF's URI.
                               Both files are the same, byte for byte, in PSMutant.
src/Path.ps1                   what a file is called, whoever wrote its name: the one form a path is
                               turned into as it comes in, and whether two names are one file. A
                               record is named by the path the caller took, a change is MATCHED by
                               the real path behind links; keep the two apart, or gating through a
                               link would rename every entry in that project's baseline. Reaches
                               only shared/Link.ps1; read a path anywhere else and #231 is back.
src/Diff.ps1                   changed lines from a unified diff (#168): the `+++` and `@@` headers,
                               and which unit owns each changed line. Pure: text and a span table.
src/Change.ps1                 which files a run is about: what -ChangedFile or -ChangedDiff names, less
                               what the config excludes, and the changes the run should have read
                               and did not. Asked by the scan, by the two commands (to refuse a
                               bad change before a scan starts) and by the editor rule (whether
                               the config excludes the file). Never scans.
src/Size.ps1                   lines of code per unit, counted as SonarQube counts them. Pure.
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
                               reading a JSON document back.
src/Markdown.ps1               the Markdown summary (#167): hotspots, per-file totals, the
                               gate's breaches, a comparison with a previous report. Renders what
                               the scan and the gate decided.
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

**Splitting a file moves whatever now sits first in it into the header's shadow.** A `<# #>` block
immediately before `function` IS that function's comment-based help. `Measure-PSComplexity.ps1`
carried one harmlessly for as long as an internal function sat first; splitting the scan out put a
PUBLIC command there and three help tests failed on the same run. File headers in `src/` are `#`
line comments for exactly this reason -- check the top of a file after moving anything out of it.

## Practices to preserve

Habits this repo already has. They are written down because they are cheap to lose in a hurry
and expensive to rebuild, and because each one has already earned its keep.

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
  and knows nothing about metrics; `Report.ps1` is a **sink** that reaches only
  `shared/Document.ps1`, asserted separately, because a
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

- **`Ast.ps1` is a layer, not a shared-helpers bucket.** Every function in it answers one
  question: what the parent chain looks like relative to a unit boundary. That is why
  `Get-PSCxNesting` belongs there even though only `Cognitive.ps1` calls it -- placement
  follows what a function consults, not who calls it.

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

- **`Test-PSComplexity` is a thin predicate over `Measure-PSComplexity`, and should stay one.**
  It duplicates no measurement and re-parses nothing. The temptation is to make it return
  violation objects instead of a bool; resist it. Nothing in the backlog routes through it --
  the queued features all build over `Measure-PSComplexity`'s records. Run-level facts went into
  the scan (`Get-PSCxScan`, published through `-ReportPath`), not into a richer verdict.

- **Nothing in `src/` swallows an error.** There is no `-ErrorAction SilentlyContinue`, and every
  `catch` -- in `Read-PSCxDocument`, which attaches the path, and in `Get-PSCxVolumeLetter`, which names
  the volume -- throws again rather than continuing. Keep it that way: the failure this project exists to catch is a number that was
  never measured being reported as a number that was, and a swallowed error is how that happens.

  This entry used to say "there is no `try`", which was false and in a way that mattered: read as
  a ban on the keyword it argues against catching-and-rethrowing, which is the one shape that
  makes an error MORE specific. The rule is about swallowing, not about syntax.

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
