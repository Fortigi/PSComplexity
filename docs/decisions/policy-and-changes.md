# Acceptances, baselines, unit identity and changed files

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

`-UpdateBaseline` refuses to write such an entry too (#292). It used to record it, and the next gate
run then refused the file. Leaving the unit out with a warning was the other choice; it would write a
baseline that the gate still fails on, with the reason in a warning CI logs lose. The message holds the advice
for overloads as well as for functions, because the unit's name does not say which of the two it is.

A function's **scope modifier is not identity** (#158): `function global:Get-Fact` is the unit
`Get-Fact`, so adding the modifier cannot orphan a baseline entry. It was dropped in 0.6.0 because
that release's metric version change already forces every baseline to be regenerated -- a key
change was never going to be cheaper. Recursion compares names the same way, through the one
pattern in `Ast.ps1`; the two must agree, or a scoped function stops counting its own calls.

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

- **An identity has to survive a commit and a machine** (#14). `File` is relative to the working
  directory with forward slashes, never absolute or platform-separated, and the policy key is
  `File` and `Unit` as two fields -- see the Layout section for why the unit name and not the line.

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
