# Paths that cannot be read, pipeline input and the published formats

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
  `System.Collections.Specialized.OrderedDictionary`. `Save-SharedDocument` refuses a document that
  was cut off, because raising the depth fixes today's document and the next nested field
  reintroduces it. It used to look for such a type name in the text, and so refused a report whose
  acceptance reason held one; it now serialises again at the greatest depth and compares.

  **One function writes every file**, `Save-SharedText`, and it resolves the path through PowerShell.
  .NET resolves a relative path against the directory the process started in, which `Set-Location`
  does not move, so the folder was made in one place and the file looked for in another.
  `[IO.Path]::GetFullPath` has the same fault and does not know a PowerShell drive. It is in
  `src/shared/Document.ps1` and not in `Path.ps1`: it says where a file goes, not how a record is
  written, and PSMutant writes its reports with the same code.

  **Documents are written before an error is reported.** Where errors stop a script, as in GitHub
  Actions, an error written first means that there is no report to read the reason in.
