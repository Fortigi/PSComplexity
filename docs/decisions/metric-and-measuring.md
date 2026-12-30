# The metric, what a unit is, and how a file is measured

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
  empty.

- Reference scores are the contract: `tests/Cognitive.Tests.ps1` pins the SonarSource
  examples (prime sieve = 7, plain switch = 1, recursive fibonacci = 3,
  `if (a -and b -or c)` = 3). If a change moves one of those, the change is wrong until
  proven otherwise.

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

- **A number anyone persists carries a version** (#20). `$script:PSCxMetricVersion` in
  `src/Scan.ps1` is stamped on every record, report and baseline, and moves whenever a score can
  change for source that did not. A baseline from another version is refused rather than
  compared, because an unversioned metric re-baselines everything on upgrade, silently.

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

- **The metric maps take ROWS, not an Ast.** "The map is a projection of the rows" is then
  structural rather than a claim about a private local, and it is what lets one row set feed two
  projections: `-Detailed` used to collect the cognitive rows a second time for the contributions,
  which was eighteen more traversals of a tree that had just produced them. `Get-PSCxFileScan`
  collects each row set once and hands it on.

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
